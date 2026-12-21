# Web APIs (WinterTC subset)

**English** · [简体中文](web-apis.zh-CN.md)

`flutter_qjs_next` installs a subset of the Web platform APIs into every JS
context. It is **not** a WinterTC-conformant runtime: QuickJS has no
`WebAssembly`, which the Minimum Common API requires.

Design notes: `doc/design/2026-09-13-web-apis.md`. Task-oriented walkthrough
(which modules to pick, `fetch` with a policy, upgrading from 1.4):
[Recipe: choosing Web APIs](../recipes/choosing-web-apis.md).

## Modules

Web APIs are installed per module. You name the modules you want and the runtime
installs their **dependency closure**, in dependency order. What a module needs
from another module is the module's business, not yours.

Modules are a **functional** split, not a permission split: they let a context
pay only for the APIs it uses. Leaving a module out is not a sandbox, and
modules other than `fetch` touch the host too (`core` has timers, `console` and
the system random source; `navigator` reports the configured user agent). What
scripts may do outside the heap is set by host objects such as `JsFetchOptions`
and by `memoryLimit` / `callTimeout`; see [Security](../guides/security.md).

**Optional** dependencies are never installed on a module's behalf. When you
install them anyway, they come first and the listed features appear.

| Module | Requires | Optional | Globals |
|---|---|---|---|
| `core` | — | — | `setTimeout` / `clearTimeout` / `setInterval` / `clearInterval`, `queueMicrotask`, `reportError`, `console`, `performance`, `structuredClone`, `atob` / `btoa`, `DOMException`, `crypto.getRandomValues` / `crypto.randomUUID` |
| `events` | `core` | — | `Event`, `CustomEvent`, `EventTarget`, `AbortController`, `AbortSignal` |
| `encoding` | `core` | — | `TextEncoder`, `TextDecoder` |
| `url` | `core` | — | `URL`, `URLSearchParams` |
| `crypto` | `core` | — | `crypto.subtle`, `SubtleCrypto`, `CryptoKey` |
| `navigator` | `core` | — | `Navigator`, `navigator` |
| `streams` | `core`, `events` | `encoding` → `TextEncoderStream`, `TextDecoderStream` | `ReadableStream`, `WritableStream`, `TransformStream`, the queuing strategies |
| `blob` | `core` | `streams` → `Blob.prototype.stream()` | `Blob`, `File`, `FormData` |
| `http` | `core`, `url`, `events`, `streams` | `blob` → `blob()` / `formData()` on `Request` / `Response`, `Blob` and `FormData` bodies | `Headers`, `Request`, `Response` |
| `fetch` | `core`, `http`, `events`, `streams` | — | `fetch` — **needs `JsFetchOptions`**, see below |

```dart
// Presets.
const JsWebApis.none();       // nothing at all: plain ECMAScript
const JsWebApis();            // core only (the default)
const JsWebApis.standard();   // every module except fetch
JsWebApis.standard(fetch: JsFetchOptions(...));

// Or name what you need; dependencies come along.
const JsWebApis(modules: {JsWebModule.url});   // core + url, 224 KiB
const JsWebApis(modules: {JsWebModule.http});  // pulls url, events and streams;
                                               // add blob for blob()/formData()
```

`createJsRuntime(webApis: ...)`, `QuickJsRuntime(webApis: ...)`,
`JsRuntimePoolConfig(webApis: ...)`, and `JsIsolateRuntime(webApis: ...)` all
take the same object. `JsWebApis.resolvedModules` returns the ordered closure
and `installs(module)` answers whether a module ends up in it.

### `fetch` needs its host configuration

`fetch` cannot be switched on by name alone: it is installed when — and only
when — you pass `JsFetchOptions`, which carries the network policy
(`allowUrl`, `maxResponseBytes`, `handler`, …).

```dart
JsWebApis(modules: {JsWebModule.fetch})              // ArgumentError
JsWebApis(fetch: JsFetchOptions(...))                // fetch + its closure, no blob
JsWebApis.standard(fetch: JsFetchOptions(...))       // everything
```

