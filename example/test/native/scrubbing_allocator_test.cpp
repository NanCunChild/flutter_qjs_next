/* Include every bridge translation unit to test their private allocator
 * tables and pool state (a unity build also proves the TUs share no colliding
 * internal names). Linker wrapping observes bytes BEFORE libc free, avoiding
 * reads of freed memory. Keep in sync with QJS_FFI_SOURCES in quickjs.cmake. */
#include "../../../cxx/ffi.cpp"
#include "../../../cxx/ffi_eval_cache.cpp"
#include "../../../cxx/ffi_fast_bridge.cpp"
#include "../../../cxx/ffi_host_channel.cpp"
#include "../../../cxx/ffi_metrics.cpp"
#include "../../../cxx/ffi_module_slot.cpp"
#include "../../../cxx/ffi_pool.cpp"
#include "../../../cxx/ffi_web_natives.cpp"
#include "../../../cxx/ffi.h"
#include "../../../cxx/ffi.h"

#include <cstdio>
#include <cstdlib>

static void require(bool condition, const char *message)
{
    if (!condition) {
        std::fprintf(stderr, "scrubbing allocator: %s\n", message);
        std::abort();
    }
}

static void *watched;
static size_t watched_length;
static uint8_t expected_byte;
static bool fail_array_buffer, fail_typed_array;
static bool fail_malloc;

extern "C" void *__real_malloc(size_t size);
extern "C" void *__wrap_malloc(size_t size)
{
    if (fail_malloc) {
        fail_malloc = false;
        return nullptr;
    }
    return __real_malloc(size);
}

extern "C" void __real_free(void *ptr);
extern "C" void __wrap_free(void *ptr)
{
    if (ptr && ptr == watched) {
        watched = nullptr;
        const uint8_t *bytes = static_cast<const uint8_t *>(ptr);
        for (size_t i = 0; i < watched_length; i++)
            require(bytes[i] == expected_byte, "memory was not wiped before system free");
    }
    __real_free(ptr);
}

extern "C" JSValue __real_JS_NewArrayBuffer(JSContext *, uint8_t *, size_t,
                                             JSFreeArrayBufferDataFunc *, void *, JS_BOOL);
extern "C" JSValue __wrap_JS_NewArrayBuffer(JSContext *ctx, uint8_t *buf, size_t len,
                                             JSFreeArrayBufferDataFunc *free_func,
                                             void *opaque, JS_BOOL shared)
{
    if (fail_array_buffer) {
        fail_array_buffer = false;
        return JS_ThrowOutOfMemory(ctx);
    }
    return __real_JS_NewArrayBuffer(ctx, buf, len, free_func, opaque, shared);
}

extern "C" JSValue __real_JS_NewTypedArray(JSContext *, int, JSValueConst *, JSTypedArrayEnum);
extern "C" JSValue __wrap_JS_NewTypedArray(JSContext *ctx, int argc, JSValueConst *argv,
                                           JSTypedArrayEnum type)
{
    if (fail_typed_array) {
        fail_typed_array = false;
        return JS_ThrowOutOfMemory(ctx);
    }
    return __real_JS_NewTypedArray(ctx, argc, argv, type);
}

static void watch(void *ptr, size_t length, uint8_t byte = 0)
{
    require(watched == nullptr, "previous allocation was not freed");
    watched = ptr;
    watched_length = length;
    expected_byte = byte;
}

static void watch_allocation(void *ptr)
{
    auto *header = static_cast<ScrubAllocationHeader *>(ptr) - 1;
    watch(header, header->size + sizeof(*header));
}

static void *channel(JSContext *, size_t, void *) { return nullptr; }

static void eval(JSContext *ctx, const char *source)
{
    JSValue *value = jsEval(ctx, source, strlen(source), "allocator-test.js", 0);
    require(!jsIsException(value), "runtime evaluation failed");
    jsFreeValue(ctx, value, 1);
}

