flutter_qjs_next 2.2.1 bridge, pool, host-callback & dispatch optimization micro-benchmark archive (commit 795291b)

Test environment:
- CPU: Intel(R) Core(TM) Ultra 7 155H (22 logical CPUs, x86_64)
- OS / Kernel: Arch Linux — Linux 7.3.9-arch1-1 #1 SMP PREEMPT_DYNAMIC (2026-12-14)
- SDK / Harness: Flutter 3.44.1 (stable), Dart 3.12.1, flutter_tester
- Command (debug native .so, apples-to-apples vs 3261eb4, 2.0.0 5f1e0f9, 2.1.0 41146c9, and 2.2.0 db7da0c):
  cd example && flutter test test/benchmark_test.dart --dart-define=BENCH_RUNS=32 --reporter expanded
- Command (release native .so, -O3 C/C++ library via FLUTTER_QJS_NEXT_LIBRARY):
  FLUTTER_QJS_NEXT_LIBRARY="$PWD/example/build/linux/x64/release/bundle/lib/libflutter_qjs_next_plugin.so" \
  bash -c 'cd example && flutter test test/benchmark_test.dart --dart-define=BENCH_RUNS=32 --reporter expanded'
- Suite: BENCH_RUNS=32, length=10000, iterations=40 (same 32 RNG seeds as 3261eb4, 5f1e0f9, 41146c9, and db7da0c)
- Control groups:
  - flutter_qjs baseline commit 3261eb4 (`benchmark_results/3261eb4/3261eb4_BENCH_RUNS32.txt`)
  - flutter_qjs_next 2.0.0 commit 5f1e0f9 (`benchmark_results/2.0.0/5f1e0f9_BENCH_RUNS32.txt`)
  - flutter_qjs_next 2.1.0 commit 41146c9 (`benchmark_results/2.1.0/41146c9_BENCH_RUNS32_{debug,release}.txt`)
  - flutter_qjs_next 2.2.0 commit db7da0c (`benchmark_results/2.2.0/db7da0c_BENCH_RUNS32_{debug,release}.txt`)

Files:
- 795291b_BENCH_RUNS32_debug.txt     Raw 32-seed output with Debug native .so (apples-to-apples with 2.2.0, 2.1.0, 2.0.0 & 3261eb4).
- 795291b_BENCH_RUNS32_release.txt   Raw 32-seed output with Release (-O3) native .so.

Contemporaneous native memcpy reference (n=32, mean ± σ | med | p95):
- native memcpy (1 KiB):     Debug   0.0 ± 0.0 (med   0.0, p95   0.0) us   | Release   0.0 ± 0.0 (med   0.0, p95   0.0) us
- native memcpy (64 KiB):    Debug   1.1 ± 0.1 (med   1.1, p95   1.2) us   | Release   1.1 ± 0.1 (med   1.1, p95   1.2) us  [med 56.6–56.9 GiB/s]
- native memcpy (1 MiB):     Debug  28.1 ± 5.3 (med  26.1, p95  39.6) us   | Release  31.9 ± 9.9 (med  27.6, p95  52.6) us  [med 36.2–38.2 GiB/s]
- native memcpy (16 MiB):    Debug 755.5 ± 175.5 (med 700.5, p95 1075.1) us| Release 889.8 ± 180.5 (med 844.4, p95 1207.4) us [med 18.9–22.8 GiB/s]

