# 性能

[English](performance.md) · **简体中文**

生产环境问题通常在于**进程 RSS、UI 卡顿和集成误用**，而不是小表达式上的 us/op。发布时请参考[生产集成检查清单](production-checklist.zh-CN.md)。

## 优先复用

创建 QuickJS 引擎的开销远高于在热运行时上执行 `eval`。

- 长期存活的功能 → **一个** `JsRuntime`
- 并行运行短脚本 → **`JsRuntimePool`**，并设置适中的 `maxSize`
- 避免在高频循环中每次请求都调用 `createJsRuntime()`
- 多租户：优先使用 **`resetMode: JsResetMode.soft`**。**不要**把 `JsResetMode.hard` 当作通用的“内存修复”手段——它会在每次释放时重建引擎（在 `no_typed_array` 浸泡测试中吞吐量降低约 19 %），而进程 RSS 结束时并不更低。参见[浸泡测试 RSS 分析](soak-rss-analysis.zh-CN.md)。

## 选择合适的求值路径

| 工作负载 | 优先选择 |
|----------|--------|
| `QuickJsRuntime` 上的小表达式、混合类型、函数、大数组与大对象 | `eval`（`2.1.0` 单次 FFI 融合调用帧 + 迭代式二进制线缆编解码器，大数组与大对象上均比 `evalJson` 快 **1.7×–2.7×**） |
| `JsIsolateRuntime` 上的跨 isolate 大型类 JSON 数据或批量表达式 | **`evalJson`** / **`evalJsonBatch`**（跨 isolate 仅传输单条 JSON 字符串） |
| 二进制缓冲区 | TypedArray / `Uint8List` 批量路径（`2.1.0` 对临时 `>= 16 KiB` JS→Dart 缓冲区零拷贝移交），而不是嵌套的 JS 数字数组 |
| 同一脚本重复多次 | `compile` 一次 + `evalBytecode` |

**会消耗 CPU 和内存的误用：** 对多 MiB 的图做深层 `eval`、把二进制当作 `number[]`、在紧密的 UI isolate 循环中进行 Dart→JS 批量复制。

## 缓存宿主可调用对象

```dart
final add = js.eval('(a,b)=>a+b') as JsInvokable;
// invoke many times
add.dispose();
```

每次调用都创建新的函数值会产生分配，并需要遵守 dispose 纪律。

### <a id="call-cost-since-150"></a>自 1.5.0 起的调用开销

自 1.5.0 起，调用进入 JS 的成本大幅降低。在此之前，`JsInvokable.invoke`、
`evalJson` 和 `callFunction` 每次调用都会向引擎的事件循环
端口投递一条消息，而除非 `dispatch()` 正在运行，否则没有任何东西读取它。
开销会随积压增长。单引擎、无 `dispatch()`、数百万次调用
（`benchmark_results/87a7363/`）：

| 调用 | 1.4 (`75f5289`) | 1.5.0 | |
|---|---:|---:|---:|
| `invoke` `(a,b)=>a+b` | 2.09 µs | 0.50 µs | 4.2× |
| `invoke` identity，短字符串 | 4.12 µs | 0.71 µs | 5.8× |
| `invoke` identity，1 KiB `Uint8List` | 10.3 µs | 2.6 µs | 4.0× |
| `evalJson('[1,2,3]')` | 13.8 µs | 8.1 µs | 1.7× |
| `eval('1+1')`（两种情况下都不发送端口消息） | 5.5 µs | 3.6 µs | 1.5× |
| 运行后的进程 RSS | 2.7 GiB | 173 MiB | |

`eval` 从未投递该消息；它在 1.4 上变慢只是因为前面用例的
积压让 Dart 堆变大了。在标准测试套件
（`benchmark_test.dart`，每个用例几百次调用，因此积压很少）中，
同样的修复体现为 `invoke host` 上 2.2×、字符串 identity 上 1.7×，
以及小型 TypedArray 调用上 1.2–1.7×；大块复制和 `eval` 不变。

## 任务（job）

默认 `autoExecutePendingJobs: true` 会在求值后清空任务队列。对于纯同步工作的微基准测试，
可以关闭它；对于真实应用，除非你自己驱动，否则请保持开启。

## 本仓库中的基准测试

```bash
cd example
flutter test test/benchmark_test.dart --dart-define=BENCH_RUNS=1
```

已提交的参考对比使用 `BENCH_RUNS=32`，在 Linux 上以当前运行器测量。
结果按提交分组存放在 `benchmark_results/` 下：

