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
| `QuickJsRuntime` 上的小表达式、混合类型、函数、大数组与大对象 | `eval`（`2.1.0+`/`2.2.0` 单次 FFI 融合调用帧 + 迭代式二进制线缆编解码器 + 16 槽编译字节码 LRU 缓存，大数组与大对象上均比 `evalJson` 快 **1.7×–2.7×**） |
| `JsIsolateRuntime` 上的跨 isolate 大型类 JSON 数据或批量表达式 | **`evalJson`** / **`evalJsonBatch`**（`QuickJsRuntime` 上 `<= 64 KiB` 走单次 FFI 融合 `jsEvalJsonFast`；跨 isolate 仅传输单条 JSON 字符串） |
| 二进制缓冲区 | TypedArray / `Uint8List` 批量路径（`2.2.0+` 对顶层与嵌套临时 `>= 16 KiB` JS→Dart 缓冲区零拷贝移交；`2.2.1` 将 QuickJS 原生大块与移交的 `QJS_STEAL_LIBC` 内存统一纳入有界 LIFO/LRU 缓冲池，Dart→JS 走内联帧 / 池化缓冲），而不是嵌套的 JS 数字数组 |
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

默认 `autoExecutePendingJobs: true` 会在求值后清空任务队列。自 `2.2.1` 起，`executePendingJobs()` 在单次原生 FFI 切换内批量排空微任务（`jsExecutePendingJobs`），同时完整保留逐任务 `callTimeout` 窗口与 `evalCount` 统计；`dispatch()` 也对唤醒信号做合并去重，开启 `dispatch()` 时高频 `eval` 不再积压事件循环端口消息。对于纯同步工作的微基准测试，可以关闭 `autoExecutePendingJobs`；对于真实应用，除非你自己驱动，否则请保持开启。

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
- `benchmark_results/2.2.0/db7da0c_BENCH_RUNS32_debug.txt` 与 `db7da0c_BENCH_RUNS32_release.txt`（`2.2.0` 融合 `evalJson`、Dart→JS 内联/池化 TypedArray、最高 `16 MiB` 两层 LIFO 原生外部缓冲池、`qjs_encode_wire` 嵌套零拷贝移交以及 `cxx/quickjs/qjs_opt_vm.h` QuickJS Tier 1 + Tier 2 独立 VM 快路径；32 种子包含均值、中位数、p95 与同期 `native memcpy`；摘要见 `benchmark_results/2.2.0/README.txt`）
- `benchmark_results/2.2.1/795291b_BENCH_RUNS32_debug.txt` 与 `795291b_BENCH_RUNS32_release.txt`（`2.2.1` 统一外部 + 原生大块缓冲池、LRU 队首淘汰与锁外 `free()`、融合 JS→Dart 宿主回调、批量 `executePendingJobs()`、合并 `dispatch()`、4 路 eval 缓存哈希、非对齐 UTF-16 线缆直读与 SWAR ASCII `TextEncoder`/`TextDecoder`；32 种子包含均值、中位数、p95 与同期 `native memcpy`；摘要见 `benchmark_results/2.2.1/README.txt`）

### <a id="multi-version-benchmarks"></a>多版本基准对比（`BENCH_RUNS=32`）

以下各版本快照均在同一台 22 逻辑核心 Linux x64 宿主（`Intel Core Ultra 7 155H`、`flutter_tester`、`BENCH_RUNS=32`、`length=10000`、`iterations=40`，相同 32 个随机种子）采集。由于主机内存带宽在不同次运行间存在波动，且零拷贝移交与缓冲池路径尾部方差较大，`2.2.0+` 同时报告 **均值 [中位数 / p95]** 与 **同期 `native memcpy`**。