Selected summary (n=32, mean ± σ | med | p95) — Debug & Release native .so:
- eval tiny (auto jobs on):               Debug    0.7 ± 0.2 (med    0.6, p95    1.0) | Release    0.2 ± 0.1 (med    0.2, p95    0.4) us/op
- eval tiny (auto jobs off):              Debug    0.7 ± 0.1 (med    0.6, p95    0.9) | Release    0.2 ± 0.1 (med    0.2, p95    0.4) us/op
- eval unique tiny (uncached):            Debug    4.0 ± 0.7 (med    3.8, p95    5.1) | Release    1.1 ± 0.3 (med    1.0, p95    1.6) us/op
- evalJson small ({a:1,b:"x"}):           Debug    5.1 ± 1.4 (med    4.7, p95    6.4) | Release    1.6 ± 1.1 (med    1.2, p95    2.6) us/op
- invoke host (a,b)=>a+b:                 Debug    0.3 ± 0.2 (med    0.2, p95    0.5) | Release    0.2 ± 0.1 (med    0.1, p95    0.3) us/op
- string Dart->JS->Dart (identity):       Debug    0.5 ± 0.5 (med    0.4, p95    0.7) | Release    0.3 ± 0.4 (med    0.2, p95    0.9) us/op
- small Map Dart->JS->Dart (identity):    Debug    6.1 ± 2.2 (med    5.3, p95    7.8) | Release    3.4 ± 4.0 (med    2.4, p95    4.7) us/op
- Dart Uint8List->JS steady (1 KiB):      Debug    1.2 ± 0.3 (med    1.1, p95    1.6) | Release    0.4 ± 0.5 (med    0.3, p95    1.0) us/op
- Dart Uint8List->JS steady (64 KiB):     Debug    2.6 ± 0.6 (med    2.4, p95    4.1) | Release    1.7 ± 0.6 (med    1.5, p95    2.7) us/op  [med 42.4 GiB/s]
- Dart Uint8List->JS steady (1 MiB):      Debug   34.6 ± 10.3 (med  29.8, p95   58.9) | Release   33.6 ± 6.3 (med   32.5, p95   44.1) us/op  [med 30.8–33.6 GiB/s]
- Dart Uint8List->JS steady (16 MiB):     Debug  817.9 ± 209.8 (med 747.5, p95 1142.8)| Release  948.1 ± 173.1 (med 934.0, p95 1217.0) us/op [med 17.1–21.4 GiB/s]
- Dart Float64List->JS (10000):           Debug    3.1 ± 0.9 (med    2.8, p95    4.4) | Release    2.2 ± 0.9 (med    1.9, p95    3.4) us/op  [med 40.7 GiB/s]
- eval large array (direct jsToDart):     Debug 1301.2 ± 77.8 (med 1261.0, p95 1432.2)| Release  371.8 ± 43.7 (med  358.8, p95  415.0) us/op
- evalJson large array:                   Debug 3077.5 ± 126.9 (med 3034.7, p95 3306.7)| Release 1001.0 ± 67.0 (med  970.5, p95 1138.6) us/op
- eval large object (direct jsToDart):    Debug  913.1 ± 69.2 (med  885.1, p95 1019.4)| Release  372.7 ± 62.5 (med  355.3, p95  468.6) us/op
- evalJson large object:                  Debug 2306.9 ± 88.2 (med 2272.4, p95 2473.7)| Release  635.4 ± 43.1 (med  620.5, p95  726.9) us/op
- JS allocate Uint8Array->Dart (1 KiB):   Debug    1.3 ± 0.4 (med    1.2, p95    2.1) | Release    0.4 ± 0.2 (med    0.3, p95    0.8) us/op
- JS allocate Uint8Array->Dart (64 KiB):  Debug    8.8 ± 1.4 (med    8.3, p95   10.7) | Release    8.0 ± 2.0 (med    7.4, p95   10.8) us/op  [med 8.5 GiB/s]
- JS allocate Uint8Array->Dart (1 MiB):   Debug  145.0 ± 81.3 (med  116.6, p95  306.0)| Release  132.6 ± 61.9 (med  104.5, p95  286.1) us/op [med 9.6 GiB/s]
- JS allocate Uint8Array->Dart (16 MiB):  Debug 1092.3 ± 411.1 (med 1034.5, p95 1768.3)| Release 1158.0 ± 384.0 (med 1241.7, p95 1753.5) us/op [zero-copy steal + raw pool]
- fixed JS Uint8Array->Dart (1 MiB):      Debug  168.2 ± 61.8 (med  149.3, p95  281.3)| Release  155.4 ± 71.9 (med  137.4, p95  273.8) us/op [med 7.3 GiB/s]
- fixed JS Uint8Array->Dart (16 MiB):     Debug 1325.2 ± 250.8 (med 1295.3, p95 1721.0)| Release 1375.5 ± 227.3 (med 1341.4, p95 1658.6) us/op [med 11.9–12.4 GiB/s]
- JS Float64Array->Dart (10000):          Debug   14.6 ± 2.0 (med   14.3, p95   17.9) | Release   13.1 ± 2.7 (med   12.7, p95   17.0) us/op  [med 6.0 GiB/s]
- fixed JS Uint8Clamped->Dart (offset):   Debug    4.5 ± 1.0 (med    4.1, p95    6.4) | Release    4.6 ± 1.9 (med    3.9, p95    6.7) us/op  [med 8.0 GiB/s]
- fixed JS Uint8 offset->Dart:            Debug    3.8 ± 3.2 (med    3.3, p95    5.6) | Release    3.1 ± 1.9 (med    2.5, p95    6.2) us/op  [med 12.7 GiB/s]
- nested {data: Uint8Array}->Dart 1MiB:   Debug  128.1 ± 68.7 (med  106.9, p95  264.4)| Release  123.4 ± 71.2 (med   97.2, p95  284.4) us/op [med 10.3 GiB/s, nested steal]
- nested retained {data: TA}->Dart 1MiB:  Debug  105.4 ± 26.4 (med   95.7, p95  148.3)| Release  105.9 ± 34.0 (med   87.6, p95  177.0) us/op [med 11.4 GiB/s]
- QJS VM: TypedArray sum+write (64 KiB):  Debug 12184.1 ± 236.1 (med 12114.1)        | Release 2578.0 ± 123.1 (med 2541.7, p95 2768.0) us/op
- QJS VM: Array.push + method (10000):    Debug 1162.5 ± 26.2 (med 1154.6)           | Release  257.7 ± 16.4 (med  254.4, p95  274.9) us/op
- QJS VM: dict[key]++ histogram (10000):  Debug 1247.2 ± 31.9 (med 1236.6)           | Release  386.1 ± 22.6 (med  378.6, p95  423.7) us/op
- QJS VM: charCodeAt+Math+Map.get (10k):  Debug 2889.1 ± 99.7 (med 2860.3)           | Release  648.9 ± 27.8 (med  639.5, p95  710.8) us/op
- JS->Dart host call x200 (2 ints):       Debug   89.8 ± 44.5 (med   78.7, p95  117.2)| Release   50.5 ± 43.1 (med   41.2, p95   65.5) us/op [med 0.21 us/call]
- JS->Dart host call x200 (object arg):   Debug  449.1 ± 173.6 (med 407.7, p95  526.5)| Release  225.7 ± 182.7 (med 182.3, p95  298.1) us/op [med 0.91 us/call]
- JS->Dart host echo x200 (string):       Debug  124.4 ± 93.7 (med  103.8, p95  149.4)| Release   67.7 ± 70.4 (med   52.8, p95   72.2) us/op [med 0.26 us/call]
- JS->Dart host call x50 (Uint8Array 4K): Debug   46.8 ± 14.7 (med   43.8, p95   55.5)| Release   38.7 ± 15.1 (med   35.2, p95   54.6) us/op [med 5.6 GiB/s]
- Promise drain (1000 jobs):              Debug 2266.1 ± 131.9 (med 2211.8, p95 2454.7)| Release 475.8 ± 44.7 (med  459.9, p95  550.5) us/op [med 0.46 us/job]
- TextEncoder.encode ASCII (4096 B):      Debug    1.6 ± 0.2 (med    1.5, p95    1.8) | Release    0.5 ± 0.1 (med    0.5, p95    0.6) us/op  [med 8.5 GiB/s]
- TextDecoder.decode ASCII (4096 B):      Debug    4.4 ± 0.3 (med    4.3, p95    4.9) | Release    0.9 ± 0.1 (med    0.9, p95    1.1) us/op  [med 4.4 GiB/s]

