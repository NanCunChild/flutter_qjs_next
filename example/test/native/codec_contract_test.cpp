#include "ffi.h"

#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

static void require(bool condition, const char *message)
{
    if (!condition) {
        std::fprintf(stderr, "codec contract: %s\n", message);
        std::abort();
    }
}

static int rejections;
static void *channel(JSContext *, size_t type, void *)
{
    if (type == JSChannelType_PROMISE_TRACK)
        rejections++;
    return nullptr;
}

static std::string exception(JSContext *ctx)
{
    JSValue *value = jsGetException(ctx);
    size_t length = 0;
    const char *text = jsToCString(ctx, value, &length);
    std::string message = text ? std::string(text, length) : "<no exception text>";
    if (text)
        jsFreeCString(ctx, text);
    jsFreeValue(ctx, value, 1);
    return message;
}

static JSValue *evaluate(JSContext *ctx, const char *source, int flags = 0,
                         const char *name = "entry.js")
{
    JSValue *value = jsEval(ctx, source, std::strlen(source), name, flags);
    if (jsIsException(value)) {
        std::fprintf(stderr, "%s\n", exception(ctx).c_str());
        require(false, "evaluation failed");
    }
    return value;
}

static void evaluate_ok(JSContext *ctx, const char *source, int flags = 0,
                        const char *name = "entry.js")
{
    jsFreeValue(ctx, evaluate(ctx, source, flags, name), 1);
}

static int64_t integer(JSContext *ctx, const char *source)
{
    JSValue *value = evaluate(ctx, source);
    int64_t result = jsToInt64(ctx, value);
    jsFreeValue(ctx, value, 1);
    return result;
}

static void drain(JSRuntime *rt)
{
    int count = 0;
    while (jsIsJobPending(rt)) {
        require(++count < 1000, "pending job queue did not settle");
        require(jsExecutePendingJob(rt) >= 0, "pending job failed");
    }
}

static std::vector<uint8_t> payload(const std::string &name, const std::string &source)
{
    std::vector<uint8_t> result = {'Q', 'J', 'S', 'P',
                                  static_cast<uint8_t>(name.size()),
                                  static_cast<uint8_t>(name.size() >> 8)};
    result.insert(result.end(), name.begin(), name.end());
    result.insert(result.end(), source.begin(), source.end());
    return result;
}

static void register_ok(JSContext *ctx, const std::vector<uint8_t> &bytes, bool resolve = true)
{
    if (jsRegisterCustomModule(ctx, bytes.data(), bytes.size(), 0, resolve) < 0) {
        std::fprintf(stderr, "%s\n", exception(ctx).c_str());
        require(false, "registration failed");
    }
}