| 场景（us/op，越低越好） | `flutter_qjs` `3261eb4`（Debug） | `2.0.0` `5f1e0f9`（Debug） | `2.1.0` `41146c9`（Debug） | `2.1.0` `41146c9`（Release `.so`） | `2.2.0` `db7da0c`（Debug，均值 [med / p95]） | `2.2.0` `db7da0c`（Release `.so`，均值 [med / p95]） | `2.2.1` `795291b`（Debug，均值 [med / p95]） | `2.2.1` `795291b`（Release `.so`，均值 [med / p95]） |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| eval 微型（`1+1`，自动任务开 / 关） | 4.1 | 5.3 / 4.7 | 3.5 / 3.4 | 1.0 / 0.9 | 0.7 / 0.7 [0.7 / 1.0] | 0.2 / 0.3 [0.2 / 0.4] | **0.7 / 0.7** [0.6 / 1.0] | **0.2 / 0.2** [0.2 / 0.4] |
| eval 唯一微型（未命中缓存） | — | — | — | — | 3.9 [3.7 / 5.2] | 1.1 [1.0 / 2.0] | **4.0** [3.8 / 5.1] | **1.1** [1.0 / 1.6] |
| `evalJson` 小对象（`{a:1,b:"x"}`） | — | — | — | — | 5.1 [4.6 / 6.2] | 1.6 [1.2 / 2.4] | **5.1** [4.7 / 6.4] | **1.6** [1.2 / 2.6] |
| host 调用 `(a,b)=>a+b` | 2.4 | 1.2 | 0.4 | 0.2 | 0.4 [0.3 / 0.8] | 0.2 [0.1 / 0.6] | **0.3** [0.2 / 0.5] | **0.2** [0.1 / 0.3] |
| 字符串 Dart→JS→Dart | 3.2 | 2.3 | 0.6 | 0.3 | 0.6 [0.4 / 1.6] | 0.3 [0.2 / 1.0] | **0.5** [0.4 / 0.7] | **0.3** [0.2 / 0.9] |
| 小型 Map Dart→JS→Dart | 21.1 | 15.8 | 7.6 | 4.1 | 6.8 [6.1 / 11.5] | 4.3 [3.3 / 10.5] | **6.1** [5.3 / 7.8] | **3.4** [2.4 / 4.7] |
| Dart `Uint8List`→JS (1 MiB) | 141.6 | 36.2 | 28.7 | 27.7 | 32.3 [30.3 / 45.9] | 29.4 [27.5 / 36.7] | **34.6** [29.8 / 58.9] | **33.6** [32.5 / 44.1] |
| Dart `Uint8List`→JS (16 MiB) | 16102.4 | 949.9 | 761.7 | 778.4 | 642.9 [579.2 / 899.9] | 697.8 [670.7 / 910.6] | **817.9** [747.5 / 1142.8] | **948.1** [934.0 / 1217.0] |
| Dart `Float64List`→JS (10k) | 1863.5 | 4.0 | 3.1 | 2.1 | 3.2 [2.9 / 5.2] | 2.2 [2.0 / 3.7] | **3.1** [2.8 / 4.4] | **2.2** [1.9 / 3.4] |
| eval 大数组（直连 / `evalJson`） | 3004.1 | 2379.9 / 2955.6 | 1207.1 / 2911.3 | 339.2 / 924.0 | 1229.5 [1220.8 / 1267.0] / 2941.9 | 342.3 [334.9 / 351.8] / 935.9 | **1301.2** [1261.0 / 1432.2] / 3077.5 | **371.8** [358.8 / 415.0] / 1001.0 |
| eval 大对象（直连 / `evalJson`） | 5934.5 | 2823.3 / 2213.9 | 897.4 / 2147.4 | 366.0 / 607.8 | 876.5 [870.0 / 891.3] / 2264.7 | 352.6 [342.7 / 371.7] / 603.0 | **913.1** [885.1 / 1019.4] / 2306.9 | **372.7** [355.3 / 468.6] / 635.4 |
| JS `Uint8Array`→Dart (1 KiB) | 602.7 | 4.0 | 1.3 | 0.5 | 1.3 [1.1 / 2.4] | 0.4 [0.3 / 0.9] | **1.3** [1.2 / 2.1] | **0.4** [0.3 / 0.8] |
| JS `Uint8Array`→Dart (64 KiB) | 47392.2 | 12.4 | 8.7 | 7.3 | 8.5 [7.8 / 10.5] | 7.5 [6.7 / 9.1] | **8.8** [8.3 / 10.7] | **8.0** [7.4 / 10.8] |
| JS `Uint8Array`→Dart (1 MiB) | 975550.7 | 136.7 | 105.1 | 105.5 | 116.3 [97.2 / 259.0] | 110.4 [97.0 / 175.6] | **145.0** [116.6 / 306.0] | **132.6** [104.5 / 286.1] |
| JS 新建 `Uint8Array`→Dart (16 MiB) | — † | 3555.1 | 1640.5 | 1696.8 | 1355.7 [1442.7 / 1820.0] | 1401.3 [1493.5 / 1873.6] | **1092.3** [1034.5 / 1768.3] | **1158.0** [1241.7 / 1753.5] |
| 固定 JS `Uint8Array`→Dart (1 MiB) | — † | 325.1 | 141.0 | 171.9 | 150.7 [128.0 / 305.8] | 138.1 [124.0 / 172.3] | **168.2** [149.3 / 281.3] | **155.4** [137.4 / 273.8] |
| 固定 JS `Uint8Array`→Dart (16 MiB) | — † | 1220.6 | 1149.0 | 1115.5 | 1043.5 [1055.3 / 1248.0] | 1078.1 [1122.7 / 1282.9] | **1325.2** [1295.3 / 1721.0] | **1375.5** [1341.4 / 1658.6] |
| 嵌套 `{data: Uint8Array}`→Dart (1 MiB) | — | — | — | — | 135.1 [109.2 / 286.3] | 118.7 [103.9 / 217.0] | **128.1** [106.9 / 264.4] | **123.4** [97.2 / 284.4] |
| 嵌套保留 `{data: TA}`→Dart (1 MiB) | — | — | — | — | 102.3 [94.8 / 133.8] | 101.0 [81.5 / 197.7] | **105.4** [95.7 / 148.3] | **105.9** [87.6 / 177.0] |
| JS `Float64Array`→Dart (10k) | 7844.7 | 26.3 | 19.0 | 15.0 | 13.8 [13.0 / 17.5] | 11.5 [11.5 / 13.5] | **14.6** [14.3 / 17.9] | **13.1** [12.7 / 17.0] |
| JS `Uint8ClampedArray`→Dart（偏移） | 22206.8 | 6.7 | 3.6 | 3.8 | 3.9 [3.4 / 6.4] | 3.1 [2.9 / 4.7] | **4.5** [4.1 / 6.4] | **4.6** [3.9 / 6.7] |
| QJS VM：TypedArray 读写循环 (64 KiB) | — | — | — | — | 11807.3 [med 11810.4] | 2510.1 [2492.8 / 2602.7] | **12184.1** [12114.1 / 12589.7] | **2578.0** [2541.7 / 2768.0] |
| QJS VM：`Array.push` + 方法调用 (10k) | — | — | — | — | 1111.3 [med 1109.9] | 237.6 [236.1 / 243.7] | **1162.5** [1154.6 / 1191.9] | **257.7** [254.4 / 274.9] |
| QJS VM：`dict[key]++` 直方图 (10k) | — | — | — | — | 1211.6 [med 1210.0] | 373.8 [373.7 / 380.7] | **1247.2** [1236.6 / 1305.6] | **386.1** [378.6 / 423.7] |
| QJS VM：`charCodeAt`+`Math`+`Map.get` (10k) | — | — | — | — | 2907.2 [med 2886.7] | 633.8 [629.9 / 648.7] | **2889.1** [2860.3 / 3077.9] | **648.9** [639.5 / 710.8] |
| JS→Dart 宿主回调 ×200（2 int） | — | — | — | — | — | — | **89.8** [78.7 / 117.2] | **50.5** [41.2 / 65.5] |
| JS→Dart 宿主回调 ×200（对象参数） | — | — | — | — | — | — | **449.1** [407.7 / 526.5] | **225.7** [182.3 / 298.1] |
| JS→Dart 宿主回显 ×200（字符串） | — | — | — | — | — | — | **124.4** [103.8 / 149.4] | **67.7** [52.8 / 72.2] |
| JS→Dart 宿主回调 ×50（`Uint8Array` 4K） | — | — | — | — | — | — | **46.8** [43.8 / 55.5] | **38.7** [35.2 / 54.6] |
| Promise 批量排空（1000 个任务） | — | — | — | — | — | — | **2266.1** [2211.8 / 2454.7] | **475.8** [459.9 / 550.5] |
| `TextEncoder.encode` ASCII (4 KiB) | — | — | — | — | — | — | **1.6** [1.5 / 1.8] | **0.5** [0.5 / 0.6] |
| `TextDecoder.decode` ASCII (4 KiB) | — | — | — | — | — | — | **4.4** [4.3 / 4.9] | **0.9** [0.9 / 1.1] |
| 同期 `native memcpy` (1 MiB) | — | 36.5 | 25.1 | 24.7 | 26.1 [26.3 / 30.4] | 25.7 [25.7 / 31.4] | 28.1 [26.1 / 39.6] | 31.9 [27.6 / 52.6] |
| 同期 `native memcpy` (16 MiB) | — | 778.4 | 649.8 | 653.7 | 599.3 [570.4 / 794.7] | 684.3 [630.6 / 797.6] | 755.5 [700.5 / 1075.1] | 889.8 [844.4 / 1207.4] |

