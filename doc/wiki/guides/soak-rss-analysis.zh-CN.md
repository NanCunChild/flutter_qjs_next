# 浸泡测试 RSS 分析（2026-07，2026-12 更新）

[English](soak-rss-analysis.md) · **简体中文**

进程 RSS 与 QuickJS 堆 / 桥接计数器的长时间压力测试结果。
本页记录**我们测量了什么**、**如何解读**以及**如何复跑**。

相关：[测试与基准测试](../testing-and-benchmarks.zh-CN.md) · [内存与生命周期](memory-and-lifecycle.zh-CN.md)

## 产物（本地）

| 路径 | 内容 |
|------|---------|
| `soak_profiles/` | 完整的 **1 h** 矩阵：`tiny`、`no_typed_array`、`dart_to_js` × reset 开/关 + HTML `report/` |
| `20260722T114650Z/` | 完整的 **1 h** `js_to_dart` A/B + HTML `report/` |
| `20260722T080602Z/` | 较早的 1 h `dart_to_js` A/B（与矩阵结论相同） |
| `soak_profiles_postfix/` | 中间的多配置运行（更短 / 混合） |

每个用例保存 `soak_metrics.jsonl`（5 s 采样）、日志，以及 `report/` 下可选的 HTML。

测试框架参数（`config.txt` / `run-soak-ab.sh`）：

```text
pool_size=32  workers=32  ops_per_burst=8  metrics_sec=5  rss_factor=128  duration_sec=3600
started_utc ≈ 2026-07-22T11:46–11:48Z  (all cases exit_status=0)
```

打开图表：`soak_profiles/report/index.html`、`20260722T114650Z/report/index.html`。

---

## 执行摘要

