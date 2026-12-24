# FAQ

**English** · [简体中文](faq.zh-CN.md)

### Does this support Flutter Web?

No. It uses `dart:ffi` and a native QuickJS library.

### Is this the same as `flutter_js`?

No. `flutter_qjs_next` 2.0.0 provides a dedicated, FFI-free QuickJS API (`package:flutter_qjs_next/flutter_qjs_next.dart`: `createJsRuntime`, `JsRuntime`, `QuickJsRuntime`, `JsIsolateRuntime`, `eval`, `awaitPromise`). It always uses QuickJS, does not ship XHR, and removed the legacy `flutter_js` compatibility shims in 2.0.0. See [Migration from `flutter_js`](guides/migration-from-flutter-js.md) and [Migration Guide: 1.x to 2.0.0](guides/migration-1-x-to-2-0.md).

### Why is my `fetch` failing?

`fetch` is installed only when the runtime is created with
`webApis: JsWebApis(fetch: JsFetchOptions(...))`, and each URL (including every
redirect hop) must pass `allowUrl`. This applies to both `QuickJsRuntime` and `JsIsolateRuntime`. See [Web APIs](api/web-apis.md).

### What is the default memory limit?

**64 MiB per QuickJS runtime** (`kDefaultJsMemoryLimit`). Pass `memoryLimit: 0`
for an unlimited QuickJS heap (not recommended for untrusted or multi-engine
use). This does not cap Dart/Flutter/native memory or process RSS.

### Should I create a runtime per call?

No — reuse one runtime or use `JsRuntimePool`.

### Why `evalJson`?

On `QuickJsRuntime`, direct `eval()` (powered by the single-FFI binary wire codec since `2.1.0`) is now faster than `evalJson()` on both large arrays and large objects. Use `evalJson()` / `evalJsonBatch()` when you need strict `JSON.stringify` semantics, single-round-trip expression batches, or transferring a single JSON string across isolates on `JsIsolateRuntime`.

### Do I need to dispose functions returned from JS?

Yes — cast to `JsInvokable` and call **`dispose()`** when you own them. Handles the package itself holds (timer and `fetch` callbacks) are released on `dispose()` / reset.

### Can I run untrusted user scripts safely?

Only with careful limits (`callTimeout` / `executionBudget` / `wallDeadline`, `memoryLimit`) and **no privileged bridges**. See [Security](guides/security.md). This is not a multi-tenant OS sandbox.

### Why does `dart run` crash?

Recent Dart compilers can crash when compiling some FFI callback patterns. Prefer **`flutter test`** / **`flutter run`**.

### How do I load ES modules?

Use `JsModuleBundle.compileSources(...)` (works on both `QuickJsRuntime` and `JsIsolateRuntime`), `JsIsolateRuntime(moduleSources: ...)`, or `QuickJsRuntime(moduleHandler: ...)`. See [ES modules](guides/modules.md).

### Where is the changelog?

[CHANGELOG.md](../../CHANGELOG.md) at the repository root.