在独立纯 C `-O3` 绑核 CPU 0 A/B 基准测试（`-DQJS_OPT_VM=0` 对比 `1`）中，源码独立的 Tier 2 头文件（`cxx/quickjs/qjs_opt_vm.h`）在 Tier 1 之上带来 **1.14×–1.46×** 的热循环提速（`String.charCodeAt` 1.46×、`Array.push+pop` 1.44×、`dict[key]++` 1.39×、`dict[key]=v` 1.34×、`dict[key]` 1.30×、`Math.sqrt+abs` 1.25×、`Math.min+max` 1.22×、`Math.imul` 1.22×、`Array.push` 1.19×、`Set.has` 1.17×、`Math.atan2` 1.16×、`Map.get` 1.14×），且对象自有属性读取无回退（`1.00×`）。

### 2.2.1 桥接、缓冲池、宿主回调与 `dispatch()` 优化亮点

除上述完整 32 种子 `2.2.1`（`795291b`）归档外（即使同期 `memcpy` 较慢，`JS 新建 Uint8Array→Dart 16 MiB` 仍从 `1355.7 / 1401.3` 降至 **`1092.3 / 1158.0 us/op`**，`小型 Map Dart→JS→Dart` Release 从 `4.3` [med `3.3`, p95 `10.5`] 降至 **`3.4` [med `2.4`, p95 `4.7`] us/op**），同一台 Linux x64 宿主上的针对性 Release `-O3` A/B 微基准（`n=7` 中位数对比 `2.2.0`）显示：

