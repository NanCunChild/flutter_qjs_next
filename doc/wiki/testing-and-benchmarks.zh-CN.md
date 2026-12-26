# 测试与基准测试

[English](testing-and-benchmarks.md) · **简体中文**

以下所有路径都假定位于 **example** Flutter 应用（插件使用方）中。

```bash
cd example
flutter pub get
```

## 单元 / 集成测试

| 文件 | 关注点 |
|------|--------|
| `test/typed_array_test.dart` | TypedArray / ArrayBuffer 封送 |
| `test/bridge_fast_path_test.dart` | 2.1.0/2.2.0 融合快路径（`eval`、`evalJson`、`call`）、Latin-1/UTF-16 字符串、迭代线缆编解码器、顶层与嵌套 JS→Dart 零拷贝转移、两层 LIFO 缓冲池、多路复用写时复制 isolate IPC 及 QuickJS Tier 1/2 VM 快路径 |
| `test/bridge_optimizations_test.dart` | 2.2.1 融合 JS→Dart 宿主回调、防 detach 的 TypedArray 参数、批量 `executePendingJobs` 超时与错误语义、合并 `dispatch()` 唤醒、统一原生大块池回收与内存擦除安全、SWAR `TextEncoder`/`TextDecoder` 以及 `JsRuntimePool.release()` 等待者恢复 |
| `test/bridge_diagnostics_test.dart` | 原生桥接分配/复制计数器 |
| `test/bridge_counter_benchmark_test.dart` | 代表性桥接路径的计数器基准测试 |
| `test/leak_and_stress_test.dart` | 任务、池、释放（dispose）、压力测试 |
| `test/benchmark_test.dart` | 微基准测试 |
| `test/soak_stress_test.dart` | `@Tags(['soak'])` 短时浸泡测试（约 30 s 冒烟；未指定 `SOAK_DUMP_DIR` 时默认写入自动清理的系统临时目录） |
| `test/event_loop_port_test.dart` | 不运行 `dispatch()` 的调用不会在事件循环端口上留下排队内容 |
| `test/web_apis_*_test.dart` | Web API 模块、依赖闭包、`internal` 名称检查、经 Node.js 验证的行为 |
| `test/isolate_web_apis_test.dart` | `JsIsolateRuntime(webApis: ...)` 模块及宿主桥接的 `fetch` `allowUrl` |
| `test/api_2_0_surface_test.dart` | 2.0.0 规范 API、`diagnostics.dart` 与 `JsError` 行为 |
| `test/main_entry_no_ffi_test.dart` | 验证 `lib/` 仅暴露 `flutter_qjs_next.dart`（28 个无 FFI 符号）与 `diagnostics.dart`（12 个不相交符号），且没有 `@Deprecated` 注解 |

```bash
flutter test test/typed_array_test.dart
flutter test test/bridge_diagnostics_test.dart
flutter test test/bridge_counter_benchmark_test.dart
flutter test test/leak_and_stress_test.dart
flutter test test/benchmark_test.dart --dart-define=BENCH_RUNS=1
flutter test test/soak_stress_test.dart
```

## 基准测试说明

- 默认随机种子数量可通过 `BENCH_RUNS` 减少。  
- 结果取决于宿主；请用于**相对**比较。  
- 可选的 CI 产物和发布快照位于 `benchmark_results/` 下（包括 `benchmark_results/2.0.0/`、`benchmark_results/2.1.0/`、`benchmark_results/2.2.0/` 与 `benchmark_results/2.2.1/`）。
- 计数器基准测试日志存放在 `benchmark_results/<commit-short-hash>/` 下。

## 浸泡测试 / 长时间压力测试

运行器：`example/lib/soak_stress_runner.dart`（入口 `example/test/soak_stress_test.dart`，带有 `@Tags(['soak'])` 标签）。