`JsWebModule.fetch.hostConfig` names the object (`'JsFetchOptions'`); it is
`null` for every other module.

`JsWebApis(fetch: ...)` alone does not install `blob`, so `response.blob()` and
`response.formData()` are absent; add `JsWebModule.blob` or use `standard`.
Without `JsFetchOptions` the engine has no network at all.

### `JsIsolateRuntime` support (since 1.7.0)

`JsIsolateRuntime(webApis: ...)` supports all presets, module sets, and `fetch`:

- Module names and scalar `JsFetchOptions` fields (`userAgent`, `maxResponseBytes`, `maxRedirects`, `connectionTimeout`) are sent across `Isolate.spawn`.
- Because `WebApiHost` caches compiled Web API bytecode **per isolate**, each newly spawned worker isolate compiles its selected Web API modules once on first initialization (paying the compile cost once per worker isolate, not shared across isolates).
- `JsFetchOptions.allowUrl` is bridged asynchronously back to the host isolate (invoked on the spawning isolate for the initial URL and every redirect hop, surviving `close()` and worker recreation, and respecting cancellation/teardown).
- Custom `JsFetchOptions.handler` callbacks cannot cross isolates and throw `ArgumentError` synchronously in the `JsIsolateRuntime` constructor.

## Cost per module

Measured on Linux x64 (debug build), per engine: `heap` is
`getMemoryUsage().memoryUsedSize` after construction, `own` is what the module
itself adds on top of its dependencies, and `create` is engine construction
including the install.

| Modules installed | own | heap | create |
|---|---|---|---|
| *(`JsWebApis.none()`)* | — | 77 KiB | 0.22 ms |
| `core` | 84 KiB | 161 KiB | 0.90 ms |
| `+ navigator` | 3 KiB | 163 KiB | 0.84 ms |
| `+ encoding` | 7 KiB | 167 KiB | 0.89 ms |
| `+ crypto` | 22 KiB | 181 KiB | 0.95 ms |
| `+ events` | 30 KiB | 190 KiB | 1.04 ms |
| `+ url` | 64 KiB | 224 KiB | 1.09 ms |
| `+ events, encoding, streams` | 89 KiB | 286 KiB | 1.45 ms |
| `+ …, blob` | 23 KiB | 310 KiB | 1.53 ms |
| `+ …, url, http` | 51 KiB | 425 KiB | 2.10 ms |
| `JsWebApis.standard()` | — | 451 KiB | 2.28 ms |
| `JsWebApis.standard(fetch: …)` | 8 KiB | 459 KiB | 2.35 ms |

Selecting a module installs only its required closure; optional modules are
not counted:

| Selected | Installed | heap | create |
|---|---|---|---|
| `{blob}` | `core`, `blob` | 183 KiB | 0.98 ms |
| `{streams}` | `core`, `events`, `streams` | 279 KiB | 1.50 ms |
| `{http}` | `core`, `url`, `events`, `streams`, `http` | 397 KiB | 1.90 ms |
| `fetch:` only | the `http` closure + `fetch` | 405 KiB | 1.95 ms |

Before 1.5 these optional modules were hard dependencies: `{streams}` also
installed `encoding` (286 KiB), `{blob}` also installed `events`, `encoding` and
`streams` (310 KiB, 1.60 ms), and `{http}` / `fetch:` also installed `blob` and
`encoding` (425 / 433 KiB, 2.2 ms).

A context needs roughly **320 KiB** of `memoryLimit` to install `core` and about
**1 MiB** for the full `standard()` set; below that, construction fails with
`InternalError: out of memory`. Selecting fewer modules lowers both numbers — a
URL-only engine is under half the size of a `standard()` one.

Module sources are compiled to bytecode **once per isolate** (in a scratch
engine, so the compile peak is not charged to your `memoryLimit`) and then
shared by all engines in that isolate. A module you never select is never
compiled, and its source is a `const String` the AOT compiler can drop from
the binary.

