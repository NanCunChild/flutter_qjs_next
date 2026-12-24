# Performance

**English** · [简体中文](performance.zh-CN.md)

Production issues are often **process RSS, UI jank, and integration misuse** rather than us/op on small expressions. Ship with the [Production integration checklist](production-checklist.md).

## Prefer reuse

Creating a QuickJS engine is far more expensive than `eval` on a warm runtime.

- Long-lived feature → **one** `JsRuntime`  
- Parallel short scripts → **`JsRuntimePool`** with a modest `maxSize`  
- Avoid `createJsRuntime()` per request in a hot loop  
- Multi-tenant: prefer **`resetMode: JsResetMode.soft`**. Do **not** use `JsResetMode.hard` as a generic “memory fix” — it rebuilds the engine on every release (~19 % less throughput in the `no_typed_array` soak) and process RSS ends no lower. See [Soak RSS analysis](soak-rss-analysis.md).

## Choose the right eval path

| Workload | Prefer |
|----------|--------|
| Small expressions, mixed types, functions, large arrays & nested objects on `QuickJsRuntime` | `eval` (single-FFI fused call frame + iterative binary wire codec in `2.1.0`; **1.7×–2.7× faster than `evalJson`** on both large arrays and large objects) |
| Large JSON-like payloads across isolates (`JsIsolateRuntime`) or batched expressions | **`evalJson`** / **`evalJsonBatch`** (transfers a single JSON string across isolates) |
| Binary buffers | TypedArray / `Uint8List` bulk path (ephemeral JS→Dart `>= 16 KiB` buffers are zero-copy stolen in `2.1.0`), not nested JS arrays of numbers |
| Same script many times | `compile` once + `evalBytecode` |

**Misuse that burns CPU and memory:** deep `eval` on multi‑MiB graphs, binary as `number[]`, and Dart→JS bulk copies in a tight UI-isolate loop.

## Cache host callables

```dart
final add = js.eval('(a,b)=>a+b') as JsInvokable;
// invoke many times
add.dispose();
```

Creating a new function value every call allocates and needs dispose discipline.

### Call cost since 1.5.0

Calls into JS became much cheaper in 1.5.0. Before it, `JsInvokable.invoke`,
`evalJson` and `callFunction` posted a message to the engine's event-loop
port on every call, and nothing read it unless `dispatch()` was running. The
cost grew with the backlog. One engine, no `dispatch()`, millions of calls
(`benchmark_results/87a7363/`):

| Call | 1.4 (`75f5289`) | 1.5.0 | |
|---|---:|---:|---:|
| `invoke` `(a,b)=>a+b` | 2.09 µs | 0.50 µs | 4.2× |
| `invoke` identity, short string | 4.12 µs | 0.71 µs | 5.8× |
| `invoke` identity, 1 KiB `Uint8List` | 10.3 µs | 2.6 µs | 4.0× |
| `evalJson('[1,2,3]')` | 13.8 µs | 8.1 µs | 1.7× |
| `eval('1+1')` (no port message either way) | 5.5 µs | 3.6 µs | 1.5× |
| process RSS after the run | 2.7 GiB | 173 MiB | |

`eval` never posted the message; it got slower on 1.4 only because the
backlog from the earlier cases had grown the Dart heap. In the standard suite
(`benchmark_test.dart`, a few hundred calls per case, so little backlog) the
same fix shows as 2.2× on `invoke host`, 1.7× on string identity and 1.2–1.7×
on the small TypedArray calls; large copies and `eval` are unchanged.

## Jobs

Default `autoExecutePendingJobs: true` drains the job queue after evals. For micro-benchmarks of pure sync work you may disable it; for real apps leave it on unless you pump yourself.

## Benchmarks in this repo

```bash
cd example
flutter test test/benchmark_test.dart --dart-define=BENCH_RUNS=1
```

The checked-in reference comparison uses `BENCH_RUNS=32` on Linux with the
current runner. Results are grouped by commit under `benchmark_results/`:

