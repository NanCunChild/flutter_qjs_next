flutter_qjs_next 2.1.0 bridge optimization micro-benchmark archive (commit 41146c9)

Test environment:
- CPU: Intel(R) Core(TM) Ultra 7 155H (22 logical CPUs, x86_64)
- OS / Kernel: Arch Linux — Linux 7.3.9-arch1-1 #1 SMP PREEMPT_DYNAMIC (2026-12-14)
- SDK / Harness: Flutter 3.44.1 (stable), Dart 3.12.1, flutter_tester
- Command (debug native .so, apples-to-apples vs 3261eb4 & 2.0.0 5f1e0f9):
  cd example && flutter test test/benchmark_test.dart --dart-define=BENCH_RUNS=32 --reporter expanded
- Command (release native .so, -O3 C/C++ library via FLUTTER_QJS_TEST_LIB_PATH):
  FLUTTER_QJS_TEST_LIB_PATH=example/build/linux/x64/release/bundle/lib/libflutter_qjs_next_plugin.so \
  flutter test test/benchmark_test.dart --dart-define=BENCH_RUNS=32 --reporter expanded
- Suite: BENCH_RUNS=32, length=10000, iterations=40 (same 32 RNG seeds as 3261eb4 and 5f1e0f9)
- Control groups:
  - flutter_qjs baseline commit 3261eb4 (`benchmark_results/3261eb4/3261eb4_BENCH_RUNS32.txt`)
  - flutter_qjs_next 2.0.0 commit 5f1e0f9 (`benchmark_results/2.0.0/5f1e0f9_BENCH_RUNS32.txt`)

Files:
- 41146c9_BENCH_RUNS32_debug.txt     Raw 32-seed output with Debug native .so (apples-to-apples with 2.0.0 & 3261eb4).
- 41146c9_BENCH_RUNS32_release.txt   Raw 32-seed output with Release (-O3) native .so.

