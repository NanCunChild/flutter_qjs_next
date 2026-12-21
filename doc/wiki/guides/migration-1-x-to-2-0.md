# Migration Guide: 1.x to 2.0.0

**English** · [简体中文](migration-1-x-to-2-0.zh-CN.md)

`flutter_qjs_next` **2.0.0** completes the public API convergence started in `1.7.0`. All `@Deprecated` 1.x compatibility barrels, legacy aliases, `flutter_js` shims, and `dart:ffi` leaks on the primary entrypoint have been removed.

The package now exposes exactly **two** disjoint public Dart entrypoints with zero symbol overlap:

- **`package:flutter_qjs_next/flutter_qjs_next.dart`** — primary runtime API (28 symbols including `JsRef`, zero `dart:ffi` types or exports)
- **`package:flutter_qjs_next/diagnostics.dart`** — telemetry, native heap tools, bridge counters, zero-copy TypedArray transfers, and test probes (12 symbols)

---

## Upgrade Paths

### Recommended: Two-step upgrade (`1.6.x` → `1.7.0` → `2.0.0`)

1. Upgrade to `flutter_qjs_next: ^1.7.0` first (source-compatible with `1.6.x`, except see the behavioral notes in Section 5).
2. Run `dart fix --apply` to rewrite identical-signature type and method renames automatically.
3. Resolve remaining `deprecated_member_use` infos reported by `flutter analyze` using the tables below until `flutter analyze` reports **0 issues**.
4. Check Section 4a if your codebase subclasses `JsRuntime` / `QuickJsRuntime` and overrides internal bootstrap hooks (those hooks were not annotated `@Deprecated` on `1.7.0` and were privatized in `2.0.0`).
5. Bump the constraint to `flutter_qjs_next: ^2.0.0`.

### Direct upgrade (`1.6.x` / `1.7.0` → `2.0.0`)

1. Replace all legacy `import` statements with `package:flutter_qjs_next/flutter_qjs_next.dart` (plus `package:flutter_qjs_next/diagnostics.dart` if needed).
2. Run `dart fix --apply` (using the shipped `lib/fix_data.yaml`, Dart automatically rewrites renamed types, `JsRef`/`JSRef` moved out of `diagnostics.dart`, and identical-signature renamed members directly on `2.0.0` — note that `const` constructor calls to removed `1.6.x` class names such as `const JsEnginePoolConfig(...)` report `creation_with_non_type` on a direct upgrade and must be renamed manually; two-step `1.6.x → 1.7.0 → 2.0.0` upgrades rewrite them automatically).
3. Apply the manual semantic migrations below (`eval*`, `callTimeout`, `awaitPromise`, `JsError` immutability, `JsTypedArrayTransfer.of`, `stopDispatch`, etc.) until `flutter analyze` reports **0 issues**.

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
| `package:flutter_qjs_next/quickjs/ffi.dart` | `package:flutter_qjs_next/diagnostics.dart` (or `flutter_qjs_next.dart` for `JsRef`, `JsInterruptHandle`, `JsInterruptReason`, `JsMemoryUsage`, `JsResourceUsage`) |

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
| `JSRef` | `JsRef` | `flutter_qjs_next.dart` | Auto (`dart fix` via `replacedBy` — also migrates `JsRef`/`JSRef` from `diagnostics.dart`-only files and adds the main import automatically) |
| `JsEnginePool` | `JsRuntimePool` | `flutter_qjs_next.dart` | Auto (`dart fix`) |
| `JsEnginePoolConfig` | `JsRuntimePoolConfig` | `flutter_qjs_next.dart` | Auto (`dart fix`) — on direct `1.6.x → 2.0.0` upgrade, `const JsEnginePoolConfig(...)` reports `creation_with_non_type` and must be renamed by hand (two-step via `1.7.0` fixes it automatically) |
| `EngineResetMode` | `JsResetMode` | `flutter_qjs_next.dart` | Auto (`dart fix`) |
| `FlutterQjsLogger` | `JsLogger` | `flutter_qjs_next.dart` | Auto (`dart fix`) |
| `FlutterQjsLogLevel` | `JsLogLevel` | `flutter_qjs_next.dart` | Auto (`dart fix`) |
| `FlutterQjsLogHandler` | `JsLogHandler` | `flutter_qjs_next.dart` | Auto (`dart fix`) |
| `NativeHeapUsage` | `JsNativeHeapUsage` | `diagnostics.dart` | Auto (`dart fix`; rename `const NativeHeapUsage(...)` by hand on direct `1.6.x → 2.0.0` upgrade) |
| `getJavascriptRuntime(...)` | `createJsRuntime(...)` | `flutter_qjs_next.dart` | Manual — now returns `QuickJsRuntime` directly; dropped no-op `forceJavascriptCoreOnAndroid`, `xhr`, `extraArgs`; `timeout` → `callTimeout` |
| `JSEvalFlag` (`GLOBAL`, `MODULE`) | `JsEvalMode` (`global`, `module`) | `flutter_qjs_next.dart` | Manual — type-safe enum; use `QuickJsRuntimeDiagnostics.evalRaw` in `diagnostics.dart` if raw QuickJS bitmasks are required |
| `JSTypedArrayType` (`UINT8`, …) | `JsTypedArrayKind` (`uint8`, …) | `diagnostics.dart` | Manual — type-safe enum with `bytesPerElement` |

