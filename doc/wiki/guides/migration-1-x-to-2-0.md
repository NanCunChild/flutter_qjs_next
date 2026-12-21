# Migration Guide: 1.x to 2.0.0

`flutter_qjs_next` **2.0.0** completes the public API convergence started in `1.7.0`. All `@Deprecated` 1.x compatibility barrels, legacy aliases, `flutter_js` shims, and `dart:ffi` leaks on the primary entrypoint have been removed.

The package now exposes exactly **two** public Dart entrypoints:

- **`package:flutter_qjs_next/flutter_qjs_next.dart`** — primary runtime API (27 symbols, zero `dart:ffi` types or exports)
- **`package:flutter_qjs_next/diagnostics.dart`** — telemetry, native heap tools, bridge counters, zero-copy TypedArray transfers, and test probes (13 symbols)

---

## Upgrade Paths

### Recommended: Two-step upgrade (`1.6.x` → `1.7.0` → `2.0.0`)

1. Upgrade to `flutter_qjs_next: ^1.7.0` first (100% source-compatible with `1.6.x`).
2. Run `dart fix --apply` to rewrite identical-signature type and method renames automatically.
3. Resolve remaining `deprecated_member_use` infos reported by `flutter analyze` using the tables below until `flutter analyze` reports **0 issues**.
4. Bump the constraint to `flutter_qjs_next: ^2.0.0`.

### Direct upgrade (`1.6.x` / `1.7.0` → `2.0.0`)

1. Replace all legacy `import` statements with `package:flutter_qjs_next/flutter_qjs_next.dart` (plus `package:flutter_qjs_next/diagnostics.dart` if needed).
2. Run `dart fix --apply` (using the shipped `lib/fix_data.yaml`, Dart automatically fixes all 13 renamed types and 7 identical-signature renamed methods even on `2.0.0`).
3. Apply the manual semantic migrations below (`eval*`, `callTimeout`, `awaitPromise`, `JsError` immutability, `JsTypedArrayTransfer.of`, etc.) until `flutter analyze` reports **0 issues**.

---

## 1. Removed Entrypoints & Legacy Barrels

All 10 legacy import paths were removed in `2.0.0`:

| Removed in 2.0.0 | Replacement in 2.0.0 |
|---|---|
| `package:flutter_qjs_next/flutter_qjs.dart` | `package:flutter_qjs_next/flutter_qjs_next.dart` (and `diagnostics.dart` if needed) |
| `package:flutter_qjs_next/javascript_runtime.dart` | `package:flutter_qjs_next/flutter_qjs_next.dart` |
| `package:flutter_qjs_next/quickjs/quickjs_runtime2.dart` | `package:flutter_qjs_next/flutter_qjs_next.dart` |
| `package:flutter_qjs_next/js_engine_pool.dart` | `package:flutter_qjs_next/flutter_qjs_next.dart` |
| `package:flutter_qjs_next/js_module_bundle.dart` | `package:flutter_qjs_next/flutter_qjs_next.dart` |
| `package:flutter_qjs_next/js_eval_result.dart` | `package:flutter_qjs_next/flutter_qjs_next.dart` (`JsEvalMode`; `JsEvalResult` removed) |
| `package:flutter_qjs_next/flutter_qjs_logger.dart` | `package:flutter_qjs_next/flutter_qjs_next.dart` |
| `package:flutter_qjs_next/web/web_apis.dart` | `package:flutter_qjs_next/flutter_qjs_next.dart` |
| `package:flutter_qjs_next/extensions/handle_promises.dart` | Removed; use `JsRuntime.awaitPromise(...)` from `flutter_qjs_next.dart` |
| `package:flutter_qjs_next/quickjs/ffi.dart` | `package:flutter_qjs_next/diagnostics.dart` (or `flutter_qjs_next.dart` for `JsInterruptHandle` / `JsInterruptReason` / `JsMemoryUsage` / `JsResourceUsage`) |

---

## 2. Renamed Top-Level Symbols

Symbols marked **Auto (`dart fix`)** are rewritten automatically by `dart fix --apply` after switching imports.

