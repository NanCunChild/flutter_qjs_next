# Migration guide (1.6.x → 1.7.0 / `flutter_js`)

## Migrating from 1.6.x to 1.7.0

`1.7.0` introduces the converged, FFI-free public API (`package:flutter_qjs_next/flutter_qjs_next.dart`) while preserving **100% source compatibility** for `1.6.x` callers through `@Deprecated` shims. All deprecated shims and legacy barrels will be removed in `2.0.0`.

### Step 1: Run `dart fix --apply`

`flutter_qjs_next` ships `lib/fix_data.yaml`. Running `dart fix --apply` automatically migrates identical-signature renames across your project:

```bash
dart fix --apply
```

What `dart fix --apply` rewrites automatically:

- **Types**: `JavascriptRuntime` → `JsRuntime`, `QuickJsRuntime2` → `QuickJsRuntime`, `IsolateQjs` → `JsIsolateRuntime`, `JSError` → `JsError`, `JSInvokable` → `JsInvokable`, `JsEnginePool` → `JsRuntimePool`, `JsEnginePoolConfig` → `JsRuntimePoolConfig`, `EngineResetMode` → `JsResetMode`, `FlutterQjsLogger` → `JsLogger`, `FlutterQjsLogLevel` → `JsLogLevel`, `FlutterQjsLogHandler` → `JsLogHandler`, `JSRef` → `JsRef`, `NativeHeapUsage` → `JsNativeHeapUsage`
- **Methods**: `evaluateJson` → `evalJson`, `evaluateJsonBatch` → `evalJsonBatch`, `reinitialize` → `hardReset`, `evaluateBundleEntry` → `evalBundleEntry`, `readResourceUsage` → `getResourceUsage`, `memoryUsage` → `getMemoryUsage`

### Step 2: Update imports

Replace the legacy barrel and sub-file imports:

```dart
// Before (1.6.x — deprecated, removed in 2.0.0)
import 'package:flutter_qjs_next/flutter_qjs.dart';
// or deep imports like flutter_qjs_next/quickjs/quickjs_runtime2.dart, etc.

// After (1.7.0)
import 'package:flutter_qjs_next/flutter_qjs_next.dart';
// Add only if you use telemetry, native heap, JsRef, or JsTypedArrayTransfer:
import 'package:flutter_qjs_next/diagnostics.dart';
```

### Step 3: Manual migration checklist (semantic improvements)

Because these changes alter return types or parameter types, update them manually and verify with `flutter analyze`:

| 1.6.x (deprecated) | 1.7.0 (canonical) | Notes |
|--------------------|-------------------|-------|
| `getJavascriptRuntime(timeout: 3000, ...)` | `createJsRuntime(callTimeout: const Duration(seconds: 3), ...)` | Drops no-op `forceJavascriptCoreOnAndroid`, `xhr`, `extraArgs` |
| `timeout: 2000` (int ms) | `callTimeout: const Duration(seconds: 2)` (`Duration`) | Applies to `createJsRuntime`, `QuickJsRuntime`, `JsIsolateRuntime`, `JsRuntimePoolConfig`. Do not pass both `timeout` and `callTimeout`. |
| `final r = js.evaluate(code); if (r.isError) ...; use(r.rawResult);` | `try { final v = js.eval(code); } on JsError catch (e) { ... }` | `eval()` returns the marshalled value directly and throws `JsError` (which now implements `Exception`) on JS errors |
| `js.evaluate(code, name: 'a.js', evalFlags: JSEvalFlag.MODULE)` | `js.eval(code, sourceUrl: 'a.js', evalMode: JsEvalMode.module)` | Same unified signature on both `QuickJsRuntime` and `JsIsolateRuntime` |
| `js.evaluateBytecode(bc)` / `bundle.evaluate(js)` | `js.evalBytecode(bc)` / `bundle.eval(js)` | Direct return + throws `JsError` |
| `await js.handlePromise(r, timeout: ...)` | `await js.awaitPromise(js.eval(...), timeout: ...)` | Built into `JsRuntime`; no `enableHandlePromises()` needed |
| `fn.free()` | `fn.dispose()` | On `JsInvokable` |
| `js.getEngineInstanceId()` | `js.engineInstanceId` | Property getter |
| `js.setupBridge('ch', fn)` | `js.onMessage('ch', fn)` | Returns `bool` (`false` if already registered) |
| `JsRuntime.channelFunctionsRegistered[id]` | `js.hasChannel('ch')` / `js.registeredChannels` | Instance-scoped read-only inspection |
| `JsRuntimePoolConfig(resetOnRelease: true)` | `const JsRuntimePoolConfig(resetMode: JsResetMode.hard)` | Prefer `JsResetMode.soft` for multi-tenant isolation |
| `readBridgeStats()` (`Map<String, int>`) | `readBridgeStatsReport()` (`JsBridgeStats`) | Exported from `diagnostics.dart` |
| `JsTypedArrayTransfer.allocate(byteLength: n, type: JSTypedArrayType.UINT8)` | `JsTypedArrayTransfer.of(JsTypedArrayKind.uint8, n)` | Exported from `diagnostics.dart` |
| `err.message = ...` / `err.stack = ...` | `err.copyWith(message: ..., stack: ...)` | `JsError` setters are deprecated; prefer immutable `copyWith` or `JsError.structured(...)` |