---

## 3. Removed Top-Level Symbols

| Removed in 2.0.0 | Reason & Replacement |
|---|---|
| `JsEvalResult` | Replaced by direct return values + throwing `JsError` on `eval()`, `evalBytecode()`, `evalJson()`, and `JsModuleBundle.eval()`. Eliminates `JsEvalResult` wrapper allocation and eager `.toString()` serialization on every call (avoiding extra `jsToCString` FFI calls on `_JSObject` handles and Dart stringification of large results). See `benchmark_results/2.0.0/`. |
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
| `evaluateJson(code, {sourceUrl})` | **Renamed** (`dart fix`) | `evalJson(code, {sourceUrl})` (also drains pending jobs even when the result is `undefined`) |
| `evaluateJsonBatch(exprs, {sourceUrl})` | **Renamed** (`dart fix`) | `evalJsonBatch(exprs, {sourceUrl})` (safely handles expressions ending with `//` line comments) |
| `handlePromise(res, {timeout})` | **Removed** | `awaitPromise(value, {timeout})` (built into `JsRuntime`) |
| `reinitialize()` | **Renamed** (`dart fix`) | `hardReset()` |
| `getEngineInstanceId()` | **Removed** | `engineInstanceId` property getter |
| `setupBridge(name, fn)` | **Removed** | `onMessage(name, fn)` — returns `bool` (`false` if already registered); unregister a single channel with `removeChannel(name)` |
| `JsRuntime.channelFunctionsRegistered` | **Privatized** | Instance-scoped `hasChannel(name)`, `removeChannel(name)`, and read-only `Set<String> get registeredChannels` |
| `sendMessage({channelName, args, uuid})` | **Removed** | Unsafe string-eval helper; use `onMessage` bridges or `JsInvokable.invoke` |
| `callFunction(Pointer, Pointer)` | **Removed** | Use `JsInvokable.invoke(...)` (removes `dart:ffi` from `JsRuntime`) |
| `convertValue<T>(res)` / `jsonStringify(res)` | **Removed** | Cast `eval(...)` directly or use `jsonEncode(eval(...))` |
| `setInspectable(bool)` | **Removed** | No-op legacy method |
| `localContext` / `dartContext` | **Removed** | Store app state in your own Dart objects |
| `JsRuntime.debugEnabled` | **Removed** | `JsLogger.level = JsLogLevel.debug` (note broader scope in Section 5) |
| `QuickJsRuntime(timeout: ms)` / `.timeout` | **Removed** | `QuickJsRuntime(callTimeout: Duration(...))` / `.callTimeout` |
| `QuickJsRuntime.stackSize` / `.memoryLimit` | **Hardened** | Now `final int` (normalized non-null values) |
| `QuickJsRuntime.port` | **Privatized** | Use `QuickJsRuntime.stopDispatch()` to stop an active `dispatch()` loop without disposing (`close()` and `hardReset()` also stop it cleanly); `debugEventLoopPort` on `QuickJsRuntimeDiagnostics` (`diagnostics.dart`, `@visibleForTesting`) lazily creates a port on read, returns a fresh port after `stopDispatch()` / `close()` / `hardReset()`, and throws `StateError` after `dispose()` |
| `QuickJsRuntime.debugReferenceCount` | **Moved** | Extension getter on `QuickJsRuntimeDiagnostics` in `diagnostics.dart` |
| `init()`, `createWebNatives()`, `initChannelFunctions()`, `releaseHostCaches()`, `disposeChannelFunctions()` | **Privatized** | See Section 4a below (`JsRuntime` is now `abstract interface class JsRuntime`) |

