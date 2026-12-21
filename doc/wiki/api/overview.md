# API Overview

**English** · [简体中文](overview.zh-CN.md)

## Package Entrypoints

`flutter_qjs_next` 2.0.0 exposes exactly two disjoint public Dart entrypoints (zero symbol overlap):

| Entrypoint | Audience | Contents |
|---|---|---|
| `package:flutter_qjs_next/flutter_qjs_next.dart` | **Primary (recommended)** | Complete, FFI-free public runtime API (28 symbols, including `JsRef`) |
| `package:flutter_qjs_next/diagnostics.dart` | Diagnostics / telemetry / perf tooling | Native heap stats, bridge counters, zero-copy TypedArray transfers, `QuickJsRuntimeDiagnostics` (12 symbols) |

```dart
import 'package:flutter_qjs_next/flutter_qjs_next.dart';
// Optional low-level diagnostics / telemetry:
// import 'package:flutter_qjs_next/diagnostics.dart';
```

> Upgrading from `1.x`? All legacy barrels (`flutter_qjs.dart`, `javascript_runtime.dart`, `quickjs/quickjs_runtime2.dart`, `quickjs/ffi.dart`, etc.) were removed in `2.0.0`. See [Migration Guide: 1.x to 2.0.0](../guides/migration-1-x-to-2-0.md).

## Main Entrypoint (`flutter_qjs_next.dart` — 28 symbols)

| Symbol | Role |
|---|---|
| `createJsRuntime(...)` | Create a configured `QuickJsRuntime` |
| `JsRuntime` | Runtime interface (`abstract interface class`) implemented by `QuickJsRuntime` (`eval`, `evalJson`, `evalJsonBatch`, `evalBytecode`, `awaitPromise`, `onMessage`, `hasChannel`, `registeredChannels`, `removeChannel`, GC, metrics) |
| `QuickJsRuntime` | Concrete in-isolate QuickJS engine (`moduleHandler`, `hostPromiseRejectionHandler`, `autoExecutePendingJobs`, `hasPendingJobs`, `dispatch`, `stopDispatch`, `close`, `takeInterruptReason`, `interruptHandle`) |
| `JsIsolateRuntime` | QuickJS on a worker isolate (async `eval`, `evalJson`, `evalJsonBatch`, `evalBundleEntry`, `runGC`, `webApis:`, `bundle:`, `moduleSources:`, `hostFunctions:`, `wallDeadline`, `executionBudget`, `interrupt()`, `close()`, `terminate()` / `dispose()`, live `getResourceUsage()`, out-of-band `getMemoryUsage()`) |
| `JsEvalMode` | Evaluation mode enum (`global`, `module`) |
| `JsInvokable` | Callable handle to a JS function (`invoke(...)`, ref-counted `dispose()` / `free()`) |
| `JsRef` | Reference-counted base class for native-backed JS handles (`dup`, `free`, `dupRecursive`, `freeRecursive`) |
| `JsError` / `JsErrorCode` | Immutable JS exception (`implements Exception`; `final` `message`, `stack`, `code`, `category`, `interruptReason`; `JsError.structured`, `copyWith(..., clearCode:, clearCategory:, clearInterruptReason:)`) and stable error-code constants |
| `JsInterruptHandle` / `JsInterruptReason` | Thread-safe cancel / deadline / execution-budget control block and structured interrupt causes (`none`, `timeout`, `cancelled`, `wallDeadline`, `executionBudget`, `memoryLimit`, `stack`) |
| `JsRuntimePool` / `JsRuntimePoolConfig` / `JsResetMode` | Bounded multi-engine pool (`none` / `soft` / `hard`) |
| `JsModuleBundle` | ES module graph compiled once to bytecode and evaluated without a module loader ([Bytecode](bytecode.md#module-bundles)) |
| `JsWebApis` / `JsWebModule` / `JsFetchOptions` / `JsFetchRequest` / `JsFetchResponse` / `JsFetchHandler` | Opt-in Web platform APIs and `fetch` network policy ([Web APIs](web-apis.md)) |
| `JsMemoryUsage` / `JsResourceUsage` | Full 26-field QuickJS heap breakdown (`getMemoryUsage()`) and O(1) live memory + OS thread CPU snapshot (`getResourceUsage()`) |
| `JsLogger` / `JsLogLevel` / `JsLogHandler` | Logging for native/bridge diagnostics and JS `console` |
| `kDefaultJsMemoryLimit` / `kDefaultJsStackSize` | Default per-runtime QuickJS heap cap (**64 MiB**) and platform default C-stack limit (256 KiB on Windows, 1 MiB elsewhere) |

## Diagnostics Entrypoint (`diagnostics.dart` — 12 symbols)

| Symbol | Role |
|---|---|
| `JsTypedArrayTransfer` / `JsTypedArrayKind` | Owned native TypedArray transfer buffer (`JsTypedArrayTransfer.of(kind, elementCount)`) |
| `JsBridgeStats` / `readBridgeStatsReport()` / `resetBridgeStats()` | Strongly typed native bridge allocation / copy counters (`toMap()` / `toJson()`) |
| `JsNativeHeapUsage` / `readNativeHeapUsage()` / `trimNativeHeap()` | Process-wide C heap accounting and OS page release ([Memory & lifecycle](../guides/memory-and-lifecycle.md#native-c-heap)) |
| `QuickJsRuntimeDiagnostics` | Extension on `QuickJsRuntime`: `debugReferenceCount`, `debugEventLoopPort`, `evalRaw` |
| `jsAllocBuffer` / `jsFreeBuffer` / `jsMemcpy` | Low-level native buffer primitives |

## QuickJS-Specific Features

`createJsRuntime(...)` returns `QuickJsRuntime` directly, so in-isolate controls such as `hasPendingJobs`, `autoExecutePendingJobs`, `dispatch()`, `stopDispatch()`, `close()`, and `takeInterruptReason()` are immediately available without casting:

```dart
final qjs = createJsRuntime(
  callTimeout: const Duration(seconds: 3),
  moduleHandler: (name) => 'export const v = 42;',
  hostPromiseRejectionHandler: (reason) => print('unhandled: $reason'),
  autoExecutePendingJobs: false,
);
qjs.hasPendingJobs;
// final loop = qjs.dispatch();
// ...
// qjs.stopDispatch();
// await loop;
```

## Subpages

1. [Runtime](runtime.md)
2. [Bridge](bridge.md)
3. [Types & marshalling](types-and-marshalling.md)
4. [Promises & event loop](promises-and-event-loop.md)
5. [Bytecode](bytecode.md)
6. [Engine pool](engine-pool.md)
7. [Logging](logging.md)
8. [Web APIs](web-apis.md)
