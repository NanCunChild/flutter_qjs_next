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
在 `2.1.0` 中，顶层独占持有的 JS TypedArray / ArrayBuffer（`>= 16 KiB`）直接**零拷贝**移交所有权给 Dart GC；`QuickJsRuntime` 上直接 `eval()` 采用单次 FFI 二进制线缆编解码，在大数组与大对象上均已快于 `evalJson()`（在 `JsIsolateRuntime` 上仍推荐使用 `evalJson` / `evalJsonBatch` 以单条 JSON 字符串跨 isolate 传输）。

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
6. 多随机种子均值 ± σ（`kBenchmarkDefaultSeeds`，默认 **8** 次运行），以及用于跨提交比较的操作系统 /
   CPU / 可执行文件横幅

交互选项：

```bash
cd example && flutter run
# tap "Run Benchmarks" (same 8-run suite as the test default)
```

`benchmark/flutter_qjs_benchmark.dart` 仅在误用 `dart run` 调用时打印这些说明。

### 与 `flutter_qjs` 基线的性能对比

将 **`flutter_qjs_next` 2.1.0（`41146c9`）** 与 **`2.0.0`（`5f1e0f9`）** 对照原始
**`flutter_qjs` 基线（`3261eb4`）**，使用相同的 **`BENCH_RUNS=32`** 32 种子
套件（`length=10000`、`iterations=40`）。`3261eb4` 对照组使用兼容性运行器：由于其 16 MiB JS→Dart 用例
无法完成实用的多种子运行，该用例被省略；其 1 MiB JS→Dart 稳态用例使用两
次迭代而非二十次。

**测试环境**

- **CPU**：Intel(R) Core(TM) Ultra 7 155H（22 个逻辑 CPU，x86_64）
- **操作系统 / 内核**：Arch Linux（`5f1e0f9` 与 `41146c9` 为 `Linux 7.3.9-arch1-1 #1 SMP PREEMPT_DYNAMIC`；同一主机上 `3261eb4` 为 `Linux 7.1.3-arch1-3`）
- **SDK / 测试框架**：Flutter `3.44.1`（stable），Dart `3.12.1`，`flutter_tester`（Debug 原生 `.so` 用于同条件对比，另附 `2.1.0` Release `-O3` 原生 `.so` 数据）
- **运行**：`BENCH_RUNS=32`（32 个固定 RNG 种子，均值 ± σ）

| 场景 | `flutter_qjs` `3261eb4` (Debug, us/op) | `2.0.0` `5f1e0f9` (Debug, us/op) | `2.1.0` `41146c9` (Debug, us/op) | `2.1.0` `41146c9` (Release `.so`, us/op) | 对比 `3261eb4` 加速比 (Debug) |
|----------|---------------------------------------:|---------------------------------:|---------------------------------:|-----------------------------------------:|-----------------------------:|
| eval 微型（`1+1`，自动任务开 / 关） | 4.1 | 5.3 / 4.7 | **3.5 / 3.4** | **1.0 / 0.9** | **1.2×** |
| host 调用 `(a,b)=>a+b` | 2.4 | 1.2 | **0.4** | **0.2** | **6.0×** |
| 字符串 Dart→JS→Dart | 3.2 | 2.3 | **0.6** | **0.3** | **5.3×** |
| 小 Map Dart→JS→Dart | 21.1 | 15.8 | **7.6** | **4.1** | **2.8×** |
| Dart `Uint8List`→JS (1 MiB) | 141.6 | 36.2 | **28.7** | **27.7** | **4.9×** |
| Dart `Uint8List`→JS (16 MiB) | 16102.4 | 949.9 | **761.7** | **778.4** | **21.1×** |
| Dart `Float64List`→JS (10k) | 1863.5 | 4.0 | **3.1** | **2.1** | **601×** |
| eval 大数组（直接 jsToDart） | 3004.1 | 2379.9 | **1207.1** | **339.2** | **2.5×** |
| eval 大对象（直接 jsToDart） | 5934.5 | 2823.3 | **897.4** | **366.0** | **6.6×** |
| JS `Uint8Array`→Dart (1 KiB) | 602.7 | 4.0 | **1.3** | **0.5** | **464×** |
| JS `Uint8Array`→Dart (64 KiB) | 47392.2 | 12.4 | **8.7** | **7.3** | **5447×** |
| JS `Uint8Array`→Dart (1 MiB) | 975550.7 | 136.7 | **105.1** | **105.5** | **9282×** |
| JS 新建 `Uint8Array`→Dart (16 MiB) | — † | 3555.1 | **1640.5** | **1696.8** | **9.8 GiB/s**（较 2.0.0 快 2.2×） |
| 固定 JS `Uint8Array`→Dart (1 MiB) | — † | 325.1 | **141.0** | **171.9** | **7.1 GiB/s**（较 2.0.0 快 2.3×） |
| 固定 JS `Uint8Array`→Dart (16 MiB) | — † | 1220.6 | **1149.0** | **1115.5** | **14.3 GiB/s** |
| JS `Float64Array`→Dart (10k) | 7844.7 | 26.3 | **19.0** | **15.0** | **413×** |
| JS `Uint8ClampedArray`→Dart（偏移） | 22206.8 | 6.7 | **3.6** | **3.8** | **6169×** |