- **融合 JS→Dart 宿主回调（`js_channel`）：** 预分类 `HostArgRec`（基础类型/字符串/`DartObject` 零 FFI）、普通对象/数组在 C 侧直接 `qjs_encode_wire`、安全处理 detach 的 TypedArray 参数、`HostRet` 基础类型返回值、`_DartFunction.invoke` 直接参数个数分发、`JsRef` 扁平列表零分配快路径以及 `JSContext → RuntimeOpaque` 缓存——`×1000（2 个 int）` **`465.85 → 198.88 us/op`**（**2.34×**），`×200（对象参数）` **`366.63 → 189.35 us/op`**（**1.94×**），`宿主回显 ×500（字符串）` **`251.07 → 127.13 us/op`**（**1.97×**）。
- **统一外部 + 原生大块缓冲池：** 将 `free()`（`munmap`）与空闲时间戳移出 `g_ext_pool_mu`、空池未命中无锁快跳、LRU 队首淘汰，并将 QuickJS `>= 64 KiB` 原生大块分配与移交的 `QJS_STEAL_LIBC` 缓冲区（`jsReleaseRawBuffer`）纳入同一有界池预算，叠加直接类型化 `Pointer<T>.asTypedList`——保留 `32 KiB` **`10.20 → 4.13 us/op`**（**2.47×**），保留 `1 MiB` **`112.89 → 65.43 us/op`**（**1.73×**），临时 JS 新建 `Uint8Array 16 MiB` 零拷贝移交降至 **`698.40 us/op`**。
- **批量任务、合并 `dispatch()`、eval 缓存哈希与 Web 编解码：** `executePendingJobs()` 批量排空 1000 个任务耗时 **`452.30 us/op`**（对比 `506.38`，**1.12×**）；合并 `dispatch()` 唤醒使 `dispatch()` 活跃时的 `eval 微型` 从 `0.91` 降至 **`0.19 us/op`**（**4.79×**），2 万次调用后的积压排空从 `49,004` 降至 **`138 us`**（**355×**）；4 路 64 位字 eval 缓存哈希使 ~4 KiB 缓存脚本求值从 `11.96` 降至 **`8.68 us/op`**（**1.38×**）；8 字节 SWAR ASCII 快路径使原生 `TextEncoder` / `TextDecoder` 处理 4 KiB ASCII 达到 **`0.76` / `1.19 us/op`**。

