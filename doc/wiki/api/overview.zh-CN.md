# API 概览

[English](overview.md) · **简体中文**

## 包入口

`flutter_qjs_next` 2.0.0 恰好暴露两个互不相交的公开 Dart 入口（零符号重叠）：

| 入口 | 受众 | 内容 |
|---|---|---|
| `package:flutter_qjs_next/flutter_qjs_next.dart` | **主要（推荐）** | 完整、无 FFI 的公开运行时 API（28 个符号，包括 `JsRef`） |
| `package:flutter_qjs_next/diagnostics.dart` | 诊断 / 遥测 / 性能工具 | 原生堆统计、桥接计数器、零拷贝 TypedArray 传输、`QuickJsRuntimeDiagnostics`（12 个符号） |

```dart
import 'package:flutter_qjs_next/flutter_qjs_next.dart';
// Optional low-level diagnostics / telemetry:
// import 'package:flutter_qjs_next/diagnostics.dart';
```

> 从 `1.x` 升级？所有旧版 barrel（`flutter_qjs.dart`、`javascript_runtime.dart`、`quickjs/quickjs_runtime2.dart`、`quickjs/ffi.dart` 等）已在 `2.0.0` 中移除。见[迁移指南：1.x 到 2.0.0](../guides/migration-1-x-to-2-0.zh-CN.md)。

## 主入口（`flutter_qjs_next.dart` — 28 个符号）

| 符号 | 作用 |
|---|---|
| `createJsRuntime(...)` | 创建一个已配置的 `QuickJsRuntime` |
| `JsRuntime` | 由 `QuickJsRuntime` 实现的运行时接口（`abstract interface class`）（`eval`、`evalJson`、`evalJsonBatch`、`evalBytecode`、`awaitPromise`、`onMessage`、`hasChannel`、`registeredChannels`、`removeChannel`、GC、指标） |
| `QuickJsRuntime` | 具体的 isolate 内 QuickJS 引擎（`moduleHandler`、`hostPromiseRejectionHandler`、`autoExecutePendingJobs`、`hasPendingJobs`、`dispatch`、`stopDispatch`、`close`、`takeInterruptReason`、`interruptHandle`） |
| `JsIsolateRuntime` | 运行在 worker isolate 上的 QuickJS（异步 `eval`、`evalJson`、`evalJsonBatch`、`evalBundleEntry`、`runGC`、`webApis:`、`bundle:`、`moduleSources:`、`hostFunctions:`、`wallDeadline`、`executionBudget`、`interrupt()`、`close()`、`terminate()` / `dispose()`、实时 `getResourceUsage()`、带外 `getMemoryUsage()`） |
| `JsEvalMode` | 求值模式枚举（`global`、`module`） |
| `JsInvokable` | 可调用 JS 函数的句柄（`invoke(...)`、带引用计数的 `dispose()` / `free()`） |
| `JsRef` | 原生支撑 JS 句柄的引用计数基类（`dup`、`free`、`dupRecursive`、`freeRecursive`） |
| `JsError` / `JsErrorCode` | 不可变 JS 异常（`implements Exception`；`final` 字段 `message`、`stack`、`code`、`category`、`interruptReason`；`JsError.structured`、`copyWith(..., clearCode:, clearCategory:, clearInterruptReason:)`）以及稳定的错误码常量 |
| `JsInterruptHandle` / `JsInterruptReason` | 线程安全的取消 / 截止时间 / 执行预算控制块和结构化中断原因（`none`、`timeout`、`cancelled`、`wallDeadline`、`executionBudget`、`memoryLimit`、`stack`） |
| `JsRuntimePool` / `JsRuntimePoolConfig` / `JsResetMode` | 有界多引擎池（`none` / `soft` / `hard`） |
| `JsModuleBundle` | 一次性编译为字节码并在不调用模块加载器的情况下求值的 ES 模块依赖图（[字节码](bytecode.zh-CN.md#module-bundles)） |
| `JsWebApis` / `JsWebModule` / `JsFetchOptions` / `JsFetchRequest` / `JsFetchResponse` / `JsFetchHandler` | 可选的 Web 平台 API 和 `fetch` 网络策略（[Web API](web-apis.zh-CN.md)） |
| `JsMemoryUsage` / `JsResourceUsage` | 完整的 26 字段 QuickJS 堆细分（`getMemoryUsage()`）以及 O(1) 实时内存 + 操作系统线程 CPU 快照（`getResourceUsage()`） |
| `JsLogger` / `JsLogLevel` / `JsLogHandler` | 原生/桥接诊断和 JS `console` 的日志 |
| `kDefaultJsMemoryLimit` / `kDefaultJsStackSize` | 每运行时默认 QuickJS 堆上限（**64 MiB**）和平台默认 C 栈限制（Windows 上 256 KiB，其他平台 1 MiB） |

## 诊断入口（`diagnostics.dart` — 12 个符号）

| 符号 | 作用 |
|---|---|
| `JsTypedArrayTransfer` / `JsTypedArrayKind` | 拥有所有权的原生 TypedArray 传输缓冲区（`JsTypedArrayTransfer.of(kind, elementCount)`） |
| `JsBridgeStats` / `readBridgeStatsReport()` / `resetBridgeStats()` | 强类型的原生桥接分配 / 拷贝计数器（`toMap()` / `toJson()`） |
| `JsNativeHeapUsage` / `readNativeHeapUsage()` / `trimNativeHeap()` | 进程范围的 C 堆统计和操作系统页面释放（[内存与生命周期](../guides/memory-and-lifecycle.zh-CN.md#native-c-heap)） |
| `QuickJsRuntimeDiagnostics` | 对 `QuickJsRuntime` 的扩展：`debugReferenceCount`、`debugEventLoopPort`、`evalRaw` |
| `jsAllocBuffer` / `jsFreeBuffer` / `jsMemcpy` | 底层原生缓冲区原语 |

## QuickJS 特有功能

`createJsRuntime(...)` 直接返回 `QuickJsRuntime`，因此诸如 `hasPendingJobs`、`autoExecutePendingJobs`、`dispatch()`、`stopDispatch()`、`close()` 和 `takeInterruptReason()` 等 isolate 内控制项无需强制转换即可立即使用：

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

## 子页面

1. [运行时](runtime.zh-CN.md)
2. [桥接](bridge.zh-CN.md)
3. [类型与封送](types-and-marshalling.zh-CN.md)
4. [Promise 与事件循环](promises-and-event-loop.zh-CN.md)
5. [字节码](bytecode.zh-CN.md)
6. [引擎池](engine-pool.zh-CN.md)
7. [日志](logging.zh-CN.md)
8. [Web API](web-apis.zh-CN.md)
