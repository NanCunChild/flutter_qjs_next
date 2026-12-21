# flutter_qjs_next

**English** · [简体中文](README.zh-CN.md)

Flutter / Dart bindings for [QuickJS](https://github.com/bellard/quickjs) via `dart:ffi`.

- Embedded QuickJS **2026-06-04**
- Platforms: **Android, iOS, macOS, Linux, Windows** (no Web — native FFI only)
- Clean, FFI-free **2.0.0** public API (`package:flutter_qjs_next/flutter_qjs_next.dart`) plus optional diagnostics entrypoint (`package:flutter_qjs_next/diagnostics.dart`)
- Upgrading from 1.x? See [Migration Guide: 1.x to 2.0.0](doc/wiki/guides/migration-1-x-to-2-0.md) (with `dart fix --apply` support)

## Install

```bash
flutter pub add flutter_qjs_next
```

```dart
import 'package:flutter_qjs_next/flutter_qjs_next.dart';
// Optional low-level diagnostics / telemetry / native memory helpers:
// import 'package:flutter_qjs_next/diagnostics.dart';
```

## Quick start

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

### Limits

| Parameter | Meaning | Default |
|-----------|---------|---------|
| `stackSize` | JS stack size in bytes (`kDefaultJsStackSize`: 256 KiB on Windows, 1 MiB elsewhere) | platform default |
| `callTimeout` | Interrupt after this `Duration` of wall-clock JS work in an outermost engine call — **per call**, not cumulative across async chunks (`null` / `<= Duration.zero` = off) | off |
| `memoryLimit` | Heap limit in bytes (`0` = unlimited) | **64 MiB** |

Each `createJsRuntime()` / `QuickJsRuntime()` is a **separate** QuickJS engine (own heap and channels; event-loop `ReceivePort` created lazily only if `dispatch()` is called). Create many only when you need isolation; otherwise reuse one runtime or use a pool.

For a worker-isolate engine (`JsIsolateRuntime`), use `wallDeadline` for a whole-run deadline, `executionBudget` for cumulative JS time across awaits, and `interrupt()` / `terminate()` for host-driven cancellation. See [Runtime API](doc/wiki/api/runtime.md#jsisolateruntime).

### Multi-engine pool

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

Production (pool size, soft reset, `evalJson` / TypedArray, process RSS):
see **[Production checklist](doc/wiki/guides/production-checklist.md)** and
`example/lib/production_tenant_worker.dart`.

Engine ids (`engineInstanceId`) include the isolate hash (`qjs-<isolate>-<serial>-<us>`) so parallel isolates do not collide in channel maps.

### Web APIs

Every engine gets timers, `queueMicrotask`, `console`, `performance`,
`structuredClone`, `atob`/`btoa` and `crypto` random values. The standard
library (`URL`, streams, `Headers`/`Request`/`Response`, `crypto.subtle`, …) and
`fetch` are opt-in — on both `QuickJsRuntime` and `JsIsolateRuntime`:

```dart
final js = createJsRuntime(
  webApis: JsWebApis.standard(
    fetch: JsFetchOptions(allowUrl: (url) => url.host == 'api.example.com'),
  ),
);
```

Or name individual modules — `const JsWebApis(modules: {JsWebModule.url})` installs URL
parsing and nothing else. Some features need a second module that is never
pulled in for you: `response.blob()` / `formData()` need `JsWebModule.blob`,
`TextEncoderStream` needs `JsWebModule.encoding`. Modules are a functional
split, not a sandbox; network access is governed by `JsFetchOptions`.

Walkthrough: **[Recipe: choosing Web APIs](doc/wiki/recipes/choosing-web-apis.md)**.
Reference (module table, per-module costs, deviations):
**[Web APIs](doc/wiki/api/web-apis.md)**.

### Dart ↔ JS bridge

```dart
js.onMessage('log', (args) {
  print(args); // typically a List or Map decoded from JSON
});
```

```js
sendMessage('log', JSON.stringify([1, 2, 3]));
```

Inspect or unregister channels on a runtime with `js.hasChannel('log')`, `js.registeredChannels`, and `js.removeChannel('log')`. Channel names and payloads should be treated as untrusted if they come from user scripts.

### TypedArray / binary

`TypedData` (e.g. `Uint8List`) maps to JS TypedArrays via a bulk buffer path.  
`ByteBuffer` maps to `ArrayBuffer`.  
Use `evalJson` / `evalJsonBatch` when you only need a Dart JSON-like tree (often faster for large objects).

### Event loop / Promises

Timer and `fetch` callbacks run their own microtask checkpoint; for Promises returned by `eval()`, await them with `awaitPromise()` (or call `dispatch()` / `stopDispatch()` for long-lived native/async notification loops):

```dart
final value = await js.awaitPromise(
  js.eval('Promise.resolve(42)'),
  timeout: const Duration(seconds: 5),
);

// Drain Promise microtasks / jobs manually when autoExecutePendingJobs is false:
js.executePendingJobs(); // or executePendingJob() once per job
js.hasPendingJobs;
```

#### `autoExecutePendingJobs` (`QuickJsRuntime`)

Default is **`true`**: after `eval`, `evalJson`, `evalBytecode`, and `evalRaw`, the runtime automatically drains the QuickJS job queue via `executePendingJobs()` (Promise reactions / microtasks).

Implications:

- Synchronous scripts that schedule Promises often settle without an extra manual drain.
- Call order / timing can differ from engines that only run jobs when you call `dispatch()` / `executePendingJobs()` yourself.
- There is a small cost after each of those entry points when jobs are pending.

Disable when you need explicit control or minimal post-call work:

```dart
final js = createJsRuntime(autoExecutePendingJobs: false);
// or mutate on an existing QuickJsRuntime:
js.autoExecutePendingJobs = false;
```

With `autoExecutePendingJobs: false`, drain jobs yourself (`executePendingJobs()`, `dispatch()`, or `awaitPromise()`) after async JS.

### Memory / GC / diagnostics

```dart
js.runGC();
final m = js.getMemoryUsage();     // JsMemoryUsage? (26-field QuickJS heap breakdown)
final r = js.getResourceUsage();   // JsResourceUsage? (O(1) live memory + OS thread CPU)
```

For process-wide C heap accounting, bridge counters, and low-level transfer primitives, import `package:flutter_qjs_next/diagnostics.dart` (`readNativeHeapUsage()`, `trimNativeHeap()`, `readBridgeStatsReport()`, `JsTypedArrayTransfer.of(...)`, `js.debugReferenceCount`). `JsRef` is exported directly from `package:flutter_qjs_next/flutter_qjs_next.dart`.

Default **heap limit is 64 MiB** (`memoryLimit: 0` for unlimited). Always call **`dispose()`** so native `JSRuntime` / `JSContext`, `ReceivePort`, and channel maps are released.

### Logging

```dart
JsLogger.level = JsLogLevel.debug;
JsLogger.handler = (level, message, error) { /* ... */ };
```

### Upgrading from 1.x

`2.0.0` removes all deprecated 1.x compatibility barrels (`flutter_qjs.dart`, `quickjs/quickjs_runtime2.dart`, `quickjs/ffi.dart`, etc.) and legacy wrappers (`getJavascriptRuntime`, `JsEvalResult`, `evaluate*`, `handlePromise`, `timeout:` ms, `FlutterQjsLogger`, …).

Recommended upgrade path: update to `1.7.0` first, run `dart fix --apply`, resolve any remaining `deprecated_member_use` warnings, then upgrade to `2.0.0` — or migrate directly using the complete symbol and behavioral changelog in **[Migration Guide: 1.x to 2.0.0](doc/wiki/guides/migration-1-x-to-2-0.md)**.

## Documentation

Full package wiki: **[doc/wiki/](doc/wiki/README.md)**

| | |
|--|--|
| Start here | [Getting started](doc/wiki/getting-started.md) · [Concepts](doc/wiki/concepts.md) |
| API | [API reference](doc/wiki/api/overview.md) · [Runtime](doc/wiki/api/runtime.md) · [Bridge](doc/wiki/api/bridge.md) |
| Guides | [**Migration 1.x → 2.0**](doc/wiki/guides/migration-1-x-to-2-0.md) · [**Production checklist**](doc/wiki/guides/production-checklist.md) · [Security](doc/wiki/guides/security.md) · [Performance](doc/wiki/guides/performance.md) |
| Recipes | [Hello eval](doc/wiki/recipes/hello-evaluate.md) · [Async bridge](doc/wiki/recipes/async-bridge.md) · [Pool](doc/wiki/recipes/multi-tenant-pool.md) |
| Ops | [FAQ](doc/wiki/faq.md) · [Troubleshooting](doc/wiki/troubleshooting.md) · [Testing](doc/wiki/testing-and-benchmarks.md) |

## Example app

See `example/` for a full Flutter demo (AJV, typed arrays, etc.).

```bash
cd example && flutter run
```

## Benchmark

**Use Flutter’s test harness** (loads the plugin native library correctly).
Do **not** use bare `dart run` on this package: on recent Dart SDKs, standalone
compilation of `dart:ffi` callbacks (`Pointer.fromFunction`) can crash the
compiler before any code runs.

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

Shared logic: `example/lib/benchmark_runner.dart`
(`runFlutterQjsBenchmarkSuite` / `runFlutterQjsBenchmarks`).

Coverage:

1. Hot path: tiny `eval` and cached `JsInvokable.invoke`
2. String / small `Map` Dart↔JS identity round-trips
3. Buffer size ladder (1 KiB / 64 KiB / 1 MiB / 16 MiB) for owned TypedArray paths
4. TypedArray variants and non-zero-offset views in both directions
5. `evalJson` vs full `eval` (deep jsToDart) on array and object payloads
6. Multi-seed mean ± σ (`kBenchmarkDefaultSeeds`, default **8** runs) plus OS /
   CPU / executable banner for cross-commit comparison

Interactive option:

```bash
cd example && flutter run
# tap "Run Benchmarks" (same 8-run suite as the test default)
```

`benchmark/flutter_qjs_benchmark.dart` only prints these instructions if invoked
with `dart run` by mistake.

### Performance vs `flutter_qjs` baseline

Compared **`flutter_qjs_next` 2.0.0 pre-release (`5f1e0f9`)** against the original
**`flutter_qjs` baseline (`3261eb4`)** using the same **`BENCH_RUNS=32`** 32-seed
suite (`length=10000`, `iterations=40`). The `3261eb4` control uses a
compatibility runner: its 16 MiB JS→Dart case is omitted because it cannot
complete a practical multi-seed run, and its 1 MiB JS→Dart steady cases use two
iterations instead of twenty.

**Test environment**

- **CPU**: Intel(R) Core(TM) Ultra 7 155H (22 logical CPUs, x86_64)
- **OS / Kernel**: Arch Linux (`Linux 7.3.9-arch1-1 #1 SMP PREEMPT_DYNAMIC` for `5f1e0f9`; `Linux 7.1.3-arch1-3` on the same host for `3261eb4`)
- **SDK / Harness**: Flutter `3.44.1` (stable), Dart `3.12.1`, `flutter_tester` (debug test harness)
- **Runs**: `BENCH_RUNS=32` (32 fixed RNG seeds, mean ± σ)

| Scenario | `flutter_qjs` `3261eb4` (us/op) | `2.0.0` `5f1e0f9` (us/op) | Speedup |
|----------|--------------------------------:|--------------------------:|--------:|
| eval tiny (`1+1`, auto jobs on / off) | 4.1 | 5.3 / 4.7 | 0.8× / 0.9× * |
| host invoke `(a,b)=>a+b` | 2.4 | 1.2 | **2.0×** |
| string Dart→JS→Dart | 3.2 | 2.3 | **1.4×** |
| small Map Dart→JS→Dart | 21.1 | 15.8 | **1.3×** |
| Dart `Uint8List`→JS (1 MiB) | 141.6 | 36.2 | **3.9×** |
| Dart `Uint8List`→JS (16 MiB) | 16102.4 | 949.9 | **17.0×** |
| Dart `Float64List`→JS (10k) | 1863.5 | 4.0 | **466×** |
| eval large array (direct jsToDart) | 3004.1 | 2379.9 | **1.3×** |
| eval large object (direct jsToDart) | 5934.5 | 2823.3 | **2.1×** |
| evalJson large object (vs full eval) | 5934.5 | 2213.9 | **2.7×** |
| JS `Uint8Array`→Dart (1 KiB) | 602.7 | 4.0 | **151×** |
| JS `Uint8Array`→Dart (64 KiB) | 47392.2 | 12.4 | **3822×** |
| JS `Uint8Array`→Dart (1 MiB) | 975550.7 | 136.7 | **7136×** |
| fixed JS `Uint8Array`→Dart (16 MiB) | — † | 1220.6 | **13.1 GiB/s** |
| JS `Float64Array`→Dart (10k) | 7844.7 | 26.3 | **298×** |
| JS `Uint8ClampedArray`→Dart (offset) | 22206.8 | 6.7 | **3314×** |

\* `eval tiny` reflects embedded QuickJS `2026-06-04` + per-call interrupt/resource accounting and `autoExecutePendingJobs` draining (4.7 us/op with `autoExecutePendingJobs: false`).  
† `3261eb4` omits the 16 MiB JS→Dart case; `5f1e0f9` reaches `13.1 GiB/s` (~64% of raw `native memcpy`'s `20.6 GiB/s` on the same run).

**What improved most**

- **TypedArray / buffer paths** — bulk native buffer copy (plus external native
  finalizer-backed typed lists + `jsMemcpy` and reused probe slots for large
  JS→Dart transfers in `2.0.0`) instead of per-element marshalling (up to
  **466×** Dart→JS and **3314×–7136×** JS→Dart).
- **Direct `eval()` without `JsEvalResult` / `.toString()` (2.0.0)** — eliminating
  eager stringification plus the optimized JS→Dart TypedArray path cut
  `JS Float64Array→Dart (10k)` from `~512–623 us/op` on 1.x `evaluate()` down
  to **`26.3 us/op`** (**298×** over `3261eb4`), and cut `eval large object` to
  **`2823.3 us/op`** (**2.1×** over `3261eb4`). Use **`evalJson`** when you only
  need a JSON-like tree (**`2213.9 us/op`**, **2.7×**).
- **String / host invoke** — leaner FFI and value conversion (**2.0×** on `invoke`).

Raw logs (full 32-seed suite output + aggregated means & σ):  
`benchmark_results/3261eb4/3261eb4_BENCH_RUNS32.txt`,  
`benchmark_results/2.0.0/5f1e0f9_BENCH_RUNS32.txt` (summary in `benchmark_results/2.0.0/README.txt`).

Numbers are single-host microbenchmarks (Linux `flutter_tester`); treat them as
relative, not absolute product SLOs.

1.5.0 also removed a message posted on every call into JS: `invoke` is 2.2× faster in
this suite and ~4× over millions of calls, where 1.4 also held the backlog in
memory. See [Performance](doc/wiki/guides/performance.md#call-cost-since-150)
and `benchmark_results/87a7363/`.

### Soak / stress (long-haul)

Separate from micro-benchmarks: high-concurrency burn-in, RSS/metrics, fail-fast
dump (not us/op). Shared logic: `example/lib/soak_stress_runner.dart`.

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

On failure, a dump is written under `soak_dumps/` (config, pool stats, RSS,
recent ops, sample `getMemoryUsage`). Native core dump is optional/external
(`gcore` / `ulimit -c`).

## Architecture (short)

- `lib/flutter_qjs_next.dart` — main public API entrypoint (28 symbols, zero `dart:ffi` symbols)
- `lib/diagnostics.dart` — diagnostics, native memory/bridge telemetry, `JsTypedArrayTransfer` (12 symbols, zero overlap)
- `lib/src/` — implementation (runtime, isolate worker, pool, module bundles, Web APIs, FFI bindings)
- `cxx/ffi.cpp` — stable C ABI around QuickJS (`JSValue*` on the heap)
- `cxx/quickjs/` — embedded engine (the single copy all CMake platforms build; the iOS/macOS SPM trees are generated from it by `scripts/sync-native.sh`)

## Limitations / security

- Scripts run with full engine capability; do not eval untrusted code without your own sandbox policy.
- Prefer **`callTimeout`** (wall-clock interrupt) and the default **`memoryLimit`** (64 MiB) for untrusted scripts.
- No Flutter Web target (native FFI only) and no XHR; `fetch` is opt-in through `JsFetchOptions`.
- Dispose runtimes you create (`dispose()`) to free native resources.
- Module sources from `moduleHandler` are copied into QuickJS then **`free`’d in native** (no Dart microtask free race).
- `JSValue*` returned across the FFI boundary is heap-allocated; callers must free via the package APIs (`JsInvokable.dispose()` / runtime `dispose()`) — double-free of the same handle after dispose is undefined.

## References

- [bellard/quickjs](https://github.com/bellard/quickjs)
- [ekibun/flutter_qjs](https://github.com/ekibun/flutter_qjs)
- [abner/flutter_js](https://github.com/abner/flutter_js)
- [kodjodevf/flutter_qjs](https://github.com/kodjodevf/flutter_qjs)
