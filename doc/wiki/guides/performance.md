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
| Small expressions, mixed types, functions, large arrays & nested objects on `QuickJsRuntime` | `eval` (single-FFI fused call frame + iterative binary wire codec + 16-slot compiled eval LRU cache in `2.1.0+`/`2.2.0`; **1.7×–2.7× faster than `evalJson`** on both large arrays and large objects) |
| Large JSON-like payloads across isolates (`JsIsolateRuntime`) or batched expressions | **`evalJson`** / **`evalJsonBatch`** (fused single-FFI `jsEvalJsonFast` for `<= 64 KiB` on `QuickJsRuntime`; transfers a single JSON string across isolates on `JsIsolateRuntime`) |
| Binary buffers | TypedArray / `Uint8List` bulk path (ephemeral top-level & nested JS→Dart `>= 16 KiB` buffers are zero-copy stolen in `2.2.0+`; `2.2.1` unifies QuickJS raw large blocks & stolen `QJS_STEAL_LIBC` buffers into the bounded LIFO/LRU pool alongside Dart→JS inline frames / pooled buffers), not nested JS arrays of numbers |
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

Default `autoExecutePendingJobs: true` drains the job queue after evals. Since `2.2.1`, `executePendingJobs()` drains microtask batches inside a single native FFI transition (`jsExecutePendingJobs`) while preserving per-job `callTimeout` windows and `evalCount` metrics, and `dispatch()` coalesces wake-ups so high-frequency `eval` calls with `dispatch()` active no longer accumulate an event-loop port backlog. For micro-benchmarks of pure sync work you may disable `autoExecutePendingJobs`; for real apps leave it on unless you pump yourself.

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
- `benchmark_results/2.2.0/db7da0c_BENCH_RUNS32_debug.txt` & `db7da0c_BENCH_RUNS32_release.txt` (`2.2.0` fused `evalJson`, Dart→JS inline/pooled TypedArrays, two-tier LIFO external buffer pool up to `16 MiB`, nested zero-copy TypedArray steal in `qjs_encode_wire`, and QuickJS Tier 1 + Tier 2 standalone VM fast paths in `cxx/quickjs/qjs_opt_vm.h`; 32 seeds with mean, median, p95, and contemporaneous `native memcpy`; summary in `benchmark_results/2.2.0/README.txt`)
- `benchmark_results/2.2.1/795291b_BENCH_RUNS32_debug.txt` & `795291b_BENCH_RUNS32_release.txt` (`2.2.1` unified external + raw large buffer pool with LRU front-eviction and lock-free `free()`, fused JS→Dart host callbacks, batched `executePendingJobs()`, coalesced `dispatch()`, 4-lane eval-cache hash, unaligned UTF-16 wire codecs, and SWAR ASCII `TextEncoder`/`TextDecoder`; 32 seeds with mean, median, p95, and contemporaneous `native memcpy`; summary in `benchmark_results/2.2.1/README.txt`)

### <a id="multi-version-benchmarks"></a>Multi-version benchmarks (`BENCH_RUNS=32`)

All snapshots below were collected on the same 22-core Linux x64 host (`Intel Core Ultra 7 155H`, `flutter_tester`, `BENCH_RUNS=32`, `length=10000`, `iterations=40`, same 32 RNG seeds). Because host memory bandwidth fluctuates slightly across runs and steal/pool paths have higher tail variance, `2.2.0+` reports **mean [median / p95]** alongside **contemporaneous `native memcpy`**.