`3261eb4` 日志是兼容性基线。那个旧实现无法在实用的 32 种子运行中完成
16 MiB 的 JS→Dart 用例，因此省略了该用例，其 1 MiB 稳态用例使用两次迭代。
请将对比用于方向性证据，而不是产品 SLO 或精确的同类对比比值。

关于 TypedArray / ArrayBuffer 传输：
- **Dart → JS**：`<= 2 KiB` 直接内联进融合调用帧，`> 2 KiB` 至 `16 MiB` 复用有界原生外部缓冲区池；如需零拷贝传入，请直接使用 `package:flutter_qjs_next/diagnostics.dart` 中的 `JsTypedArrayTransfer.of(kind, elementCount)` 分配传输缓冲区。
- **JS → Dart**：独占持有的 JS TypedArray / ArrayBuffer（`>= 16 KiB`、非共享、不可调整大小、未启用内存擦除且未使用余量 `<= 64 KiB`）——无论是顶层返回，还是嵌套在独占持有的普通对象 / 快数组内——均会通过直接类型化 `Pointer<T>.asTypedList` **零拷贝移交所有权**给 Dart GC 管理的外部 `TypedData`（0 字节拷贝，同时安全 detach 临时 JS 缓冲区；移交的 libc 内存块在 Dart GC 回收时通过 `jsReleaseRawBuffer` 归还统一原生大块池）。若缓冲区或其祖先容器仍被 JS 引用、存在多处别名、大余量切片、共享、可调整大小或启用擦除，则回退到由统一两层原生缓冲池（小中块 `<= 2 MiB` 最多 32 块 / 总计 `16 MiB`，LIFO 查找 + LRU 队首淘汰，外加 1 个最高 `16 MiB` 单槽大块，空闲 2 秒或在 `runGC()` / `dispose()` / `trimNativeHeap()` 时立即释放，且所有 `free()` 均在池互斥锁外执行）支撑的批量 `memcpy`，完整保证 JS 修改隔离与 `dispose()` 后安全访问。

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