int main()
{
    require(jsHasCustomCodec() == (EXPECT_CODEC != 0), "capability mismatch");
    for (int scrub = 0; scrub <= 1; scrub++) {
        JSRuntime *rt = jsNewRuntimeEx(channel, 50, scrub);
        require(rt != nullptr, "runtime creation failed");
        JSContext *ctx = jsNewContext(rt);
        require(ctx != nullptr, "context creation failed");
        require(integer(ctx, "6 * 7") == 42, "default interpreter changed");
        auto bytes = payload("custom.js", "export const answer = 42;");
        if (!jsHasCustomCodec()) {
            require(jsRegisterCustomModule(ctx, bytes.data(), bytes.size(), 0, 1) == -1,
                    "disabled build accepted custom module");
            require(exception(ctx).find("custom bytecode codec is not enabled in this build") != std::string::npos,
                    "disabled build lost TypeError");
            jsFreeContext(ctx);
            jsFreeRuntime(rt);
            continue;
        }

        for (int strip = 0; strip <= 1; strip++) {
            jsSetStripInfo(rt, strip ? JS_STRIP_SOURCE | JS_STRIP_DEBUG : 0);
            auto custom = payload("custom.js", R"JS(
                export const answer = 42;
                export function add(a, b) { return a + b; }
                export function recurse(n) { return n ? recurse(n - 1) + 1 : 0; }
                export function* sequence() { yield 1; yield 2; return 3; }
                export async function later() { await Promise.resolve(); return 42; }
                export async function reject() { await 0; throw Error('rejected'); }
                export function fail() { try { throw Error('cross-boundary'); }
                    finally { globalThis.finallyRan = true; } }
            )JS");
            register_ok(ctx, custom);
            require(integer(ctx, "typeof globalThis.api === 'undefined' ? 1 : 0") == 1,
                    "registration evaluated source");
            evaluate_ok(ctx, "import * as api from './custom.js'; globalThis.api = api;",
                        JS_EVAL_TYPE_MODULE);
            drain(rt);
            require(integer(ctx, "api.add(19, 23) + api.recurse(5)") == 47,
                    "hybrid calls or recursion failed");
            int64_t calls = integer(ctx, "__codecProbeStats().calls");
            require(calls > 0, "custom normal call hook was not reached");
            evaluate_ok(ctx, "const plain = x => x * 2; plain(21)");
            require(integer(ctx, "__codecProbeStats().calls") == calls,
                    "plain source entered a custom hook");

            size_t bytecode_len = 0;
            uint8_t *bytecode = jsCompile(ctx, "export const plainBytecode = 7;", "plain.js",
                                           JS_EVAL_TYPE_MODULE, &bytecode_len);
            require(bytecode != nullptr, "standard module compilation failed");
            require(jsReadModuleBytecode(ctx, bytecode_len, bytecode, 1) == 0,
                    "standard bytecode registration failed");
            jsFree(ctx, bytecode);
            evaluate_ok(ctx, "import { plainBytecode } from './plain.js'; globalThis.plainResult = plainBytecode;",
                        JS_EVAL_TYPE_MODULE, "plain-entry.js");
            drain(rt);
            require(integer(ctx, "plainResult") == 7, "plain module interop failed");
            require(integer(ctx, "__codecProbeStats().calls") == calls,
                    "standard deserialization initialized custom flags incorrectly");

            int64_t resumes = integer(ctx, "__codecProbeStats().resumes");
            require(integer(ctx, "globalThis.seq = api.sequence(); seq.next().value + seq.next().value + seq.next().value") == 6,
                    "generator saved offset was not preserved");
            evaluate_ok(ctx, "api.later().then(v => globalThis.asyncResult = v)");
            drain(rt);
            require(integer(ctx, "asyncResult") == 42, "async await did not resume");
            require(integer(ctx, "__codecProbeStats().resumes") >= resumes + 5,
                    "generator or async resume hook was bypassed");
            evaluate_ok(ctx, "try { api.fail(); } catch (e) { globalThis.caught = e.message; }");
            require(integer(ctx, "finallyRan && caught === 'cross-boundary' ? 1 : 0") == 1,
                    "exception/finally did not cross the standard module boundary");
            int previous_rejections = rejections;
            evaluate_ok(ctx, "api.reject()");
            drain(rt);
            require(rejections > previous_rejections, "unhandled rejection tracking stopped");

            std::vector<uint8_t> malformed = {'Q', 'J'};
            require(jsRegisterCustomModule(ctx, malformed.data(), malformed.size(), 0, 1) == -1,
                    "truncated fixture accepted");
            require(exception(ctx).find("invalid fixture") != std::string::npos,
                    "fixture error lost");
            for (int flags : {2, 3}) {
                require(jsRegisterCustomModule(ctx, custom.data(), custom.size(), flags, 1) == -1,
                        "invalid codec return accepted");
                require(exception(ctx).find(flags == 2 ? "not a module" : "failed without an exception") != std::string::npos,
                        "invalid codec return has no matching exception");
            }
            require(jsRegisterCustomModule(ctx, nullptr, 1, 0, 1) == -1,
                    "null input reached codec");
            exception(ctx);
            auto missing = payload("missing.js", "import './not-registered.js'; export const x = 1;");
            require(jsRegisterCustomModule(ctx, missing.data(), missing.size(), 0, 1) == -1,
                    "unresolved import accepted");
            require(exception(ctx).find("could not load module") != std::string::npos,
                    "unresolved import lost its exception");

            auto start = std::chrono::steady_clock::now();
            require(jsRegisterCustomModule(ctx, custom.data(), custom.size(), 1, 1) == -1,
                    "registration interrupt did not fire");
            require(exception(ctx).find("interrupted") != std::string::npos,
                    "registration interrupt lost its exception");
            require(std::chrono::steady_clock::now() - start < std::chrono::seconds(2),
                    "registration exceeded interrupt budget");
            require(integer(ctx, "1 + 1") == 2, "timeout call window was not closed");

            jsFreeContext(ctx);
            jsRunGC(rt);
            ctx = jsNewContext(rt);
            require(ctx != nullptr, "context recreation failed");
            auto stats = payload("stats.js", "export const live = true;");
            register_ok(ctx, stats);
            require(integer(ctx, "__codecProbeStats().allocated - __codecProbeStats().freed") == 1,
                    "custom bytecode cleanup leaked or ran more than once");
            jsFreeContext(ctx);
            jsRunGC(rt);
            ctx = jsNewContext(rt);
        }
        jsFreeContext(ctx);
        jsFreeRuntime(rt);
    }
    std::puts("Native codec contract checks passed");
}