- `benchmark_results/3261eb4/3261eb4_BENCH_RUNS32.txt` (`flutter_qjs` pre-optimization baseline, 32 seeds)
- `benchmark_results/1c9561d/optimized_BENCH_RUNS32_clamped.txt` (1.x bulk-buffer optimization baseline, 32 seeds)
- `benchmark_results/2.0.0/5f1e0f9_BENCH_RUNS32.txt` (`2.0.0` direct-`eval` + JS→Dart external-buffer TypedArray copy baseline, 32 seeds; summary in `benchmark_results/2.0.0/README.txt`)
- `benchmark_results/2.1.0/41146c9_BENCH_RUNS32_debug.txt` & `41146c9_BENCH_RUNS32_release.txt` (`2.1.0` fused call frames, direct Latin-1/UTF-16 strings, iterative single-FFI binary wire codec, zero-copy JS→Dart TypedArray ownership steal, and external buffer pool, 32 seeds in both Debug and Release `.so`; summary in `benchmark_results/2.1.0/README.txt`)

The `3261eb4` log is a compatibility baseline. That old implementation cannot
complete the 16 MiB JS→Dart case in a practical 32-seed run, so that case is
omitted and its 1 MiB steady cases use two iterations. Use the comparison for
directional evidence, not product SLOs or exact apples-to-apples ratios.

For TypedArray / ArrayBuffer transfers:
- **Dart → JS**: buffers `<= 2 KiB` are inlined directly into the fused native
  call frame, while `> 2 KiB` through `16 MiB` reuse the tiered native external
  buffer pool; for zero-copy handoff without copying Dart heap memory, allocate
  a transfer buffer directly with `JsTypedArrayTransfer.of(kind, elementCount)`
  from `package:flutter_qjs_next/diagnostics.dart`.
- **JS → Dart**: exclusively-owned JS TypedArrays / ArrayBuffers (`>= 16 KiB`,
  non-shared, non-resizable, non-scrubbed, slack `<= 64 KiB`) — both top-level
  and nested inside exclusively-owned plain objects / fast arrays — are
  **zero-copy stolen** directly into a Dart GC-owned external `TypedData` view
  (0 copy bytes, detaching the ephemeral JS buffer). Retained, aliased,
  sliced-with-large-slack, shared, resizable, or scrubbed buffers fall back to a
  bulk `memcpy` backed by the tiered native external buffer pool (small/medium
  `<= 2 MiB` up to 32 entries / `16 MiB` total, plus a single `<= 16 MiB`
  large-block slot auto-evicted after 2 s idle or on `runGC()` / `dispose()` /
  `trimNativeHeap()`), preserving full JS mutation isolation and post-`dispose()`
  safety.

Bridge operation counters (`readBridgeStatsReport()` from `diagnostics.dart`) are exercised in:

```bash
cd example
flutter test test/bridge_diagnostics_test.dart
```

The test prints `BRIDGE_STATS` JSON records containing native allocation calls and
bytes, bridge copy calls and bytes, explicit native `memcpy` calls and bytes,
owned-buffer release callbacks, and TypedArray creation/data-access counts. The
counters are diagnostic only and do not prove zero-copy behavior.

For a one-shot counter benchmark covering representative 1 MiB paths, run:

```bash
cd example
flutter test test/bridge_counter_benchmark_test.dart
```

Captured results are stored under `benchmark_results/<commit-short-hash>/` so
measurements from different revisions remain separate.

## UI isolate

`eval` / `evalJson` / bulk bridge work on `QuickJsRuntime` is **synchronous on the calling isolate**. Multi‑ms or multi‑MiB work on the UI isolate causes jank — move it off-UI with `JsIsolateRuntime` (or a dedicated worker isolate) when latency matters.

## Logging

`JsLogger` and `console.*` have cost; raise level or disable in hot production paths if needed.

## See also

- [Production integration checklist](production-checklist.md)  
- [Memory & lifecycle](memory-and-lifecycle.md)  
- [Multi-tenant pool](../recipes/multi-tenant-pool.md)  
- [Testing & benchmarks](../testing-and-benchmarks.md)  