Targeted controlled Release (-O3) A/B vs 2.2.0 on the same host (n=7 medians):
- JS->Dart host call x1000 (2 ints):        465.85 -> 198.88 us/op (2.34x)
- JS->Dart host call x200 (object arg):     366.63 -> 189.35 us/op (1.94x)
- JS->Dart host echo x500 (string):         251.07 -> 127.13 us/op (1.97x)
- eval cached ~4 KiB script:                 11.96 ->   8.68 us/op (1.38x)
- Promise drain (1000 jobs):                506.38 -> 452.30 us/op (1.12x)
- retained JS Uint8Array->Dart (32 KiB):     10.20 ->   4.13 us/op (2.47x)
- retained JS Uint8Array->Dart (1 MiB):     112.89 ->  65.43 us/op (1.73x)
- eval tiny with dispatch() active:           0.91 ->   0.19 us/op (4.79x)
- dispatch() backlog drain after 20k evals: 49004  ->    138 us    (355x)

Key architectural changes in 2.2.1 (100% API-compatible with 2.0.0 / 2.1.0 / 2.2.0):
1. Unified external + raw large buffer pool & lock/eviction hardening (feb16d2):
   - Moved free() (munmap) and steady_clock::now() out of g_ext_pool_mu, added lockless
     fast-skip on empty small/medium misses, LRU front-eviction, and lock-guarded teardown.
   - Shared bounded pool budget with QuickJS raw large blocks (>= 64 KiB .. 16 MiB + 64 KiB,
     non-scrubbed) and stolen QJS_STEAL_LIBC buffers (jsReleaseRawBuffer, finalizer kind 4).
   - Direct typed Pointer<T>.asTypedList in _attachExternalTypedData.
2. Fused JS->Dart host callbacks, batched pending jobs & coalesced dispatch() (feb16d2):
   - HostArgRec pre-classification, native qjs_encode_wire for plain object/array args,
     detachment-safe TypedArray args, HostRet primitive returns, direct arity dispatch in
     _DartFunction.invoke, JsRef flat-list fast path + static tear-offs, context opaque cache.
   - Batched jsExecutePendingJobs (single FFI transition preserving per-job callTimeout).
   - Coalesced dispatch() wake-ups via drainScheduled + pre-dispatch / post-error drain fixes.
3. Codecs, cache-line isolation & fixes (feb16d2):
   - 4-lane 64-bit word eval-cache hash, unaligned const void * UTF-16 string/atom helpers,
     64-byte cache-line pad on JSInterruptHandle::metrics, fast jsSecureZero, SWAR 8-byte
     ASCII fast paths in native TextEncoder/TextDecoder, and JsRuntimePool.release waiter fix.
