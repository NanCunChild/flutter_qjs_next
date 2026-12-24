# 运行时 API

[English](runtime.md) · **简体中文**

## `createJsRuntime`

```dart
QuickJsRuntime createJsRuntime({
  String Function(String name)? moduleHandler,
  int? stackSize,                            // default: kDefaultJsStackSize
  Duration? callTimeout,                     // per-call wall-clock interrupt; null/<=0 = off
  JsInterruptHandle? interruptHandle,
  int? memoryLimit = kDefaultJsMemoryLimit,  // 64 MiB; 0 = unlimited
  void Function(dynamic reason)? hostPromiseRejectionHandler,
  bool autoExecutePendingJobs = true,
  JsWebApis webApis = const JsWebApis(),
});
```

直接创建并初始化 `QuickJsRuntime`（它实现了 `JsRuntime`）。

> **关于 `JsRuntime` 子类化的说明：** `JsRuntime` 是由 `QuickJsRuntime` 实现的公共引擎契约，而不是供第三方进行运行时装配的基类。Web API 安装和 `sendMessage` 通道设置在 `QuickJsRuntime` 内部私有实现。在应用代码中，优先使用组合、`onMessage` 和 `JsWebApis`；测试 fake 请使用 `implements JsRuntime`。

## `QuickJsRuntime` 构造函数

```dart
QuickJsRuntime({
  String Function(String name)? moduleHandler,
  int? stackSize,                            // default: kDefaultJsStackSize
  Duration? callTimeout,
  JsInterruptHandle? interruptHandle,
  int? memoryLimit = kDefaultJsMemoryLimit,
  void Function(dynamic reason)? hostPromiseRejectionHandler,
  bool autoExecutePendingJobs = true,
  JsWebApis webApis = const JsWebApis(),
});
```

在构造期间安装 `sendMessage` 通道桥接以及所配置的 [Web API](web-apis.zh-CN.md)。

### 内存限制语义

`memoryLimit` 是**每个运行时的 QuickJS 堆限制**，而不是整个
Flutter 进程的限制：

| 值 | 含义 |
|---|---|
| 正整数 | QuickJS 堆限制（字节） |
| `0` | 无限制的 QuickJS 堆（不建议在不可信代码中使用） |
| `null` 或负数 | 回退到 `kDefaultJsMemoryLimit`（64 MiB） |

该限制不包括 Dart 堆、Flutter 分配、进程 RSS，也不包括所有原生/插件分配。单个大于运行时限制的 `TypedData` 或 `ByteBuffer` 桥接载荷会被拒绝，但这并不是完整的进程内存配额。使用 `getMemoryUsage()` / `getResourceUsage()` 获取 QuickJS 指标，并在多个运行时同时存活时限制池大小。

### `callTimeout` 语义

`callTimeout` 是由 QuickJS 的中断处理器针对每次最外层引擎调用
（`jsEval`、`jsCall`、`jsExecutePendingJob` / `jsExecutePendingJobs` 以及
顶层结果转换）检查的挂钟 `Duration`。正的亚毫秒时长会向上舍入到
`1 ms`；`null` 或 `<= Duration.zero` 会禁用超时。每个 Promise 任务（job，
包括批量 `executePendingJobs()` 内的每个任务）或宿主重入都会获得新的窗口，
因此它是**按每次调用**计算的，而不是跨异步分块累计。QuickJS 解析器/分词器
（包括字符串/模板字面量）、JSON 解析/字符串化、BigInt（`pow` / `toString`）、
解释器、JS 字节码调用入口以及正则表达式路径都会轮询中断。跨 await 的整段运行限制请使用
`JsIsolateRuntime(executionBudget: ...)` 或 `wallDeadline:`。

### `interruptHandle`

