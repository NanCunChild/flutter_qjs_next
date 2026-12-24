flutter_qjs_next 2.2.0 bridge + QuickJS VM optimization micro-benchmark archive (commit db7da0c)

Test environment:
- CPU: Intel(R) Core(TM) Ultra 7 155H (22 logical CPUs, x86_64)
- OS / Kernel: Arch Linux — Linux 7.3.9-arch1-1 #1 SMP PREEMPT_DYNAMIC (2026-12-14)
- SDK / Harness: Flutter 3.44.1 (stable), Dart 3.12.1, flutter_tester
- Command (debug native .so, apples-to-apples vs 3261eb4, 2.0.0 5f1e0f9, and 2.1.0 41146c9):
  cd example && flutter test test/benchmark_test.dart --dart-define=BENCH_RUNS=32 --reporter expanded
- Command (release native .so, -O3 C/C++ library via FLUTTER_QJS_NEXT_LIBRARY):
  FLUTTER_QJS_NEXT_LIBRARY="$PWD/example/build/linux/x64/release/bundle/lib/libflutter_qjs_next_plugin.so" \
  bash -c 'cd example && flutter test test/benchmark_test.dart --dart-define=BENCH_RUNS=32 --reporter expanded'
- Suite: BENCH_RUNS=32, length=10000, iterations=40 (same 32 RNG seeds as 3261eb4, 5f1e0f9, and 41146c9)
- Control groups:
  - flutter_qjs baseline commit 3261eb4 (`benchmark_results/3261eb4/3261eb4_BENCH_RUNS32.txt`)
  - flutter_qjs_next 2.0.0 commit 5f1e0f9 (`benchmark_results/2.0.0/5f1e0f9_BENCH_RUNS32.txt`)
  - flutter_qjs_next 2.1.0 commit 41146c9 (`benchmark_results/2.1.0/41146c9_BENCH_RUNS32_{debug,release}.txt`)

Files:
- db7da0c_BENCH_RUNS32_debug.txt     Raw 32-seed output with Debug native .so (apples-to-apples with 2.1.0, 2.0.0 & 3261eb4).
- db7da0c_BENCH_RUNS32_release.txt   Raw 32-seed output with Release (-O3) native .so.

Contemporaneous native memcpy reference (n=32, mean ± σ | med | p95):
- native memcpy (1 KiB):     Debug   0.0 ± 0.0 (med   0.0, p95   0.0) us   | Release   0.0 ± 0.0 (med   0.0, p95   0.0) us
- native memcpy (64 KiB):    Debug   1.1 ± 0.1 (med   1.1, p95   1.2) us   | Release   1.1 ± 0.0 (med   1.1, p95   1.2) us  [57.3 GiB/s]
- native memcpy (1 MiB):     Debug  26.1 ± 2.8 (med  26.3, p95  30.4) us   | Release  25.7 ± 3.4 (med  25.7, p95  31.4) us  [38.9 GiB/s]
- native memcpy (16 MiB):    Debug 599.3 ± 91.6 (med 570.4, p95 794.7) us  | Release 684.3 ± 261.8 (med 630.6, p95 797.6) us [25.4 GiB/s]

