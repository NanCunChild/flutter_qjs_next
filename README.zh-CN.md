# flutter_qjs_next

[English](README.md) · **简体中文**

通过 `dart:ffi` 为 [QuickJS](https://github.com/bellard/quickjs) 提供 Flutter / Dart 绑定。

- 内嵌 QuickJS **2026-06-04**
- 平台：**Android、iOS、macOS、Linux、Windows**（不支持 Web——仅原生 FFI）
- 干净、无 FFI 的 **2.x** 公共 API（`package:flutter_qjs_next/flutter_qjs_next.dart`）以及可选的诊断入口（`package:flutter_qjs_next/diagnostics.dart`）
- 从 1.x 升级？参见[迁移指南：1.x 到 2.0.0](doc/wiki/guides/migration-1-x-to-2-0.zh-CN.md)（支持 `dart fix --apply`）

## 安装

```bash
flutter pub add flutter_qjs_next
```

```dart
import 'package:flutter_qjs_next/flutter_qjs_next.dart';
// Optional low-level diagnostics / telemetry / native memory helpers:
// import 'package:flutter_qjs_next/diagnostics.dart';
```

## 快速开始

```dart
import 'package:flutter_qjs_next/flutter_qjs_next.dart';

void main() {
  final js = createJsRuntime(
    callTimeout: const Duration(seconds: 5), // recommended for untrusted scripts; null/Duration.zero = off
    // memoryLimit defaults to 64 MiB; use 0 for unlimited
  );

  try {
    final value = js.eval('Math.trunc(Math.random() * 100)');
    print(value); // e.g. 42 (throws JsError on JS exception)
  } on JsError catch (e) {
    print('JS error (${e.code}): ${e.message}');
  } finally {
    js.dispose(); // always dispose — frees native heap + channel maps
  }
}
```

### 限制

| 参数 | 含义 | 默认值 |
|-----------|---------|---------|
| `stackSize` | JS 栈大小，单位为字节（`kDefaultJsStackSize`：Windows 上 256 KiB，其他平台 1 MiB） | 平台默认值 |
| `callTimeout` | 在最外层引擎调用中，经过该 `Duration` 的实际耗时 JS 工作后中断——**每次调用**，而非跨异步块累计（`null` / `<= Duration.zero` = 关闭） | 关闭 |
| `memoryLimit` | 堆限制，单位为字节（`0` = 无限制） | **64 MiB** |

每个 `createJsRuntime()` / `QuickJsRuntime()` 都是**独立的** QuickJS 引擎（拥有自己的堆和通道；事件循环 `ReceivePort` 仅在调用 `dispatch()` 时才惰性创建）。仅在需要隔离时才创建多个；否则复用单个运行时或使用池。

对于工作 isolate 引擎（`JsIsolateRuntime`），使用 `wallDeadline` 作为整次运行的截止时间，使用 `executionBudget` 作为跨 await 的累计 JS 时间，并使用 `interrupt()` / `terminate()` 进行宿主驱动的取消。参见[运行时 API](doc/wiki/api/runtime.zh-CN.md#jsisolateruntime)。

### 多引擎池

```dart
final pool = JsRuntimePool(
  maxSize: 4,
  config: const JsRuntimePoolConfig(
    callTimeout: Duration(seconds: 3),
    // default: resetMode JsResetMode.none (warm reuse).
    // multi-tenant: prefer soft; hard only when soft is not enough
    // resetMode: JsResetMode.soft,
  ),
);
final out = await pool.withRuntime((js) async {
  return js.eval('1 + 1');
});
pool.dispose();
```

生产环境（池大小、软重置、`evalJson` / TypedArray、进程 RSS）：
参见**[生产检查清单](doc/wiki/guides/production-checklist.zh-CN.md)** 和
`example/lib/production_tenant_worker.dart`。

引擎 id（`engineInstanceId`）包含 isolate 哈希（`qjs-<isolate>-<serial>-<us>`），因此并行 isolate 不会在通道映射中发生冲突。

### Web API

每个引擎都会获得定时器、`queueMicrotask`、`console`、`performance`、`structuredClone`、`atob`/`btoa` 以及 `crypto` 随机值。标准库（`URL`、流、`Headers`/`Request`/`Response`、`crypto.subtle` 等）和 `fetch` 是可选的——在 `QuickJsRuntime` 和 `JsIsolateRuntime` 上均如此：

```dart
final js = createJsRuntime(
  webApis: JsWebApis.standard(
    fetch: JsFetchOptions(allowUrl: (url) => url.host == 'api.example.com'),
  ),
);
```

或者指定单个模块——`const JsWebApis(modules: {JsWebModule.url})` 只安装 URL 解析，不安装其他内容。有些功能需要第二个模块，且不会被自动引入：`response.blob()` / `formData()` 需要 `JsWebModule.blob`，`TextEncoderStream` 需要 `JsWebModule.encoding`。模块是功能上的拆分，而不是沙箱；网络访问由 `JsFetchOptions` 控制。

演练：**[配方：选择 Web API](doc/wiki/recipes/choosing-web-apis.zh-CN.md)**。
参考（模块表、各模块成本、偏差）：
**[Web API](doc/wiki/api/web-apis.zh-CN.md)**。

### Dart ↔ JS 桥接

```dart
js.onMessage('log', (args) {
  print(args); // typically a List or Map decoded from JSON
});
```

```js
sendMessage('log', JSON.stringify([1, 2, 3]));
```

使用 `js.hasChannel('log')`、`js.registeredChannels` 和 `js.removeChannel('log')` 在运行时上检查或注销通道。如果通道名称和负载来自用户脚本，应将其视为不可信。

### TypedArray / 二进制

`TypedData`（例如 `Uint8List`）通过批量缓冲区路径映射到 JS TypedArray。  
`ByteBuffer` 映射到 `ArrayBuffer`。  
在 `2.2.0+` 中，顶层与嵌套在临时对象/数组内独占持有的 JS TypedArray / ArrayBuffer（`>= 16 KiB`）均直接**零拷贝**移交所有权给 Dart GC；Dart→JS TypedArray 采用融合帧内联（`<= 2 KiB`）与有界外部 + 原生大块缓冲池（`<= 16 MiB`，`2.2.1` 统一回收 QuickJS 大块及移交 `QJS_STEAL_LIBC` 内存并引入 LRU 淘汰）；`QuickJsRuntime` 上直接 `eval()` 采用单次 FFI 二进制线缆编解码，在大数组与大对象上均已快于 `evalJson()`；`2.2.1` 进一步融合了 JS→Dart 宿主回调参数/返回值封送、批量化 `executePendingJobs()` 并合并 `dispatch()` 唤醒；内嵌 QuickJS 同步引入独立维护的 Tier 1 + Tier 2 VM 快路径（`cxx/quickjs/qjs_opt_vm.h`）（在 `JsIsolateRuntime` 上仍推荐使用 `evalJson` / `evalJsonBatch` 以单条 JSON 字符串跨 isolate 传输）。

### 事件循环 / Promise

定时器和 `fetch` 回调会运行它们自己的微任务检查点；对于 `eval()` 返回的 Promise，使用 `awaitPromise()` 等待（或者为长期运行的 native/异步通知循环调用 `dispatch()` / `stopDispatch()`）：

```dart
final value = await js.awaitPromise(
  js.eval('Promise.resolve(42)'),
  timeout: const Duration(seconds: 5),
);

// Drain Promise microtasks / jobs manually when autoExecutePendingJobs is false:
js.executePendingJobs(); // or executePendingJob() once per job
js.hasPendingJobs;
```

#### `autoExecutePendingJobs`（`QuickJsRuntime`）

默认值为 **`true`**：在 `eval`、`evalJson`、`evalBytecode` 和 `evalRaw` 之后，运行时会通过 `executePendingJobs()` 自动清空 QuickJS 任务队列（Promise 反应 / 微任务）。

影响：

- 调度 Promise 的同步脚本通常无需额外手动排空即可完成。
- 调用顺序 / 时机可能与仅在你自己调用 `dispatch()` / `executePendingJobs()` 时才运行任务的引擎不同。
- 当存在待处理任务时，上述每个入口点之后都会有一小段开销。

当你需要显式控制或尽量少的调用后工作时，请禁用：

```dart
final js = createJsRuntime(autoExecutePendingJobs: false);
// or mutate on an existing QuickJsRuntime:
js.autoExecutePendingJobs = false;
```

当 `autoExecutePendingJobs: false` 时，在异步 JS 之后自行排空任务（`executePendingJobs()`、`dispatch()` 或 `awaitPromise()`）。

### 内存 / GC / 诊断

```dart
js.runGC();
final m = js.getMemoryUsage();     // JsMemoryUsage? (26-field QuickJS heap breakdown)
final r = js.getResourceUsage();   // JsResourceUsage? (O(1) live memory + OS thread CPU)
```

对于进程级 C 堆统计、桥接计数器以及底层传输原语，请导入 `package:flutter_qjs_next/diagnostics.dart`（`readNativeHeapUsage()`、`trimNativeHeap()`、`readBridgeStatsReport()`、`JsTypedArrayTransfer.of(...)`、`js.debugReferenceCount`）。`JsRef` 直接从 `package:flutter_qjs_next/flutter_qjs_next.dart` 导出。

默认**堆限制为 64 MiB**（`memoryLimit: 0` 表示无限制）。始终调用 **`dispose()`**，以便释放原生 `JSRuntime` / `JSContext`、`ReceivePort` 和通道映射。

### 日志

```dart
JsLogger.level = JsLogLevel.debug;
JsLogger.handler = (level, message, error) { /* ... */ };
```

### 从 1.x 升级

`2.0.0` 移除了所有已弃用的 1.x 兼容桶文件（`flutter_qjs.dart`、`quickjs/quickjs_runtime2.dart`、`quickjs/ffi.dart` 等）以及旧版包装器（`getJavascriptRuntime`、`JsEvalResult`、`evaluate*`、`handlePromise`、`timeout:` ms、`FlutterQjsLogger` 等）。

推荐的升级路径：先升级到 `1.7.0`，运行 `dart fix --apply`，解决剩余的 `deprecated_member_use` 警告，然后再升级到 `2.0.0`——或者参考**[迁移指南：1.x 到 2.0.0](doc/wiki/guides/migration-1-x-to-2-0.zh-CN.md)** 中完整的符号与行为变更日志直接迁移。

## 文档

完整包 wiki：**[doc/wiki/](doc/wiki/README.zh-CN.md)**

| | |
|--|--|
| 从这里开始 | [入门](doc/wiki/getting-started.zh-CN.md) · [概念](doc/wiki/concepts.zh-CN.md) |
| API | [API 参考](doc/wiki/api/overview.zh-CN.md) · [运行时](doc/wiki/api/runtime.zh-CN.md) · [桥接](doc/wiki/api/bridge.zh-CN.md) |
| 指南 | [**迁移 1.x → 2.0**](doc/wiki/guides/migration-1-x-to-2-0.zh-CN.md) · [**生产检查清单**](doc/wiki/guides/production-checklist.zh-CN.md) · [安全](doc/wiki/guides/security.zh-CN.md) · [性能](doc/wiki/guides/performance.zh-CN.md) |
| 配方 | [Hello eval](doc/wiki/recipes/hello-evaluate.zh-CN.md) · [异步桥接](doc/wiki/recipes/async-bridge.zh-CN.md) · [池](doc/wiki/recipes/multi-tenant-pool.zh-CN.md) |
| 运维 | [FAQ](doc/wiki/faq.zh-CN.md) · [故障排查](doc/wiki/troubleshooting.zh-CN.md) · [测试](doc/wiki/testing-and-benchmarks.zh-CN.md) |

## 示例应用

参见 `example/` 获取完整的 Flutter 演示（AJV、类型化数组等）。

```bash
cd example && flutter run
```

## 基准测试

**使用 Flutter 的测试框架**（它能正确加载插件原生库）。
**不要**在此包上直接使用 `dart run`：在较新的 Dart SDK 上，独立编译 `dart:ffi` 回调（`Pointer.fromFunction`）可能会在任何代码运行前导致编译器崩溃。

```bash
cd example
# default: 8 RNG seeds → mean ± σ (us/op; buffers also MiB/s)
flutter test test/benchmark_test.dart

# adjust repeats (1 = single seed, faster smoke)
flutter test test/benchmark_test.dart --dart-define=BENCH_RUNS=3
flutter test test/benchmark_test.dart --dart-define=BENCH_RUNS=1

# base seed (used when BENCH_RUNS=1, or to extend seeds when runs>8)
flutter test test/benchmark_test.dart --dart-define=BENCH_SEED=464037
```

共享逻辑：`example/lib/benchmark_runner.dart`
（`runFlutterQjsBenchmarkSuite` / `runFlutterQjsBenchmarks`）。

覆盖范围：

1. 热路径：极小的 `eval` 和缓存的 `JsInvokable.invoke`
2. 字符串 / 小 `Map` 的 Dart↔JS 恒等往返
3. 缓冲大小阶梯（1 KiB / 64 KiB / 1 MiB / 16 MiB），用于自有 TypedArray 路径
4. 双向的 TypedArray 变体与带非零偏移的视图
5. 在数组和对象负载上对比 `evalJson` 与完整 `eval`（深度 jsToDart）
6. QuickJS VM 热循环、JS→Dart 宿主回调（基础类型、字符串、对象、TypedArray）、批量 Promise 任务排空与原生 Web UTF-8 编解码（`TextEncoder`/`TextDecoder`）
7. 多随机种子均值 ± σ、中位数与 p95（`kBenchmarkDefaultSeeds`，默认 **8** 次运行），以及用于跨提交比较的操作系统 /
   CPU / 可执行文件横幅

交互选项：

```bash
cd example && flutter run
# tap "Run Benchmarks" (same 8-run suite as the test default)
```

`benchmark/flutter_qjs_benchmark.dart` 仅在误用 `dart run` 调用时打印这些说明。

### 与 `flutter_qjs` 基线的性能对比

将最新 **`flutter_qjs_next` 2.2.1（`795291b`）** 对照原始
**`flutter_qjs` 基线（`3261eb4`）**，使用相同的 **`BENCH_RUNS=32`** 32 种子
套件（`length=10000`、`iterations=40`）。`2.0.0`、`2.1.0`、`2.2.0`、`1.5.0` 等历史版本的完整多版本对比见
[性能文档](doc/wiki/guides/performance.zh-CN.md#multi-version-benchmarks)。`3261eb4` 对照组使用兼容性运行器：由于其 16 MiB JS→Dart 用例无法完成实用的多种子运行，该用例被省略；其 1 MiB JS→Dart 稳态用例使用两次迭代而非二十次。

**测试环境**

- **CPU**：Intel(R) Core(TM) Ultra 7 155H（22 个逻辑 CPU，x86_64）
- **操作系统 / 内核**：Arch Linux（`795291b` 为 `Linux 7.3.9-arch1-1 #1 SMP PREEMPT_DYNAMIC`；同一主机上 `3261eb4` 为 `Linux 7.1.3-arch1-3`）
- **SDK / 测试框架**：Flutter `3.44.1`（stable），Dart `3.12.1`，`flutter_tester`（Debug 原生 `.so` 用于同条件对比，另附 `2.2.1` Release `-O3` 原生 `.so` 数据）
- **运行**：`BENCH_RUNS=32`（32 个固定 RNG 种子，原始归档含均值 / 中位数 / p95；同期 `native memcpy` 1 MiB 为 Debug `28.1` / Release `31.9 us/op`，16 MiB 为 Debug `755.5` / Release `889.8 us/op`）

| 场景 | `flutter_qjs` `3261eb4` (Debug, us/op) | `2.2.1` `795291b` (Debug, 均值 / 中位数 us/op) | `2.2.1` `795291b` (Release `.so`, 均值 / 中位数 us/op) | 对比 `3261eb4` 加速比 (Debug) |
|----------|---------------------------------------:|-----------------------------------------------:|-------------------------------------------------------:|-----------------------------:|
| eval 微型（`1+1`，自动任务开 / 关） | 4.1 | **0.7 / 0.7**（med 0.6 / 0.6） | **0.2 / 0.2**（med 0.2 / 0.2） | **5.9×** |
| eval 唯一微型（未命中缓存编译+执行） | — | **4.0**（med 3.8） | **1.1**（med 1.0） | — |
| evalJson 小对象（`{a:1,b:"x"}`） | — | **5.1**（med 4.7） | **1.6**（med 1.2） | — |
| host 调用 `(a,b)=>a+b` | 2.4 | **0.3**（med 0.2） | **0.2**（med 0.1） | **8.0×** |
| 字符串 Dart→JS→Dart | 3.2 | **0.5**（med 0.4） | **0.3**（med 0.2） | **6.4×** |
| 小 Map Dart→JS→Dart | 21.1 | **6.1**（med 5.3） | **3.4**（med 2.4） | **3.5×** |
| Dart `Uint8List`→JS (1 MiB) | 141.6 | **34.6**（med 29.8，`33.6 GiB/s`） | **33.6**（med 32.5，`30.8 GiB/s`） | **4.1×** |
| Dart `Uint8List`→JS (16 MiB) | 16102.4 | **817.9**（med 747.5，`21.4 GiB/s`） | **948.1**（med 934.0，`17.1 GiB/s`） | **19.7×** |
| Dart `Float64List`→JS (10k) | 1863.5 | **3.1**（med 2.8，`27.0 GiB/s`） | **2.2**（med 1.9，`40.7 GiB/s`） | **601×** |
| eval 大数组（直接 jsToDart） | 3004.1 | **1301.2**（med 1261.0） | **371.8**（med 358.8） | **2.3×** |
| eval 大对象（直接 jsToDart） | 5934.5 | **913.1**（med 885.1） | **372.7**（med 355.3） | **6.5×** |
| JS `Uint8Array`→Dart (1 KiB) | 602.7 | **1.3**（med 1.2） | **0.4**（med 0.3） | **464×** |
| JS `Uint8Array`→Dart (64 KiB) | 47392.2 | **8.8**（med 8.3） | **8.0**（med 7.4，`8.5 GiB/s`） | **5385×** |
| JS `Uint8Array`→Dart (1 MiB) | 975550.7 | **145.0**（med 116.6，`8.6 GiB/s`） | **132.6**（med 104.5，`9.6 GiB/s`） | **6728×** |
| JS 新建 `Uint8Array`→Dart (16 MiB) | — † | **1092.3**（med 1034.5，`15.5 GiB/s`） | **1158.0**（med 1241.7，`13.8 GiB/s`） | 零拷贝移交 + 原生大块池 |
| 固定 JS `Uint8Array`→Dart (1 MiB) | — † | **168.2**（med 149.3，`6.7 GiB/s`） | **155.4**（med 137.4，`7.3 GiB/s`） | 统一有界池 |
| 固定 JS `Uint8Array`→Dart (16 MiB) | — † | **1325.2**（med 1295.3，`12.4 GiB/s`） | **1375.5**（med 1341.4，`11.9 GiB/s`） | 16 MiB 单槽大块 |
| 嵌套 `{data: Uint8Array}`→Dart (1 MiB) | — † | **128.1**（med 106.9，`9.4 GiB/s`） | **123.4**（med 97.2，`10.3 GiB/s`） | 嵌套零拷贝移交 |
| JS `Float64Array`→Dart (10k) | 7844.7 | **14.6**（med 14.3） | **13.1**（med 12.7，`6.0 GiB/s`） | **537×** |
| JS `Uint8ClampedArray`→Dart（偏移） | 22206.8 | **4.5**（med 4.1） | **4.6**（med 3.9，`8.0 GiB/s`） | **4935×** |
| QJS VM：`Array.push` / `dict[k]++` (10k) | — | **1162.5 / 1247.2** | **257.7 / 386.1** | Tier 1 + 2 VM |
| JS→Dart 宿主回调 ×200（2 int / 对象） | — | **89.8 / 449.1**（med 78.7 / 407.7） | **50.5 / 225.7**（med 41.2 / 182.3） | 融合 `js_channel` |
| JS→Dart 宿主回显 ×200（字符串） | — | **124.4**（med 103.8） | **67.7**（med 52.8） | 零 FFI 字符串参数 |
| JS→Dart 宿主回调 ×50（`Uint8Array` 4K） | — | **46.8**（med 43.8，`4.5 GiB/s`） | **38.7**（med 35.2，`5.6 GiB/s`） | 内联原始 TA 参数 |
| Promise 批量排空（1000 个任务） | — | **2266.1**（med 2211.8） | **475.8**（med 459.9） | 批量任务排空 |
| `TextEncoder` / `TextDecoder` ASCII (4K) | — | **1.6 / 4.4**（med 1.5 / 4.3） | **0.5 / 0.9**（med 0.5 / 0.9，`8.5 / 4.4 GiB/s`） | SWAR ASCII 快路径 |
| 原生 `memcpy`（1 MiB / 16 MiB） | — | 28.1 / 755.5（med 26.1 / 700.5） | 31.9 / 889.8（med 27.6 / 844.4） | 内存带宽上限参考 |

† `3261eb4` 省略了 16 MiB JS→Dart 用例；`2.2.1`（`795291b`）在 16 MiB Dart→JS 上达到同期裸 `native memcpy` 带宽的 **90%–94%**，凭借统一原生大块缓冲池回收 + 零拷贝所有权移交，将 `JS 新建 Uint8Array→Dart (16 MiB)` 降至 **Debug `1092.3`（med `1034.5`，`15.5 GiB/s`）/ Release `1158.0 us/op`**（即使同期 `memcpy` 较慢，仍显著优于 `2.2.0` 的 `1355.7` / `1401.3 us/op`），且顶层与嵌套临时 `>= 16 KiB` JS TypedArray 均实现**零桥接拷贝字节**。

**改进最大的部分**

- **单次 FFI 二进制线缆编解码与融合调用帧（`jsEvalFast` / `jsEvalJsonFast` / `jsCallFast`）**——QuickJS 直连 Latin-1/UTF-16 字符串编解码（`2.2.1` 支持非对齐 UTF-16 线缆直读）、延迟 `FREE_OBJECT`（`isLeaf: true`）与迭代式 C↔Dart 二进制线缆编解码器将 `host 调用` 降至 **`0.2 us/op`** Release（Debug `0.3 us/op`，对比 `3261eb4` **8.0×**），`字符串 Dart→JS→Dart` 降至 **`0.3 us/op`** Release（Debug **6.4×**），`小 Map Dart→JS→Dart` 降至 **`3.4 us/op`** Release（med **`2.4`**，Debug **3.5×**），`eval 大对象` 降至 **`372.7 us/op`** Release（Debug **6.5×**），使 `QuickJsRuntime` 上直接 `eval()` 在大数组与大对象上均比 `evalJson()` 快 **1.7×–2.7×**。
- **顶层与嵌套零拷贝 TypedArray 移交 + 统一外部/原生大块 LIFO/LRU 缓冲池（`2.2.1`）**——独占持有的临时 `>= 16 KiB` JS TypedArray / ArrayBuffer 通过直接类型化 `Pointer<T>.asTypedList` 零拷贝移交 Dart GC（0 拷贝字节）；QuickJS 原生大块（`>= 64 KiB .. 16 MiB + 64 KiB`，非擦除模式）、移交的 `QJS_STEAL_LIBC` 缓冲区（`jsReleaseRawBuffer`）、Dart→JS（`> 2 KiB .. 16 MiB`）与保留的 JS→Dart 复制共享同一有界两层池，引入 LRU 队首淘汰与锁外 `free()`，将 16 MiB `JS 新建 Uint8Array→Dart` 降至 **Debug `1092.3` / Release `1158.0 us/op`**（对比 `3261eb4` Dart→JS 最高 **601×**，JS→Dart 最高 **4935×–6728×**）。
- **融合 JS→Dart 宿主回调、批量任务、合并 `dispatch()` 与 SWAR Web 编解码（`2.2.1`）**——预分类 `HostArgRec` + 原生线缆对象参数 + `HostRet` 基础类型返回值将 Release 下 JS→Dart 宿主回调中位数压至 **`0.21 us/次`**（2 int）、**`0.26 us/次`**（字符串回显）与 **`0.91 us/次`**（对象参数）（同条件 A/B 较 `2.2.0` 提速 **1.94×–2.34×**）；批量 `executePendingJobs()` 排空 1000 个任务仅 **`459.9 us`** 中位数（**1.12×**）；合并 `dispatch()` 唤醒使活跃态 `eval` 提速 **4.79×**、2 万次积压排空提速 **355×**；8 字节 SWAR ASCII 快路径将原生 `TextEncoder` / `TextDecoder` 4 KiB ASCII 提速至 **`0.5` / `0.9 us/op`**（**`8.5 / 4.4 GiB/s`**）。
- **QuickJS Tier 1 与 Tier 2 VM 快路径（`cxx/quickjs/qjs_opt_vm.h`）**——TypedArray 操作码内联（`1.30×–1.40×`）、采用 4 路 64 位字哈希的 16 槽有界编译字节码 LRU 缓存（`eval 微型` 降至 **`0.2 us/op`** Release / **`0.7 us/op`** Debug，`2.2.1` 下 ~4 KiB 缓存脚本再提速 **1.38×**），以及源码独立的 Tier 2 VM 快路径（`qjs_opt_vm.h`，在 Tier 1 之上再提速 **1.14×–1.46×**）。

原始日志（完整 32 种子套件输出 + 均值、σ、中位数与 p95）：  
`benchmark_results/3261eb4/3261eb4_BENCH_RUNS32.txt`，  
`benchmark_results/2.2.1/795291b_BENCH_RUNS32_debug.txt` 与 `795291b_BENCH_RUNS32_release.txt`（摘要见 `benchmark_results/2.2.1/README.txt`；`2.0.0`、`2.1.0` 与 `2.2.0` 等历史版本对比详见[性能文档](doc/wiki/guides/performance.zh-CN.md#multi-version-benchmarks)）。

这些数字是单主机微基准测试（Linux `flutter_tester`）；应将其视为相对值，而非绝对的产品 SLO。

1.5.0 还移除了一条在每次调用进入 JS 时都会投递的消息：在此套件中
`invoke` 快 2.2×，在数百万次调用下快约 4×，而 1.4 还会在内存中
保留积压。参见[性能](doc/wiki/guides/performance.zh-CN.md#call-cost-since-150)
和 `benchmark_results/87a7363/`。

### 浸泡 / 压力测试（长时间）

与微基准测试分开：高并发老化测试、RSS/指标、快速失败转储
（不是 us/op）。共享逻辑：`example/lib/soak_stress_runner.dart`。

```bash
cd example
# short smoke (default ~30s)
flutter test test/soak_stress_test.dart

# ≥1h burn-in example
flutter test test/soak_stress_test.dart \
  --dart-define=SOAK_DURATION_SEC=3600 \
  --dart-define=SOAK_POOL_SIZE=8 \
  --dart-define=SOAK_WORKERS=32
```

失败时，转储会写入 `soak_dumps/` 下（配置、池统计、RSS、
近期操作、采样 `getMemoryUsage`）。原生核心转储是可选的/外部的
（`gcore` / `ulimit -c`）。

## 架构（简述）

- `lib/flutter_qjs_next.dart` — 主公共 API 入口点（28 个符号，零 `dart:ffi` 符号）
- `lib/diagnostics.dart` — 诊断、原生内存/桥接遥测、`JsTypedArrayTransfer`（12 个符号，零重叠）
- `lib/src/` — 实现（运行时、isolate worker、池、模块包、Web API、FFI 绑定）
- `cxx/ffi.cpp` — QuickJS 周围的稳定 C ABI（堆上的 `JSValue*`）
- `cxx/quickjs/` — 内嵌引擎（所有 CMake 平台构建的单一副本；iOS/macOS SPM 树由 `scripts/sync-native.sh` 从其生成）

## 限制 / 安全

- 脚本以完整的引擎能力运行；如果没有你自己的沙箱策略，不要对不可信代码求值（eval）。
- 对于不可信脚本，优先使用 **`callTimeout`**（实际时间中断）和默认 **`memoryLimit`**（64 MiB）。
- 不支持 Flutter Web 目标（仅原生 FFI），也不支持 XHR；`fetch` 通过 `JsFetchOptions` 选择启用。
- 释放你创建的运行时（`dispose()`）以释放原生资源。
- 来自 `moduleHandler` 的模块源会被复制到 QuickJS 中，然后**在原生侧 `free`**（不会出现 Dart 微任务释放竞争）。
- 跨 FFI 边界返回的 `JSValue*` 是堆分配的；调用方必须通过包 API 释放（`JsInvokable.dispose()` / 运行时 `dispose()`）——释放后对同一句柄重复释放是未定义行为。
- 有关受支持的版本、`v1.x` 生命支持末尾说明以及安全漏洞私密报告流程，请参见 [安全策略（SECURITY.zh-CN.md）](SECURITY.zh-CN.md)（[English](SECURITY.md)）。

## 参考资料

- [bellard/quickjs](https://github.com/bellard/quickjs)
- [ekibun/flutter_qjs](https://github.com/ekibun/flutter_qjs)
- [abner/flutter_js](https://github.com/abner/flutter_js)
- [kodjodevf/flutter_qjs](https://github.com/kodjodevf/flutter_qjs)