> **2026-09-19 部分内容已被取代。** 下文中的非 fetch 增长主要是真实的
> Dart 侧泄漏：`jsCall` 会向一个无人监听的事件循环端口投递唤醒消息。
> 已在 `9634345` 中修复；参见
> [2026-09-19 更新](#update-2026-09-19--the-non-fetch-climb-was-the-event-loop-port)。
> 请将该表视为修复前状态；各配置已在 1.5.0 上复跑，见
> [2026-09-19 复跑](#re-run-2026-09-19-150)。

| 问题 | 回答 |
|----------|--------|
| 旧的 `JSValue*` / defineProperty box 泄漏是否再次出现？ | **没有** — 桥接 `allocCalls == freeCalls`；QJS 堆持平或**下降** |
| 进程 RSS 在压力下是否仍会攀升？ | **会** — 取决于路径 |
| 最健康的路径 | **`tiny` + `resetOnRelease=false`**：预热后进入**平台期**（约 +18 MiB，15 分钟后斜率约为 0） |
| 同样健康 | **`js_to_dart` + reset_off**：约 +30 MiB 后进入**平台期** |
| 最差路径 | **`dart_to_js`**：约 **+1.1–1.4 GiB/h**，QJS 持平，桥接平衡 |
| 出人意料 | **`no_typed_array` + reset_off**：约 **+1.1 GiB/h** 线性增长（无桥接分配）——并非只有 TypedArray 有问题 |
| `resetOnRelease` 对 RSS 有帮助吗？ | 作为通用解决方案**没有**：在 `tiny`/`js_to_dart` 上更差；在重负载路径上绝对末端 RSS 略低，但仍大幅攀升 |
| 真正的逻辑泄漏？ | 引擎/桥接记账方面**没有**；RSS = **Dart/原生驻留 + 碎片化 / 页面未归还 OS**，有时伴随 GC 锯齿 |

**对应用作者而言的要点：** 进程 RSS ≠ QuickJS `mallocSize`。优先采用**引擎复用，不做逐操作重置**。对高频的大块 Dart→JS 缓冲区以及混合的 “no_typed_array” 抖动（evaluate/string/map/array/createDispose），要谨慎评估 RSS 预算。在这些运行中，纯 JS→Dart TypedArray 看起来安全得多。

---

## 如何解读指标

| 字段 | 用途 |
|-------|-----|
| `rss` / `procMemory.Private_Dirty` / `Pss` | 进程驻留内存 |
| `nativeHeap.arena` / `inUse` / `free` / `mmapped` | 原生 C 分配器（`mallinfo2`）驻留内存（用于区分原生堆与 Dart 堆） |
| `fds` / `web.fetchOps` / `web.fetchBytes` | 打开的文件描述符与 HTTP fetch 吞吐计数 |
| `engines[].qjs.mallocSize` / `memoryUsedSize` | 存活的 QuickJS 堆（池内求和） |
| `engines[].dartRefs` | 引擎对应的 Dart 侧引用 |
| `bridge.allocCalls` / `freeCalls` / `allocBytes` | 原生桥接缓冲区记账 |
| `pool.resetCount` / `resetMode` | 池释放重置次数与重置模式（`none`、`soft`、`hard`） |
| `opCounts` | 按操作类型统计的总数 |
| `errors` | 必须保持为 0 |

### 泄漏 vs “虚假” RSS 增长

| 信号 | 真实保留泄漏 | 分配器 / GC / 碎片化 |
|--------|--------------------|--------------------------------|
| Σ QJS `mallocSize` | 随操作数向上增长 | 持平或下降 |
| `allocCalls − freeCalls` | 保持 ≫ 0 | ~0 |
| `dartRefs` | 无界攀升 | 稳定（或重置后为 0） |
| RSS 曲线 | 单调，几乎没有回收 | 锯齿和/或底线上移 |
| `tiny` + 无重置 | 也永远线性增长 | 预热后**进入平台期** |

---

## 结果矩阵（1 h，全部 exit 0 / errors 0）

### 汇总表

| 配置（Profile） | reset | ops | ops/s | ΔRSS | 峰值 RSS | Σ QJS malloc | 桥接余额 | 总体斜率 | 最后 20% 斜率 | >5 MiB 的下降次数 |
|---------|-------|-----|-------|------|----------|--------------|------------|---------------|----------------|--------------|
| **tiny** | **off** | 326 M | 90 600 | **+17.8 MiB** | 188 | **Δ0** (5.47) | n/a | **~0.9 MiB/h** | **~0** | 0 |
| tiny | on | 70 M | 19 462 | +269 MiB | 456 | **−16.5** | n/a | ~267 MiB/h | ~269 | 1 |
| **no_typed_array** | **off** | 52 M | 14 431 | **+1108 MiB** | 1278 | **Δ0** | 0 | ~1116 MiB/h | ~1099 | **0** |
| no_typed_array | on | 33 M | 9076 | +720 MiB | 906 | **−14.3** | 0 | ~703 MiB/h | ~761 | 1 |
| **dart_to_js** | **off** | 24 M | 6728 | **+1412 MiB** | 1629 | **Δ0** | **0** | ~1200 MiB/h | ~1245 | **337** |
| dart_to_js | on | 19 M | 5357 | +1100 MiB | 1437 | **−8.0** | **0** | ~1002 MiB/h | ~891 | 324 |
| **js_to_dart** | **off** | 4.5 M | 1239 | **+30 MiB** | 198 | **Δ0** | 0 | **~0.3 MiB/h** | **~4** | 0 |
| js_to_dart | on | 4.4 M | 1217 | +79 MiB | 330 | **−1.4** | 0 | ~0.9 MiB/h* | ~21 | 1 |

\* `js_to_dart` + reset_on：早期尖峰后斜率较低；结束时仍约为 247 MiB，而 reset_off 约为 195 MiB。

每次操作的大致进程净字节数（ΔRSS / Δops，整小时）：

| 用例 | B/op |
|------|------|
| tiny / off | ~0.1 |
| tiny / on | ~4.0 |
| no_typed_array / off | ~22 |
| no_typed_array / on | ~23 |
| dart_to_js / off | ~61 |
| dart_to_js / on | ~60 |
| js_to_dart / off | ~7 |
| js_to_dart / on | ~19 |

### `tiny` —— 健康基线（reset_off）

- 326 M 次 `evaluateTiny` 操作；QJS 总和**恒定**为 5.47 MiB；dartRefs 为 **32**。
- RSS：167 → 185 MiB；约 5 分钟后下限稳定在 **~185 MiB**。
- 15–60 分钟窗口斜率 ≈ **0**。这就是“引擎复用没问题”的通过标准。

`reset_on`（8.8 M 次重置）：预热后 QJS 缩小，但 RSS **线性增长 +269 MiB/h**——重新初始化的抖动并非没有代价。

### `js_to_dart` —— TypedArray 导出的健康表现（reset_off）

- 100% 为 `jsUint8ToDart`（测试运行器中的大小：1 KiB / 64 KiB）。
- QJS 持平；桥接 alloc/free 为 **0**（该路径可能不会像 dart→js 那样以相同方式使用计入统计的原生分配 API）。
- RSS +30 MiB 后进入**平台期**（各 15 分钟区间约为 194 MiB 且持平）。
  → **JS → Dart TypedArray 与 Dart → JS 不是同一个问题。**

`reset_on`：底线上限温和抬升（~167 → 247）；仍远好于 dart_to_js。

### `dart_to_js` —— 高频 Dart → JS 抖动

- 100% 为 `dartUint8ToJs`（1 KiB / 64 KiB / 256 KiB；`allocBytes/call` 平均约 110 KiB）。
- 桥接：**allocCalls == freeCalls**（数千万次）；QJS **Δ0**。
- RSS：锯齿（**300+** 次 >5 MiB 的下降）+ **底线上移**（按每 5 分钟最小值计，约从 179 升到 1073+ MiB）。
- reset_on **不能**解决驻留问题（仍约 1 GiB/h）；吞吐更低。

### `no_typed_array` —— 无 TypedArray 的线性增长

均匀混合（数量大致相等）：`evaluateTiny`、`invokeCached`、`stringRoundTrip`、`mapRoundTrip`、`evaluateJsonArray`、`evaluateFullArray`、`promiseMicrotask`、`createDisposeEngine`、`runGcSample`。

- **reset_off**：RSS 几乎**完全线性**（+1108 MiB），**零次**大幅下降，QJS 持平，桥接未使用。
- **reset_on**：仍然线性（约 +720 MiB），操作数更少。

因此问题**不只是**大块 TypedArray 桥接。混合的对象/字符串/数组/evaluate/createDispose 抖动同样会让进程驻留持续攀升，而 QuickJS 记账保持持平——这是 **Dart 堆 / FFI / 分配器碎片化**的强烈信号，而不是“忘了释放 JSValue*”。

---

## 解读

```text
                    ┌─────────────────────────────────────┐
                    │  Process RSS / Private_Dirty        │
                    │  (what soak plots show climbing)    │
                    └─────────────────────────────────────┘
                         ▲                ▲
           Dart + Flutter heap    glibc / arena / pages
           temporary objects      not returned to OS
                         ▲
              ┌──────────┴──────────┐
              │  Bridge copies      │  QJS live heap
              │  (alloc==free OK)   │  (flat on healthy
              │                     │   engines)
              └─────────────────────┘
```

1. **引擎记账在此构建上看起来是可靠的**，适用于上面所有 1 h 用例。
2. **RSS 的两种故障模式**（并不互斥）：
   - **锯齿 + 底线上移**（`dart_to_js`）：GC 回收大块数据；底线仍在攀升。
   - **平滑线性**（`no_typed_array` reset_off）：几乎看不到回收；进程级约 22 B/op。
3. **硬 `reinitialize` / `resetOnRelease: true`** 会清空 QJS 状态（malloc 下降），但**不会**带来免费的 RSS 收益；在 `tiny` 上它**会造成**攀升。
4. 在抖动场景下如需隔离，优先使用 **`JsResetMode.soft`**；仅在你需要完整原生重建时才使用**硬重置**——不要把它当作内存策略。
5. 生产风险取决于流量形态：
   - 大多是小规模 evaluate / JS→Dart 字节流 → 更接近**平台期**；
   - 持续的大块 Dart→JS 缓冲区或繁重的混合封送 → 请为每小时几百 MiB 到几 GiB 的 RSS 做好规划。

### 可选的后续工作

- 固定大小的 `dart_to_js`（仅 1 KiB vs 仅 256 KiB）。
- 禁用单个 `no_typed_array` 操作（二分排查 createDispose vs 字符串 vs 数组）。
- 周期性 `runGC()` + 空闲后诊断性 `malloc_trim`。
- 当 QJS 持平但 Private_Dirty 上升时，采样 `/proc/self/smaps`。

---

## 2026-09-17 更新——内存增长实际所在的位置

本页（以及 `doc/design/2026-09-16-web-apis-soak.md` 中）此前的解读
是这种攀升“看起来像 glibc 分配器碎片化”。**实际上不是。**
`jsNativeHeapUsage`（glibc `mallinfo2`，导出为 `readNativeHeapUsage()`，
现已作为 `nativeHeap` 采样写入 `soak_metrics.jsonl`）给出了答案：

| | 起始 | 运行 `web_fetch` 150 s 后 |
|---|---|---|
| 进程 RSS | 151 MB | 691 MB |
| C 堆 arena | 4 MB | **41 MB** |
| C 堆已使用 | 3 MB | **5 MB** |
| `malloc_trim(0)` 回收 | — | **24 MB** |

C 堆是持平的。所有增长都在 `malloc` 之外，也就是 **Dart 堆**。
同一运行上的 `getAllocationProfile` 显示，增长来自通用异步机制加响应体字节——
`_Closure`、`Context`、`_List`、`_Future`、`_DelayedData`、`_Uint8List`——
全部与操作数线性相关，没有一项来自 QuickJS。

### 哪个工作负载

90–150 s 运行后半段的斜率，池 32 / workers 32，`resetOnRelease=true`：

| 配置（Profile） | MB/s | B/op |
|---|---|---|
| `tiny`, `all`, `web_url`, `web_encoding`, `web_blob`, `web_streams` | ≤ 0.05 | 平台期 |
| `web_core` | 0.23 | 154 |
| `web_crypto` | 0.19 | 254 |
| `mixed_all` | 0.76 | 919 |
| **`web_fetch`** | **3.04** | **6655** |

`mixed_all` 约有 16 % 是 fetch 操作，这几乎解释了它的全部斜率：
那个触发 `RSS growth exceeded: rss=16649916416 … factor=128.0` 的 8 h 远程运行
是 fetch 问题，而不是引擎生命周期问题。它自己的计数器也印证了这一点——
QuickJS 堆逐字节恒定（`mallocSize` 665 KB、`objCount` 840），桥接
`allocCalls == freeCalls`，`dartRefs` 为 18，fd 持平。

### fetch 的哪一部分

一次只测一个操作（`SOAK_PROFILE=op:<opName>`，每个 90 s）：

| 操作 | MB/s | B/op |
|---|---|---|
| **`fetchAbort`** | **5.12** | **6654** |
| `fetchStream` | 0.26 | 546 |
| `fetchJson` | 0.18 | 269 |
| `fetchGet` | 0.13 | 186 |
| `fetchAbandoned` | 0.13 | 106 |
| `fetchUpload` | 0.12 | 214 |
| `fetchRedirect` | 0.04 | 117 |

除了 `fetchAbort`，其他都与会进入平台期的非 Web 配置处于同一区间。
**中止一个进行中的请求就是全部泄漏所在。**

另外两个对照实验，进程中完全没有 QuickJS
（`example/test/http_control_test.dart`，相同的客户端/服务器形态，每 8 个请求一个
`HttpClient`，像引擎租约一样强制关闭）：

| 对照 | ops | RSS |
|---|---|---|
| 将短响应体读到结尾（`CONTROL_MODE=read`） | 278 k | 持平 ~205 MB |
| 停止读取慢响应，取消订阅（`CONTROL_MODE=cancel`） | 43 k | 持平 ~228 MB |
| 同上，但像 fetch 宿主那样在分块之间暂停（`CONTROL_MODE=cancelpaused`） | 13 k | 持平 ~223 MB |
| **对慢响应调用 `HttpClientRequest.abort()`（`CONTROL_MODE=abort`）** | **30 k** | **150 → 1206 MB** |

三种非 abort 形态都进入平台期；abort 形态以每个请求约 40 KB 线性增长，
且进程中完全没有 QuickJS。因此这种保留属于该 SDK（Flutter 3.44.1 / Dart 3.10）上
`dart:io` 的已中止请求路径，而不是 fetch 桥接，也不是 QuickJS。取消响应体是
停止读取的廉价方式；`abort()` 不是——但 `abort()` 也是停止一个响应尚未到达的请求的唯一方式，
因此 `AbortSignal` 支持不能简单地丢弃它。

测试框架在同一操作中还有第二个独立 bug：进程内的 `/slow` 端点会继续向已经离开的
对端写入。向已中止套接字的写入既不会失败也不会完成，因此处理程序会永远挂起，每个被中止的请求
都会保留其响应图——10 k 次请求后有 6682 个存活处理程序。`_startSoakServer` 现在会监视
`response.done` 并为 `flush()`/`close()` 设置上限，从而让存活处理程序保持有界。

**对调用方的启示（2.2.1+ 之前）：** 在 1.5.0 上，`fetch` 的 `AbortController` 即使在响应头已到达后也会调用 `HttpClientRequest.abort()`，导致 `dart:io` 为每次中止保留约 40 KB 内存。
> **已在 2.2.1+（`caa8656`）中根除。** `_HttpClientFetchHandler` 现在会在 `await httpRequest.close()` 返回后标记 `headersReceived = true`，一旦响应头到达便改为直接取消响应体 `StreamSubscription` 而不再调用 `httpRequest.abort()`；详见
> [2026-12 更新（2.2.1+）](#update-2026-12-221)。

### 重新归因

```bash
cd example
# one operation at a time (SOAK_PROFILE=op:<opName>)
flutter test test/soak_stress_test.dart --timeout none \
  --dart-define=SOAK_PROFILE=op:fetchStream --dart-define=SOAK_DURATION_SEC=150 \
  --dart-define=SOAK_POOL_SIZE=32 --dart-define=SOAK_WORKERS=32

# Dart heap by class: start the run paused, then attach
flutter test test/soak_stress_test.dart --timeout none --start-paused ... &
dart run tool/heap_profile.dart <printed VM service URI> 8
dart run tool/heap_histogram.dart <printed VM service URI> 120
```

先读取 `soak_metrics.jsonl` 中的 `nativeHeap.arena` / `nativeHeap.inUse`：如果
`rss` 攀升时它们持平，就不要去 QuickJS 或分配器里找了。

## <a id="update-2026-09-19--the-non-fetch-climb-was-the-event-loop-port"></a>2026-09-19 更新——非 fetch 的内存增长来自事件循环端口

`profile=all`（不使用 Web API，因此没有 fetch）在 `75f5289` 上仍以约 28 B/op
线性增长：1 h 内从 172 → 947 MB，而 QuickJS 堆、C 堆、桥接、fd 和
`dartRefs` 都持平。

**原因。** `jsCall` 每次调用都会向运行时的 `ReceivePort` 投递 `#call`，
却没有 `jsEval` 已有的 `eventLoopActive` 检查。只有 `dispatch()` 监听该端口，
而池化的引擎从不运行它。无人监听的 `ReceivePort` 会把每条消息作为 `_DelayedData`（32 B）
缓冲在其 `_PendingEvents` 队列中。端口每个引擎只创建一次，且只在
`dispose()` 中关闭（reset 不会重新创建它），因此该队列会随引擎的生命周期增长，对池而言
就是随进程的生命周期增长。`JSInvokable.invoke`、
`evaluateJson`（它通过 `jsCall` 调用 `JSON.stringify`）以及 `callFunction`
都会经过 `jsCall`；`all` 混合平均每次操作约 0.7 次调用。

**A/B**（同一棵树，仅切换守卫；`all`，`web=none`，池 32 / workers
32，120 s 时堆快照）：

| | 移除守卫（= `75f5289`） | 有守卫（`9634345`） |
|---|---|---|
| Dart 堆上的 `_DelayedData` | **417 543，13.4 MB** | 无 |
| `_PendingEvents` | 36（≈ 每个引擎一个） | 5 |
| RSS 斜率，20–115 s | 36.5 B/op | 11.4 B/op（预热，见下文） |

约 600 k 次操作产生 417 543 条消息，× 32 B ≈ 22 B/op，与 25 B/op 的差距吻合。

**1 h 确认**（`9634345`，相同配置，`SOAK_MAX_RSS_GROWTH=0`）：

| | `75f5289` | `9634345` |
|---|---|---|
| ops / 错误数 | 25.9 M / 0 | 18.9 M / 0 |
| 300 s → 3500 s 的 RSS | 263 → 870 MB | 207 → 209 MB |
| 300–1800 s 斜率 | 655 MB/h，26.1 B/op | 2.2 MB/h，0.13 B/op |
| 1800–3500 s 斜率 | 707 MB/h，29.4 B/op | 3.2 MB/h，0.17 B/op |
| 结束 RSS / 峰值 | 947 / 947 MB | 205 / 220 MB |

经过约 5 分钟预热后，RSS 在接下来的一小时内保持在 203–211 MB 区间。

**这对 2026-07 矩阵意味着什么。** 其模式符合同一原因：
`tiny`（只做 evaluate，经过带守卫的 `jsEval`）和
`js_to_dart` 进入平台期，而会调用 JS 函数的 `dart_to_js` 和 `no_typed_array`
则攀升 1.1–1.4 GiB/h。当时所说的“碎片化 / 页面未归还”解读对这些配置而言是错误的；
下面的复跑不再攀升。

回归测试：`example/test/event_loop_port_test.dart` 在没有 `dispatch()` 运行时发起 1000 次调用，
并断言没有任何内容等待在 `port` 上（移除守卫后会看到 1001 条消息）。

### <a id="re-run-2026-09-19-150"></a>2026-09-19 复跑（1.5.0）

相同测试框架（池 32 / workers 32，`web=none`，各 10 分钟，在单一 Linux x64 宿主机上通过
用户 systemd 单元连续运行，debug 构建）。`75f5289` 和
`87a7363`（1.5.0）加载相同的原生库；只有 Dart 代码不同。
斜率是对前 300 s 之后的 RSS 做的最小二乘拟合。

| 配置（Profile） | reset | 树 | ops/s | 300 s 时 RSS → 结束 | 斜率 | 错误数 |
|---|---|---|---|---|---|---|
| `all` | on | `75f5289` | 5127 | 244 → 307 MB | 573 MB/h，**31 B/op** | 0 |
| `all` | on | 1.5.0 | 5348 | 208 → 222 MB | 37 MB/h，1.9 B/op | 0 |
| `no_typed_array` | off | 1.5.0 | 6733 | 206 → 212 MB | 99 MB/h，4.1 B/op | 0 |
| `no_typed_array` | on | 1.5.0 | 5451 | 204 → 208 MB | 51 MB/h，2.6 B/op | 0 |
| `dart_to_js` | off | 1.5.0 | 13069 | 220 → 212 MB | 18 MB/h，0.4 B/op | 0 |
| `tiny` | on | 1.5.0 | 21423 | 197 → 200 MB | 44 MB/h，0.6 B/op | 0 |

- `no_typed_array` 和 `dart_to_js` 在 2026-07 曾攀升 1.1–1.4 GiB/h
  （每 10 分钟约 190–230 MB）。在 1.5.0 上，它们结束时与 300 s 时的值相差不到 10 MB。
  剩余斜率是 10 分钟窗口内的预热；上面 1 h 的 `all`
  运行在约 5 分钟后稳定在 2–3 MB/h。10 分钟无法排除缓慢漂移；在依赖某个配置的持平曲线之前，请先跑 1 h。
- `resetOnRelease`（硬重置）不再抬高 RSS（`tiny` +3 MB，
  `no_typed_array` 208 vs 未重置时 212 MB），但仍会损失吞吐：
  `no_typed_array` 上 −19 %。2026-07 的 `tiny` + reset 增长（+269 MiB/h）
  早于 1.2.2，该版本停止了每次重建时为每个上下文分配类 id；这很可能是原因，但这里未重新验证。
- 每次运行中 C 堆 arena 都保持在 14–27 MB。

上面的“执行摘要”和“结果矩阵”部分描述的是 1.5.0 之前的状态；请将其作为历史阅读。

---

## <a id="update-2026-12-221"></a>2026-12 更新（2.2.1+）——根除 `fetchAbort` RSS 泄漏与 v2.2.1+ 热路径实测验证

### `fetchAbort` 根因与修复

在上面的 2026-09-17 归因中，`op:fetchAbort` 曾以 **5.12 MB/s** 线性攀升（`dart:io` 每次中止请求保留约 40 KB），而直接取消响应流订阅的对照实验（`CONTROL_MODE=cancel` / `cancelpaused`）则平稳停留在 ~223–228 MB 平台期。

排查 `lib/src/web/src/fetch_host.dart`（`_HttpClientFetchHandler.call`）定位到两个根因：

1. **响应头到达后仍无条件调用 `httpRequest.abort()`**：即使 `final response = await httpRequest.close()` 已经返回响应头，`request.onAbort.then((_) => httpRequest.abort())` 监听依然生效。由于 `op:fetchAbort` 在 `/slow` 流式响应开始后 5–24 ms 触发中止（此时响应头早已到达），宿主调用了触发 `dart:io` 内存保留路径的 `HttpClientRequest.abort()`，而非仅取消 `HttpClientResponse` 流订阅。
2. **无界 `drain<void>()` 与重定向跳点闭包滞留**：被丢弃的重定向响应或中止后迟到的响应调用了 `response.body.drain<void>()`（会继续拉取未读响应体字节而非立即取消订阅），且多跳重定向在 `operation.abort` 上累积了旧跳点的 `HttpClientRequest` 引用。

**修复（`caa8656`）**：

- `_HttpClientFetchHandler` 在 `await httpRequest.close()` 返回后立即标记 `headersReceived = true`，并为每一跳使用在 `finally` 中解绑的独立中止监听。若 `AbortSignal` 在响应头到达**之前**（DNS/TCP 建连或请求体上传阶段）触发，仍立即调用 `httpRequest.abort()` 中断连接；一旦响应头已到达，中止回调直接返回而不再调用 `httpRequest.abort()`，交由 `_FetchHost` 干净取消响应体 `StreamSubscription`。
- 所有未交付给 JS 的响应体（中止后迟到响应、`redirect: 'error'`、重定向中间跳响应体、超出 `maxRedirects`）统一改用 `_discardBody`（`listen` 后立即 `cancel()`）替代无界 `drain<void>()`。

### 实测验证矩阵（60 s 压测 + 15 s 冷却，Linux x64 debug 原生库）

测试框架参数：`poolSize=4`、`workers=16`、`opsPerBurst=8`、`SOAK_DURATION_SEC=60`、`SOAK_COOLDOWN_SEC=15`，基于 `584ca57` 构建的 Linux x64 debug 原生库（`flutter test test/soak_stress_test.dart`）。

| 工作负载 | 重置模式 | 操作数 (60 s) | Ops/s | 错误数 | 起始基线 RSS | 30 s 时 RSS | 峰值 RSS | 冷却后 RSS | `nativeHeap` (`arena` / `inUse`) | Σ QJS `mallocSize` | `dartRefs` (4 引擎) | FDs (结束 / 基线) | 桥接 (`alloc == free`) |
|----------|----------|--------------:|------:|-------:|-------------:|------------:|---------:|-----------:|---------------------------------:|-------------------:|--------------------:|------------------:|-----------------------:|
| `op:fetchAbort`（`SOAK_FETCH_STUB=1`） | `hard` | 14,464 | 241.1 | 0 | 124.33 MiB | 185.89 MiB | 195.84 MiB | **193.29 MiB** | 8.32 / 5.49 MiB | 2,644.6 KiB | `[18, 18, 18, 18]` | 91 / 91 | 0 / 0 |
| `op:fetchAbort`（真实本地回环 `HttpClient`） | `hard` | 13,461 | 224.3 | 0 | 126.10 MiB | 232.75 MiB | 246.41 MiB | **236.04 MiB** | 13.64 / 5.99 MiB | 2,644.6 KiB | `[18, 18, 18, 18]` | 91 / 92 | 0 / 0 |
| `mixed_all`（核心 + Web L0/L1/L2 真实 HTTP） | `soft` | 51,001 | 850.0 | 0 | 126.49 MiB | 230.61 MiB | 240.41 MiB | **228.99 MiB** | 19.56 / 7.27 MiB | 2,644.7 KiB | `[18, 18, 18, 18]` | 91 / 92 | 22,729 / 22,729 |
| `isolate_churn`（`JsIsolateRuntime` + 32 KiB IPC + `webApis`） | `hard` | 38,697 | 645.0 | 0 | 124.34 MiB | 235.72 MiB | 246.59 MiB | **233.95 MiB** | 46.02 / 6.54 MiB | 1,038.2 KiB | `[7, 7, 7, 7]` | 91 / 91 | 38,697 / 38,697 |
| `v2_all`（全部五类 v2.2.1+ 热路径） | `hard` | 156,942 | 2,615.7 | 0 | 124.54 MiB | 222.44 MiB | 230.13 MiB | **226.21 MiB** | 28.93 / 5.50 MiB | 1,038.7 KiB | `[7, 7, 7, 7]` | 91 / 91 | 12,347 / 12,347 |

核心结论：

1. **原 5.12 MB/s `fetchAbort` 泄漏已彻底根除**：修复前 13,461 次真实 `fetchAbort` 会额外滞留约 538 MB 内存（总 RSS 突破 665+ MB）。引入 `headersReceived` 守卫后，真实 HTTP `op:fetchAbort` 峰值仅为 **246.41 MiB**，15 s 冷却后回落至 **236.04 MiB**（仅比 30 s 预热水位高 3.29 MiB），且所有回环套接字在冷却后完全归还至基线（**91 vs 92 FDs**）。进程内桩对照（`SOAK_FETCH_STUB=1`，14,464 次操作）冷却后稳定在 **193.29 MiB**（**91 / 91 FDs**）。
2. **`mixed_all` + `JsResetMode.soft` 平稳进入平台期**：51,001 次混合操作（含 5,905 次真实 `fetch` 请求——其中 847 次 `fetchAbort`、808 次 `fetchAbandoned`——及 28.0 MB 流式数据）零错误完成，冷却后 RSS（**228.99 MiB**）甚至低于 30 s 时的水位（**230.61 MiB**），桥接 `allocCalls == freeCalls == 22,729`，文件描述符零增长（**91 / 92**）。
3. **`JsIsolateRuntime` 高频起停与预编译 Web API（`isolate_churn`）**：60 s 内完成 **38,697** 次完整后台 Isolate 创建 / `eval` / 周期性 `close()`+重开 / `dispose()` 循环（含预编译 `JsWebApis.standard()` 字节码缓存注入、双向 `32 KiB` `TransferableTypedData` 零拷贝传输及非零偏移 `Float64List` 子视图校验），吞吐达 **645.0 次 Isolate 生命周期/秒**，冷却后 RSS **233.95 MiB**（低于 30 s 时的 235.72 MiB），`nativeHeap.inUse` 稳定在 **6.54 MiB**（验证 worker 退出时 `releaseIsolateNativeScratch()` 完整释放每线程原生缓冲区），FDs **91 / 91**。
4. **v2.2.1+ 全热路径组合（`v2_all`）**：156,942 次操作（`hostCallbacks` 37,417、`wireNested` 37,755、`evalCacheChurn` 34,943、`vmHot` 34,480、`isolateChurn` 12,347）稳定在 **2,615.7 ops/s**，0 错误，`nativeHeap.inUse` 仅 **5.50 MiB**，空闲引擎 `dartRefs` 恒为 **7**，冷却后 RSS 为 **226.21 MiB**。

---

## 测试说明

使用 **Flutter 的测试框架**（插件原生库）。这些 FFI 插件测试**不要**使用裸 `dart run`。

### 前置条件

```bash
cd /path/to/flutter_qjs_next
cd example && flutter pub get && cd ..
```

RSS / `/proc` 指标假定为 Linux 桌面环境。

### 快速冒烟（约 30 s）

```bash
cd example
flutter test test/soak_stress_test.dart
```

`soak_stress_test.dart` 已标记 `@Tags(['soak'])`，且在未传入 `SOAK_DUMP_DIR` 时默认使用 `Directory.systemTemp` 下的自动清理临时目录，运行冒烟测试绝不会污染 git 工作树。

### 复现本地矩阵

```bash
# 传统 1 h 矩阵 — 对应 soak_profiles/
scripts/run-soak-ab.sh \
  --full-test \
  --profiles tiny,no_typed_array,dart_to_js \
  --duration 3600 \
  --rss-factor 128 \
  --output /tmp/soak_profiles

# v2.2.1+ 与 Web API 软重置 + 冷却期验证
scripts/run-soak-ab.sh \
  --full-test \
  --profiles mixed_all,v2_all,isolate_churn \
  --reset-mode soft \
  --duration 300 \
  --cooldown 30 \
  --rss-factor 128 \
  --output /tmp/soak_v2_verify
```

### 单配置 A/B

```bash
scripts/run-soak-ab.sh --profile tiny --duration 3600 --rss-factor 128 --output /tmp/soak_tiny --plot
scripts/run-soak-ab.sh --profile v2_all --reset-mode ab --duration 600 --cooldown 30 --output /tmp/soak_v2_ab --plot
```

可用配置：
- 核心 / 传统：`all`、`tiny`、`no_typed_array`、`dart_to_js`、`js_to_dart`、`typed_array`
- v2.2.1+ 热路径：`host_callbacks`、`wire_nested`、`eval_cache_churn`、`vm_hot`、`isolate_churn`、`v2_all`
- Web API：`web_core`、`web_url`、`web_encoding`、`web_blob`、`web_streams`、`web_crypto`、`web_fetch`、`web_all`、`mixed_all`
- 单操作定向：`op:<opName>`（如 `op:fetchAbort`、`op:isolateChurn`）

### 绘制已有转储

```bash
scripts/run-soak-ab.sh --plot-only /tmp/soak_v2_verify
# 或
python3 scripts/plot-soak-metrics.py --root /tmp/soak_v2_verify --output /tmp/soak_v2_verify/report
python3 scripts/plot-soak-metrics.py path/to/soak_metrics.jsonl -o report.html
```

打开 `…/report/index.html`（Chart.js CDN）。报告绘制 RSS/PSS、原生 C 堆（`nativeHeap.arena` / `inUse` / `free` / `mmapped`）、打开的 `fds`、吞吐量、Web `fetchOps` / `fetchBytes`、QJS 堆、池统计、桥接计数器以及操作/桥接热力图。

### 常用参数

| 参数 | 含义 |
|------|---------|
| `--profile NAME` / `--profiles CSV` | 单个配置或逗号分隔的多配置列表 |
| `--reset-mode MODE` | `none`、`soft`、`hard` 或 `ab`（对比 `none` 与 `hard`，默认） |
| `--duration SEC` | 每个用例的压测时长 |
| `--cooldown SEC` | 压测结束后的 GC / 套接字回收冷却期（`SOAK_COOLDOWN_SEC`） |
| `--fetch-stub` | 使用进程内桩响应 `fetch`（`SOAK_FETCH_STUB=1`） |
| `--rss-factor N` | RSS 限制 / 停止启发式系数（1 h 运行常用 128） |
| `--output DIR` | 产物根目录 |
| `--plot` / `--no-plot` | HTML 报告开关 |
| `--full-test` | 多配置矩阵（默认开启绘图） |

参见 `scripts/run-soak-ab.sh --help` 以及每次运行的 `config.txt`。

### 运行后检查什么

1. `summary.tsv` —— 所有 `exit_status=0`。
2. 每个 `**/soak_metrics.jsonl` 的最后一个采样：
   - `errors == 0`
   - 如使用桥接：`bridge.allocCalls == bridge.freeCalls`
   - 冷却后 `nativeHeap.inUse` 与 `fds` 持平
   - Σ `engines[].qjs.mallocSize` 与 `dartRefs` 不随时间无界增长
3. RSS：基线 / 30 s+ 预热后 / 峰值 / 冷却后；后段窗口斜率（HTML 报告或 JSONL 脚本）。
4. 对比同一配置下不同 `resetMode`（`none` vs `soft` vs `hard`）。

### 回归判定启发式

| 检查 | 通过条件 |
|-------|---------|
| 正确性 | `errors=0`，退出码 0 |
| 桥接 | TypedArray / Isolate 路径上 `allocCalls == freeCalls` |
| 原生堆与 FD | `nativeHeap.inUse` 有界；冷却后 `fds` 回落至起始基线 |
| QJS 与句柄 | 空闲引擎上 Σ `mallocSize` 与 `dartRefs` 稳定 |
| RSS 基线 | **`tiny` + reset_off**、**`mixed_all` + soft** 与 **`v2_all`**：预热后进入平台期；冷却后 RSS 贴近预热水位 |

不要在没有 QJS/桥接/`nativeHeap` 上下文的情况下，仅凭绝对的 `dart_to_js` RSS 判定构建失败——宿主分配器和 Dart GC 时机各有不同。

### 短时单元 / 桥接测试

```bash
cd example
flutter test test/bridge_diagnostics_test.dart
flutter test test/bridge_counter_benchmark_test.dart
flutter test test/leak_and_stress_test.dart
flutter test test/typed_array_test.dart
```

---

## 本分析变更记录

| 日期（UTC） | 数据集 | 备注 |
|------------|---------|------|
| 2026-07-22 | `soak_profiles_postfix` | 中间结果；tiny/reset_off 健康 |
| 2026-07-22 | `20260722T080602Z` | 1 h dart_to_js A/B；锯齿 + 底线上移 |
| 2026-07-22 | **`soak_profiles/`** | 完整的 1 h tiny / no_typed_array / dart_to_js；**无 TA 的 no_typed_array 也线性增长** |
| 2026-07-22 | **`20260722T114650Z/`** | 完整的 1 h js_to_dart；**reset_off 进入平台期** |
| 2026-09-17 | `profile=all`、`web_fetch`、`op:<name>` | C 堆持平；fetch 增长归因至 `dart:io` `HttpClientRequest.abort()`（见 2026-09-17 更新） |
| 2026-09-19 | `profile=all` 1 h，`75f5289` vs `9634345` + 带堆快照的 150 s A/B | 非 fetch 增长是 `jsCall` 在无人监听的事件循环端口上排队；已修复，稳定在 ~207 MB 的平台期 |
| 2026-09-19 | 1.5.0 上各 10 min：`all`（A/B 对比 `75f5289`）、`no_typed_array` ±reset、`dart_to_js`、`tiny` + reset | 2026-07 的攀升已消失；硬重置损失的是吞吐而非 RSS（见 2026-09-19 复跑） |
| 2026-12-26 | 2.2.1+ (`584ca57`)：`op:fetchAbort`（桩与真实 HTTP）、`mixed_all`（`soft`）、`isolate_churn`、`v2_all`（60 s + 15 s 冷却） | 响应头到达后跳过 `HttpClientRequest.abort()` 彻底根除 5.12 MB/s 泄漏；新增 v2.2.1+ 桥接/VM/Isolate 热路径配置全部零错误、零 FD/原生泄漏进入平台期 |