## Event loop

Timer callbacks and `fetch` data are host tasks: the runtime calls into JS and
then performs the microtask checkpoint, so a promise resolved inside a timer
callback continues without a manual pump.

```js
setTimeout(() => { Promise.resolve().then(() => { done = true; }); }, 5);
```

When `QuickJsRuntime.autoExecutePendingJobs` is `false` the checkpoint is left
to you, as with `eval`.

`clearTimeout` / `clearInterval` cancel the Dart `Timer`. An exception thrown by
a timer callback, a `queueMicrotask` callback or an event listener is reported
through `reportError`, which logs at error level via `JsLogger`.

## `fetch`

```dart
JsFetchOptions(
  allowUrl: (url) => url.scheme == 'https' && url.host.endsWith('.example.com'),
  handler: myHandler,           // optional (in-isolate only): replace the network implementation
  maxResponseBytes: 64 << 20,   // 0 = unlimited
  maxRedirects: 20,
  connectionTimeout: Duration(seconds: 10),
)
```

- `allowUrl` is checked for the initial URL **and every redirect hop**.
- Only `http:` and `https:` are supported.
- Response bodies stream: the Dart subscription stays paused until the script
  reads the next chunk, so back-pressure reaches the socket.
- Redirects are followed by the runtime, not by the handler: `303`, and
  `301`/`302` on `POST`, become a bodyless `GET`, and `Authorization` is dropped
  when the origin changes.
- A custom `handler` performs exactly one exchange and must not follow
  redirects (in-isolate `QuickJsRuntime` only). Use it to plug in your own HTTP
  stack or a test stub:

```dart
JsFetchOptions(handler: (request) async => JsFetchResponse(
  status: 200,
  headers: const [MapEntry('content-type', 'application/json')],
  body: Stream.value(utf8.encode('{"stub":true}')),
));
```

Without `JsFetchOptions`, `fetch` is not defined at all — the engine has no
network. See [Security](../guides/security.md).

## Deviations

- **URL**: no full UTS #46 / IDNA mapping. Non-ASCII hosts go through NFC,
  lowercase and Punycode.
- **Streams**: byte streams (`type: 'bytes'`) and BYOB readers throw
  `TypeError`. Pull scheduling can differ from other engines by one microtask.
- **`TextDecoder`**: UTF-8 only; other labels throw `RangeError`.
- **`crypto.subtle`**: `digest` (SHA-1/256/384/512) and HMAC
  (`generateKey` / `importKey` / `exportKey` / `sign` / `verify`) only.
  Everything else rejects with `NotSupportedError`.
- **`fetch`**: no cookie store, no CORS, no cache. A `ReadableStream` request
  body is buffered before sending. `redirect: 'manual'` returns the real 3xx
  response rather than an opaque one.
- **Not implemented**: `WebAssembly`, `CompressionStream` / `DecompressionStream`,
  `URLPattern`, `XMLHttpRequest`, `WebSocket`.
- **`JsIsolateRuntime`**: supports all `JsWebApis` modules and `fetch` (including
  host-bridged `allowUrl`), except custom `JsFetchOptions.handler` callbacks.

Behaviour is verified against Node.js 24 by the differential tests in
`example/test/web_apis_*_test.dart`. Where Node itself deviates from the spec
(`webkitRelativePath`, `endings: 'native'` with a lone `CR`, cloning
`FormData`), this package follows the spec and the tests say so.

## Compatibility notes

The previous `console` / `setTimeout` implementation used the internal channels
`ConsoleLog` and `SetTimeout` and the globals `__NATIVE_FLUTTER_JS__*`. Both are
gone: `console` now formats like `util.format` / `util.inspect` (`%s`, `%d`,
`%o`, BigInt, cycles, `Error` stacks) and calls `JsLogger` directly, and global
Web API properties are non-enumerable, as in a browser.