#### 4a. Un-deprecated 1.x Subclassing Hooks Privatized in 2.0.0

> [!IMPORTANT]
> The following five protected/internal lifecycle methods on `JavascriptRuntime` / `QuickJsRuntime2` were **not** marked `@Deprecated` in `1.7.0`, so custom subclasses overriding them compiled cleanly on `1.7.0` and will fail to compile on `2.0.0`:
> - `init()`
> - `createWebNatives()`
> - `initChannelFunctions()`
> - `releaseHostCaches()`
> - `disposeChannelFunctions()`

In `2.0.0`, `JsRuntime` is the public engine contract implemented by `QuickJsRuntime` — it is not a third-party runtime-wiring base class. Web API installation and `sendMessage` channel setup live privately inside `QuickJsRuntime`.

- **To extend runtime behavior in app code:** prefer composition wrapping a `QuickJsRuntime`, register Dart bridges via `onMessage(...)`, and configure platform globals via `JsWebApis`.
- **To write unit-test fakes or spies:** use `implements JsRuntime` (or extend `QuickJsRuntime` only to override public `JsRuntime` methods such as `executePendingJob`).

### `JsIsolateRuntime` (formerly `IsolateQjs`)

| 1.x Member | 2.0.0 Status | Replacement / Notes |
|---|---|---|
| `evaluate(code, {name, evalFlags, moduleSources})` | **Removed** | `eval(code, {sourceUrl, evalMode = JsEvalMode.global, moduleSources})` |
| `evaluateBundleEntry({moduleSources})` | **Renamed** (`dart fix`) | `evalBundleEntry({moduleSources})` |
| `readResourceUsage()` | **Renamed** (`dart fix`) | `getResourceUsage()` (synchronous, O(1), non-blocking) |
| `memoryUsage()` | **Renamed** (`dart fix`) | `getMemoryUsage()` (async, out-of-band) |
| `timeout:` / `.timeout` | **Removed** | `callTimeout: Duration(...)` / `.callTimeout` |
| `stackSize` / `memoryLimit` | **Hardened** | Now normalized non-null `final int` (matching `QuickJsRuntime`; constructor params still accept `int?`) |
| `close()` | **Changed** | Now returns non-nullable `Future<void>` (was `Future<dynamic>?`); idempotent and no-op when not running or after termination |
| *(new)* `evalJson(code, {sourceUrl})` | **Added** | Evaluates in worker, transfers a single JSON string across isolates, and decodes once on the caller's isolate (sync JSON only — does not accept `moduleSources`/`evalMode` and does not await Promises) |
| *(new)* `evalJsonBatch(expressions, {sourceUrl})` | **Added** | Evaluates multiple JSON-serializable expressions in one cross-isolate JSON round-trip |
| *(new)* `runGC()` | **Added** | Triggers a QuickJS GC pass inside the worker isolate (no-op if not started / closing / terminated) |
| *(new)* `webApis:` constructor parameter | **Added** | Supports all `JsWebApis` presets/modules and `fetch` with host-bridged `allowUrl` (custom `JsFetchOptions.handler` throws `ArgumentError`) |
| *(new)* `hostFunctions:` constructor parameter | **Added** | Preserved and rebound automatically across `close()` + reopen (unlike per-session `setHostFunctions(...)`) |
| *(new)* `dispose({grace})` | **Added** | Terminal alias of `terminate({grace})` — cannot be reopened (unlike `close()`, which allows a subsequent `eval()` to recreate the worker) |

#### `JsRuntime` / `QuickJsRuntime` vs `JsIsolateRuntime` Capability Matrix