| Scenario (us/op, lower is better) | `flutter_qjs` `3261eb4` (Debug) | `2.0.0` `5f1e0f9` (Debug) | `2.1.0` `41146c9` (Debug) | `2.1.0` `41146c9` (Release `.so`) | `2.2.0` `db7da0c` (Debug, mean [med / p95]) | `2.2.0` `db7da0c` (Release `.so`, mean [med / p95]) | `2.2.1` `795291b` (Debug, mean [med / p95]) | `2.2.1` `795291b` (Release `.so`, mean [med / p95]) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| eval tiny (`1+1`, jobs on / off) | 4.1 | 5.3 / 4.7 | 3.5 / 3.4 | 1.0 / 0.9 | 0.7 / 0.7 [0.7 / 1.0] | 0.2 / 0.3 [0.2 / 0.4] | **0.7 / 0.7** [0.6 / 1.0] | **0.2 / 0.2** [0.2 / 0.4] |
| eval unique tiny (uncached) | — | — | — | — | 3.9 [3.7 / 5.2] | 1.1 [1.0 / 2.0] | **4.0** [3.8 / 5.1] | **1.1** [1.0 / 1.6] |
| `evalJson` small (`{a:1,b:"x"}`) | — | — | — | — | 5.1 [4.6 / 6.2] | 1.6 [1.2 / 2.4] | **5.1** [4.7 / 6.4] | **1.6** [1.2 / 2.6] |
| host invoke `(a,b)=>a+b` | 2.4 | 1.2 | 0.4 | 0.2 | 0.4 [0.3 / 0.8] | 0.2 [0.1 / 0.6] | **0.3** [0.2 / 0.5] | **0.2** [0.1 / 0.3] |
| string Dart→JS→Dart | 3.2 | 2.3 | 0.6 | 0.3 | 0.6 [0.4 / 1.6] | 0.3 [0.2 / 1.0] | **0.5** [0.4 / 0.7] | **0.3** [0.2 / 0.9] |
| small Map Dart→JS→Dart | 21.1 | 15.8 | 7.6 | 4.1 | 6.8 [6.1 / 11.5] | 4.3 [3.3 / 10.5] | **6.1** [5.3 / 7.8] | **3.4** [2.4 / 4.7] |
| Dart `Uint8List`→JS (1 MiB) | 141.6 | 36.2 | 28.7 | 27.7 | 32.3 [30.3 / 45.9] | 29.4 [27.5 / 36.7] | **34.6** [29.8 / 58.9] | **33.6** [32.5 / 44.1] |
| Dart `Uint8List`→JS (16 MiB) | 16102.4 | 949.9 | 761.7 | 778.4 | 642.9 [579.2 / 899.9] | 697.8 [670.7 / 910.6] | **817.9** [747.5 / 1142.8] | **948.1** [934.0 / 1217.0] |
| Dart `Float64List`→JS (10k) | 1863.5 | 4.0 | 3.1 | 2.1 | 3.2 [2.9 / 5.2] | 2.2 [2.0 / 3.7] | **3.1** [2.8 / 4.4] | **2.2** [1.9 / 3.4] |
| eval large array (direct / `evalJson`) | 3004.1 | 2379.9 / 2955.6 | 1207.1 / 2911.3 | 339.2 / 924.0 | 1229.5 [1220.8 / 1267.0] / 2941.9 | 342.3 [334.9 / 351.8] / 935.9 | **1301.2** [1261.0 / 1432.2] / 3077.5 | **371.8** [358.8 / 415.0] / 1001.0 |
| eval large object (direct / `evalJson`) | 5934.5 | 2823.3 / 2213.9 | 897.4 / 2147.4 | 366.0 / 607.8 | 876.5 [870.0 / 891.3] / 2264.7 | 352.6 [342.7 / 371.7] / 603.0 | **913.1** [885.1 / 1019.4] / 2306.9 | **372.7** [355.3 / 468.6] / 635.4 |
| JS `Uint8Array`→Dart (1 KiB) | 602.7 | 4.0 | 1.3 | 0.5 | 1.3 [1.1 / 2.4] | 0.4 [0.3 / 0.9] | **1.3** [1.2 / 2.1] | **0.4** [0.3 / 0.8] |
| JS `Uint8Array`→Dart (64 KiB) | 47392.2 | 12.4 | 8.7 | 7.3 | 8.5 [7.8 / 10.5] | 7.5 [6.7 / 9.1] | **8.8** [8.3 / 10.7] | **8.0** [7.4 / 10.8] |
| JS `Uint8Array`→Dart (1 MiB) | 975550.7 | 136.7 | 105.1 | 105.5 | 116.3 [97.2 / 259.0] | 110.4 [97.0 / 175.6] | **145.0** [116.6 / 306.0] | **132.6** [104.5 / 286.1] |
| JS allocate `Uint8Array`→Dart (16 MiB) | — † | 3555.1 | 1640.5 | 1696.8 | 1355.7 [1442.7 / 1820.0] | 1401.3 [1493.5 / 1873.6] | **1092.3** [1034.5 / 1768.3] | **1158.0** [1241.7 / 1753.5] |
| fixed JS `Uint8Array`→Dart (1 MiB) | — † | 325.1 | 141.0 | 171.9 | 150.7 [128.0 / 305.8] | 138.1 [124.0 / 172.3] | **168.2** [149.3 / 281.3] | **155.4** [137.4 / 273.8] |
| fixed JS `Uint8Array`→Dart (16 MiB) | — † | 1220.6 | 1149.0 | 1115.5 | 1043.5 [1055.3 / 1248.0] | 1078.1 [1122.7 / 1282.9] | **1325.2** [1295.3 / 1721.0] | **1375.5** [1341.4 / 1658.6] |
| nested `{data: Uint8Array}`→Dart (1 MiB) | — | — | — | — | 135.1 [109.2 / 286.3] | 118.7 [103.9 / 217.0] | **128.1** [106.9 / 264.4] | **123.4** [97.2 / 284.4] |
| nested retained `{data: TA}`→Dart (1 MiB) | — | — | — | — | 102.3 [94.8 / 133.8] | 101.0 [81.5 / 197.7] | **105.4** [95.7 / 148.3] | **105.9** [87.6 / 177.0] |
| JS `Float64Array`→Dart (10k) | 7844.7 | 26.3 | 19.0 | 15.0 | 13.8 [13.0 / 17.5] | 11.5 [11.5 / 13.5] | **14.6** [14.3 / 17.9] | **13.1** [12.7 / 17.0] |
| JS `Uint8ClampedArray`→Dart (offset) | 22206.8 | 6.7 | 3.6 | 3.8 | 3.9 [3.4 / 6.4] | 3.1 [2.9 / 4.7] | **4.5** [4.1 / 6.4] | **4.6** [3.9 / 6.7] |
| QJS VM: TypedArray sum+write (64 KiB) | — | — | — | — | 11807.3 [med 11810.4] | 2510.1 [2492.8 / 2602.7] | **12184.1** [12114.1 / 12589.7] | **2578.0** [2541.7 / 2768.0] |
| QJS VM: `Array.push` + method (10k) | — | — | — | — | 1111.3 [med 1109.9] | 237.6 [236.1 / 243.7] | **1162.5** [1154.6 / 1191.9] | **257.7** [254.4 / 274.9] |
| QJS VM: `dict[key]++` histogram (10k) | — | — | — | — | 1211.6 [med 1210.0] | 373.8 [373.7 / 380.7] | **1247.2** [1236.6 / 1305.6] | **386.1** [378.6 / 423.7] |
| QJS VM: `charCodeAt`+`Math`+`Map.get` (10k) | — | — | — | — | 2907.2 [med 2886.7] | 633.8 [629.9 / 648.7] | **2889.1** [2860.3 / 3077.9] | **648.9** [639.5 / 710.8] |
| JS→Dart host call ×200 (2 ints) | — | — | — | — | — | — | **89.8** [78.7 / 117.2] | **50.5** [41.2 / 65.5] |
| JS→Dart host call ×200 (object arg) | — | — | — | — | — | — | **449.1** [407.7 / 526.5] | **225.7** [182.3 / 298.1] |
| JS→Dart host echo ×200 (string) | — | — | — | — | — | — | **124.4** [103.8 / 149.4] | **67.7** [52.8 / 72.2] |
| JS→Dart host call ×50 (`Uint8Array` 4K) | — | — | — | — | — | — | **46.8** [43.8 / 55.5] | **38.7** [35.2 / 54.6] |
| Promise drain (1000 jobs) | — | — | — | — | — | — | **2266.1** [2211.8 / 2454.7] | **475.8** [459.9 / 550.5] |
| `TextEncoder.encode` ASCII (4 KiB) | — | — | — | — | — | — | **1.6** [1.5 / 1.8] | **0.5** [0.5 / 0.6] |
| `TextDecoder.decode` ASCII (4 KiB) | — | — | — | — | — | — | **4.4** [4.3 / 4.9] | **0.9** [0.9 / 1.1] |
| Contemporaneous `native memcpy` (1 MiB) | — | 36.5 | 25.1 | 24.7 | 26.1 [26.3 / 30.4] | 25.7 [25.7 / 31.4] | 28.1 [26.1 / 39.6] | 31.9 [27.6 / 52.6] |
| Contemporaneous `native memcpy` (16 MiB) | — | 778.4 | 649.8 | 653.7 | 599.3 [570.4 / 794.7] | 684.3 [630.6 / 797.6] | 755.5 [700.5 / 1075.1] | 889.8 [844.4 / 1207.4] |