int main()
{
    uint8_t range[] = {1, 2, 3, 4, 5};
    jsSecureZero(range + 1, 3);
    require(range[0] == 1 && range[1] == 0 && range[2] == 0 && range[3] == 0 && range[4] == 5,
            "secure zero exceeded its byte range");
    jsSecureZero(nullptr, 0);
    jsSecureZero(nullptr, 100);
    jsSecureZero(range, 0);

    JSMallocState state = {0, 0, SIZE_MAX, nullptr};
    require(js_scrub_malloc(&state, SIZE_MAX) == nullptr, "allocation size overflow accepted");
    require(js_scrub_realloc(&state, nullptr, 0) == nullptr, "zero-size realloc(NULL) allocated");
    auto *ptr = static_cast<uint8_t *>(js_scrub_malloc(&state, 64));
    require(ptr && reinterpret_cast<uintptr_t>(ptr) % alignof(std::max_align_t) == 0,
            "allocator alignment is insufficient");
    require(state.malloc_count == 1 && state.malloc_size == 64 + sizeof(ScrubAllocationHeader),
            "allocation bookkeeping is incorrect");
    memset(ptr, 0xa5, 64);
    state.malloc_limit = state.malloc_size;
    require(js_scrub_realloc(&state, ptr, 128) == nullptr, "realloc exceeded memory limit");
    require(js_scrub_realloc(&state, ptr, SIZE_MAX) == nullptr, "realloc size overflow accepted");
    require(ptr[0] == 0xa5 && ptr[63] == 0xa5 && state.malloc_count == 1,
            "failed realloc modified or freed the original block");
    state.malloc_limit = SIZE_MAX;
    fail_malloc = true;
    require(js_scrub_realloc(&state, ptr, 128) == nullptr && ptr[63] == 0xa5,
            "system allocation failure destroyed the old block");
    watch_allocation(ptr);
    ptr = static_cast<uint8_t *>(js_scrub_realloc(&state, ptr, 128));
    require(ptr && !watched, "growing realloc did not wipe the old block");
    for (size_t i = 0; i < 64; i++)
        require(ptr[i] == 0xa5, "growing realloc lost data");
    watch_allocation(ptr);
    ptr = static_cast<uint8_t *>(js_scrub_realloc(&state, ptr, 8));
    require(ptr && !watched && ptr[7] == 0xa5, "shrinking realloc failed");
    watch_allocation(ptr);
    require(js_scrub_realloc(&state, ptr, 0) == nullptr && !watched,
            "realloc-to-zero did not wipe and free");
    require(state.malloc_count == 0 && state.malloc_size == 0, "allocation accounting leaked");
    state.malloc_limit = sizeof(ScrubAllocationHeader);
    require(js_scrub_malloc(&state, 1) == nullptr, "allocation header bypassed memory limit");
    js_scrub_free(&state, nullptr);

    fail_malloc = true;
    require(jsNewRuntimeEx(channel, 1000, 1) == nullptr,
            "runtime initialization ignored allocator failure");

    for (int scrub = 0; scrub <= 1; scrub++) {
        JSRuntime *rt = jsNewRuntimeEx(channel, 1000, scrub);
        require(rt != nullptr, "runtime creation failed");
        JSContext *ctx = jsNewContext(rt);
        require(ctx != nullptr, "context creation failed");
        eval(ctx, "globalThis.large = new Uint8Array(100000); large.fill(165); large.buffer.transfer(200000)");
        for (int kind = 0; kind < 4; kind++) {
            uint8_t *buffer = jsAllocBuffer(64);
            require(buffer != nullptr, "owned buffer allocation failed");
            memset(buffer, 0xa5, 64);
            watch(buffer, 64, scrub ? 0 : 0xa5);
            fail_array_buffer = kind == 1;
            fail_typed_array = kind == 3;
            JSValue *value = kind < 2 ? jsNewArrayBufferOwned(ctx, buffer, 64)
                                     : jsNewTypedArrayOwned(ctx, buffer, 64, JS_TYPED_ARRAY_UINT8);
            require(jsIsException(value) == (kind == 1 || kind == 3), "forced allocation failure lost");
            jsFreeValue(ctx, value, 1);
            if (kind == 1 || kind == 3)
                JS_FreeValue(ctx, JS_GetException(ctx));
            require(!watched, "owned buffer cleanup did not run");
        }

        for (int grow = 0; grow <= 1; grow++) {
            uint8_t *buffer = jsAllocBuffer(64);
            memset(buffer, 0xa5, 64);
            watch(buffer, 64, scrub ? 0 : 0xa5);
            JSValue *owned = jsNewArrayBufferOwned(ctx, buffer, 64);
            JSValue global = JS_GetGlobalObject(ctx);
            require(JS_SetPropertyStr(ctx, global, "owned", JS_DupValue(ctx, *owned)) == 1,
                    "could not retain owned buffer");
            JS_FreeValue(ctx, global);
            jsFreeValue(ctx, owned, 1);
            eval(ctx, grow ? "globalThis.moved = owned.transfer(128); delete globalThis.owned;"
                           : "globalThis.moved = owned.transfer(); delete globalThis.owned;");
            require((watched == nullptr) == (grow != 0), "transfer ownership or original length lost");
            eval(ctx, "delete globalThis.moved");
            require(!watched, "transfer lost its scrubbing finalizer");
        }

        jsSetMemoryLimit(rt, 65536);
        JSValue *limited = jsEval(ctx, "new Uint8Array(1000000)", 23, "limit.js", 0);
        require(jsIsException(limited), "runtime allocator ignored memoryLimit");
        jsFreeValue(ctx, limited, 1);
        jsSetMemoryLimit(rt, SIZE_MAX);
        JSValue error = JS_GetException(ctx);
        const char *message = JS_ToCString(ctx, error);
        /* QuickJS throws null if it cannot allocate the OOM Error itself. */
        require(JS_IsNull(error) || (message && strstr(message, "out of memory")),
                "memoryLimit failed for an unrelated reason");
        JS_FreeCString(ctx, message);
        JS_FreeValue(ctx, error);
        eval(ctx, "1 + 1");

        uint8_t *buffer = jsAllocBuffer(64);
        memset(buffer, 0xa5, 64);
        watch(buffer, 64, scrub ? 0 : 0xa5);
        JSValue *owned = jsNewArrayBufferOwned(ctx, buffer, 64);
        JSValue global = JS_GetGlobalObject(ctx);
        JS_SetPropertyStr(ctx, global, "owned", JS_DupValue(ctx, *owned));
        JS_FreeValue(ctx, global);
        jsFreeValue(ctx, owned, 1);
        jsFreeContext(ctx);
        jsFreeRuntime(rt);
        require(!watched, "runtime teardown lost the owned-buffer scrubbing policy");
    }

    /* ---- CRT-matched allocator exports ---- */
    {
        void *z = jsLibcAlloc(0);
        require(z != nullptr, "jsLibcAlloc(0) returned nullptr");
        jsLibcFree(z);
        jsLibcFree(nullptr);
        void *b = jsLibcAlloc(128);
        require(b != nullptr, "jsLibcAlloc(128) failed");
        memset(b, 0x5a, 128);
        jsLibcFree(b);
    }

    /* ---- HostRet ABI layout & jsCallFast boundary / scrub hardening ---- */
    {
        require(sizeof(HostRet) == 16 && offsetof(HostRet, len) == 8,
                "HostRet ABI layout mismatch");

        JSRuntime *rt = jsNewRuntimeEx(channel, 1000, 1);
        require(rt != nullptr, "scrub runtime creation failed");
        JSContext *ctx = jsNewContext(rt);
        require(ctx != nullptr, "scrub context creation failed");
        JSValue *fn = jsEval(ctx, "(function(a, b) { return [a, b]; })", 35, "fn.js", 0);
        require(fn && !jsIsException(fn), "failed to compile test fn");

        uint8_t res_buf[256];
        int64_t *hdr = reinterpret_cast<int64_t *>(res_buf);

        /* Negative argc -> RangeError exception, no crash. */
        jsCallFast(ctx, fn, nullptr, nullptr, 0, -1, 0, res_buf, sizeof(res_buf));
        require(hdr[0] == FAST_RES_EXCEPTION, "negative argc did not throw");
        JS_FreeValue(ctx, JS_GetException(ctx));

        /* Truncated arg whose payload mimics FAST_ARG_TYPED_ARRAY_OWNED + bogus ptr:
           pos_aligned must be false so unconsumed-arg scanner never frees bogus ptr. */
        uint8_t bad_buf[32];
        memset(bad_buf, 0, sizeof(bad_buf));
        bad_buf[0] = FAST_ARG_STR8;
        uint32_t bogus_len = 1000; /* exceeds arg_bytes */
        memcpy(bad_buf + 1, &bogus_len, 4);
        bad_buf[5] = FAST_ARG_TYPED_ARRAY_OWNED;
        uint64_t bogus_ptr = 0xdeadbeefULL;
        memcpy(bad_buf + 18, &bogus_ptr, 8);
        jsCallFast(ctx, fn, nullptr, bad_buf, sizeof(bad_buf), 2, 0, res_buf, sizeof(res_buf));
        require(hdr[0] == FAST_RES_EXCEPTION, "truncated str8 did not throw");
        JS_FreeValue(ctx, JS_GetException(ctx));

        /* STR16 length that would overflow len * 2 on 32-bit. */
        uint8_t str16_ovf[16];
        memset(str16_ovf, 0, sizeof(str16_ovf));
        str16_ovf[0] = FAST_ARG_STR16;
        uint32_t huge_u16 = 0x80000001u;
        memcpy(str16_ovf + 1, &huge_u16, 4);
        jsCallFast(ctx, fn, nullptr, str16_ovf, sizeof(str16_ovf), 1, 0, res_buf, sizeof(res_buf));
        require(hdr[0] == FAST_RES_EXCEPTION, "overflowing str16 did not throw");
        JS_FreeValue(ctx, JS_GetException(ctx));

        /* Aligned JS OOM on arg 0 with unconsumed pooled arg 1 in scrub mode:
           arg 1 must be zeroed and freed directly (never returned to g_ext_pool). */
        js_ext_buf_pool_drain();
        uint8_t *pooled = jsAllocPooledBuffer(64);
        require(pooled != nullptr, "jsAllocPooledBuffer failed");
        memset(pooled, 0xa5, 64);
        const uint32_t big_str_len = 65536; /* exceeds QuickJS slab, hits js_scrub_malloc */
        std::vector<uint8_t> arg_buf(1 + 4 + big_str_len + 1 + 20, 'x');
        size_t p = 0;
        arg_buf[p++] = FAST_ARG_STR8;
        memcpy(arg_buf.data() + p, &big_str_len, 4);
        p += 4;
        p += big_str_len;
        arg_buf[p++] = FAST_ARG_TYPED_ARRAY_POOLED;
        int32_t ta_u8 = JS_TYPED_ARRAY_UINT8;
        uint64_t blen = 64;
        uint64_t bptr = static_cast<uint64_t>(reinterpret_cast<uintptr_t>(pooled));
        memcpy(arg_buf.data() + p, &ta_u8, 4);
        memcpy(arg_buf.data() + p + 4, &blen, 8);
        memcpy(arg_buf.data() + p + 12, &bptr, 8);
        p += 20;

        /* Force OOM on arg 0 allocation so arg 1 is released by js_fast_release_unconsumed_args. */
        jsSetMemoryLimit(rt, 1);
        jsCallFast(ctx, fn, nullptr, arg_buf.data(), p, 2, 0, res_buf, sizeof(res_buf));
        jsSetMemoryLimit(rt, SIZE_MAX);
        require(hdr[0] == FAST_RES_EXCEPTION, "OOM arg 0 did not throw");
        JS_FreeValue(ctx, JS_GetException(ctx));
        require(g_ext_pool_count_approx.load(std::memory_order_relaxed) == 0 &&
                !g_ext_large_present.load(std::memory_order_relaxed),
                "scrub mode returned unconsumed pooled arg to global ext pool");

        /* Same test with FAST_ARG_TYPED_ARRAY_OWNED to verify payload is wiped before free(). */
        uint8_t *owned_buf = jsAllocBuffer(64);
        require(owned_buf != nullptr, "jsAllocBuffer failed");
        memset(owned_buf, 0xa5, 64);
        watch(owned_buf, 64, 0);
        p = 0;
        arg_buf[p++] = FAST_ARG_STR8;
        memcpy(arg_buf.data() + p, &big_str_len, 4);
        p += 4;
        p += big_str_len;
        arg_buf[p++] = FAST_ARG_TYPED_ARRAY_OWNED;
        bptr = static_cast<uint64_t>(reinterpret_cast<uintptr_t>(owned_buf));
        memcpy(arg_buf.data() + p, &ta_u8, 4);
        memcpy(arg_buf.data() + p + 4, &blen, 8);
        memcpy(arg_buf.data() + p + 12, &bptr, 8);
        p += 20;
        jsSetMemoryLimit(rt, 1);
        jsCallFast(ctx, fn, nullptr, arg_buf.data(), p, 2, 0, res_buf, sizeof(res_buf));
        jsSetMemoryLimit(rt, SIZE_MAX);
        require(hdr[0] == FAST_RES_EXCEPTION, "OOM arg 0 (owned) did not throw");
        JS_FreeValue(ctx, JS_GetException(ctx));
        require(!watched, "unconsumed owned arg was not wiped and freed in scrub mode");

        /* Scrub mode jsEvalFast returning >= 16 KiB TypedArray must use fk=0 (not g_ext_pool). */
        uint8_t large_res[512];
        int64_t *lhdr = reinterpret_cast<int64_t *>(large_res);
        const char *ta_src = "(() => { const a = new Uint8Array(32768); a.fill(7); return a; })()";
        jsEvalFast(ctx, ta_src, strlen(ta_src), "scrub-ta.js", 0, 0, large_res, sizeof(large_res));
        require(lhdr[0] == FAST_RES_TYPED_ARRAY_EXTERNAL, "expected external TA result");
        require(lhdr[5] == 0, "scrub mode jsEvalFast must use finalizer_kind 0 (non-pooled)");
        void *tok = reinterpret_cast<void *>(static_cast<uintptr_t>(lhdr[4]));
        jsLibcFree(tok);
        require(g_ext_pool_count_approx.load(std::memory_order_relaxed) == 0 &&
                !g_ext_large_present.load(std::memory_order_relaxed),
                "scrub mode jsEvalFast polluted global ext pool");

        /* Scrub mode wire path returning { b: new Uint8Array(32768) } must use fk=0. */
        const char *wire_ta_src = "({ b: new Uint8Array(32768) })";
        jsEvalFast(ctx, wire_ta_src, strlen(wire_ta_src), "scrub-wire.js", 0, 0,
                   large_res, sizeof(large_res));
        require(lhdr[0] == FAST_RES_WIRE_INLINE || lhdr[0] == FAST_RES_WIRE_ALLOC,
                "expected wire result");
        const uint8_t *wdata = lhdr[0] == FAST_RES_WIRE_ALLOC
                                   ? reinterpret_cast<const uint8_t *>(static_cast<uintptr_t>(lhdr[4]))
                                   : (large_res + kFastResHeaderBytes);
        size_t wlen = static_cast<size_t>(lhdr[1]);
        /* Wire ends with [QJS_WIRE_TYPED_ARRAY_EXTERNAL, ta_type(4), byte_len(8), dst(8), tok(8), fk(1)]. */
        require(wlen >= 30 && wdata[wlen - 1] == 0, "scrub mode wire external TA must use fk=0");
        uint64_t wtok_u64 = 0;
        memcpy(&wtok_u64, wdata + wlen - 9, 8);
        jsLibcFree(reinterpret_cast<void *>(static_cast<uintptr_t>(wtok_u64)));
        if (lhdr[3] != 0)
            jsLibcFree(reinterpret_cast<void *>(static_cast<uintptr_t>(lhdr[3])));
        if (lhdr[0] == FAST_RES_WIRE_ALLOC && lhdr[4] != 0)
            jsLibcFree(reinterpret_cast<void *>(static_cast<uintptr_t>(lhdr[4])));

        /* Scrub mode js_channel Pass 3 receiving >= 16 KiB TypedArray must use fk=0
           and wipe unconsumed token on return (never polluting g_ext_pool). */
        static int64_t observed_channel_fk = -1;
        static int64_t observed_channel_kind = -1;
        JSChannel *scrub_chan = [](JSContext *, size_t type, void *argv) -> void * {
            if (type == JSChannelType_METHON) {
                void **data = static_cast<void **>(argv);
                auto *recs = static_cast<HostArgRec *>(data[5]);
                observed_channel_kind = recs[0].kind;
                if (recs[0].kind == HOST_ARG_TYPED_ARRAY_EXT) {
                    auto *er = reinterpret_cast<HostExtRec *>(
                        static_cast<uintptr_t>(recs[0].a));
                    observed_channel_fk = er->finalizer_kind;
                    /* Leave er->token non-zero so ~HostExtRecList scrubs and frees it. */
                }
                return jsUNDEFINED();
            }
            return nullptr;
        };
        JSRuntime *crt = jsNewRuntimeEx(scrub_chan, 1000, 1);
        require(crt != nullptr, "scrub channel runtime creation failed");
        JSContext *cctx = jsNewContext(crt);
        require(cctx != nullptr, "scrub channel context creation failed");
        JSValue *fd = jsUNDEFINED();
        JSValue *cfn = jsNewCFunction(cctx, fd);
        jsFreeValue(cctx, fd, 1);
        require(jsSetGlobalProperty(cctx, "sink", cfn) >= 0, "setGlobal sink failed");
        eval(cctx, "(() => { const a = new Uint8Array(32768); a.fill(0x55); sink(a); })()");
        require(observed_channel_kind == HOST_ARG_TYPED_ARRAY_EXT,
                "expected HOST_ARG_TYPED_ARRAY_EXT in js_channel Pass 3");
        require(observed_channel_fk == 0,
                "scrub mode js_channel Pass 3 must use finalizer_kind 0 (non-pooled)");
        require(g_ext_pool_count_approx.load(std::memory_order_relaxed) == 0 &&
                !g_ext_large_present.load(std::memory_order_relaxed),
                "scrub mode js_channel Pass 3 polluted global ext pool");
        jsFreeContext(cctx);
        jsFreeRuntime(crt);

        jsFreeValue(ctx, fn, 1);
        jsFreeContext(ctx);
        jsFreeRuntime(rt);
    }

    /* ---- eval_cache: JS_EVAL_FLAG_BACKTRACE_BARRIER and long filename bypass ---- */
    {
        JSRuntime *rt = jsNewRuntimeEx(channel, 1000, 0);
        require(rt != nullptr, "runtime creation failed");
        JSContext *ctx = jsNewContext(rt);
        require(ctx != nullptr, "context creation failed");
        auto *op = static_cast<RuntimeOpaque *>(JS_GetRuntimeOpaque(rt));
        uint8_t res_buf[256];
        int64_t *hdr = reinterpret_cast<int64_t *>(res_buf);

        const char *src = "1 + 2";
        jsEvalFast(ctx, src, strlen(src), "barrier.js",
                   JS_EVAL_TYPE_GLOBAL | JS_EVAL_FLAG_BACKTRACE_BARRIER,
                   0, res_buf, sizeof(res_buf));
        require(hdr[0] == FAST_RES_INT64 && hdr[1] == 3, "backtrace barrier eval failed");
        for (size_t i = 0; i < kEvalCacheEntries; ++i)
            require(op->eval_cache[i].ctx == nullptr, "BACKTRACE_BARRIER eval was cached");

        std::string long_name(1025, 'a');
        jsEvalFast(ctx, src, strlen(src), long_name.c_str(),
                   JS_EVAL_TYPE_GLOBAL, 0, res_buf, sizeof(res_buf));
        require(hdr[0] == FAST_RES_INT64 && hdr[1] == 3, "long filename eval failed");
        for (size_t i = 0; i < kEvalCacheEntries; ++i)
            require(op->eval_cache[i].ctx == nullptr, "long filename (>1024) eval was cached");

        /* Normal short eval DOES cache, and jsRunGC clears + shrinks it. */
        jsEvalFast(ctx, src, strlen(src), "ok.js",
                   JS_EVAL_TYPE_GLOBAL, 0, res_buf, sizeof(res_buf));
        require(hdr[0] == FAST_RES_INT64 && hdr[1] == 3, "normal eval failed");
        bool found_cached = false;
        for (size_t i = 0; i < kEvalCacheEntries; ++i)
            if (op->eval_cache[i].ctx == ctx)
                found_cached = true;
        require(found_cached, "normal eval was not cached");
        jsRunGC(rt);
        for (size_t i = 0; i < kEvalCacheEntries; ++i)
            require(op->eval_cache[i].ctx == nullptr && op->eval_cache[i].source.empty(),
                    "jsRunGC did not clear eval cache");

        jsFreeContext(ctx);
        jsFreeRuntime(rt);
    }

    /* ---- js_tracked_malloc raw-pool headroom accounts for QJS_MALLOC_OVERHEAD ---- */
    {
        js_ext_buf_pool_drain();
        size_t raw_size = kRawPoolMinBlockBytes;
        void *seed = malloc(raw_size);
        require(seed != nullptr, "seed malloc failed");
        size_t seed_usable = js_tracked_malloc_usable_size(seed);
        jsReleaseRawBuffer(seed);

        /* With QJS_MALLOC_OVERHEAD > 0, headroom - overhead < seed_usable so pool
           must NOT hand back seed (whose usable + overhead would exceed malloc_limit). */
        if (QJS_MALLOC_OVERHEAD > 0 && seed_usable >= raw_size) {
            JSMallocState st = {0, 0, seed_usable, nullptr};
            void *p = js_tracked_malloc(&st, raw_size);
            require(p != seed, "js_tracked_malloc popped pooled block exceeding malloc_limit after overhead");
            if (p)
                js_tracked_free(&st, p);
        }
        js_ext_buf_pool_drain();
    }

    /* ---- js_host_arg_try_wire early bailout on handles, getters, and Proxies ---- */
    {
        static int64_t last_rec_kind = -1;
        JSChannel *probe_chan = [](JSContext *, size_t type, void *argv) -> void * {
            if (type == JSChannelType_METHON) {
                void **data = static_cast<void **>(argv);
                auto *recs = static_cast<HostArgRec *>(data[5]);
                last_rec_kind = recs[0].kind;
                return jsUNDEFINED();
            }
            return nullptr;
        };
        JSRuntime *rt = jsNewRuntimeEx(probe_chan, 1000, 0);
        require(rt != nullptr, "bailout probe runtime creation failed");
        JSContext *ctx = jsNewContext(rt);
        require(ctx != nullptr, "bailout probe context creation failed");
        JSValue *fd = jsUNDEFINED();
        JSValue *cfn = jsNewCFunction(ctx, fd);
        jsFreeValue(ctx, fd, 1);
        require(jsSetGlobalProperty(ctx, "probe", cfn) >= 0, "setGlobal probe failed");

        /* Pure plain object/array + nested TypedArray takes HOST_ARG_WIRE. */
        last_rec_kind = -1;
        eval(ctx, "probe({ a: 1, b: [1, 2, 3], c: new Uint8Array(16) })");
        require(last_rec_kind == HOST_ARG_WIRE, "pure plain object did not take HOST_ARG_WIRE");

        /* Numeric-key plain object without getters still takes HOST_ARG_WIRE. */
        last_rec_kind = -1;
        eval(ctx, "probe({ 0: 'zero', 1: 'one', tag: true })");
        require(last_rec_kind == HOST_ARG_WIRE, "numeric-key plain object did not take HOST_ARG_WIRE");

        /* Getter object bails out BEFORE executing getter (calls stays 0 in C probe). */
        last_rec_kind = -1;
        eval(ctx, "globalThis._gcalls = 0; probe({ get x() { globalThis._gcalls++; return 1; }, fn: () => 2 })");
        require(last_rec_kind == HOST_ARG_SLOW, "getter+fn object did not bail out to HOST_ARG_SLOW");
        JSValue *gc = jsEval(ctx, "globalThis._gcalls", 18, "check.js", 0);
        require(gc && !jsIsException(gc) && jsToInt64(ctx, gc) == 0,
                "getter was executed during speculative wire walk");
        jsFreeValue(ctx, gc, 1);

        /* Numeric key followed by getter also bails out without executing getter. */
        last_rec_kind = -1;
        eval(ctx, "globalThis._gcalls = 0; probe({ 0: 'a', get b() { globalThis._gcalls++; return 2; } })");
        require(last_rec_kind == HOST_ARG_SLOW, "numeric-key + getter did not bail out to HOST_ARG_SLOW");
        gc = jsEval(ctx, "globalThis._gcalls", 18, "check.js", 0);
        require(gc && !jsIsException(gc) && jsToInt64(ctx, gc) == 0,
                "getter after numeric key was executed during speculative wire walk");
        jsFreeValue(ctx, gc, 1);

        /* Proxy bails out without running ownKeys / get traps. */
        last_rec_kind = -1;
        eval(ctx, "globalThis._pcalls = 0; probe(new Proxy({ a: 1 }, { ownKeys(t) { globalThis._pcalls++; return Reflect.ownKeys(t); } }))");
        require(last_rec_kind == HOST_ARG_SLOW, "Proxy did not bail out to HOST_ARG_SLOW");
        gc = jsEval(ctx, "globalThis._pcalls", 18, "check.js", 0);
        require(gc && !jsIsException(gc) && jsToInt64(ctx, gc) == 0,
                "Proxy ownKeys trap ran during speculative wire walk");
        jsFreeValue(ctx, gc, 1);

        /* Array starting with a function bails out immediately to HOST_ARG_SLOW. */
        last_rec_kind = -1;
        eval(ctx, "(() => { const arr = [() => {}]; for (let i = 0; i < 10000; i++) arr.push(i); probe(arr); })()");
        require(last_rec_kind == HOST_ARG_SLOW, "array starting with Function did not bail out to HOST_ARG_SLOW");

        require(!JS_HasException(ctx), "bailout left a pending JS exception");
        jsFreeContext(ctx);
        jsFreeRuntime(rt);
    }

    /* ---- Batch 1 regressions: refcounted JSInterruptHandle, ExtBufHeader alignment,
       reentrant JS_UpdateStackTop, moduleHandler/nested callTimeout, jsCallFast UAF,
       jsSetGlobalProperty timeout, wire & host-channel scrub-on-free ---- */
    {
        /* H2: ExtBufHeader must not exceed std::max_align_t (32-bit malloc alignment). */
        static_assert(alignof(ExtBufHeader) <= alignof(std::max_align_t),
                      "ExtBufHeader alignment exceeds malloc guarantee");

        /* C1: Refcounted JSInterruptHandle survives early host jsFreeInterruptHandle
           while attached to a running JSRuntime (including replacement & teardown). */
        {
            JSRuntime *rt = jsNewRuntimeEx(channel, 1000, 0);
            JSContext *ctx = jsNewContext(rt);
            JSInterruptHandle *h1 = jsNewInterruptHandle();
            require(h1 != nullptr, "jsNewInterruptHandle failed");
            jsSetInterruptHandle(rt, h1);
            /* Host drops its reference early while runtime still holds a ref. */
            jsFreeInterruptHandle(h1);
            eval(ctx, "let s = 0; for (let i = 0; i < 1000; i++) s += i; s");
            int64_t usage[11] = {};
            jsRuntimeResourceUsage(rt, usage, 11);
            require(usage[9] >= 1, "runtime resource usage failed after early host handle free");
            /* Swap to a second handle and also drop host ref before jsFreeRuntime. */
            JSInterruptHandle *h2 = jsNewInterruptHandle();
            jsSetInterruptHandle(rt, h2);
            jsFreeInterruptHandle(h2);
            eval(ctx, "1 + 2");
            jsFreeContext(ctx);
            jsFreeRuntime(rt);
        }

        /* C5: jsCallFast must dup func_obj and this_obj before decoding Map keys
           whose toString() calls into host and disposes both JSValue* handles. */
        {
            static JSValue *victim_fn = nullptr;
            static JSValue *victim_this = nullptr;
            JSChannel *dispose_chan = [](JSContext *c, size_t type, void *) -> void * {
                if (type == JSChannelType_METHON) {
                    if (victim_fn) {
                        jsFreeValue(c, victim_fn, 1);
                        victim_fn = nullptr;
                    }
                    if (victim_this) {
                        jsFreeValue(c, victim_this, 1);
                        victim_this = nullptr;
                    }
                    return jsUNDEFINED();
                }
                return nullptr;
            };
            JSRuntime *rt = jsNewRuntimeEx(dispose_chan, 1000, 0);
            JSContext *ctx = jsNewContext(rt);
            JSValue *fd = jsUNDEFINED();
            JSValue *kill_fn = jsNewCFunction(ctx, fd);
            jsFreeValue(ctx, fd, 1);
            require(jsSetGlobalProperty(ctx, "killHandles", kill_fn) >= 0, "setGlobal killHandles failed");

            victim_fn = jsEval(ctx, "(function(m) { return this.tag + ':' + m.k; })", 44, "uaf-fn.js", 0);
            victim_this = jsEval(ctx, "({ tag: 'ok' })", 15, "uaf-this.js", 0);
            JSValue *key_obj = jsEval(ctx, "({ toString() { killHandles(); return 'k'; } })", 47, "uaf-key.js", 0);
            require(victim_fn && victim_this && key_obj, "setup values failed");

            /* Encode 1 arg: Map { [key_obj]: 42 } */
            std::vector<uint8_t> buf;
            auto put_u8 = [&](uint8_t b) { buf.push_back(b); };
            auto put_u32 = [&](uint32_t v) {
                size_t p = buf.size();
                buf.resize(p + 4);
                memcpy(buf.data() + p, &v, 4);
            };
            auto put_u64 = [&](uint64_t v) {
                size_t p = buf.size();
                buf.resize(p + 8);
                memcpy(buf.data() + p, &v, 8);
            };
            put_u8(FAST_ARG_MAP);
            put_u32(1);
            put_u8(FAST_ARG_JSVALUE_HANDLE);
            put_u64(static_cast<uint64_t>(reinterpret_cast<uintptr_t>(key_obj)));
            put_u8(FAST_ARG_INT64);
            put_u64(42);

            alignas(8) uint8_t res_buf[256];
            int64_t *hdr = reinterpret_cast<int64_t *>(res_buf);
            jsCallFast(ctx, victim_fn, victim_this, buf.data(), buf.size(), 1, 0, res_buf, sizeof(res_buf));
            require(victim_fn == nullptr && victim_this == nullptr, "killHandles did not run mid-decode");
            require(hdr[0] == FAST_RES_STR8_INLINE && hdr[1] == 5 &&
                    memcmp(res_buf + kFastResHeaderBytes, "ok:42", 5) == 0,
                    "jsCallFast failed after mid-decode handle disposal");
            jsFreeValue(ctx, key_obj, 1);
            jsFreeContext(ctx);
            jsFreeRuntime(rt);
        }

        /* C6: jsSetGlobalProperty enforces callTimeout on globalThis setter. */
        {
            JSRuntime *rt = jsNewRuntimeEx(channel, 30, 0);
            JSContext *ctx = jsNewContext(rt);
            eval(ctx, "Object.defineProperty(globalThis, 'spin', { set() { while (true) {} } });");
            JSValue *v = jsNewInt64(ctx, 1);
            int32_t rc = jsSetGlobalProperty(ctx, "spin", v);
            require(rc < 0, "jsSetGlobalProperty did not enforce callTimeout on setter");
            require(jsRuntimeTakeInterruptReason(rt) == JSInterruptReason_TIMEOUT,
                    "jsSetGlobalProperty timeout reason missing");
            JS_FreeValue(ctx, JS_GetException(ctx));
            jsFreeContext(ctx);
            jsFreeRuntime(rt);
        }

        /* H3: Reentrant js_begin_call must NOT reset JS_UpdateStackTop and defeat stack limit. */
        {
            static int bounce_count = 0;
            JSChannel *reenter_chan = [](JSContext *c, size_t type, void *argv) -> void * {
                if (type == JSChannelType_METHON) {
                    bounce_count++;
                    void **data = static_cast<void **>(argv);
                    JSValueConst *args = static_cast<JSValueConst *>(data[2]);
                    JSValue *fn_box = new JSValue(JS_DupValue(c, args[0]));
                    JSValue *undef = jsUNDEFINED();
                    JSValue *ret = jsCall(c, fn_box, undef, 0, nullptr);
                    jsFreeValue(c, fn_box, 1);
                    jsFreeValue(c, undef, 1);
                    return ret;
                }
                return nullptr;
            };
            JSRuntime *rt = jsNewRuntimeEx(reenter_chan, 2000, 0);
            jsSetMaxStackSize(rt, 64 * 1024);
            JSContext *ctx = jsNewContext(rt);
            JSValue *fd = jsUNDEFINED();
            JSValue *reenter = jsNewCFunction(ctx, fd);
            jsFreeValue(ctx, fd, 1);
            require(jsSetGlobalProperty(ctx, "reenter", reenter) >= 0, "setGlobal reenter failed");
            bounce_count = 0;
            const char *bomb = "function bomb() { return reenter(bomb); } bomb();";
            JSValue *res = jsEval(ctx, bomb, strlen(bomb), "stack-bomb.js", 0);
            require(jsIsException(res), "reentrant stack bomb did not throw stack overflow");
            jsFreeValue(ctx, res, 1);
            JSValue exc = JS_GetException(ctx);
            const char *msg = JS_ToCString(ctx, exc);
            require(msg && strstr(msg, "stack overflow") != nullptr,
                    "reentrant stack bomb did not report stack overflow");
            JS_FreeCString(ctx, msg);
            JS_FreeValue(ctx, exc);
            require(bounce_count > 0 && bounce_count < 200, "unexpected reentrancy depth");
            jsFreeContext(ctx);
            jsFreeRuntime(rt);
        }

        /* H4a: Reentrant JS inside moduleHandler still enforces callTimeout. */
        {
            static bool nested_timed_out = false;
            JSChannel *mod_chan = [](JSContext *c, size_t type, void *) -> void * {
                if (type == JSChannelType_MODULE) {
                    const char *loop = "while (true) {}";
                    JSValue *r = jsEval(c, loop, strlen(loop), "mod-loop.js", 0);
                    nested_timed_out = jsIsException(r) != 0;
                    jsFreeValue(c, r, 1);
                    JS_FreeValue(c, JS_GetException(c));
                    char *src = static_cast<char *>(malloc(24));
                    memcpy(src, "export const x = 7;", 20);
                    return src;
                }
                return nullptr;
            };
            JSRuntime *rt = jsNewRuntimeEx(mod_chan, 30, 0);
            JSContext *ctx = jsNewContext(rt);
            nested_timed_out = false;
            const char *mod_src = "import { x } from 'dep.js'; globalThis._mx = x;";
            JSValue *r = jsEval(ctx, mod_src, strlen(mod_src), "entry.js", JS_EVAL_TYPE_MODULE);
            require(!jsIsException(r), "module eval unexpectedly failed after nested timeout");
            jsFreeValue(ctx, r, 1);
            require(nested_timed_out, "reentrant JS inside moduleHandler bypassed callTimeout");
            jsFreeContext(ctx);
            jsFreeRuntime(rt);
        }

        /* H4b: Nested timeout caught by host callback must NOT clear outer callTimeout. */
        {
            JSChannel *nest_chan = [](JSContext *c, size_t type, void *) -> void * {
                if (type == JSChannelType_METHON) {
                    const char *loop = "while (true) {}";
                    JSValue *r = jsEval(c, loop, strlen(loop), "inner-loop.js", 0);
                    require(jsIsException(r), "inner loop did not time out");
                    jsFreeValue(c, r, 1);
                    JS_FreeValue(c, JS_GetException(c));
                    return jsUNDEFINED();
                }
                return nullptr;
            };
            JSRuntime *rt = jsNewRuntimeEx(nest_chan, 30, 0);
            JSContext *ctx = jsNewContext(rt);
            JSValue *fd = jsUNDEFINED();
            JSValue *cfn = jsNewCFunction(ctx, fd);
            jsFreeValue(ctx, fd, 1);
            require(jsSetGlobalProperty(ctx, "nestTimeout", cfn) >= 0, "setGlobal nestTimeout failed");
            const char *outer = "nestTimeout(); while (true) {}";
            JSValue *r = jsEval(ctx, outer, strlen(outer), "outer-loop.js", 0);
            require(jsIsException(r), "outer loop escaped callTimeout after nested timeout");
            jsFreeValue(ctx, r, 1);
            JS_FreeValue(ctx, JS_GetException(ctx));
            jsFreeContext(ctx);
            jsFreeRuntime(rt);
        }

        /* H5: Wire failure path & HostWireHeapList must scrub secret bytes in scrub mode. */
        {
            JSRuntime *rt = jsNewRuntimeEx(channel, 1000, 1);
            JSContext *ctx = jsNewContext(rt);
            alignas(8) uint8_t res_buf[256];
            int64_t *hdr = reinterpret_cast<int64_t *>(res_buf);
            /* Track the 32 KiB external copy allocated inside qjs_encode_wire
               and then freed by js_wire_free_ext when getter `b` throws. */
            const char *fail_wire =
                "({ a: new Uint8Array(32768).fill(0x55), get b() { throw new Error('boom'); } })";
            /* Capture the next 32768-byte malloc isn't needed directly via watch,
               instead verify via a dedicated scrubbing runtime + js_channel heap wire >1 KiB. */
            jsEvalFast(ctx, fail_wire, strlen(fail_wire), "wire-fail.js", 0, 0, res_buf, sizeof(res_buf));
            require(hdr[0] == FAST_RES_EXCEPTION, "wire-fail getter did not throw");
            JS_FreeValue(ctx, JS_GetException(ctx));

            /* Verify js_wire_free_ext wipes finalizer_kind==0 buffer in scrub mode. */
            auto *op = static_cast<RuntimeOpaque *>(JS_GetRuntimeOpaque(rt));
            uint8_t *secret = static_cast<uint8_t *>(malloc(64));
            memset(secret, 0x55, 64);
            watch(secret, 64, 0);
            js_wire_free_ext(op, secret, 64, 0);
            require(!watched, "js_wire_free_ext did not scrub finalizer_kind==0 buffer");

            /* Verify HostWireHeapList wipes >1 KiB heap wire buffer on destruction in scrub mode. */
            static void *observed_wire_ptr = nullptr;
            static size_t observed_wire_len = 0;
            JSChannel *wire_watch_chan = [](JSContext *, size_t type, void *argv) -> void * {
                if (type == JSChannelType_METHON) {
                    void **data = static_cast<void **>(argv);
                    auto *recs = static_cast<HostArgRec *>(data[5]);
                    if (recs[0].kind == HOST_ARG_WIRE) {
                        observed_wire_ptr = reinterpret_cast<void *>(static_cast<uintptr_t>(recs[0].a));
                        observed_wire_len = static_cast<size_t>(recs[0].b);
                        watch(observed_wire_ptr, observed_wire_len, 0);
                    }
                    return jsUNDEFINED();
                }
                return nullptr;
            };
            JSRuntime *wrt = jsNewRuntimeEx(wire_watch_chan, 1000, 1);
            JSContext *wctx = jsNewContext(wrt);
            JSValue *wfd = jsUNDEFINED();
            JSValue *wsink = jsNewCFunction(wctx, wfd);
            jsFreeValue(wctx, wfd, 1);
            require(jsSetGlobalProperty(wctx, "wsink", wsink) >= 0, "setGlobal wsink failed");
            observed_wire_ptr = nullptr;
            observed_wire_len = 0;
            eval(wctx, "wsink({ s: 'S'.repeat(2048) })");
            require(observed_wire_ptr != nullptr && observed_wire_len > 1024,
                    "expected heap wire buffer in js_channel");
            require(!watched, "HostWireHeapList did not scrub heap wire buffer before free");
            jsFreeContext(wctx);
            jsFreeRuntime(wrt);

            jsFreeContext(ctx);
            jsFreeRuntime(rt);
        }

        /* M2: jsExecutePendingJobs exact evalCount (+K, never +(K+1)) and fast_stop check. */
        {
            JSRuntime *rt = jsNewRuntimeEx(channel, 1000, 0);
            JSContext *ctx = jsNewContext(rt);
            int64_t before[11] = {};
            int64_t after[11] = {};
            eval(ctx, "Promise.resolve(1).then(() => {});");
            jsRuntimeResourceUsage(rt, before, 11);
            int32_t err = 0;
            int32_t ran = jsExecutePendingJobs(rt, 64, &err);
            jsRuntimeResourceUsage(rt, after, 11);
            require(ran == 1 && err == 0, "expected 1 pending job to run");
            require(after[9] - before[9] == 1, "jsExecutePendingJobs overcounted eval_count on 1 job");

            eval(ctx,
                 "Promise.resolve(1).then(() => {});"
                 "Promise.resolve(2).then(() => {});"
                 "Promise.resolve(3).then(() => {});");
            jsRuntimeResourceUsage(rt, before, 11);
            ran = jsExecutePendingJobs(rt, 64, &err);
            jsRuntimeResourceUsage(rt, after, 11);
            require(ran == 3 && err == 0, "expected 3 pending jobs to run");
            require(after[9] - before[9] == 3, "jsExecutePendingJobs overcounted eval_count on 3 jobs");
            jsFreeContext(ctx);
            jsFreeRuntime(rt);
        }

        /* M3 & P3: Unaligned / undersized res_buf, null guards, module slot, jsMemcpy, non-Dart func_data. */
        {
            jsRunGC(nullptr);
            jsFreeContext(nullptr);
            jsMemcpy(nullptr, nullptr, 0);

            JSRuntime *rt = jsNewRuntimeEx(channel, 1000, 0);
            JSContext *ctx = jsNewContext(rt);

            /* Unaligned res_buf (addr % 8 == 1) must not trigger UBSan misaligned store. */
            uint8_t raw[129];
            memset(raw, 0xCC, sizeof(raw));
            const char *expr = "42";
            jsEvalFast(ctx, expr, strlen(expr), "unaligned.js", 0, 0, raw + 1, 128);
            int64_t kind = 0, val = 0;
            memcpy(&kind, raw + 1, sizeof(kind));
            memcpy(&val, raw + 1 + 8, sizeof(val));
            require(kind == FAST_RES_INT64 && val == 42, "unaligned jsEvalFast header mismatch");

            /* Null / undersized res_buf must safely free JSValue without writing OOB. */
            uint8_t tiny[32];
            memset(tiny, 0xAA, sizeof(tiny));
            jsEvalFast(ctx, "'hello'", 7, "tiny.js", 0, 0, tiny, sizeof(tiny));
            for (size_t i = 0; i < sizeof(tiny); ++i)
                require(tiny[i] == 0xAA, "undersized res_buf was written");
            jsEvalFast(ctx, "'hello'", 7, "null.js", 0, 0, nullptr, 256);

            /* jsCompileLen with nullptr filename and nullptr script. */
            size_t bc_len = 0;
            uint8_t *bc = jsCompileLen(ctx, "1 + 2", 5, nullptr, 0, &bc_len);
            require(bc != nullptr && bc_len > 0, "jsCompileLen with nullptr fileName failed");
            jsFree(ctx, bc);
            bc_len = 999;
            require(jsCompileLen(ctx, nullptr, 0, nullptr, 0, &bc_len) == nullptr && bc_len == 0,
                    "jsCompileLen with nullptr script should fail cleanly");

            /* jsModuleSlotResolve with nullptr source and len > 0 must reject. */
            JSModuleSlot *slot = jsNewModuleSlot();
            require(slot != nullptr, "jsNewModuleSlot failed");
            jsModuleSlotResolve(slot, nullptr, 16);
            int32_t slot_status = -1;
            char *slot_src = jsModuleSlotWait(slot, nullptr, &slot_status);
            require(slot_src == nullptr && slot_status == 1,
                    "jsModuleSlotResolve(nullptr, 16) did not reject");

            /* js_channel with non-DartObject func_data (e.g. an Error/Array) must pass nullptr data[4]. */
            static void *observed_opaque = reinterpret_cast<void *>(0x1);
            JSChannel *opaque_chan = [](JSContext *, size_t type, void *argv) -> void * {
                if (type == JSChannelType_METHON) {
                    void **data = static_cast<void **>(argv);
                    observed_opaque = data[4];
                    return jsUNDEFINED();
                }
                return nullptr;
            };
            JSRuntime *ort = jsNewRuntimeEx(opaque_chan, 1000, 0);
            JSContext *octx = jsNewContext(ort);
            jsNewClass(octx, "DartObject");
            JSValue *arr_fd = jsNewArray(octx);
            JSValue *ofn = jsNewCFunction(octx, arr_fd);
            jsFreeValue(octx, arr_fd, 1);
            require(jsSetGlobalProperty(octx, "foreignFn", ofn) >= 0, "setGlobal foreignFn failed");
            observed_opaque = reinterpret_cast<void *>(0x1);
            eval(octx, "foreignFn()");
            require(observed_opaque == nullptr, "js_channel leaked non-DartObject opaque pointer");
            jsFreeContext(octx);
            jsFreeRuntime(ort);

            jsFreeContext(ctx);
            jsFreeRuntime(rt);
        }
    }

    std::puts("Scrubbing allocator checks passed");
}