| Capability | `QuickJsRuntime` (`JsRuntime`) | `JsIsolateRuntime` |
|---|---|---|
| Execution thread | Calling isolate (synchronous) | Dedicated background Dart `Isolate` (async) |
| `eval` / `evalJson` / `evalJsonBatch` | Synchronous (`evalJson` is sync JSON-only) | `Future` (`eval` accepts `moduleSources`/`evalMode` and awaits Promises; `evalJson*` transfers one JSON string and does not await Promises or accept `moduleSources`) |
| `evalBytecode` / `compile` / `registerModuleBytecode` | Supported | Use `bundle: JsModuleBundle` + `evalBundleEntry()` |
| Promises | `awaitPromise(val, {timeout})` or `dispatch()` / `stopDispatch()` | Awaited automatically by `eval` / `evalBundleEntry` |
| Host bridge | `onMessage(channel, fn)` (`sendMessage` in JS) | `hostFunctions:` / `setHostFunctions(...)` (inject-once) |
| Web APIs (`webApis:`) | Full support including custom `JsFetchOptions.handler` | Full support including host-bridged `allowUrl`; custom `handler` throws `ArgumentError` |
| Limits & cancellation | `callTimeout`, `memoryLimit`, `stackSize`, shared `JsInterruptHandle` | Plus `wallDeadline`, `executionBudget`, `interrupt([reason])` |
| Metrics & GC | `runGC()`, `getMemoryUsage()`, `getResourceUsage()` | `await runGC()`, `await getMemoryUsage()`, sync `getResourceUsage()` |
| Reset / teardown | `softReset()`, `hardReset()`, `close()` (reopenable), `dispose()` (terminal) | `close()` (reopenable), `terminate()` / `dispose()` (terminal) |

### `JsError` (formerly `JSError`) & `JsErrorCode`

| Change | 1.x | 2.0.0 |
|---|---|---|
| Type hierarchy | Did not implement `Exception` (until 1.7.0) | `implements Exception` — caught by both `on JsError` and `on Exception` |
| Mutability | Mutable fields (`err.message = ...`, etc.) | All 5 fields (`message`, `stack`, `code`, `category`, `interruptReason`) are **`final`**; setters removed |
| Construction & cloning | Positional constructor only | Positional `JsError(...)`, named `JsError.structured(message: ..., ...)`, and immutable `copyWith(..., clearCode:, clearCategory:, clearInterruptReason:)` |
| Machine-readable codes | Raw strings | `JsErrorCode` constants (`cancelled`, `moduleNotFound`, `isolateExited`, `isolateSpawnFailed`, `isolateInitFailed`, `isolateError`) |

### `JsRuntimePool` & `JsRuntimePoolConfig` (formerly `JsEnginePool*`)

| 1.x Member | 2.0.0 Status | Replacement |
|---|---|---|
| `JsRuntimePool.withEngine(...)` | **Renamed** (`dart fix`) | `JsRuntimePool.withRuntime(...)` |
| `JsRuntimePool.idleEngines` | **Renamed** (`dart fix`) | `JsRuntimePool.idleRuntimes` |
| `timeout:` / `.timeout` | **Removed** | `callTimeout: Duration(...)` / `.callTimeout` |
| `resetOnRelease:` / `.resetOnRelease` | **Removed** | `resetMode: JsResetMode.hard` (prefer `JsResetMode.soft` for multi-tenant isolation) |

### `JsInterruptHandle`

| 1.x Member | 2.0.0 Status | Replacement / Notes |
|---|---|---|
| `readResourceUsage()` | **Renamed** (`dart fix`) | `getResourceUsage()` |
| `setDeadlineIn(delay)` / `resetBudget(budget)` | **Behavioral fix** | Positive sub-millisecond durations now round up to `1 ms` (matching `callTimeout`), instead of truncating to `0` (disabled) |
| `address`, `fromAddress(int)`, `attachToRuntime(Pointer)`, `detachFromRuntime(Pointer)` | **Privatized** | Internal FFI helpers only; pass `JsInterruptHandle` directly to `QuickJsRuntime(interruptHandle: ...)` or `createJsRuntime(interruptHandle: ...)` |

### `JsModuleBundle`, `JsRef`, `JsInvokable`, & `JsTypedArrayTransfer`

