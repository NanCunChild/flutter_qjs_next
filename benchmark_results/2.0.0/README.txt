flutter_qjs_next 2.0.0 pre-release micro-benchmark archive (commit 08d59e3)

Test environment:
- CPU: Intel(R) Core(TM) Ultra 7 155H (22 logical CPUs, x86_64)
- OS / Kernel: Arch Linux — Linux 7.3.9-arch1-1 #1 SMP PREEMPT_DYNAMIC (2026-12-14)
- SDK / Harness: Flutter 3.44.1 (stable), Dart 3.12.1, flutter_tester (debug)
- Command: cd example && flutter test test/benchmark_test.dart --dart-define=BENCH_RUNS=32 --reporter expanded
- Suite: BENCH_RUNS=32, length=10000, iterations=40 (same 32 RNG seeds as control group 3261eb4)
- Control group: flutter_qjs baseline commit 3261eb4 (`benchmark_results/3261eb4/3261eb4_BENCH_RUNS32.txt`,
  same 22-core Linux x64 host & flutter_tester, BENCH_RUNS=32)

Files:
- 08d59e3_BENCH_RUNS32.txt   Raw output of test/benchmark_test.dart (32 seeds, mean ± σ).

Selected summary (mean ± σ, n=32) vs flutter_qjs (3261eb4, n=32):
- eval tiny (auto jobs on):              5.3 ± 0.8 us/op   (3261eb4: 4.1 us/op)
- eval tiny (auto jobs off):             4.8 ± 1.0 us/op
- invoke host (a,b)=>a+b:                1.3 ± 0.6 us/op   (3261eb4: 2.4 us/op,    1.8x)
- string Dart->JS->Dart (identity):      2.4 ± 1.2 us/op   (3261eb4: 3.2 us/op,    1.3x)
- small Map Dart->JS->Dart (identity):  17.1 ± 7.2 us/op   (3261eb4: 21.1 us/op,   1.2x)
- Dart Uint8List->JS steady (1 MiB):    39.6 ± 9.6 us/op   (25222.7 MiB/s; 3261eb4: 141.6 us/op,    3.6x)
- Dart Uint8List->JS steady (16 MiB):  775.5 ± 138.4 us/op (20631.9 MiB/s; 3261eb4: 16102.4 us/op, 20.8x)
- Dart Float64List->JS (10000):          4.2 ± 1.4 us/op   (18054.4 MiB/s; 3261eb4: 1863.5 us/op,  444x)
- eval large array (direct jsToDart): 2336.9 ± 70.0 us/op  (3261eb4: 3004.1 us/op, 1.3x)
- evalJson large array:               2981.0 ± 65.1 us/op
- eval large object (direct jsToDart):2957.8 ± 77.7 us/op  (3261eb4: 5934.5 us/op, 2.0x)
- evalJson large object:              2209.7 ± 51.2 us/op  (2.7x vs 3261eb4 full eval)
- JS Uint8Array->Dart steady (1 KiB):    4.2 ± 0.5 us/op   (3261eb4: 602.7 us/op,   144x)
- JS Uint8Array->Dart steady (64 KiB):  14.5 ± 3.6 us/op   (3261eb4: 47392.2 us/op, 3268x)
- JS Uint8Array->Dart steady (1 MiB):  616.2 ± 270.2 us/op (3261eb4: 975550.7 us/op, 1583x)
- JS Float64Array->Dart (10000):        45.9 ± 28.0 us/op  (1662.5 MiB/s; 3261eb4: 7844.7 us/op,  171x)
- JS Uint8Clamped->Dart (offset):       11.8 ± 6.3 us/op   (3261eb4: 22206.8 us/op, 1882x)

Note: In 2.0.0, `eval()` returns the converted Dart value directly without
allocating `JsEvalResult` or eagerly calling `.toString()`. Compared with 1.x's
`evaluate()` (e.g. ~512-623 us/op on `JS Float64Array->Dart (10000)` due to
`Float64List.toString()`), 2.0.0 cuts that case to 45.9 us/op (~171x over
3261eb4). Direct `eval()` is faster than `evalJson()` for flat numeric arrays,
while `evalJson()` remains faster for large nested object trees and avoids
recursive cross-isolate serialization on `JsIsolateRuntime`.
