# Concepts

**English** · [简体中文](concepts.zh-CN.md)

Mental model for **flutter_qjs_next**. Read this after [Getting Started](getting-started.md).

## One runtime = one QuickJS engine

`createJsRuntime()` (or `QuickJsRuntime(...)`) creates:

- A native `JSRuntime` + `JSContext` (QuickJS heap)
- Dart channel maps keyed by a **unique engine instance id** (`engineInstanceId`)
- An optional `ReceivePort` allocated lazily only when `dispatch()` is called for continuous event-loop pumping

Engines do **not** share `globalThis`. Create many only when you need isolation; otherwise reuse one runtime or use [`JsRuntimePool`](api/engine-pool.md).

Engine ids look like:

```text
qjs-<isolateHash>-<serial>-<microseconds>
```

so parallel isolates do not collide in the channel registry.

## Layering

```text
Your Flutter / Dart app
        │
        ▼
lib/flutter_qjs_next.dart  (JsRuntime, QuickJsRuntime, JsIsolateRuntime, JsRuntimePool, JsWebApis, JsRef)
lib/diagnostics.dart       (JsTypedArrayTransfer, JsBridgeStats, native heap, debug probes)
lib/src/                   (internal implementation + dart:ffi marshalling)
        │  dart:ffi
        ▼
cxx/ffi.cpp   stable C ABI (heap-allocated JSValue*)
        │
        ▼
cxx/quickjs/  embedded QuickJS 2026-06-04
```

You almost always stay on `package:flutter_qjs_next/flutter_qjs_next.dart`, which exposes zero `dart:ffi` types. Freeing raw `JSValue*` yourself is undefined; use package wrappers (`JsInvokable.dispose()`, `runtime.dispose()`, etc.).

## Built-ins installed on construction

When a `QuickJsRuntime` (or `createJsRuntime`) is constructed, it initializes:

| Feature | Role |
|---------|------|
| [Web APIs](api/web-apis.md) `core` | `console`, timers, `queueMicrotask`, `performance`, `structuredClone`, `atob`/`btoa`, `DOMException`, `crypto` random values |
| [Web APIs](api/web-apis.md) other modules | Off by default: `URL`, encoding, events, streams, `Blob`, `Headers`/`Request`/`Response`, `crypto.subtle`, `navigator`, and `fetch` |
| `sendMessage(channel, payload)` | Call Dart handlers registered with `onMessage` |

These are reinstalled after [`hardReset()`](api/runtime.md) and `softReset()` (pool reset).
Web APIs are selected per module and installed with their dependency closure:
`const JsWebApis()` installs `core` only, `const JsWebApis(modules: {JsWebModule.url})` adds
URL parsing, `const JsWebApis.standard()` installs every module except `fetch`,
and `const JsWebApis.none()` gives an engine with no Web APIs at all. The same `webApis:` option works on `JsIsolateRuntime` too.

## Evaluating code

| API | Use when |
|-----|----------|
| `eval` | Default path; single-FFI binary wire codec since `2.1.0` — fastest for expressions, large arrays, and nested objects on `QuickJsRuntime` (throws `JsError` on JS exceptions) |
| `evalJson` / `evalJsonBatch` | Native `JSON.stringify` + `jsonDecode`; prefer for cross-isolate JSON payloads (`JsIsolateRuntime`), batched expressions, or strict JSON normalization |
| `compile` + `evalBytecode` | Precompile once, run bytecode many times |
| `JsIsolateRuntime.eval` | Off-UI-isolate async evaluation with `wallDeadline` / `executionBudget` / `interrupt()` |

## Jobs, Promises, and the host loop

QuickJS Promise reactions and other microtasks sit on a **job queue**.

- By default **`autoExecutePendingJobs` is `true`**: after `eval` / `evalJson` / `evalBytecode`, the runtime drains pending jobs.
- You can also call `executePendingJob()` / `executePendingJobs()` yourself.
- Timer and `fetch` callbacks run a microtask checkpoint themselves; for Promises returned from `eval()`, await them with [`awaitPromise`](api/promises-and-event-loop.md) (or run `dispatch()` for long-lived event-loop notification).

Disabling auto-drain is useful when you want explicit control or minimal post-call work.

## Dart ↔ JS values

Marshalling converts:

- Primitives, lists, maps  
- Errors → `JsError` (implements `Exception`, with `code`, `category`, `interruptReason`, `copyWith`)  
- Functions → `JsInvokable` (call with `invoke`, then **`dispose()`** when done)  
- `TypedData` ↔ TypedArray (bulk copy fast path)  
- `ByteBuffer` ↔ `ArrayBuffer`  

Since `2.1.0`, `QuickJsRuntime.eval` encodes object and array graphs through a single-FFI iterative binary wire codec that outperforms `evalJson` on both large arrays and large objects; use `evalJson` when you need JSON semantics, batched evaluation, or single-string transfer across isolates on `JsIsolateRuntime`.

Details: [Types & marshalling](api/types-and-marshalling.md).

## Bridges (host functions)

JS calls Dart:

```js
sendMessage('myChannel', JSON.stringify({ a: 1 }));
```

Dart registers:

```dart
js.onMessage('myChannel', (args) { /* args often a List/Map from JSON */ });
```

Treat channel names and payloads as **untrusted** if scripts are untrusted. Prefer bridges over string-building eval for host entry points.

## Isolation strategies

| Approach | When |
|----------|------|
| Single long-lived runtime | One app feature, trusted or carefully gated scripts |
| Multiple runtimes / `JsIsolateRuntime` | Hard isolation or off-UI execution between features/tenants |
| [`JsRuntimePool`](api/engine-pool.md) | Bounded concurrency; default warm reuse (`resetMode: JsResetMode.none`); multi-tenant prefer **`JsResetMode.soft`** (not `hard` as RSS fix) |

Ship multi-tenant / high-churn code with the [Production checklist](guides/production-checklist.md).

## Upgrading from 1.x or `flutter_js`

In `2.0.0`, all deprecated 1.x barrels (`flutter_qjs.dart`, `javascript_runtime.dart`, `quickjs/quickjs_runtime2.dart`, `quickjs/ffi.dart`, etc.) and `flutter_js` shims (`getJavascriptRuntime`, `evaluate`, `JsEvalResult`, `handlePromise`) have been removed. See [Migration Guide: 1.x to 2.0.0](guides/migration-1-x-to-2-0.md) and [Migration from `flutter_js`](guides/migration-from-flutter-js.md).

## Next

- [API overview](api/overview.md)  
- [Security](guides/security.md)  
- [Recipes](recipes/hello-evaluate.md)  
