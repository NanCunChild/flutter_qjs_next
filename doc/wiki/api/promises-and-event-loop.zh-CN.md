# Promise 与事件循环

[English](promises-and-event-loop.md) · **简体中文**

## 任务队列

QuickJS 将 Promise 反应及类似工作调度为**任务**（jobs）。

### 自动排空（默认）

`QuickJsRuntime.autoExecutePendingJobs` 默认为 **`true`**。

在 `eval`、`evalJson`、`evalBytecode` 和 `evalRaw` 之后，运行时会调用 `executePendingJobs()`（注意：`JsInvokable.invoke()` 不会自动排空任务；直接调用异步 JS 函数时请调用 `executePendingJobs()` 或 `awaitPromise()`）。

影响：

- 仅调度微任务的同步脚本通常无需额外手动排空即可稳定完成。  
- 排序可能与只在显式 pump 时才运行任务的引擎不同。  
- 存在待处理任务时有小幅开销。

禁用即可获得显式控制：

```dart
final js = createJsRuntime(autoExecutePendingJobs: false);
// or toggle on an existing QuickJsRuntime:
js.autoExecutePendingJobs = false;
```

### 手动排空

```dart
js.executePendingJob();           // one
js.executePendingJobs();          // batched native drain up to maxJobs (default 10000)
js.hasPendingJobs;
```

## `awaitPromise`

直接构建在 `JsRuntime` 上（无需扩展或调用 `enableHandlePromises()`）：

```dart
final pending = js.eval('Promise.resolve(1)');
final value = await js.awaitPromise(
  pending,
  timeout: const Duration(seconds: 5),
);
```

- 如果 `value` 已经是非 `Future` 值，`awaitPromise` 会直接返回它。  
- 如果它是 Dart `Future`（封送后的 JS Promise），`awaitPromise` 会等待它，同时每 4 ms 调用一次 `executePendingJobs()`，并在 `Future` 完成或超时后立即干净地取消定时器。  
- 拒绝会以 `JsError`（或被拒绝的 Dart 值）传播；超时会抛出 `TimeoutException`。
- 注意：`awaitPromise` 上的 `timeout` 会立即取消 4 ms 的 pump 定时器并使 Dart `Future` 拒绝，但**不会**中止底层的 JS Promise 或已调度的定时器。请配合 `JsInterruptHandle.cancel()` 或 `JsIsolateRuntime.interrupt()` 来取消正在进行的 JS 执行。

> 从 1.x 升级？`HandlePromises` 扩展（`enableHandlePromises`、`handlePromise`）已在 `2.0.0` 中移除，改用 `JsRuntime.awaitPromise`；见[迁移指南：1.x 到 2.0.0](../guides/migration-1-x-to-2-0.zh-CN.md)。

## 定时器

`setTimeout` / `setInterval` / `clearTimeout` / `clearInterval` 由 Dart `Timer` 支撑（见 [Web API](web-apis.zh-CN.md)）：

1. JS 保存回调并调用宿主函数。
2. Dart 启动一个 `Timer`（间隔使用 `Timer.periodic`）。
3. 触发时，Dart 调用缓存的 JS 调度器，然后运行**微任务检查点**——在回调中 resolve 的 Promise 会继续执行，无需手动 pump（除非 `autoExecutePendingJobs` 为 `false`）。

`clearTimeout` / `clearInterval` 取消 Dart `Timer` 本身。回调异常会交给 `reportError`（以 error 级别记录日志），而不是被静默吞掉。

宿主挂钟定时器仍然需要 Dart 事件循环运行（在 Flutter 中这是正常的）。

## `dispatch()` 和 `stopDispatch()`

```dart
// QuickJsRuntime — long-lived pump
final loop = js.dispatch();
// ... later, stop the loop without disposing the runtime:
js.stopDispatch();
await loop;
```

懒加载地打开内部 `ReceivePort`，启动时先排空已入队的任务，并消费合并去重后的唤醒通知，直到 `stopDispatch()`、`close()`、`hardReset()` 或 `dispose()` 关闭端口（若单个任务抛出异常会自动重新调度，确保剩余队列任务不会被遗留）。一次只能运行一个 `dispatch()` 循环（并发调用会抛出 `StateError`，且不影响活动循环）。仅在原生/异步路径会通知该端口并且你需要持续执行任务时使用。如果你只使用同步 `eval`、`setTimeout`、`fetch` 或 `awaitPromise`，不要启动 `dispatch()`——未使用时根本不会分配 `ReceivePort`。

## 典型的异步求值模式

```dart
final pending = js.eval('fetchLike().then(x => x)');
final result = await js.awaitPromise(
  pending,
  timeout: const Duration(seconds: 5),
);
```

见[异步桥接配方](../recipes/async-bridge.zh-CN.md)和 `example/lib/main.dart`。

## 未处理的拒绝

`QuickJsRuntime` 上可选的 `hostPromiseRejectionHandler`。默认：通过 `JsLogger` 记录警告。