| 1.x Symbol | 2.0.0 Symbol | Entrypoint | Migration |
|---|---|---|---|
| `JavascriptRuntime` | `JsRuntime` | `flutter_qjs_next.dart` | Auto (`dart fix`) |
| `QuickJsRuntime2` | `QuickJsRuntime` | `flutter_qjs_next.dart` | Auto (`dart fix`) |
| `IsolateQjs` | `JsIsolateRuntime` | `flutter_qjs_next.dart` | Auto (`dart fix`) |
| `JSError` | `JsError` | `flutter_qjs_next.dart` | Auto (`dart fix`) |
| `JSInvokable` | `JsInvokable` | `flutter_qjs_next.dart` | Auto (`dart fix`) |
| `JsEnginePool` | `JsRuntimePool` | `flutter_qjs_next.dart` | Auto (`dart fix`) |
| `JsEnginePoolConfig` | `JsRuntimePoolConfig` | `flutter_qjs_next.dart` | Auto (`dart fix`) |
| `EngineResetMode` | `JsResetMode` | `flutter_qjs_next.dart` | Auto (`dart fix`) |
| `FlutterQjsLogger` | `JsLogger` | `flutter_qjs_next.dart` | Auto (`dart fix`) |
| `FlutterQjsLogLevel` | `JsLogLevel` | `flutter_qjs_next.dart` | Auto (`dart fix`) |
| `FlutterQjsLogHandler` | `JsLogHandler` | `flutter_qjs_next.dart` | Auto (`dart fix`) |
| `NativeHeapUsage` | `JsNativeHeapUsage` | `diagnostics.dart` | Auto (`dart fix`) |
| `JSRef` | `JsRef` | `diagnostics.dart` | Auto (`dart fix`) |
| `getJavascriptRuntime(...)` | `createJsRuntime(...)` | `flutter_qjs_next.dart` | Manual (dropped no-op `forceJavascriptCoreOnAndroid`, `xhr`, `extraArgs`; `timeout` → `callTimeout`) |
| `JSEvalFlag` (`GLOBAL`, `MODULE`) | `JsEvalMode` (`global`, `module`) | `flutter_qjs_next.dart` | Manual (type-safe enum; use `QuickJsRuntimeDiagnostics.evalRaw` in `diagnostics.dart` if raw QuickJS bitmasks are required) |
| `JSTypedArrayType` (`UINT8`, …) | `JsTypedArrayKind` (`uint8`, …) | `diagnostics.dart` | Manual (type-safe enum with `bytesPerElement`) |

---

## 3. Removed Top-Level Symbols

| Removed in 2.0.0 | Reason & Replacement |
|---|---|
| `JsEvalResult` | Replaced by direct return values + throwing `JsError` on `eval()`, `evalBytecode()`, `evalJson()`, and `JsModuleBundle.eval()`. Eliminates wrapper allocation and unconditional `.toString()` FFI overhead on every call. |
| `HandlePromises` extension (`enableHandlePromises`, `handlePromise`) | Replaced by built-in `JsRuntime.awaitPromise(value, {timeout})`. `enableHandlePromises()` was a no-op and is simply deleted. |
| `FlutterJsPlatformEmpty` | Unused `flutter_js` stub; removed. |
| `IsolateFunction` | Internal cross-isolate callable wrapper; now library-private (`_IsolateFunction`). Type handles as `JsInvokable` and register host callbacks via `JsIsolateRuntime(hostFunctions: ...)` or `setHostFunctions(...)`. |
| `normalizeJsMemoryLimit` | Internal helper; now package-private. Runtimes normalize `memoryLimit` automatically during construction. |
| `readBridgeStats()` (`Map<String, int>`) | Replaced by `readBridgeStatsReport()` returning strongly typed `JsBridgeStats` (with `.toMap()` and `.toJson()`) in `diagnostics.dart`. |

---

## 4. Per-Class Member Changes

### `JsRuntime` & `QuickJsRuntime`

