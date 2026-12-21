flutter_qjs_next 2.0.0 pre-release micro-benchmark archive (commit 5f1e0f9)

Test environment:
- CPU: Intel(R) Core(TM) Ultra 7 155H (22 logical CPUs, x86_64)
- OS / Kernel: Arch Linux — Linux 7.3.9-arch1-1 #1 SMP PREEMPT_DYNAMIC (2026-12-14)
- SDK / Harness: Flutter 3.44.1 (stable), Dart 3.12.1, flutter_tester (debug)
- Command: cd example && flutter test test/benchmark_test.dart --dart-define=BENCH_RUNS=32 --reporter expanded
- Suite: BENCH_RUNS=32, length=10000, iterations=40 (same 32 RNG seeds as control group 3261eb4)
- Control group: flutter_qjs baseline commit 3261eb4 (`benchmark_results/3261eb4/3261eb4_BENCH_RUNS32.txt`,
  same 22-core Linux x64 host & flutter_tester, BENCH_RUNS=32)

Files:
- 5f1e0f9_BENCH_RUNS32.txt   Raw output of test/benchmark_test.dart (32 seeds, mean ± σ).

Selected summary (mean ± σ, n=32) vs flutter_qjs (3261eb4, n=32):
- eval tiny (auto jobs on):              5.3 ± 0.9 us/op   (3261eb4: 4.1 us/op)
- eval tiny (auto jobs off):             4.7 ± 0.9 us/op
- invoke host (a,b)=>a+b:                1.2 ± 0.5 us/op   (3261eb4: 2.4 us/op,    2.0x)
- string Dart->JS->Dart (identity):      2.3 ± 1.1 us/op   (3261eb4: 3.2 us/op,    1.4x)
- small Map Dart->JS->Dart (identity):  15.8 ± 7.0 us/op   (3261eb4: 21.1 us/op,   1.3x)
- Dart Uint8List->JS steady (1 MiB):    36.2 ± 6.8 us/op   (27588.6 MiB/s; 3261eb4: 141.6 us/op,    3.9x)
- Dart Uint8List->JS steady (16 MiB):  949.9 ± 103.5 us/op (16844.5 MiB/s; 3261eb4: 16102.4 us/op, 17.0x)
- Dart Float64List->JS (10000):          4.0 ± 1.3 us/op   (19051.2 MiB/s; 3261eb4: 1863.5 us/op,  466x)
- eval large array (direct jsToDart): 2379.9 ± 65.1 us/op  (3261eb4: 3004.1 us/op, 1.3x)
- evalJson large array:               2955.6 ± 80.0 us/op
- eval large object (direct jsToDart):2823.3 ± 71.5 us/op  (3261eb4: 5934.5 us/op, 2.1x)
- evalJson large object:              2213.9 ± 59.3 us/op  (2.7x vs 3261eb4 full eval)
- JS Uint8Array->Dart steady (1 KiB):    4.0 ± 0.6 us/op   (3261eb4: 602.7 us/op,   151x)
- JS Uint8Array->Dart steady (64 KiB):  12.4 ± 2.2 us/op   (5039.7 MiB/s; 3261eb4: 47392.2 us/op, 3822x)
- JS Uint8Array->Dart steady (1 MiB):  136.7 ± 9.5 us/op   (7313.1 MiB/s; 3261eb4: 975550.7 us/op, 7136x)
- fixed JS Uint8Array->Dart (16 MiB): 1220.6 ± 69.8 us/op  (13108.1 MiB/s; ~64% of 20554.0 MiB/s native memcpy)
- JS Float64Array->Dart (10000):        26.3 ± 14.0 us/op  (2895.6 MiB/s; 3261eb4: 7844.7 us/op,  298x)
- JS Uint8Clamped->Dart (offset):        6.7 ± 2.0 us/op   (4649.0 MiB/s; 3261eb4: 22206.8 us/op, 3314x)

Note: In 2.0.0, `eval()` returns the converted Dart value directly without
allocating `JsEvalResult` or eagerly calling `.toString()`, and `5f1e0f9`
accelerates JS TypedArray/ArrayBuffer -> Dart copies (>= 16 KiB) with
native `malloc` + `jsMemcpy` + `malloc.nativeFree` external typed lists plus
reused isolate-local probe slots and `isLeaf: true` metadata FFI probes.
Compared with pre-optimization 2.0.0 (`08d59e3`), `JS Uint8Array->Dart steady (1 MiB)`
dropped from 616.2 ± 270.2 us/op to 136.7 ± 9.5 us/op (4.5x), `fixed JS Uint8Array->Dart (16 MiB)`
dropped from 3769.7 ± 180.5 us/op to 1220.6 ± 69.8 us/op (3.1x, 13.1 GiB/s), and
`JS Float64Array->Dart (10000)` dropped from 45.9 to 26.3 us/op (298x vs `3261eb4`).
Direct `eval()` is faster than `evalJson()` for flat numeric arrays, while
`evalJson()` remains faster for large nested object trees and avoids recursive
cross-isolate serialization on `JsIsolateRuntime`.