`QuickJsRuntime` 和 `createJsRuntime` 接受一个可选的 `JsInterruptHandle`
（通过 `JsInterruptHandle.create()` 创建，归调用方所有；运行时
仅借用它，并在内部初始化完成后附加）。该
句柄支持线程安全的 `cancel()`、`expireDeadline()`、相对
`setDeadlineIn(...)`、`resetBudget(...)`、只读 `reason`，以及 O(1)
非阻塞的 `getResourceUsage()`。与 `callTimeout` 一样，传递给
`setDeadlineIn` 或 `resetBudget` 的正亚毫秒时长会向上舍入
到 `1 ms`，而 `null` 或 `<= Duration.zero` 会禁用限制。
当运行时中断执行时，`JsError.interruptReason` 中可获取
`JsInterruptReason`（同时还有可选的 `code` 和 `category`）。

## 求值（Evaluate）

```dart
dynamic eval(
  String code, {
  String? sourceUrl,
  JsEvalMode evalMode = JsEvalMode.global,
});

dynamic evalBytecode(Uint8List bytecode);

dynamic evalJson(String code, {String? sourceUrl});
List<dynamic> evalJsonBatch(Iterable<String> expressions, {String? sourceUrl});

Future<dynamic> awaitPromise(
  Object? value, {
  Duration? timeout,
});
```

- **`eval`** 直接转换并返回 JS 值（对于 JS Promise 则返回 Dart `Future`），并在 JS 异常时**抛出 `JsError`**。经典脚本使用 `evalMode: JsEvalMode.global`（默认），ES 模块使用 `evalMode: JsEvalMode.module`。
- **`evalJson`** 运行脚本，直接调用 QuickJS 原生 `JS_JSONStringify`（不受脚本篡改 `globalThis.JSON` 的影响），并在 Dart 中执行 `jsonDecode`。
  - 在 `QuickJsRuntime` 上，`2.1.0` 起的直接 `eval()`（二进制线缆编解码）通常在大数组与大对象上更快；`evalJson` / `evalJsonBatch` 更适合需要 JSON 归一化语义、批量表达式或 `JsIsolateRuntime` 跨 isolate 单字符串传输的场景
  - 结果必须是同步且可 JSON 序列化的（函数 / `undefined` 解码为 `null`，Promise 序列化为空对象 `{}`，循环引用抛出 `JsError`）
  - JS 异常时抛出 `JsError`
- **`evalJsonBatch`** 在一次原生往返中求值多个表达式（可安全处理以 `//` 单行注释结尾的表达式），并解码结果 JSON 列表。
- **`awaitPromise`** 对非 `Future` 值立即返回，或等待 `eval` 返回的 `Future`，同时使用可取消的计时器每 4 ms 泵一次 QuickJS 任务（job）。当 `timeout` 到期时，4 ms 计时器立即停止，返回的 `Future` 以 `TimeoutException` 失败，但不会取消底层的 JS Promise（请搭配 `JsInterruptHandle.cancel()` 或 `JsIsolateRuntime.interrupt()` 中止 JS 工作）。

> 在寻找 1.x 的 `evaluate()`、`JsEvalResult` 或 `handlePromise()`？它们已在 `2.0.0` 中移除；参见[迁移指南：1.x 到 2.0.0](../guides/migration-1-x-to-2-0.zh-CN.md)。

## 任务（Jobs）/ GC / 指标

```dart
int executePendingJob();                 // one job; ≤0 if none / error
int executePendingJobs({int maxJobs = 10000});
bool hasPendingJobs;                     // QuickJsRuntime
bool autoExecutePendingJobs;             // QuickJsRuntime, default true
JsInterruptReason takeInterruptReason(); // QuickJsRuntime

void runGC();
JsMemoryUsage? getMemoryUsage();         // full 26-field QuickJS heap breakdown
JsResourceUsage? getResourceUsage();     // live per-container memory + CPU snapshot
```

- `JsMemoryUsage` 暴露全部 26 个 QuickJS `JS_ComputeMemoryUsage` 字段（malloc/堆大小、atom、字符串、对象、属性、shape、JS/C 函数、字节码/pc2line、数组、二进制对象）。
- `JsResourceUsage` 提供 O(1) 的实时按容器快照，包括 QuickJS 分配器字节数（`mallocBytes`、`mallocLimit`、`peakMallocBytes`、`mallocCount`）、外部拥有的原生 ArrayBuffer/TypedArray 字节数（`externalOwnedBytes`、`peakExternalOwnedBytes`、`totalTrackedBytes`）、worker OS 线程 CPU 时间（`cpuTime`）、累计活跃 JS 挂钟时间（`activeWallTime`）、`isExecuting`、`evalCount` 以及 `interruptPollCount`。