| 1.x Member | 2.0.0 Status | Replacement / Notes |
|---|---|---|
| `evaluate(code, {sourceUrl, name, evalFlags})` | **Removed** | `eval(code, {sourceUrl, evalMode = JsEvalMode.global})` — returns Dart value directly and throws `JsError` |
| `evaluateAsync(code, {sourceUrl})` | **Removed** | `eval(code, ...)` (the 1.x method was only `Future.value(evaluate(...))`) or use `JsIsolateRuntime.eval(...)` for real off-thread async execution |
| `evaluateBytecode(bytes)` | **Removed** | `evalBytecode(bytes)` — returns Dart value directly and throws `JsError` |
| `evaluateAsyncBytecode(bytes)` | **Removed** | `evalBytecode(bytes)` |
| `evaluateJson(code, {sourceUrl})` | **Renamed** (`dart fix`) | `evalJson(code, {sourceUrl})` |
| `evaluateJsonBatch(exprs, {sourceUrl})` | **Renamed** (`dart fix`) | `evalJsonBatch(exprs, {sourceUrl})` |
| `handlePromise(res, {timeout})` | **Removed** | `awaitPromise(value, {timeout})` (built into `JsRuntime`) |
| `reinitialize()` | **Renamed** (`dart fix`) | `hardReset()` |
| `getEngineInstanceId()` | **Removed** | `engineInstanceId` property getter |
| `setupBridge(name, fn)` | **Removed** | `onMessage(name, fn)` — now returns `bool` (`false` if already registered) |
| `JsRuntime.channelFunctionsRegistered` | **Privatized** | Instance-scoped `hasChannel(name)` and read-only `Set<String> get registeredChannels` |
| `sendMessage({channelName, args, uuid})` | **Removed** | Unsafe string-eval helper; use `onMessage` bridges or `JsInvokable.invoke` |
| `callFunction(Pointer, Pointer)` | **Removed** | Use `JsInvokable.invoke(...)` (removes `dart:ffi` from `JsRuntime`) |
| `convertValue<T>(res)` / `jsonStringify(res)` | **Removed** | Cast `eval(...)` directly or use `jsonEncode(eval(...))` |
| `setInspectable(bool)` | **Removed** | No-op legacy method |
| `localContext` / `dartContext` | **Removed** | Store app state in your own Dart objects |
| `JsRuntime.debugEnabled` | **Removed** | `JsLogger.level = JsLogLevel.debug` |
| `QuickJsRuntime(timeout: ms)` / `.timeout` | **Removed** | `QuickJsRuntime(callTimeout: Duration(...))` / `.callTimeout` |
| `QuickJsRuntime.port` | **Privatized** | `debugEventLoopPort` on `QuickJsRuntimeDiagnostics` in `diagnostics.dart` (`@visibleForTesting`) |
| `QuickJsRuntime.debugReferenceCount` | **Moved** | Extension getter on `QuickJsRuntimeDiagnostics` in `diagnostics.dart` |
| `init()`, `createWebNatives()`, `initChannelFunctions()`, `releaseHostCaches()`, `disposeChannelFunctions()` | **Privatized** | Internal lifecycle details moved to private methods on `QuickJsRuntime` |

### `JsIsolateRuntime` (formerly `IsolateQjs`)

| 1.x Member | 2.0.0 Status | Replacement / Notes |
|---|---|---|
| `evaluate(code, {name, evalFlags, moduleSources})` | **Removed** | `eval(code, {sourceUrl, evalMode = JsEvalMode.global, moduleSources})` |
| `evaluateBundleEntry({moduleSources})` | **Renamed** (`dart fix`) | `evalBundleEntry({moduleSources})` |
| `readResourceUsage()` | **Renamed** (`dart fix`) | `getResourceUsage()` (still synchronous, O(1), non-blocking) |
| `memoryUsage()` | **Renamed** (`dart fix`) | `getMemoryUsage()` (still async, out-of-band) |
| `timeout:` / `.timeout` | **Removed** | `callTimeout: Duration(...)` / `.callTimeout` |
| *(new)* `webApis:` constructor parameter | **Added** | Supports all `JsWebApis` presets/modules and `fetch` with host-bridged `allowUrl` (custom `JsFetchOptions.handler` is rejected with `ArgumentError`) |
| *(new)* `hostFunctions:` constructor parameter | **Added** | Shorthand equivalent to calling `setHostFunctions(...)` right after construction |
| *(new)* `dispose({grace})` | **Added** | Terminal alias of `terminate({grace})` — cannot be reopened (unlike `close()`, which allows a subsequent `eval()` to recreate the worker) |