- `benchmark_results/3261eb4/3261eb4_BENCH_RUNS32.txt`（`flutter_qjs` 优化前基线，32 个随机种子）
- `benchmark_results/1c9561d/optimized_BENCH_RUNS32_clamped.txt`（1.x 批量缓冲区优化基线，32 个随机种子）
- `benchmark_results/2.0.0/5f1e0f9_BENCH_RUNS32.txt`（`2.0.0` 直接 `eval` + JS→Dart 外部缓冲区 TypedArray 复制基线，32 个随机种子；摘要见 `benchmark_results/2.0.0/README.txt`）
- `benchmark_results/2.1.0/41146c9_BENCH_RUNS32_debug.txt` 与 `41146c9_BENCH_RUNS32_release.txt`（`2.1.0` 融合调用帧、直连 Latin-1/UTF-16 字符串、单次 FFI 迭代二进制线缆编解码器、JS→Dart TypedArray 零拷贝所有权转移与外部缓冲区池，Debug 与 Release `.so` 均含 32 种子；摘要见 `benchmark_results/2.1.0/README.txt`）

`3261eb4` 日志是兼容性基线。那个旧实现无法在实用的 32 种子运行中完成
16 MiB 的 JS→Dart 用例，因此省略了该用例，其 1 MiB 稳态用例使用两次迭代。
请将对比用于方向性证据，而不是产品 SLO 或精确的同类对比比值。

关于 TypedArray / ArrayBuffer 传输：
- **Dart → JS**：`<= 2 KiB` 直接内联进融合调用帧，`> 2 KiB` 至 `16 MiB` 复用分层原生外部缓冲区池；如需零拷贝传入，请直接使用 `package:flutter_qjs_next/diagnostics.dart` 中的 `JsTypedArrayTransfer.of(kind, elementCount)` 分配传输缓冲区。
- **JS → Dart**：独占持有的 JS TypedArray / ArrayBuffer（`>= 16 KiB`、非共享、不可调整大小、未启用内存擦除且未使用余量 `<= 64 KiB`）——无论是顶层返回，还是嵌套在独占持有的普通对象 / 快数组内——均会**零拷贝移交所有权**给 Dart GC 管理的外部 `TypedData`（0 字节拷贝，同时安全 detach 临时 JS 缓冲区）。若缓冲区或其祖先容器仍被 JS 引用、存在多处别名、大余量切片、共享、可调整大小或启用擦除，则回退到由分层原生外部缓冲区池（小中块 `<= 2 MiB` 最多 32 块 / 总计 `16 MiB`，外加 1 个最高 `16 MiB` 单槽大块，空闲 2 秒或在 `runGC()` / `dispose()` / `trimNativeHeap()` 时立即释放）支撑的批量 `memcpy`，完整保证 JS 修改隔离与 `dispose()` 后安全访问。

桥接操作计数器（`diagnostics.dart` 中的 `readBridgeStatsReport()`）在以下测试中得到覆盖：

```bash
cd example
flutter test test/bridge_diagnostics_test.dart
```

该测试会打印 `BRIDGE_STATS` JSON 记录，包含原生分配调用与
字节数、桥接复制调用与字节数、显式原生 `memcpy` 调用与字节数、
自有缓冲区释放回调，以及 TypedArray 创建/数据访问计数。
这些计数器仅用于诊断，不能证明零拷贝行为。

如需运行覆盖代表性 1 MiB 路径的一次性计数器基准测试，请执行：

```bash
cd example
flutter test test/bridge_counter_benchmark_test.dart
```

采集的结果存放在 `benchmark_results/<commit-short-hash>/` 下，以便来自不同修订版的测量结果保持分离。

## UI isolate

`QuickJsRuntime` 上的 `eval` / `evalJson` / 批量桥接工作是在**调用方 isolate 上同步执行的**。在 UI isolate 上执行数毫秒或数 MiB 的工作会导致卡顿——当延迟很重要时，请使用 `JsIsolateRuntime`（或专用 worker isolate）将其移出 UI。

## 日志

`JsLogger` 和 `console.*` 有成本；如有需要，请在生产热路径中提高日志级别或禁用它。

## 另见

- [生产集成检查清单](production-checklist.zh-CN.md)  
- [内存与生命周期](memory-and-lifecycle.zh-CN.md)  
- [多租户池](../recipes/multi-tenant-pool.zh-CN.md)  
- [测试与基准测试](../testing-and-benchmarks.zh-CN.md)  
