# API overview

## Three-tier package entrypoints

| Entrypoint | Audience | Contents |
|------------|----------|----------|
| `package:flutter_qjs_next/flutter_qjs_next.dart` | **Primary (recommended)** | Complete FFI-free public API (27 symbols) |
| `package:flutter_qjs_next/diagnostics.dart` | Diagnostics / telemetry / perf tooling | Native heap stats, bridge counters, `JsTypedArrayTransfer`, `JsRef`, `QuickJsRuntimeDiagnostics` (14 symbols) |
| `package:flutter_qjs_next/flutter_qjs.dart` *(deprecated)* | 1.6.x / `flutter_js` compatibility | Re-exports both of the above plus deprecated aliases (`getJavascriptRuntime`, `JavascriptRuntime`, `QuickJsRuntime2`, `IsolateQjs`, `JsEvalResult`, …); removed in `2.0.0` |

```dart
import 'package:flutter_qjs_next/flutter_qjs_next.dart';
// Optional low-level diagnostics / telemetry:
// import 'package:flutter_qjs_next/diagnostics.dart';
```

## Main entrypoint (`flutter_qjs_next.dart`)

| Symbol | Role |
|--------|------|
| `createJsRuntime(...)` | Create a configured `JsRuntime` (`QuickJsRuntime`) |
| `JsRuntime` | Abstract runtime interface (`eval`, `evalJson`, `evalBytecode`, `awaitPromise`, channels, GC, metrics) |
| `QuickJsRuntime` | Concrete in-isolate QuickJS engine (supports `moduleHandler`, `hostPromiseRejectionHandler`, `autoExecutePendingJobs`, `hasPendingJobs`, `dispatch`, `interruptHandle`) |
| `JsIsolateRuntime` | QuickJS on a worker isolate (async `eval`, `evalBundleEntry`, `webApis:`, `bundle:`, `moduleSources:`, `wallDeadline`, `executionBudget`, `interrupt()`, `terminate()`, live `getResourceUsage()`, out-of-band `getMemoryUsage()`) |
| `JsEvalMode` | Evaluation mode enum (`global`, `module`, `strict`) |
| `JsInvokable` | Callable handle to a JS function (`invoke(...)`, `dispose()`) |
| `JsError` / `JsErrorCode` | Structured JS exception (`implements Exception`; `message`, `stack`, `code`, `category`, `interruptReason`, `copyWith`) and stable error-code constants |
| `JsInterruptHandle` / `JsInterruptReason` | Thread-safe cancel / deadline / execution-budget control block and structured interrupt causes (`none`, `timeout`, `cancelled`, `wallDeadline`, `executionBudget`) |
| `JsRuntimePool` / `JsRuntimePoolConfig` / `JsResetMode` | Bounded multi-engine pool (`none` / `soft` / `hard`) |
| `JsModuleBundle` | ES module graph compiled once to bytecode and evaluated without a module loader ([Bytecode](bytecode.md#module-bundles)) |
| `JsWebApis` / `JsWebModule` / `JsFetchOptions` / `JsFetchRequest` / `JsFetchResponse` / `JsFetchHandler` | Opt-in Web platform APIs and `fetch` network policy ([Web APIs](web-apis.md)) |
| `JsMemoryUsage` / `JsResourceUsage` | Full 26-field QuickJS heap breakdown (`getMemoryUsage()`) and O(1) live memory + OS thread CPU snapshot (`getResourceUsage()`) |
| `JsLogger` / `JsLogLevel` / `JsLogHandler` | Logging for native/bridge diagnostics and JS `console` |
| `kDefaultJsMemoryLimit` / `kDefaultJsStackSize` | Default per-runtime QuickJS heap cap (**64 MiB**) and platform default C-stack limit (256 KiB on Windows, 1 MiB elsewhere) |

## Diagnostics entrypoint (`diagnostics.dart`)

| Symbol | Role |
|--------|------|
| `JsTypedArrayTransfer` / `JsTypedArrayKind` | Owned native TypedArray transfer buffer (`JsTypedArrayTransfer.of(kind, elementCount)`) |
| `JsBridgeStats` / `readBridgeStatsReport()` / `resetBridgeStats()` | Structured native bridge allocation / copy counters (plus deprecated `readBridgeStats()`) |
| `JsNativeHeapUsage` / `readNativeHeapUsage()` / `trimNativeHeap()` | Process-wide C heap accounting and OS page release ([Memory & lifecycle](../guides/memory-and-lifecycle.md#native-c-heap)) |
| `JsRef` | Low-level native reference handle base type |
| `QuickJsRuntimeDiagnostics` | Extension on `QuickJsRuntime`: `debugReferenceCount`, `debugEventLoopPort`, `evalRaw` |
| `jsAllocBuffer` / `jsFreeBuffer` / `jsMemcpy` | Low-level native buffer primitives |

## QuickJS-only features

Use `QuickJsRuntime` directly (or cast from `JsRuntime`) when you need in-isolate QuickJS specifics:

```dart
final qjs = QuickJsRuntime(
  callTimeout: const Duration(seconds: 3),
  moduleHandler: (name) => 'export const v = 42;',
  hostPromiseRejectionHandler: (reason) => print('unhandled: $reason'),
  autoExecutePendingJobs: false,
);
qjs.hasPendingJobs;
// unawaited(qjs.dispatch());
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
