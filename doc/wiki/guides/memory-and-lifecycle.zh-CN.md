# 内存与生命周期

[English](memory-and-lifecycle.md) · **简体中文**

## 内存限制

默认值：每个 QuickJS 引擎 **`kDefaultJsMemoryLimit` = 64 MiB**。

```dart
createJsRuntime(memoryLimit: 32 * 1024 * 1024);
createJsRuntime(memoryLimit: 0); // unlimited — avoid for multi-engine / untrusted
```

`memoryLimit` 作用于单个运行时的 QuickJS 堆。`0` 表示无限制；
`null` 和负值使用 64 MiB 默认值。它不是进程级内存上限。Dart 对象、Flutter 内存、所有原生/插件分配以及进程 RSS 都在此限制之外。过大的单个 `TypedData` 和
`ByteBuffer` 桥接载荷会被拒绝，但累积的桥接分配和 Dart 侧结果分配并未完全计入。

`getMemoryUsage()` 在引擎存活时返回完整的 26 字段 QuickJS 堆细分（`JsMemoryUsage`）；在已销毁 / 未就绪时返回 `null`。

对于实时的每容器内存**和 CPU** 监控，使用 **`getResourceUsage()`**（统一提供于 `QuickJsRuntime`、`JsRuntime`、`JsIsolateRuntime` 和 `JsInterruptHandle`）：

```dart
// On a JsIsolateRuntime worker (synchronous, O(1), non-blocking even during a tight JS loop):
final usage = qjs.getResourceUsage();
if (usage != null) {
  print('QJS heap: ${usage.mallocBytes} / ${usage.mallocLimit} B '
      '(peak ${usage.peakMallocBytes} B), '
      'owned buffers: ${usage.externalOwnedBytes} B, '
      'CPU: ${usage.cpuTime.inMilliseconds} ms, '
      'active wall: ${usage.activeWallTime.inMilliseconds} ms, '
      'executing: ${usage.isExecuting}');
}

// Same-isolate QuickJsRuntime:
final rtUsage = js.getResourceUsage();
```

| API | 作用域 | 会在 JS 循环 / `await` 上阻塞吗？ | 报告内容 |
|-----|--------|-----------------------------------|----------|
| `JsIsolateRuntime.getResourceUsage()` / `JsInterruptHandle.getResourceUsage()` / `QuickJsRuntime.getResourceUsage()` | 单个容器 | **不会**（O(1) 原生原子读取；循环中途也能实时读取） | QuickJS 实时/峰值/限制字节数、分配计数、自有的原生 ArrayBuffer/TypedArray 实时/峰值字节数、worker 的 OS 线程 CPU 时间（`CLOCK_THREAD_CPUTIME_ID` / `GetThreadTimes`）、活跃 JS 挂钟时间、`isExecuting`、`evalCount`、`interruptPollCount` |
| `JsIsolateRuntime.getMemoryUsage()` / `QuickJsRuntime.getMemoryUsage()` | 单个容器 | 在空闲 `await` 期间带外读取；若 worker 处于紧凑同步循环中则会等待 | 完整的 26 字段 QuickJS `JS_ComputeMemoryUsage` 细分（atoms、字符串、对象、属性、shapes、JS/C 函数、字节码/pc2line、数组、二进制对象） |
| `readNativeHeapUsage()` / `trimNativeHeap()`（`diagnostics.dart`） | 整个进程 | 不会 | 进程级 C 分配器 arena / 使用中 / 空闲 / mmap 字节数（glibc ≥ 2.33） |

```dart
js.runGC(); // force QuickJS GC
```

进程 RSS 包括 Dart、Flutter、原生和插件堆。请单独监控它；
仅靠 QuickJS 堆限制无法强制进程 RSS 上限。

浸泡测试证据（RSS 攀升 vs 平坦的 QJS / 平衡的桥接）：参见
[浸泡测试 RSS 分析](soak-rss-analysis.zh-CN.md)。

### <a id="native-c-heap"></a>原生（C）堆

`getMemoryUsage()` 只覆盖单个引擎的 QuickJS 堆。对于整个进程的 C
分配器——每个引擎、桥接缓冲区、分配器的空闲链表——请导入
`package:flutter_qjs_next/diagnostics.dart` 并使用 `readNativeHeapUsage()`：

```dart
import 'package:flutter_qjs_next/diagnostics.dart';

final heap = readNativeHeapUsage();
if (heap.isSupported) {
  print('arena ${heap.arenaBytes >> 20} MiB, in use ${heap.inUseBytes >> 20} MiB, '
      'free ${heap.freeBytes >> 20} MiB');
}
if (trimNativeHeap()) {
  // the allocator returned free pages to the OS
}
```