## `JsIsolateRuntime`

`JsIsolateRuntime` 在后台 Dart `Isolate` 上运行 QuickJS 并序列化命令。

```dart
final qjs = JsIsolateRuntime(
  callTimeout: const Duration(seconds: 2),            // per-call timeout
  wallDeadline: const Duration(seconds: 5),           // whole-run deadline
  executionBudget: const Duration(milliseconds: 500), // cumulative JS time
  webApis: JsWebApis.standard(
    fetch: JsFetchOptions(allowUrl: (url) => url.host == 'api.example.com'),
  ),
  hostFunctions: {'greet': (String name) => 'hi $name'},
);

final value = await qjs.eval('await greet("world")');
final json = await qjs.evalJson('({ count: 42 })');   // single JSON string crosses isolate boundary
final batch = await qjs.evalJsonBatch(['1 + 1', '"ok"']);
await qjs.runGC();                                    // trigger worker GC pass
qjs.interrupt('cancelled by user');                   // stops sync loop or unsettled Promise
final live = qjs.getResourceUsage();                  // O(1) non-blocking memory + CPU (works mid-loop)
final usage = await qjs.getMemoryUsage();             // out-of-band 26-field QuickJS heap snapshot
qjs.pendingHostCallCount;                             // in-flight host bridge calls
qjs.lastInterruptReason;                              // JsInterruptReason
await qjs.dispose(grace: const Duration(seconds: 1)); // terminal teardown (alias of terminate())
```