每次运行都会重新覆盖写入 `SOAK_DUMP_DIR/soak_metrics.jsonl`（不再向旧运行文件无限追加；未指定 `SOAK_DUMP_DIR` 时，`soak_stress_test.dart` 默认在 `Directory.systemTemp` 下创建临时目录并在 `tearDown` 自动清理，确保冒烟测试绝不污染工作树）。采样记录进程 RSS、Linux `/proc` 驻留内存、`nativeHeap`（`arena`、`inUse`、`free`、`mmapped`）、打开的文件描述符（`fds`）、各引擎 QuickJS 堆与 `dartRefs`、池统计与 `resetMode`、原生桥接计数器、按操作统计的 `opCounts` 以及 `web.fetchOps` / `web.fetchBytes`。

### v2.2.1+ 热路径与 Isolate 工作负载

除传统封送配置外，`soak_stress_runner.dart` 还提供针对 2.1.x–2.2.1+ 桥接、VM 快路径与后台 Isolate 架构的专项工作负载：

| 配置（Profile） | 关注点 |
|-----------------|--------|
| `host_callbacks` | JS→Dart 融合宿主回调：混合 `int`、UTF-8/emoji 字符串、线缆编码嵌套对象、防 detach 调用方 `Uint8Array`，以及 `{ get g(), fn }` 触发 `QJS_WIRE_BAILOUT` → `HOST_ARG_SLOW` 单次 getter 回退 |
| `wire_nested` | 嵌套临时 `Uint8Array` 零拷贝转移（`{ data: new Uint8Array(...) }`）、`Float64Array`/`Int32Array`/`Uint16Array` 子视图、UTF-16/emoji rope 拼接字符串与 DAG/循环引用图 |
| `eval_cache_churn` | 热重复脚本（字节码 eval cache 命中）与高基数唯一脚本（eval cache LRU 淘汰）交替压测 |
| `vm_hot` | QuickJS Tier 1/2 VM 热循环（`Int32Array` 索引读写、`Array.push`/`pop`、普通对象 `dict[key]++`、`Map.set`/`get`）及精确校验和验证 |
| `isolate_churn` | `JsIsolateRuntime` 创建 / 执行 / 周期性 `close()`+重开 / `dispose()` 循环，覆盖预编译 `JsWebApis.standard()` 字节码注入、`32 KiB` `TransferableTypedData` 零拷贝 IPC 与非零偏移 `Float64List` 视图 |
| `v2_all` | 上述五类 v2.2.1+ 场景的加权组合配置 |

```bash
# 使用软重置与冷却期运行 v2.2.1+ 组合压力配置
flutter test test/soak_stress_test.dart --timeout none \
  --dart-define=SOAK_PROFILE=v2_all \
  --dart-define=SOAK_RESET_MODE=soft \
  --dart-define=SOAK_DURATION_SEC=300 \
  --dart-define=SOAK_COOLDOWN_SEC=30 \
  --dart-define=SOAK_DUMP_DIR=/tmp/qjs_soak_v2
```

### Web API 工作负载

Web API 系列（`doc/design/2026-09-16-web-apis-soak.md`）会演练定时器、
`structuredClone`、`console`、`URL`、编码、`Blob`/`FormData`、流、
`crypto.subtle` 和 `fetch`（针对进程内 HTTP 服务器或 `--fetch-stub`）。每个操作都会
验证自身结果，因此长时间运行同时也可作为一致性测试。

```bash
# 带软重置与冷却期的混合 Web API 负载，便于评估冷却后保留的 RSS
flutter test test/soak_stress_test.dart --timeout none \
  --dart-define=SOAK_PROFILE=mixed_all \
  --dart-define=SOAK_RESET_MODE=soft \
  --dart-define=SOAK_DURATION_SEC=300 \
  --dart-define=SOAK_COOLDOWN_SEC=90 \
  --dart-define=SOAK_DUMP_DIR=/tmp/qjs_soak_web
```

额外参数：`SOAK_RESET_MODE`（`none`/`soft`/`hard`，兼容旧版 `SOAK_RESET_ON_RELEASE`）、
`SOAK_WEB`（`none`/`core`/`standard`/`fetch`）、`SOAK_COOLDOWN_SEC`、
`SOAK_FETCH_STUB=1`（用进程内桩替换网络）、
`SOAK_MAX_FD_GROWTH`、`SOAK_MAX_DART_REFS`、`SOAK_MAX_ENGINE_HEAP_MB`。