Selected summary (n=32, mean ± σ | med | p95) — Debug & Release native .so:
- eval tiny (auto jobs on):             Debug    0.7 ± 0.2 (med    0.7, p95    1.0) | Release    0.2 ± 0.1 (med    0.2, p95    0.4) us/op
- eval tiny (auto jobs off):            Debug    0.7 ± 0.2 (med    0.7, p95    1.0) | Release    0.3 ± 0.1 (med    0.2, p95    0.5) us/op
- eval unique tiny (uncached):          Debug    3.9 ± 0.5 (med    3.7, p95    5.2) | Release    1.1 ± 0.4 (med    1.0, p95    2.0) us/op
- evalJson small ({a:1,b:"x"}):         Debug    5.1 ± 1.3 (med    4.6, p95    6.2) | Release    1.6 ± 1.1 (med    1.2, p95    2.4) us/op
- invoke host (a,b)=>a+b:               Debug    0.4 ± 0.2 (med    0.3, p95    0.8) | Release    0.2 ± 0.2 (med    0.1, p95    0.6) us/op
- string Dart->JS->Dart (identity):     Debug    0.6 ± 0.5 (med    0.4, p95    1.6) | Release    0.3 ± 0.4 (med    0.2, p95    1.0) us/op
- small Map Dart->JS->Dart (identity):  Debug    6.8 ± 2.8 (med    6.1, p95   11.5) | Release    4.3 ± 3.1 (med    3.3, p95   10.5) us/op
- Dart Uint8List->JS steady (1 KiB):    Debug    1.5 ± 0.7 (med    1.2, p95    3.0) | Release    0.6 ± 0.6 (med    0.3, p95    1.7) us/op
- Dart Uint8List->JS steady (64 KiB):   Debug    2.9 ± 1.3 (med    2.4, p95    5.4) | Release    1.9 ± 0.8 (med    1.5, p95    3.6) us/op  [med 40.7 GiB/s]
- Dart Uint8List->JS steady (1 MiB):    Debug   32.3 ± 8.2 (med   30.3, p95   45.9) | Release   29.4 ± 5.6 (med   27.5, p95   36.7) us/op  [med 36.4 GiB/s]
- Dart Uint8List->JS steady (16 MiB):   Debug  642.9 ± 138.1 (med 579.2, p95 899.9) | Release  697.8 ± 146.1 (med 670.7, p95 910.6) us/op [med 23.9–27.6 GiB/s]
- Dart Float64List->JS (10000):         Debug    3.2 ± 0.8 (med    2.9, p95    5.2) | Release    2.2 ± 0.7 (med    2.0, p95    3.7) us/op  [med 39.1 GiB/s]
- eval large array (direct jsToDart):   Debug 1229.5 ± 50.3 (med 1220.8, p95 1267.0)| Release  342.3 ± 39.6 (med  334.9, p95  351.8) us/op
- evalJson large array:                 Debug 2941.9 ± 60.2 (med 2928.3, p95 3058.0)| Release  935.9 ± 32.0 (med  927.9, p95  986.7) us/op
- eval large object (direct jsToDart):  Debug  876.5 ± 40.3 (med  870.0, p95  891.3)| Release  352.6 ± 48.6 (med  342.7, p95  371.7) us/op
- evalJson large object:                Debug 2264.7 ± 36.7 (med 2262.7, p95 2307.0)| Release  603.0 ± 12.5 (med  601.1, p95  625.7) us/op
- JS allocate Uint8Array->Dart (1 KiB): Debug    1.3 ± 0.4 (med    1.1, p95    2.4) | Release    0.4 ± 0.2 (med    0.3, p95    0.9) us/op
- JS allocate Uint8Array->Dart (64 KiB):Debug    8.5 ± 2.4 (med    7.8, p95   10.5) | Release    7.5 ± 2.3 (med    6.7, p95    9.1) us/op  [med 9.3 GiB/s]
- JS allocate Uint8Array->Dart (1 MiB): Debug  116.3 ± 58.2 (med  97.2, p95  259.0) | Release  110.4 ± 44.9 (med   97.0, p95  175.6) us/op [med 10.3 GiB/s]
- JS allocate Uint8Array->Dart (16 MiB):Debug 1355.7 ± 372.1 (med 1442.7, p95 1820.0)| Release 1401.3 ± 365.9 (med 1493.5, p95 1873.6) us/op [zero-copy steal]
- fixed JS Uint8Array->Dart (1 MiB):    Debug  150.7 ± 58.5 (med 128.0, p95  305.8) | Release  138.1 ± 44.2 (med  124.0, p95  172.3) us/op [med 8.1 GiB/s]
- fixed JS Uint8Array->Dart (16 MiB):   Debug 1043.5 ± 146.1 (med 1055.3, p95 1248.0)| Release 1078.1 ± 164.3 (med 1122.7, p95 1282.9) us/op [14.8–15.3 GiB/s]
- JS Float64Array->Dart (10000):        Debug   13.8 ± 2.0 (med   13.0, p95   17.5) | Release   11.5 ± 1.5 (med   11.5, p95   13.5) us/op  [med 6.6 GiB/s]
- fixed JS Uint8Clamped->Dart (offset): Debug    3.9 ± 1.5 (med    3.4, p95    6.4) | Release    3.1 ± 1.3 (med    2.9, p95    4.7) us/op  [med 10.8 GiB/s]
- fixed JS Uint8 offset->Dart:          Debug    3.1 ± 1.9 (med    2.8, p95    6.5) | Release    2.7 ± 2.5 (med    2.1, p95    6.2) us/op  [med 14.7 GiB/s]
- nested {data: Uint8Array}->Dart 1MiB: Debug  135.1 ± 83.0 (med 109.2, p95  286.3) | Release  118.7 ± 54.4 (med  103.9, p95  217.0) us/op [zero-copy steal]
- nested retained {data: TA}->Dart 1MiB:Debug  102.3 ± 24.8 (med  94.8, p95  133.8) | Release  101.0 ± 49.1 (med   81.5, p95  197.7) us/op [med 12.3 GiB/s]
- QJS VM: TypedArray sum+write (64 KiB):Debug 11807.3 ± 100.6 (med 11810.4)         | Release 2510.1 ± 64.1 (med 2492.8, p95 2602.7) us/op
- QJS VM: Array.push + method (10000):  Debug  1111.3 ± 20.5 (med 1109.9)           | Release  237.6 ± 8.0 (med  236.1, p95  243.7) us/op
- QJS VM: dict[key]++ histogram (10000):Debug  1211.6 ± 34.9 (med 1210.0)           | Release  373.8 ± 6.0 (med  373.7, p95  380.7) us/op
- QJS VM: charCodeAt+Math+Map.get (10k):Debug  2907.2 ± 116.6 (med 2886.7)          | Release  633.8 ± 23.4 (med  629.9, p95  648.7) us/op

