# Testing & benchmarks

**English** · [简体中文](testing-and-benchmarks.zh-CN.md)

All paths below assume the **example** Flutter app (plugin consumer).

```bash
cd example
flutter pub get
```

## Unit / integration tests

| File | Focus |
|------|--------|
| `test/typed_array_test.dart` | TypedArray / ArrayBuffer marshalling |
| `test/bridge_fast_path_test.dart` | 2.1.0/2.2.0 fused fast path (`eval`, `evalJson`, `call`), Latin-1/UTF-16 strings, iterative wire codec, top-level & nested zero-copy JS→Dart steal, two-tier LIFO pool, multiplexed COW isolate IPC, and QuickJS Tier 1/2 VM fast paths |
| `test/bridge_optimizations_test.dart` | 2.2.1 fused JS→Dart host callbacks, detachment-safe TypedArray args, batched `executePendingJobs` timeout/error semantics, coalesced `dispatch()`, unified raw-pool recycling & scrubbing safety, SWAR `TextEncoder`/`TextDecoder`, and `JsRuntimePool.release()` waiter recovery |
| `test/bridge_diagnostics_test.dart` | Native bridge allocation/copy counters |
| `test/bridge_counter_benchmark_test.dart` | Counter benchmark for representative bridge paths |
| `test/leak_and_stress_test.dart` | Jobs, pool, dispose, stress |
| `test/benchmark_test.dart` | Micro-benchmarks |
| `test/soak_stress_test.dart` | Short soak (~30 s smoke) |
| `test/event_loop_port_test.dart` | Calls without `dispatch()` leave nothing queued on the event-loop port |
| `test/web_apis_*_test.dart` | Web API modules, dependency closure, `internal` name checks, Node.js-verified behaviour |
| `test/isolate_web_apis_test.dart` | `JsIsolateRuntime(webApis: ...)` modules and host-bridged `fetch` `allowUrl` |
| `test/api_2_0_surface_test.dart` | 2.0.0 canonical API, `diagnostics.dart`, and `JsError` behavior |
| `test/main_entry_no_ffi_test.dart` | Verifies `lib/` exposes only `flutter_qjs_next.dart` (28 FFI-free symbols) & `diagnostics.dart` (12 disjoint symbols) with zero `@Deprecated` annotations |

```bash
flutter test test/typed_array_test.dart
flutter test test/bridge_diagnostics_test.dart
flutter test test/bridge_counter_benchmark_test.dart
flutter test test/leak_and_stress_test.dart
flutter test test/benchmark_test.dart --dart-define=BENCH_RUNS=1
flutter test test/soak_stress_test.dart
```

## Benchmark notes

- Default seed count can be reduced with `BENCH_RUNS`.  
- Results are host-dependent; use for **relative** comparisons.  
- Optional CI artifacts and release snapshots live under `benchmark_results/` (including `benchmark_results/2.0.0/`, `benchmark_results/2.1.0/`, `benchmark_results/2.2.0/`, and `benchmark_results/2.2.1/`).
- Counter benchmark logs are stored under `benchmark_results/<commit-short-hash>/`.

## Soak / long-haul stress

Runner: `example/lib/soak_stress_runner.dart` (entry `example/test/soak_stress_test.dart`).

Metrics are appended as JSONL under `SOAK_DUMP_DIR/soak_metrics.jsonl` (RSS, open file
descriptors, QJS heap, pool stats, bridge counters, per-op `opCounts`, fetch counters).

### Web API workloads

The Web API families (`doc/design/2026-09-16-web-apis-soak.md`) exercise timers,
`structuredClone`, `console`, `URL`, encoding, `Blob`/`FormData`, streams,
`crypto.subtle` and `fetch` (against an in-process HTTP server). Each operation
validates its own result, so a long run doubles as a consistency test.

```bash
# Mixed Web API load with a cooldown so RSS can be interpreted
flutter test test/soak_stress_test.dart --timeout none \
  --dart-define=SOAK_PROFILE=web_all \
  --dart-define=SOAK_DURATION_SEC=300 \
  --dart-define=SOAK_COOLDOWN_SEC=90
```

Extra knobs: `SOAK_WEB` (none/core/standard/fetch), `SOAK_COOLDOWN_SEC`,
`SOAK_FETCH_STUB=1` (replace the network with an in-process stub),
`SOAK_MAX_FD_GROWTH`, `SOAK_MAX_DART_REFS`, `SOAK_MAX_ENGINE_HEAP_MB`.

RSS rises during the first minutes (warm-up) and the Dart heap rarely returns
pages, so judge memory by the slope after warm-up, or by the `retained` /
`retainedPerOp` / `retainedPerReset` line printed after the cooldown, not by the
absolute curve during the run.

### A/B and full_test matrix

From the **repo root**:

```bash
# Single profile, reset on vs off (default 1h each)
scripts/run-soak-ab.sh --profile tiny --duration 3600 --rss-factor 128

# Full matrix: every profile × reset on/off, then HTML charts
scripts/run-soak-ab.sh --full-test --duration 3600 --rss-factor 128 --output soak_profiles

# Custom profile list
scripts/run-soak-ab.sh --full-test --profiles tiny,no_typed_array,dart_to_js --duration 600
```

Profiles: `all`, `tiny`, `no_typed_array`, `dart_to_js`, `js_to_dart`, `typed_array`,
`web_core`, `web_url`, `web_encoding`, `web_blob`, `web_streams`, `web_crypto`,
`web_fetch`, `web_all`, `mixed_all`.

### Charts (line + path heatmaps)

```bash
# After a run (or for existing dumps)
scripts/run-soak-ab.sh --plot-only soak_profiles
# or
python3 scripts/plot-soak-metrics.py --root soak_profiles --output soak_profiles/report

# Single metrics file
python3 scripts/plot-soak-metrics.py path/to/soak_metrics.jsonl -o report.html
```

Open `…/report/index.html` in a browser (Chart.js CDN; offline needs network once for the CDN).

Each case report includes:

- Line charts: RSS/PSS, throughput, QJS heap, pool, bridge counters  
- Path heatmaps: op-kind activity over time (`opCounts`) and bridge counter deltas  

`--full-test` enables plotting by default; use `--plot` / `--no-plot` to override.

### Interpreting RSS vs leaks

Long-haul results (the 2026-07 matrix, the event-loop port leak fixed in 1.5.0, and the re-runs on 1.5.0):
**[Soak RSS analysis](guides/soak-rss-analysis.md)**.

## In-app tools

`example/lib/main.dart` exposes UI for demos and may open a benchmarks screen.  
`example/lib/soak_stress_runner.dart` drives longer soaks.

## Minimal smoke for app authors

```dart
import 'package:flutter_qjs_next/flutter_qjs_next.dart';
import 'package:flutter_test/flutter_test.dart';

test('qjs smoke', () {
  final js = createJsRuntime(callTimeout: const Duration(seconds: 3));
  addTearDown(js.dispose);
  expect(js.eval('1+1'), 2);
});
```

Run with **`flutter test`**, not standalone `dart test` without plugin linkage.

## Analyze

```bash
flutter analyze
```