### `JsError` (formerly `JSError`) & `JsErrorCode`

| Change | 1.x | 2.0.0 |
|---|---|---|
| Type hierarchy | Did not implement `Exception` (until 1.7.0) | `implements Exception` — caught by both `on JsError` and `on Exception` |
| Mutability | Mutable fields (`err.message = ...`, etc.) | All 5 fields (`message`, `stack`, `code`, `category`, `interruptReason`) are **`final`**; setters removed |
| Construction & cloning | Positional constructor only | Positional `JsError(...)`, named `JsError.structured(message: ..., ...)`, and immutable `copyWith(...)` |
| Machine-readable codes | Raw strings | `JsErrorCode` constants (`cancelled`, `moduleNotFound`, `isolateExited`, `isolateSpawnFailed`, `isolateInitFailed`, `isolateError`) |

### `JsRuntimePoolConfig` (formerly `JsEnginePoolConfig`)

| 1.x Member | 2.0.0 Status | Replacement |
|---|---|---|
| `timeout:` / `.timeout` | **Removed** | `callTimeout: Duration(...)` / `.callTimeout` |
| `resetOnRelease:` / `.resetOnRelease` | **Removed** | `resetMode: JsResetMode.hard` (prefer `JsResetMode.soft` for multi-tenant isolation) |

### `JsInterruptHandle`

| 1.x Member | 2.0.0 Status | Replacement / Notes |
|---|---|---|
| `readResourceUsage()` | **Renamed** (`dart fix`) | `getResourceUsage()` |
| `address`, `fromAddress(int)`, `attachToRuntime(Pointer)`, `detachFromRuntime(Pointer)` | **Privatized** | Internal FFI helpers only; pass `JsInterruptHandle` directly to `QuickJsRuntime(interruptHandle: ...)` or `createJsRuntime(interruptHandle: ...)` |

### `JsModuleBundle`, `JsInvokable`, & `JsTypedArrayTransfer`

| 1.x Member | 2.0.0 Status | Replacement / Notes |
|---|---|---|
| `JsModuleBundle.evaluate(runtime)` | **Removed** | `JsModuleBundle.eval(runtime)` (returns value / Promise `Future` directly, throws `JsError`) |
| `JsInvokable.free()` | **Kept** | Prefer `JsInvokable.dispose()` (identical semantics; `free()` remains inherited from `JsRef`) |
| `JsTypedArrayTransfer.allocate({byteLength, type})` | **Removed** | `JsTypedArrayTransfer.of(JsTypedArrayKind kind, int elementCount)` (`diagnostics.dart`) |
| `JsTypedArrayTransfer.type` (`int`) | **Removed** | `JsTypedArrayTransfer.kind` (`JsTypedArrayKind`) |
| `JsTypedArrayTransfer(ptr, byteLength, int type)` | **Changed** | `JsTypedArrayTransfer(ptr, byteLength, JsTypedArrayKind kind)` |

---

## 5. Before / After Code Recipes

### Basic evaluation & error handling

```dart
// Before (1.6.x)
import 'package:flutter_qjs_next/flutter_qjs.dart';

final js = getJavascriptRuntime(timeout: 3000);
final r = js.evaluate('JSON.parse(input)');
if (r.isError) {
  print('Error: ${r.stringResult}');
} else {
  print(r.rawResult);
}
js.dispose();
```

```dart
// After (2.0.0)
import 'package:flutter_qjs_next/flutter_qjs_next.dart';

final js = createJsRuntime(callTimeout: const Duration(seconds: 3));
try {
  final value = js.eval('JSON.parse(input)');
  print(value);
} on JsError catch (e) {
  print('Error (${e.code}): ${e.message}');
} finally {
  js.dispose();
}
```

