flutter_qjs_next 2.0.0 micro-benchmark archive (commit bca1ac8)

Host: Linux x64 (Linux 7.3.9-arch1-1), flutter_tester (debug), 22 processors.
Command: cd example && flutter test test/benchmark_test.dart --reporter expanded
Default suite: BENCH_RUNS=8 seeds=[464037, 1118481, 2236962, 3355443, 11259375, 5613141, 14593470, 12648430]

Files:
- 2.0.0_BENCH_RUNS8.txt   Raw output of test/benchmark_test.dart (8 seeds, mean ± σ).

Selected summary (mean ± σ, n=8):
- eval tiny (auto jobs on):              6.5 ± 2.2 us/op
- eval tiny (auto jobs off):             5.5 ± 1.4 us/op
- invoke host (a,b)=>a+b:                1.8 ± 1.0 us/op
- string Dart->JS->Dart (identity):      3.3 ± 1.8 us/op
- small Map Dart->JS->Dart (identity):  22.2 ± 11.9 us/op
- eval large array (direct jsToDart): 2231.0 ± 49.2 us/op
- evalJson large array:               2881.0 ± 41.6 us/op
- eval large object (direct jsToDart):2875.9 ± 83.9 us/op
- evalJson large object:              2147.8 ± 52.1 us/op
- Dart Uint8List->JS steady (1 MiB):    36.7 ± 9.6 us/op   (27229.4 MiB/s)
- JS Uint8Array->Dart steady (1 MiB):  361.5 ± 40.1 us/op  ( 2766.2 MiB/s)
- JS Float64Array->Dart (10000):        35.6 ± 30.1 us/op  ( 2142.1 MiB/s)

Note: In 2.0.0, `eval()` returns the converted Dart value directly without
allocating `JsEvalResult` or eagerly calling `.toString()`. Direct `eval()`
is faster for large flat numeric arrays, while `evalJson()` remains faster for
large nested object graphs (and avoids recursive per-property marshaling across
isolates on `JsIsolateRuntime`).