In standalone pure-C `-O3` A/B benchmarks (`-DQJS_OPT_VM=0` vs `1` on pinned CPU 0), the upgrade-isolated Tier 2 header (`cxx/quickjs/qjs_opt_vm.h`) adds **1.14×–1.46×** on top of Tier 1 across JS hot loops (`String.charCodeAt` 1.46×, `Array.push+pop` 1.44×, `dict[key]++` 1.39×, `dict[key]=v` 1.34×, `dict[key]` 1.30×, `Math.sqrt+abs` 1.25×, `Math.min+max` 1.22×, `Math.imul` 1.22×, `Array.push` 1.19×, `Set.has` 1.17×, `Math.atan2` 1.16×, `Map.get` 1.14×) with zero regressions on own-property loads (`1.00×`).

### 2.2.1 bridge, pool, host-callback & dispatch highlights

In addition to the full 32-seed `2.2.1` (`795291b`) archive above (notably cutting `JS allocate Uint8Array→Dart 16 MiB` from `1355.7 / 1401.3` to **`1092.3 / 1158.0 us/op`** despite slower contemporaneous host `memcpy`, and `small Map Dart→JS→Dart` Release from `4.3` [med `3.3`, p95 `10.5`] to **`3.4` [med `2.4`, p95 `4.7`] us/op**), targeted controlled Release `-O3` A/B microbenchmarks (`n=7` medians on the same host vs `2.2.0`) show:

