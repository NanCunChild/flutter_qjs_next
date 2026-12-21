# FAQ

### Does this support Flutter Web?

No. It uses `dart:ffi` and a native QuickJS library.

### Is this the same as flutter_js?

`flutter_qjs_next` 1.7.0 provides a clean, FFI-free public API (`package:flutter_qjs_next/flutter_qjs_next.dart`: `createJsRuntime`, `JsRuntime`, `QuickJsRuntime`, `JsIsolateRuntime`, `eval`, `awaitPromise`). A deprecated `flutter_js` / 1.6.x compatibility shim (`package:flutter_qjs_next/flutter_qjs.dart`) remains available through 1.x and will be removed in 2.0.0. Always uses QuickJS and does not ship XHR. See [Migration](guides/migration-from-flutter-js.md).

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

Deep JS→Dart conversion is expensive for large pure data. Native `JSON.stringify` + Dart `jsonDecode` is much faster.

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