After migrating, `flutter analyze` should report **0 issues** (including zero `deprecated_member_use` infos).

---

## Migrating from `flutter_js` / older `flutter_qjs`

### Package

| Before | After |
|--------|-------|
| `flutter_js` | `flutter_qjs_next` |
| Older `flutter_qjs` forks | `package:flutter_qjs_next/flutter_qjs_next.dart` |

```bash
flutter pub add flutter_qjs_next
```

```dart
import 'package:flutter_qjs_next/flutter_qjs_next.dart';
```

### Behavioral differences from `flutter_js`

| Topic | flutter_qjs_next |
|-------|------------------|
| Engine on Android | **Always QuickJS** (no JavaScriptCore backend) |
| XHR / fetch | No XHR ever. `fetch` is available by opting in: `webApis: JsWebApis(fetch: JsFetchOptions(...))` |
| Default QuickJS heap | **64 MiB per runtime** unless you set `memoryLimit` |
| Evaluate errors | `eval()` returns the converted value directly and throws `JsError` (legacy `evaluate()` / `JsEvalResult` shim still available in 1.7.x via `flutter_qjs.dart`) |
| Promise jobs | `autoExecutePendingJobs: true` by default |
| Promise helper | Built-in `js.awaitPromise(...)` (no 20 ms poll registry) |
| Multi-engine | `JsRuntimePool`; for tenants prefer `resetMode: JsResetMode.soft` |
| Logging | `JsLogger` (not only `print`) |

### Fetch

`flutter_js` shipped an XHR-based `fetch`. Here `fetch` is native to the package
but off unless you pass a policy; the demo button in `example/lib/main.dart`
uses `JsWebApis.standard(fetch: JsFetchOptions(allowUrl: ...))`, which
allows only the host it reads. `response.blob()` / `formData()` also need
`JsWebModule.blob` (included in `standard`). See
[Choosing Web APIs](../recipes/choosing-web-apis.md).

### Native library env (advanced)

Set `FLUTTER_QJS_NEXT_LIBRARY` to the path of a native library build to load it
instead of the one bundled with the app, e.g. in tooling or when running tests
against a specific build. A library older than the Dart code fails at load with
the missing symbol and how to rebuild.

### Checklist

1. Change dependency + imports to `package:flutter_qjs_next/flutter_qjs_next.dart`.  
2. Remove assumptions about JSC-only APIs.  
3. Add `callTimeout` / keep default `memoryLimit` for untrusted scripts.  
4. Switch `evaluate` + `handlePromise` to `eval` + `awaitPromise` (or use `flutter_qjs.dart` temporarily while migrating).  
5. Replace any XHR-dependent scripts with host bridges or an explicit polyfill.  

The default heap limit is not a process-memory limit. If the migrated app uses
large Dart buffers, many runtimes, or untrusted bridge payloads, add explicit
payload validation and keep the pool size bounded.