- **Fused JS→Dart host callbacks (`js_channel`):** pre-classified `HostArgRec` (zero FFI for primitives/strings/`DartObject`), native `qjs_encode_wire` for plain objects/arrays, detachment-safe TypedArray args, `HostRet` primitive returns, direct arity dispatch in `_DartFunction.invoke`, flat-list fast path in `JsRef`, and cached `JSContext → RuntimeOpaque` lookup — `×1000 (2 ints)` **`465.85 → 198.88 us/op`** (**2.34×**), `×200 (object arg)` **`366.63 → 189.35 us/op`** (**1.94×**), `host echo ×500 (string)` **`251.07 → 127.13 us/op`** (**1.97×**).
- **Unified external + raw large buffer pool:** `free()` (`munmap`) and idle timestamps moved outside `g_ext_pool_mu`, lockless fast-skip on empty small/medium misses, LRU front-eviction, and unified recycling of QuickJS `>= 64 KiB` raw allocations and stolen `QJS_STEAL_LIBC` buffers (`jsReleaseRawBuffer`) plus direct typed `Pointer<T>.asTypedList` — retained `32 KiB` **`10.20 → 4.13 us/op`** (**2.47×**), retained `1 MiB` **`112.89 → 65.43 us/op`** (**1.73×**), ephemeral JS allocate `Uint8Array 16 MiB` steal **`698.40 us/op`**.
- **Batched jobs, coalesced `dispatch()`, eval-cache hash & Web codecs:** `executePendingJobs()` batches 1000 jobs in **`452.30 us/op`** (vs `506.38`, **1.12×**); coalesced `dispatch()` cuts `eval tiny` with `dispatch()` active from `0.91` to **`0.19 us/op`** (**4.79×**) and 20k-eval backlog drain from `49,004` to **`138 us`** (**355×**); 4-lane 64-bit eval-cache hash speeds up cached ~4 KiB scripts **`11.96 → 8.68 us/op`** (**1.38×**); SWAR 8-byte ASCII fast paths bring native `TextEncoder` / `TextDecoder` 4 KiB ASCII to **`0.76` / `1.19 us/op`**.

The `3261eb4` log is a compatibility baseline. That old implementation cannot
complete the 16 MiB JS→Dart case in a practical 32-seed run, so that case is
omitted and its 1 MiB steady cases use two iterations. Use the comparison for
directional evidence, not product SLOs or exact apples-to-apples ratios.

For TypedArray / ArrayBuffer transfers:
- **Dart → JS**: buffers `<= 2 KiB` are inlined directly into the fused native
  call frame, while `> 2 KiB` through `16 MiB` reuse the bounded native external
  buffer pool; for zero-copy handoff without copying Dart heap memory, allocate
  a transfer buffer directly with `JsTypedArrayTransfer.of(kind, elementCount)`
  from `package:flutter_qjs_next/diagnostics.dart`.
- **JS → Dart**: exclusively-owned JS TypedArrays / ArrayBuffers (`>= 16 KiB`,
  non-shared, non-resizable, non-scrubbed, slack `<= 64 KiB`) — both top-level
  and nested inside exclusively-owned plain objects / fast arrays — are
  **zero-copy stolen** directly into a Dart GC-owned external `TypedData` view
  via direct typed `Pointer<T>.asTypedList` (0 copy bytes, detaching the
  ephemeral JS buffer; stolen libc blocks return to the unified raw pool via
  `jsReleaseRawBuffer` on Dart GC). Retained, aliased, sliced-with-large-slack,
  shared, resizable, or scrubbed buffers fall back to a bulk `memcpy` backed by
  the unified two-tier native buffer pool (small/medium `<= 2 MiB` up to 32
  entries / `16 MiB` total with LIFO lookup + LRU front-eviction, plus a single
  `<= 16 MiB` large-block slot auto-evicted after 2 s idle or on `runGC()` /
  `dispose()` / `trimNativeHeap()`, with all `free()` calls performed outside
  the pool mutex), preserving full JS mutation isolation and post-`dispose()`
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