Key architectural changes in 2.2.0 (100% API-compatible with 2.0.0 / 2.1.0):
1. Bridge review fixes (9065e31, 1c4d5e8, c4e03e6):
   - Fused single-FFI `jsEvalJsonFast` (`<= 64 KiB` JSON on `FastBridgeFrame`).
   - Dart->JS TypedArray/ArrayBuffer inline (`<= 2 KiB`) and pooled (`> 2 KiB .. 16 MiB`)
     buffers via `jsAllocPooledBuffer`/`jsFreePooledBuffer` with `QJS_STEAL_POOLED`.
   - Two-tier LIFO `JsExternalBufferPool`: small/medium tier `<= 2 MiB` (32 entries / 16 MiB)
     with reverse LIFO exact-size lookup + single-slot `<= 16 MiB` large tier (2s idle TTL,
     drained on `runGC()`/`dispose()`/`trimNativeHeap()`).
   - Zero-copy steal and pooled copy inside `qjs_encode_wire` (`QjsWireExternalOps`) for
     ephemeral vs retained nested TypedArrays (`{ data: new Uint8Array(...) }`).
2. QuickJS Tier 1 VM fast paths (cc9df7c):
   - Inline TypedArray element opcodes (`GET_ARRAY_EL_INLINE`, `OP_get_array_el3`,
     `OP_put_array_el`), fast-array/TypedArray non-numeric property skip + `.length`
     fast paths, 16-slot per-context compiled eval bytecode LRU cache (`<= 4 KiB`),
     and `-O3` for non-Debug GCC/Clang builds.
3. QuickJS Tier 2 standalone VM fast paths in `cxx/quickjs/qjs_opt_vm.h` (9b53f36):
   - Zero struct/GC/bytecode-format changes, 6 toggleable (`-DQJS_OPT_VM=0`) macro hooks
     in `JS_CallInternal`: direct C-function call dispatch bypassing the 512 B recursive
     `JS_CallInternal` trampoline + leaf fast paths (`Math.*`, `Array.push`/`pop`,
     `String.charCodeAt`, `Map.get`/`has`, `Set.has`), primitive string/rope prototype
     method lookup, and interned-atom `dict[key]` / `dict[key] = v` / `dict[key]++` /
     `str[i]` fast paths (1.14x–1.46x faster in pure-C `-O3` A/B benchmarks).