- `arenaBytes` 增长而 `inUseBytes` 持平，表示分配器为复用保留的页，并非泄漏。`inUseBytes` 增长才是活跃的 C 内存。
- 如果 RSS 增长而 `arenaBytes` 持平，则增长位于 C 堆之外
  （通常是 Dart 堆）；请转而检查那里。
- `trimNativeHeap()` 会先清空进程级原生外部/大块缓冲池，再请求分配器将空闲页归还给操作系统。
  在大量引擎周转（`dispose()`、hard 重置）之后调用它，而不是每次操作都调用。它使用 `malloc_trim`（glibc）、`mallopt(M_PURGE)`（Android，运行时解析；Android 9 之前为空操作）或 `malloc_zone_pressure_relief`（Apple），在没有任何释放或其他平台（Windows）上返回 `false`。
- 只有 glibc ≥ 2.33（Linux）报告用量数字；其他平台每个字段都是 0
  且 `isSupported` 为 `false`。

## 运行时生命周期

```text
create → eval… → (optional close / softReset / hardReset) → dispose
```

| 调用 | 效果 |
|------|------|
| `close()` | 释放原生 rt/ctx；释放缓存；下次 eval 时可能重新创建 |
| `softReset()` | 替换 `JSContext`；清除全局变量 / 通道 / 定时器；保留原生堆 + `engineInstanceId` |
| `hardReset()` | `close()` + 清除通道注册表 + 轮换 `engineInstanceId` + 重新初始化（池 `JsResetMode.hard`） |
| `dispose()` | 最终操作：不可重新打开；端口关闭；通道移除 |

### `JsIsolateRuntime` 生命周期

`JsIsolateRuntime` 每个生命周期创建一个 worker isolate：

- **`close()`** 是优雅且幂等的：它会排空待处理命令、重置中断状态、关闭 worker isolate，并允许之后的 `eval()` 启动新的 worker。
- **`terminate({grace})`** 和 **`dispose({grace})`**（相同的终结性拆除）会取消共享原生句柄、拒绝待处理的宿主调用、最多等待 `grace`、回退到 `Isolate.kill(priority: Isolate.immediate)`，并进入无法重新打开的终结状态。
- 宿主函数处理器（以及桥接的 `allowUrl` 回调）作用域限定于 worker 会话，并在 close/terminate 时释放，即使 worker 从未发送最后的 `#free` 消息也是如此。

- `await qjs.getMemoryUsage()` 返回 worker 的 QuickJS `JsMemoryUsage`（没有 worker 运行时为 null）；`QuickJsRuntime` 上的 `getMemoryUsage()` 是同一 isolate 上的同步等价物。
- `pendingHostCallCount` 报告当前被桥接等待的宿主函数调用数；`lastInterruptReason` 报告最近一次 `JsInterruptReason`。
- `readNativeHeapUsage()` / `trimNativeHeap()`（`diagnostics.dart`）是**进程级**的。它们不是每 isolate 的指标；在诊断重复创建/销毁循环时，请与 `getMemoryUsage()` 一起使用。

## 常见泄漏 / RSS 模式

1. 从不**对自有运行时调用 `dispose()`**
2. 在循环中创建引擎而没有池上限（每个请求 `createJsRuntime`）
3. 持有 **`JsInvokable`** 而不 **`dispose()`**
4. 注册许多唯一通道名而不销毁/重置
5. 在多租户之间使用 `resetMode: JsResetMode.none`（默认值）且全局变量不干净
6. 在多租户负载下使用 **`JsResetMode.hard` 期望“释放内存”**——它不会降低进程 RSS，还会损失吞吐量；优先尝试 **`JsResetMode.soft`**
7. 只关注 QJS 的 `getMemoryUsage()`，而**进程 RSS** 正在攀升（Dart + Flutter + FFI + OS 堆都在 `memoryLimit` 之外）
8. 停留在 **1.5.0** 之前的版本并使用调用 JS 的长寿命引擎：每次 `JsInvokable.invoke` / `evalJson` 都会在引擎的事件循环端口上排入一条消息，每次调用至少 32 B 从未被释放（同步循环使 isolate 繁忙时更多）

## 池

- `maxSize` 限制并发引擎数。  
- 每个引擎有自己的堆限制；池的总 QuickJS 用量大致为
  `maxSize * memoryLimit`，尚未计入 Dart 和原生开销。
- 默认 **`resetMode: JsResetMode.none`** 复用热引擎（在周转下进程 RSS 更佳）。对于租户，优先使用 **`JsResetMode.soft`**；仅在需要完整原生重建时使用 **`JsResetMode.hard`**。
- 集成检查清单：[生产环境集成检查清单](production-checklist.zh-CN.md)。

## 压力测试

```bash
cd example
flutter test test/leak_and_stress_test.dart
flutter test test/soak_stress_test.dart
```

参见[测试与基准测试](../testing-and-benchmarks.zh-CN.md)。