Selected summary (mean ± σ, n=32) — Debug native .so vs 2.0.0 (5f1e0f9) & flutter_qjs (3261eb4), plus Release native .so:
- eval tiny (auto jobs on):              3.5 ± 0.9 us/op   [Release:   1.0 ± 0.2]   (2.0.0: 5.3, 1.5x; 3261eb4: 4.1, 1.2x)
- eval tiny (auto jobs off):             3.4 ± 0.4 us/op   [Release:   0.9 ± 0.1]   (2.0.0: 4.7, 1.4x)
- invoke host (a,b)=>a+b:                0.4 ± 0.2 us/op   [Release:   0.2 ± 0.2]   (2.0.0: 1.2, 3.0x; 3261eb4: 2.4, 6.0x)
- string Dart->JS->Dart (identity):      0.6 ± 0.5 us/op   [Release:   0.3 ± 0.4]   (2.0.0: 2.3, 3.8x; 3261eb4: 3.2, 5.3x)
- small Map Dart->JS->Dart (identity):   7.6 ± 2.7 us/op   [Release:   4.1 ± 2.4]   (2.0.0: 15.8, 2.1x; 3261eb4: 21.1, 2.8x)
- Dart Uint8List->JS steady (1 MiB):    28.7 ± 6.1 us/op   [Release:  27.7 ± 4.4]   (34885.0 / 36076.7 MiB/s; 3261eb4: 141.6, 4.9x)
- Dart Uint8List->JS steady (16 MiB):  761.7 ± 90.7 us/op  [Release: 778.4 ± 101.6] (21005.0 / 20554.0 MiB/s; 3261eb4: 16102.4, 21.1x)
- Dart Float64List->JS (10000):          3.1 ± 0.8 us/op   [Release:   2.1 ± 0.7]   (24785.9 / 35628.0 MiB/s; 3261eb4: 1863.5, 601x)
- eval large array (direct jsToDart): 1207.1 ± 30.7 us/op  [Release: 339.2 ± 36.1]  (2.0.0: 2379.9, 2.0x; 3261eb4: 3004.1, 2.5x)
- evalJson large array:               2911.3 ± 49.6 us/op  [Release: 924.0 ± 21.3]  (direct eval is 2.4x Debug / 2.7x Release faster)
- eval large object (direct jsToDart): 897.4 ± 94.4 us/op  [Release: 366.0 ± 95.8]  (2.0.0: 2823.3, 3.1x; 3261eb4: 5934.5, 6.6x)
- evalJson large object:              2147.4 ± 34.4 us/op  [Release: 607.8 ± 40.6]  (direct eval is 2.4x Debug / 1.7x Release faster)
- JS Uint8Array->Dart steady (1 KiB):    1.3 ± 0.4 us/op   [Release:   0.5 ± 0.4]   (2.0.0: 4.0, 3.1x; 3261eb4: 602.7, 464x)
- JS Uint8Array->Dart steady (64 KiB):   8.7 ± 1.6 us/op   [Release:   7.3 ± 1.3]   (7169.1 / 8577.2 MiB/s; 3261eb4: 47392.2, 5447x)
- JS Uint8Array->Dart steady (1 MiB):  105.1 ± 39.3 us/op  [Release: 105.5 ± 51.8]  (9516.2 / 9480.1 MiB/s; 3261eb4: 975550.7, 9282x)
- JS Uint8Array->Dart steady (16 MiB):1640.5 ± 432.9 us/op [Release:1696.8 ± 363.3] (9753.1 / 9429.5 MiB/s; 2.0.0: 3555.1, 2.2x; zero-copy steal)
- fixed JS Uint8Array->Dart (1 MiB):   141.0 ± 39.7 us/op  [Release: 171.9 ± 100.4] (7093.5 / 5816.8 MiB/s; 2.0.0: 325.1, 2.3x)
- fixed JS Uint8Array->Dart (16 MiB): 1149.0 ± 63.2 us/op  [Release:1115.5 ± 106.7] (13925.4 / 14343.5 MiB/s)
- JS Float64Array->Dart (10000):        19.0 ± 5.2 us/op   [Release:  15.0 ± 5.6]   (4012.5 / 5069.4 MiB/s; 3261eb4: 7844.7, 413x)
- JS Uint8Clamped->Dart (offset):        3.6 ± 1.4 us/op   [Release:   3.8 ± 1.3]   (8771.9 / 8203.4 MiB/s; 3261eb4: 22206.8, 6169x)
- fixed JS Uint8 offset->Dart:           2.6 ± 1.8 us/op   [Release:   2.3 ± 1.1]   (12062.7 / 13400.3 MiB/s; 2.0.0: 5.3, 2.0x)

Key architectural changes in 2.1.0 (zero breaking public API changes):
1. Step 1 (b4cb663): Exception-free object inspection (`jsInspectObject`), direct
   `JS_JSONStringify` (`jsEvalJson`), `jsSetGlobalProperty`, empty-job fast-path,
   lazy thread-CPU clock sampling, relaxed bridge stat atomics, isolate-local
   UTF-8 scratch buffer, direct `func_data` opaque IDs, pure-Dart Float64 tag check.
2. Step 2 (dc8cf7a): Fused `jsEvalFast` / `jsCallFast` single-FFI call frames,
   direct QuickJS Latin-1 / UTF-16 string codecs (bypassing UTF-8 round-trips),
   and deferred `FREE_OBJECT` queue allowing `isLeaf: true` on hot FFI bindings.
3. Step 3 (5c0cb7e): Iterative single-FFI binary wire codec (`qjs_encode_wire` +
   Dart→JS container wire encoding) with fast dense Int32/Float64 array chunks,
   `JSShape` property walk, key atom interning, cycle/backref preservation, and
   non-recursive arbitrary-depth decoding. Direct `eval()` now beats `evalJson()`
   on both large arrays (2.4x Debug / 2.7x Release) and large objects (2.4x Debug /
   1.7x Release) on `QuickJsRuntime`.
4. Step 4 (41146c9): Zero-copy ownership steal (`qjs_steal_array_buffer`) for
   top-level exclusively-owned JS TypedArrays / ArrayBuffers >= 16 KiB (0 copy
   bytes for ephemeral buffers, 2.2x faster at 16 MiB), bounded external buffer
   pool (`JsExternalBufferPool`, drained by `trimNativeHeap()`) for repeated
   non-stealable copies (2.3x faster at 1 MiB fixed JS->Dart), and multiplexed
   copy-on-write isolate IPC on `JsIsolateRuntime`.