† `3261eb4` 省略了 16 MiB JS→Dart 用例；`2.1.0`（`41146c9`）在 16 MiB 固定缓冲区复制上达到 `14.3 GiB/s`，并在 JS 新建 16 MiB 缓冲区场景通过零拷贝所有权转移达到 `9.8 GiB/s`（零桥接拷贝字节）。

**改进最大的部分**

- **单次 FFI 二进制线缆编解码与融合调用帧（`2.1.0`）**——`jsEvalFast` / `jsCallFast`、
  QuickJS 直连 Latin-1/UTF-16 字符串编解码、延迟 `FREE_OBJECT`（`isLeaf: true`）以及迭代式 C↔Dart 二进制线缆编解码器，将 `host 调用` 降至 **`0.4 us/op`**（Debug）/ **`0.2 us/op`**（Release，对比 `3261eb4` **6.0×**），`字符串 Dart→JS→Dart` 降至 **`0.6 us/op`**（Debug）/ **`0.3 us/op`**（Release），`eval 大对象` 降至 **`897.4 us/op`**（Debug）/ **`366.0 us/op`**（Release，对比 `3261eb4` **6.6×**），使直接 `eval()` 在大数组与大对象上均比 `evalJson()` 快 **1.7×–2.7×**。
- **JS→Dart TypedArray 零拷贝所有权转移与外部缓冲区池（`2.1.0`）**——
  顶层独占的 `>= 16 KiB` 临时 JS TypedArray / ArrayBuffer 直接零拷贝移交 Dart GC（`JS 新建 16 MiB` 从 `3555.1` 降至 **`1640.5 us/op`**，提速 **2.2×**）；被保留的不可转移缓冲区复用有界原生外部缓冲区池（`固定 JS 1 MiB` 从 `325.1` 降至 **`141.0 us/op`**，提速 **2.3×**；对比 `3261eb4` Dart→JS 最高 **601×**，JS→Dart 最高 **6169×–9282×**）。
- **多路复用写时复制 isolate IPC（`2.1.0`）**——`JsIsolateRuntime` 在不含句柄/错误时跳过容器深拷贝，并在常驻 `ReceivePort` 上多路复用 RPC 回复。

原始日志（完整 32 种子套件输出 + 聚合均值与 σ）：  
`benchmark_results/3261eb4/3261eb4_BENCH_RUNS32.txt`，  
`benchmark_results/2.0.0/5f1e0f9_BENCH_RUNS32.txt`，  
`benchmark_results/2.1.0/41146c9_BENCH_RUNS32_debug.txt` 与 `41146c9_BENCH_RUNS32_release.txt`（摘要见 `benchmark_results/2.1.0/README.txt`）。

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

## 参考资料

- [bellard/quickjs](https://github.com/bellard/quickjs)
- [ekibun/flutter_qjs](https://github.com/ekibun/flutter_qjs)
- [abner/flutter_js](https://github.com/abner/flutter_js)
- [kodjodevf/flutter_qjs](https://github.com/kodjodevf/flutter_qjs)