| 1.x Member | 2.0.0 Status | Replacement / Notes |
|---|---|---|
| `JsModuleBundle.evaluate(runtime)` | **Removed** | `JsModuleBundle.eval(runtime)` (returns value / Promise `Future` directly, throws `JsError`) |
| `JsRef.runtimeRefId` / `JsRef.destroy()` | **Hardened** | `runtimeRefId` privatized; `destroy()` marked `@protected` (call `dispose()` or `free()` instead) |
| `JsInvokable.free()` | **Kept** | Prefer `JsInvokable.dispose()` (ref-counted alias of `JsRef.free()`, paired with `dup()`) |
| `JsTypedArrayTransfer.allocate({byteLength, type})` | **Removed** | `JsTypedArrayTransfer.of(JsTypedArrayKind kind, int elementCount)` (`diagnostics.dart`) — **element count, not bytes!** |
| `JsTypedArrayTransfer.type` (`int`) | **Removed** | `JsTypedArrayTransfer.kind` (`JsTypedArrayKind`) |
| `JsTypedArrayTransfer.transferred` | **Renamed** (`dart fix`) | `JsTypedArrayTransfer.isTransferred` |
| `JsTypedArrayTransfer(ptr, byteLength, int type)` | **Changed** | `JsTypedArrayTransfer(ptr, byteLength, JsTypedArrayKind kind)` |

> [!WARNING]
> **Unit change on `JsTypedArrayTransfer.allocate` → `JsTypedArrayTransfer.of`:**
> In `1.x`, `JsTypedArrayTransfer.allocate(byteLength: N, type: ...)` took a **byte length**.
> In `2.0.0`, `JsTypedArrayTransfer.of(kind, elementCount)` takes an **element count** and allocates `elementCount * kind.bytesPerElement` bytes.
>
> For single-byte types (`uint8`, `int8`, `uint8Clamped`) the numbers happen to match, **but for multi-byte types (`int16`, `uint16`, `float16`, `int32`, `uint32`, `float32`, `float64`, `bigInt64`, `bigUint64`), passing raw `byteLength` silently allocates `2×` to `8×` too much memory!** Divide by `kind.bytesPerElement` (for example, `4096` bytes of `Float64Array` is `512` elements: `JsTypedArrayTransfer.of(JsTypedArrayKind.float64, 512)`).

---

## 5. Behavioral & Semantic Changes (`1.6.x` → `2.0.0`)

Beyond compile-time renames, check these runtime behavioral differences when upgrading from `1.6.x`:

1. **`JsError` now `implements Exception`** *(introduced in 1.7.0)*:
   - In `1.6.x`, `JSError` did not implement `Exception`, so `catch (e)` caught it while `on Exception catch (e)` let it bypass.
   - In `2.0.0`, `on Exception catch (e)` **will catch `JsError`**. If you have a broad `on Exception` handler above JS calls and want `JsError` handled separately, place `on JsError` before `on Exception`.
2. **`JsRuntime.debugEnabled` → `JsLogger.level = JsLogLevel.debug`**:
   - The old `JavascriptRuntime.debugEnabled` boolean only toggled verbose `handlePromise` prints. Setting `JsLogger.level = JsLogLevel.debug` enables package-wide debug logging (including JS `console.debug` and native diagnostics). Keep `JsLogLevel.warning` or `JsLogLevel.error` in hot production paths.
3. **`JsEvalResult.stringResult` removal**:
   - `eval(...)` returns the converted Dart value directly instead of `JsEvalResult(rawResult, stringResult)`. If your code previously relied on `.stringResult`, call `value.toString()` (or `jsonEncode(value)` / `evalJson(...)`) explicitly.
4. **`JsInvokable.dispose()` is reference-counted**:
   - `JsInvokable.dispose()` delegates to `JsRef.free()`, decrementing the reference count by one and releasing the native handle when the count drops below zero. If you called `dup()` to retain an extra reference, pair each `dup()` with a matching `dispose()` / `free()`.
5. **`QuickJsRuntime.port.close()` → `QuickJsRuntime.stopDispatch()`**:
   - Stopping a running `dispatch()` loop without disposing the runtime now uses `js.stopDispatch()` instead of accessing the private port. The internal event-loop `ReceivePort` is created lazily when `dispatch()` is called and closed automatically by `stopDispatch()`, `close()`, and `dispose()`.
6. **`JsRef` promoted to `flutter_qjs_next.dart`**:
   - You no longer need to import `package:flutter_qjs_next/diagnostics.dart` just to call `JsRef.freeRecursive(...)`, `JsRef.dupRecursive(...)`, or check `value is JsRef`.
7. **`awaitPromise(value, timeout: ...)` does not cancel JS execution**:
   - When `timeout` elapses, `awaitPromise` cancels its 4 ms job-pump `Timer` immediately and completes the Dart `Future` with `TimeoutException`, but the underlying JS Promise or host timer is not automatically aborted. Pair with `JsInterruptHandle.cancel()` or `JsIsolateRuntime.interrupt()` to cancel JS work.