- **`evalJson` / `evalJsonBatch`**：在 worker isolate 内求值，运行 QuickJS 的原生 `JSON.stringify`，跨 isolate 边界传输单个 `String`（避免递归的 Dart 对象图序列化），并在调用方 isolate 上调用一次 `jsonDecode`。与 `eval` 不同，`evalJson` 不接受 `moduleSources` / `evalMode`，也不等待 Promise（`Promise` 会序列化为 `{}`）。
- **`runGC()`**：在 worker isolate 内运行 QuickJS 垃圾回收（未启动 worker 或运行时正在关闭/已终止时为无操作）。
- **`webApis:`**：支持 `JsWebApis.none()`、`JsWebApis()`、`JsWebApis.standard(...)`、自定义 `modules:`，以及带宿主桥接 `allowUrl` 的 `fetch:`（按请求和重定向跳转在宿主 isolate 上异步调用）。每个 worker isolate 会为所选的 Web API 字节码按 isolate 编译一次。自定义 `JsFetchOptions.handler` 回调无法跨 isolate，会在构造函数中同步以 `ArgumentError` 拒绝。
- **`interrupt([reason])`** 设置原生原子取消标志，以携带你自定义 reason 的结构化 `CancellationError` 拒绝待处理的宿主调用，并发送带外取消信号，中止未决的纯 JS Promise 和 Web API 计时器。
- **`close()`** 返回 `Future<void>`，是优雅的，且在过程中幂等：它通过 worker 命令队列等待当前的 `eval`，重置中断状态，干净地拆除 worker isolate，并允许后续 `eval()` 启动新的 worker（保留构造函数提供的 `bundle`、`moduleSources`、`moduleHandler`、`webApis` 和 `hostFunctions`）。在未运行或 `terminate()` / `dispose()` 之后调用 `close()` 是无操作。
- **`terminate({grace})`** 和 **`dispose({grace})`**（相同的终态拆除）会立即取消共享的原生句柄，拒绝待处理的宿主调用，最多等待 `grace`，回退到 `Isolate.kill(priority: Isolate.immediate)`，并进入**终态**，无法通过后续 `eval()` 调用重新打开。
- **`getResourceUsage()`** 直接在宿主 isolate 上读取共享的原生指标块（同步、O(1)、即使 JS 卡在紧密同步循环中也非阻塞）。**`await getMemoryUsage()`** 在 worker isolate 上带外处理，因此即使 `eval` 暂停在 `await` 上也能响应（对于阻塞的紧密循环，优先使用 `getResourceUsage()`）。
- **`eval(..., sourceUrl: ..., evalMode: ..., moduleSources: {...})`** 和 **`evalBundleEntry(moduleSources: {...})`** 在求值前安装模块源码，避免一次 `moduleHandler` 往返。缺失的模块带有 `code: JsErrorCode.moduleNotFound`（`'module_not_found'`）/ `category: 'ModuleError'`。
- **`wallDeadline`** 从第一次 `eval` 开始计时；正亚毫秒时长会向上舍入到 `1 ms`（与 `callTimeout` 一致），宿主计时器会在截止时间使原生截止时间过期，并即使 JS 空闲也会在截止时间放弃待处理的宿主调用和未决 JS Promise。**`executionBudget`** 仅统计 `jsBeginCall`/`jsEndCall` 之间的活跃 JS 窗口，不包括宿主等待和远程 `moduleHandler` I/O（同样将正亚毫秒时长向上舍入到 `1 ms`）。
- 传递给构造函数 `hostFunctions:` 参数的宿主函数会在 `close()` + 重新打开后保留；额外的 `setHostFunctions(...)` 调用会在第一次 `eval` 之前按 key 为当前会话合并。终止后的延迟结果解析会被忽略，且 `JsError` 会在 JS 桥接之间保留 `code` / `category` / `interruptReason`。
- 进程级 C 堆统计（`readNativeHeapUsage()` / `trimNativeHeap()`）和 `readBridgeStatsReport()` 位于 `package:flutter_qjs_next/diagnostics.dart`。
- 有关 `QuickJsRuntime` 和 `JsIsolateRuntime` 的并排对比，请参见[能力矩阵](../guides/migration-1-x-to-2-0.zh-CN.md#jsruntime--quickjsruntime-vs-jsisolateruntime-capability-matrix)。

## 生命周期（`JsRuntime` / `QuickJsRuntime`）

| 方法 / 属性 | 含义 |
|---|---|
| `engineInstanceId` | 唯一的引擎 id（`qjs-<isolate>-<serial>-<us>`） |
| `stopDispatch()` *（QuickJsRuntime）* | 停止活动的 `dispatch()` 循环并关闭其 `ReceivePort`，而不释放运行时 |
| `close()` *（QuickJsRuntime）* | 停止任何活动的 `dispatch()` 循环并释放原生运行时/上下文；下一次 `eval` 会重新创建引擎（除非已释放） |
| `dispose()` | 幂等的终态拆除：标记为已释放、停止 dispatch、释放原生堆、丢弃通道；**无法重新打开** |
| `softReset()` | 在同一 `JSRuntime` 上替换 `JSContext`；清除全局对象 / 通道 / 计时器；保留原生堆 + `engineInstanceId`（池的 `JsResetMode.soft`） |
| `hardReset()` | `close()`（停止任何活动的 `dispatch()` 循环）+ 清除通道 + 轮换 `engineInstanceId` + 重新初始化桥接与 Web API（池的 `JsResetMode.hard`） |

当你拥有一个运行时并完成使用时，请始终调用 **`dispose()`**。

## Dispatch 循环

```dart
// QuickJsRuntime
final loop = qjs.dispatch();
// ...
qjs.stopDispatch(); // stops the loop cleanly while keeping qjs usable
await loop;
```

惰性打开内部 `ReceivePort`，在启动时排空此前已入队的 QuickJS 待处理任务，并对后续唤醒进行合并去重，直到 `stopDispatch()`、`close()`、`hardReset()` 或 `dispose()` 关闭该端口（若某个任务抛出异常会自动重新调度排空，避免后续任务滞留）。同一时间只能运行一个 `dispatch()` 循环（并发调用 `dispatch()` 会抛出 `StateError`，且不会干扰活动循环）。对于普通的同步 `eval`、`setTimeout`、`fetch` 或 `awaitPromise()` 从不需要它（未使用时根本不会分配 `ReceivePort`）。

## 相关

- [Promise 与事件循环](promises-and-event-loop.zh-CN.md)
- [字节码](bytecode.zh-CN.md)
- [引擎池](engine-pool.zh-CN.md)