RSS 会在前几分钟上升（预热），而 Dart 堆很少归还页面，
因此应通过预热后的斜率来判断内存，或通过冷却后打印的 `retained` /
`retainedPerOp` / `retainedPerReset` 行来判断，而不是看运行期间的绝对曲线。

### A/B 与 full_test 矩阵

在**仓库根目录**执行：

```bash
# 单配置，reset 开 vs 关（默认各 1h）
scripts/run-soak-ab.sh --profile tiny --duration 3600 --rss-factor 128

# 多配置矩阵：指定软重置与冷却期，随后生成 HTML 图表
scripts/run-soak-ab.sh --full-test \
  --profiles mixed_all,v2_all,isolate_churn \
  --reset-mode soft \
  --duration 600 \
  --cooldown 30 \
  --rss-factor 128 \
  --output /tmp/soak_profiles

# 单操作 fetchAbort 浸泡验证（启用进程内 fetch 桩）
scripts/run-soak-ab.sh --full-test \
  --profiles op:fetchAbort \
  --reset-mode hard \
  --fetch-stub \
  --duration 60 \
  --cooldown 15 \
  --output /tmp/soak_fetch_abort
```

可用配置：
- 核心 / 传统：`all`、`tiny`、`no_typed_array`、`dart_to_js`、`js_to_dart`、`typed_array`
- v2.2.1+ 热路径：`host_callbacks`、`wire_nested`、`eval_cache_churn`、`vm_hot`、`isolate_churn`、`v2_all`
- Web API：`web_core`、`web_url`、`web_encoding`、`web_blob`、`web_streams`、`web_crypto`、`web_fetch`、`web_all`、`mixed_all`
- 单操作定向：`op:<opName>`（如 `op:fetchAbort`、`op:hostCallbacks`、`op:isolateChurn`）

`run-soak-ab.sh` 关键参数：`--reset-mode none|soft|hard|ab`、`--cooldown SEC`、`--fetch-stub`、`--pool-size N`、`--workers N`、`--ops-per-burst N`、`--rss-factor F`、`--plot` / `--no-plot`。

### 图表（折线图 + 路径热力图）

```bash
# 运行结束后（或针对已有转储目录）
scripts/run-soak-ab.sh --plot-only /tmp/soak_profiles
# 或
python3 scripts/plot-soak-metrics.py --root /tmp/soak_profiles --output /tmp/soak_profiles/report

# 单个指标文件
python3 scripts/plot-soak-metrics.py path/to/soak_metrics.jsonl -o report.html
```

在浏览器中打开 `…/report/index.html`（Chart.js CDN；离线环境需要联网一次以获取 CDN）。

每个用例报告包含：

- 折线图：RSS/PSS、原生 C 堆（`nativeHeap.arena` / `inUse` / `free` / `mmapped`）、打开的 `fds`、吞吐量（`ops/s`）、Web `fetchOps` 与 `fetchBytes`、QJS 堆、池统计、桥接计数器  
- 路径热力图：随时间变化的操作类型活动（`opCounts`）以及桥接计数器增量  

`--full-test` 默认启用绘图；可使用 `--plot` / `--no-plot` 覆盖。

### 解读 RSS 与泄漏

长时间运行结果（2026-07 矩阵、1.5.0 中修复的事件循环端口泄漏、2.2.1+ 根除的 `fetchAbort` RSS 泄漏及 2.2.1+ 实测验证）：
**[浸泡测试 RSS 分析](guides/soak-rss-analysis.zh-CN.md)**。

## 应用内工具

`example/lib/main.dart` 提供演示 UI，并可能打开基准测试界面。  
`example/lib/soak_stress_runner.dart` 驱动更长时间的浸泡测试。

## 面向应用作者的最小冒烟测试

```dart
import 'package:flutter_qjs_next/flutter_qjs_next.dart';
import 'package:flutter_test/flutter_test.dart';

test('qjs smoke', () {
  final js = createJsRuntime(callTimeout: const Duration(seconds: 3));
  addTearDown(js.dispose);
  expect(js.eval('1+1'), 2);
});
```

使用 **`flutter test`** 运行，不要在没有插件链接的情况下使用独立的 `dart test`。

## 分析

```bash
flutter analyze
```