8. **Sub-millisecond deadline / budget rounding**:
   - Positive durations shorter than `1 ms` passed to `callTimeout`, `JsInterruptHandle.setDeadlineIn`, `JsInterruptHandle.resetBudget`, `JsIsolateRuntime.wallDeadline`, or `JsIsolateRuntime.executionBudget` now round **up to `1 ms`** consistently, rather than truncating to `0` (which previously disabled the limit silently).
9. **`hardReset()` stops an active `dispatch()` loop**:
   - `hardReset()` delegates to `close()`, which now calls `stopDispatch()` to prevent leaking a `ReceivePort`. `softReset()` keeps the same `JSRuntime` and event-loop port intact. If you run `dispatch()` on a pooled runtime configured with `JsResetMode.hard`, restart `dispatch()` after `release()` or switch to `JsResetMode.soft`. Calling `dispatch()` concurrently while a loop is already active throws `StateError` without disrupting the running loop.
10. **Dart 3 class modifiers & `evalJson` Promise semantics**:
    - `JsRuntime` is now `abstract interface class JsRuntime` (use `implements JsRuntime` for test fakes), and immutable data/config/handle classes (`JsError`, `JsInterruptHandle`, `JsMemoryUsage`, `JsResourceUsage`, `JsNativeHeapUsage`, `JsBridgeStats`, `JsRuntimePoolConfig`, `JsModuleBundle`, `JsWebApis`, `JsWebModule`, `JsFetchOptions`, `JsFetchRequest`, `JsFetchResponse`, `JsTypedArrayTransfer`) are `final class`.
    - `evalJson()` uses native `JSON.stringify` without awaiting Promises, so a JS `Promise` serializes to an empty `Map` (`{}`), not `null`. Use `eval()` (plus `awaitPromise()` on `QuickJsRuntime`) whenever evaluating async code. Note also that `autoExecutePendingJobs` drains microtasks after `eval*`, not after `JsInvokable.invoke()`.

---

## 6. Before / After Code Recipes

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

### Promises, `dispatch()` & `stopDispatch()`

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

// Or when running a long-lived dispatch() loop on QuickJsRuntime:
final loop = js.dispatch();
// ... later, stop the loop without disposing the runtime:
js.stopDispatch();
await loop;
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
final json = await qjs.evalJson('({ total: 42 })');
await qjs.runGC();
final live = qjs.getResourceUsage();
final mem = await qjs.getMemoryUsage();
await qjs.dispose(); // terminal (alias of terminate()); use close() to allow reopen
```

### Diagnostics & TypedArray transfer (multi-byte element-count example)

```dart
// Before (1.6.x) — 512 Float64 elements = 4096 bytes
import 'package:flutter_qjs_next/quickjs/ffi.dart';

final xfer = JsTypedArrayTransfer.allocate(
  byteLength: 4096,
  type: JSTypedArrayType.FLOAT64,
);
final stats = readBridgeStats();
print(stats['allocCalls']);
```

```dart
// After (2.0.0) — pass elementCount (512), NOT byteLength (4096)!
import 'package:flutter_qjs_next/diagnostics.dart';

final xfer = JsTypedArrayTransfer.of(JsTypedArrayKind.float64, 512);
assert(xfer.byteLength == 4096);
final stats = readBridgeStatsReport();
print(stats.allocCalls);
```

---

## 7. Post-Migration Verification Checklist

1. If upgrading directly from `1.6.x` to `2.0.0`, grep for any residual `const JsEnginePoolConfig(` or `const NativeHeapUsage(` calls (`dart fix` cannot rewrite `const` invocations of removed classes).
2. `flutter analyze` reports **0 issues** across your project.
3. No imports of `flutter_qjs.dart`, `quickjs/ffi.dart`, or other removed 1.x barrels remain.
4. Every `eval()`, `evalBytecode()`, `evalJson()`, and `awaitPromise()` call handles `JsError` via `try / on JsError` (and places `on JsError` before `on Exception` where distinct handling is needed).
5. Every migrated `JsTypedArrayTransfer.of(kind, elementCount)` call passes an **element count**, not a byte length.
6. All owned `JsInvokable` handles call `dispose()`, and all owned runtimes/pools call `dispose()`.
7. Run your test suite with `flutter test`.