### Promises & async bridge

```dart
// Before (1.6.x)
final pending = await js.evaluateAsync('fetchSomething()');
js.executePendingJob();
final done = await js.handlePromise(pending, timeout: const Duration(seconds: 5));
if (done.isError) throw StateError(done.stringResult);
final data = done.rawResult;
```

```dart
// After (2.0.0)
final data = await js.awaitPromise(
  js.eval('fetchSomething()'),
  timeout: const Duration(seconds: 5),
);
```

### ES modules & module bundles

```dart
// Before (1.6.x)
final started = js.evaluate(
  "import { v } from './lib.js'; globalThis.out = v;",
  name: 'entry.js',
  evalFlags: JSEvalFlag.MODULE,
);
await js.handlePromise(started);
await js.handlePromise(bundle.evaluate(js));
```

```dart
// After (2.0.0)
await js.awaitPromise(
  js.eval(
    "import { v } from './lib.js'; globalThis.out = v;",
    sourceUrl: 'entry.js',
    evalMode: JsEvalMode.module,
  ),
);
await js.awaitPromise(bundle.eval(js));
```

### Multi-tenant pool & channel inspection

```dart
// Before (1.6.x)
final pool = JsEnginePool(
  maxSize: 4,
  config: const JsEnginePoolConfig(
    timeout: 2000,
    resetOnRelease: true,
  ),
);
final hasCh = JavascriptRuntime.channelFunctionsRegistered[js.getEngineInstanceId()]
    ?.containsKey('log') ?? false;
```

```dart
// After (2.0.0)
final pool = JsRuntimePool(
  maxSize: 4,
  config: const JsRuntimePoolConfig(
    callTimeout: Duration(seconds: 2),
    resetMode: JsResetMode.soft, // or JsResetMode.hard
  ),
);
final hasCh = js.hasChannel('log');
```

### Worker isolate (`JsIsolateRuntime`)

```dart
// Before (1.6.x)
final qjs = IsolateQjs(timeout: 2000, bundle: bundle);
qjs.setHostFunctions({'add': (int a, int b) => a + b});
await qjs.evaluateBundleEntry();
final res = await qjs.evaluate('add(1, 2)');
final live = qjs.readResourceUsage();
final mem = await qjs.memoryUsage();
await qjs.terminate();
```

```dart
// After (2.0.0)
final qjs = JsIsolateRuntime(
  callTimeout: const Duration(seconds: 2),
  bundle: bundle,
  hostFunctions: {'add': (int a, int b) => a + b},
  webApis: JsWebApis.standard(
    fetch: JsFetchOptions(allowUrl: (uri) => uri.host == 'api.example.com'),
  ),
);
await qjs.evalBundleEntry();
final res = await qjs.eval('add(1, 2)');
final live = qjs.getResourceUsage();
final mem = await qjs.getMemoryUsage();
await qjs.dispose(); // terminal (alias of terminate()); use close() to allow reopen
```

### Diagnostics & TypedArray transfer

```dart
// Before (1.6.x)
import 'package:flutter_qjs_next/quickjs/ffi.dart';

final xfer = JsTypedArrayTransfer.allocate(
  byteLength: 4096,
  type: JSTypedArrayType.UINT8,
);
final stats = readBridgeStats();
print(stats['allocCalls']);
```

```dart
// After (2.0.0)
import 'package:flutter_qjs_next/diagnostics.dart';

final xfer = JsTypedArrayTransfer.of(JsTypedArrayKind.uint8, 4096);
final stats = readBridgeStatsReport();
print(stats.allocCalls);
```

---

## 6. Post-Migration Verification Checklist

1. `flutter analyze` reports **0 issues** across your project.
2. No imports of `flutter_qjs.dart`, `quickjs/ffi.dart`, or other removed 1.x barrels remain.
3. Every `eval()`, `evalBytecode()`, `evalJson()`, and `awaitPromise()` call handles `JsError` via `try / on JsError` where appropriate.
4. All owned `JsInvokable` handles call `dispose()`, and all owned runtimes/pools call `dispose()`.
5. Run your test suite with `flutter test`.
