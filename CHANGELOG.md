## 2.2.1

* **100% API-compatible with `2.0.0` / `2.1.0` / `2.2.0`** — zero breaking changes to `package:flutter_qjs_next/flutter_qjs_next.dart` (28 symbols) or `package:flutter_qjs_next/diagnostics.dart` (12 symbols).
* **Perf (unified external + raw large buffer pool & lock/eviction hardening):**
  * Moved `free()` (`munmap` syscalls) and unnecessary `steady_clock::now()` calls out of `g_ext_pool_mu`, added lockless fast-skip on empty small/medium misses, added LRU front-eviction when the small/medium tier is full so stale cold sizes cannot starve hot allocations, and flipped `g_ext_pool_alive` inside the lock during process teardown to eliminate shutdown races.
  * Unified QuickJS raw large allocations (`>= 64 KiB .. 16 MiB + 64 KiB`, non-Emscripten, non-scrubbed) and stolen `QJS_STEAL_LIBC` buffers (`jsReleaseRawBuffer`, finalizer kind `4`) into the same bounded native pool budget, eliminating repeated `mmap`/`munmap` and cold zero-page faults while preserving `memoryLimit` accounting and `scrub_memory_on_free` semantics.
* **Perf (fused JS→Dart host callbacks, batched pending jobs & coalesced `dispatch()`):**
  * Pre-classified `js_channel` host callback arguments into `HostArgRec` (zero FFI calls for primitives, strings, and `DartObject` wrappers), serialized plain objects/arrays in native C via `qjs_encode_wire`, and fast-pathed TypedArray / ArrayBuffer arguments (`< 16 KiB` inline raw copy, `>= 16 KiB` pooled external copy) with detachment-safe pass ordering; encoded primitive host return values via `HostRet` (skipping per-call `new JSValue` heap cells), added direct arity dispatch in `_DartFunction.invoke`, added a zero-allocation flat-list fast path + static tear-offs in `JsRef`, and cached `JSContext → RuntimeOpaque` lookups in `ffi.dart`.
  * Added batched `jsExecutePendingJobs` so `executePendingJobs()` drains microtask batches in one FFI transition and accounting window while preserving per-job `callTimeout` and `evalCount` semantics.
  * Coalesced `dispatch()` event-loop wake-ups via `drainScheduled` only when native work is queued, eliminating per-call port backlog buildup when `dispatch()` is active.
* **Perf (codecs, cache-line isolation & Dart allocation reduction):**
  * Replaced byte-serial FNV-1a eval-cache hashing with a 4-lane 64-bit word hash; accepted unaligned `const void *` in `qjs_new_string_utf16` / `qjs_new_atom_utf16` to eliminate `std::vector` bounce copies on odd wire offsets.
  * Used direct typed `Pointer<T>.asTypedList` in `_attachExternalTypedData` (avoiding extra `_ByteBuffer` + view wrapper allocations), removed the `releaseOnce` closure in `_unpackFastResult`, and replaced `Map.entries` iteration with `forEach` in `_encodeFastGraph`.
  * Added 64-byte cache-line padding between `JSInterruptHandle::metrics` and `mu`/`fast_stop`, accelerated `jsSecureZero` (`SecureZeroMemory` / `memset` + compiler barrier), and added 8-byte SWAR ASCII fast paths to native `TextEncoder` / `TextDecoder`.
* **Fix (pool waiter recovery, `dispatch()` job draining & error ordering):**
  * Fixed `JsRuntimePool.release()` losing a dequeued waiter (leaving `acquire()` / `withRuntime()` hanging) if replacement `_create()` throws after a failed reset.
  * Fixed `QuickJsRuntime.dispatch()` not draining pre-queued jobs present before `dispatch()` started, and re-armed draining after a failing job throws so remaining queued jobs are never stranded.
  * Fixed `jsReadModuleBytecode` throwing custom-codec errors before `js_end_call` instead of after.
* **Measured Release (`-O3`) microbenchmarks (`n=7` medians, Linux x64 vs `2.2.0` on the same host):**
  * JS→Dart host calls: `×1000 (2 ints)` **`465.85 → 198.88 us/op`** (**2.34×**), `×200 (object arg)` **`366.63 → 189.35 us/op`** (**1.94×**), `host echo ×500 (string)` **`251.07 → 127.13 us/op`** (**1.97×**), `×200 (Uint8Array 4 KiB)` **`84.58 us/op`**.
  * Retained & stolen TypedArrays: retained `32 KiB` **`10.20 → 4.13 us/op`** (**2.47×**), retained `1 MiB` **`112.89 → 65.43 us/op`** (**1.73×**), ephemeral JS allocate `Uint8Array 16 MiB` steal **`698.40 us/op`** (vs `2.2.0` Release 32-seed median `1493.5 us/op`).
  * Eval cache, jobs, `dispatch()` & Web codecs: cached ~4 KiB script **`11.96 → 8.68 us/op`** (**1.38×**), Promise drain (`1000` jobs) **`506.38 → 452.30 us/op`** (**1.12×**), `eval tiny` with `dispatch()` active **`0.91 → 0.19 us/op`** (**4.79×**), `dispatch()` backlog drain after 20k evals **`49,004 → 138 us`** (**355×**), native `TextEncoder.encode` / `TextDecoder.decode` ASCII 4 KiB **`0.76` / `1.19 us/op`**.
* **Tests & native sync:**
  * Added `example/test/bridge_optimizations_test.dart` (23 regression tests covering fused host callbacks, detachment-safe TypedArray args, batched jobs with timeout/error preservation, coalesced `dispatch()`, raw-pool recycling & scrubbing safety, SWAR `TextEncoder`/`TextDecoder`, and `JsRuntimePool.release()` waiter recovery).
  * Synced all Apple SPM native copies (`sh scripts/sync-native.sh`, `130` FFI exports intact, zero QuickJS/codec symbol leaks).

## 2.2.0

* **100% API-compatible with `2.0.0` / `2.1.0`** — zero breaking changes to `package:flutter_qjs_next/flutter_qjs_next.dart` (28 symbols) or `package:flutter_qjs_next/diagnostics.dart` (12 symbols).
* **Perf (bridge review hardening & nested zero-copy steal):**
  * Connected `evalJson()` to the same fused single-FFI call frame (`jsEvalJsonFast`, `<= 64 KiB` single-FFI fast path) and updated all EN/zh-CN docs and Dartdoc to clarify that `QuickJsRuntime.eval()` outperforms `evalJson()` on large arrays and nested objects.
  * Eliminated cold `malloc`/page-fault overhead on Dart→JS TypedData/ArrayBuffer calls: buffers `<= 2 KiB` are inlined directly into `FastBridgeFrame`, while `> 2 KiB .. 16 MiB` reuse the tiered native external buffer pool (`jsAllocPooledBuffer` / `jsFreePooledBuffer`) with round-trip `QJS_STEAL_POOLED` support.
  * Upgraded `JsExternalBufferPool` to a two-tier LIFO design: small/medium tier `<= 2 MiB` raised to `32` entries / `16 MiB` total with reverse LIFO exact-size lookup (preserving L3 cache locality and slashing steady-state variance), plus a dedicated single-slot `<= 16 MiB` large tier auto-evicted after 2 s idle or immediately on `runGC()` / `dispose()` / `trimNativeHeap()`.
  * Extended zero-copy JS→Dart TypedArray ownership steal (`qjs_steal_array_buffer`) into the iterative binary wire codec (`qjs_encode_wire` with `QjsWireExternalOps` and ancestor-chain exclusivity tracking), so ephemeral nested objects/arrays like `{ data: new Uint8Array(1048576) }` transfer with **0 copies / 0 `memcpy`**, while retained/aliased containers safely copy via the tiered external buffer pool.
* **Perf (QuickJS Tier 1 & Tier 2 VM execution optimizations):**
  * **Tier 1 (`cxx/quickjs/quickjs.c`, `cxx/ffi.cpp`, `cxx/quickjs.cmake`):** inline TypedArray element access in `GET_ARRAY_EL_INLINE`, `OP_get_array_el3`, and `OP_put_array_el` (**1.30×–1.40×** faster in pure-C `-O3` TypedArray loops); non-numeric property skip for fast arrays/TypedArrays + `OP_get_length` fast path for TypedArrays and strings/ropes; bounded 16-slot per-context compiled eval script LRU cache (`<= 4 KiB` global scripts, disabled under `scrub_memory_on_free`, cleared on GC/teardown/`>= 75%` `memoryLimit`); enabled `-O3` for non-Debug GCC/Clang builds (`cxx/quickjs.cmake`).
  * **Tier 2 (`cxx/quickjs/qjs_opt_vm.h`, standalone & upgrade-isolated):** isolated all Tier 2 VM fast paths in a single standalone header with **zero** struct/GC/bytecode-format changes and only 6 toggleable (`-DQJS_OPT_VM=0`) macro hooks inside `JS_CallInternal()`: direct C-function call dispatch bypassing the 512-byte recursive `JS_CallInternal` trampoline plus leaf fast paths (`Math.*` `f_f`/`f_f_f`/`min`/`max`/`imul`, fast `Array.push`/`pop`, `String.charCodeAt`, `Map.get`/`has`, `Set.has`), primitive `JS_TAG_STRING` / rope prototype method lookup, and interned-atom `dict[key]` / `dict[key] = v` / `dict[key]++` / `str[i]` fast paths (**1.14×–1.46×** faster across real-world JS hot loops on top of Tier 1).
* **Benchmarks (`benchmark_results/2.2.0/`, `BENCH_RUNS=32`, commit `db7da0c`):**
  * Debug native `.so` (mean [median / p95], apples-to-apples vs `flutter_qjs` `3261eb4`): `eval tiny` **`0.7 us/op`** [0.7 / 1.0] (**5.9×** vs `3261eb4`, **5.0×** vs `2.1.0`), `eval unique tiny (uncached)` **`3.9 us/op`** [3.7 / 5.2], `evalJson small` **`5.1 us/op`** [4.6 / 6.2], `invoke host` **`0.4 us/op`** [0.3 / 0.8] (**6.0×** vs `3261eb4`), `Dart Uint8List→JS (16 MiB)` **`642.9 us/op`** [579.2 / 899.9] (**25.0×** vs `3261eb4`), `eval large object` **`876.5 us/op`** [870.0 / 891.3] (**6.8×** vs `3261eb4`), `JS allocate Uint8Array→Dart (16 MiB)` **`1355.7 us/op`** [1442.7 / 1820.0] (zero-copy steal), `fixed JS Uint8Array→Dart (16 MiB)` **`1043.5 us/op`** [1055.3 / 1248.0] (`15.3 GiB/s`, tiered pool), `nested {data: Uint8Array}→Dart (1 MiB)` **`135.1 us/op`** [109.2 / 286.3] (zero-copy steal); contemporaneous `native memcpy` `26.1 us` (1 MiB) / `599.3 us` (16 MiB).
  * Release (`-O3`) native `.so` (mean [median / p95]): `eval tiny` **`0.2 us/op`** [0.2 / 0.4], `eval unique tiny` **`1.1 us/op`** [1.0 / 2.0], `evalJson small` **`1.6 us/op`** [1.2 / 2.4], `invoke host` **`0.2 us/op`** [0.1 / 0.6], `string Dart→JS→Dart` **`0.3 us/op`** [0.2 / 1.0], `Dart Uint8List→JS (1 MiB / 16 MiB)` **`29.4`** [27.5 / 36.7] (`med 36.4 GiB/s`) / **`697.8 us/op`** [670.7 / 910.6] (`med 23.9 GiB/s`), `eval large array` **`342.3 us/op`** [334.9 / 351.8] (vs `evalJson` `935.9`, **2.7×**), `eval large object` **`352.6 us/op`** [342.7 / 371.7] (vs `evalJson` `603.0`, **1.7×**), `fixed JS Uint8Array→Dart (16 MiB)` **`1078.1 us/op`** [1122.7 / 1282.9] (`14.8 GiB/s`), `nested {data: Uint8Array}→Dart (1 MiB)` **`118.7 us/op`** [103.9 / 217.0], `QJS VM` loops (`TypedArray 64 KiB` `2510.1`, `Array.push 10k` `237.6`, `dict[key]++ 10k` `373.8`, `charCodeAt+Math+Map.get 10k` `633.8 us/op`); contemporaneous `native memcpy` `25.7 us` (1 MiB) / `684.3 us` (16 MiB).
* **CI, tests & native sync:**
  * Updated `example/lib/benchmark_runner.dart` to report `median`, `p95`, `min`, `max`, and median MiB/s alongside mean ± σ, and added benchmarks for uncached `eval`, small `evalJson`, nested TypedArray steal/retained, and QuickJS VM hot loops.
  * Expanded `example/test/bridge_fast_path_test.dart` with adversarial regression tests for tiered pool eviction, nested steal/retained isolation, eval cache invalidation/re-entrancy, and all Tier 1 & Tier 2 VM fast paths.
  * Hardened `.github/workflows/ci.yml` with Gradle dependency caching (`gradle/actions/setup-gradle@v4`) on Android and `fail-fast: false` across platform matrices.
  * Synced all Apple SPM native copies (`sh scripts/sync-native.sh`, `128` FFI exports intact, zero QuickJS/codec symbol leaks).

## 2.1.0

* **100% API-compatible with `2.0.0`** — zero breaking changes to `package:flutter_qjs_next/flutter_qjs_next.dart` (28 symbols) or `package:flutter_qjs_next/diagnostics.dart` (12 symbols).
* **Perf (hot-path FFI elimination, exception-free inspection & fused call frames):**
  * Replaced per-object `ArrayBuffer`/`TypedArray` exception probes with a single exception-free `jsInspectObject` C entry point, moved `evalJson` directly onto native `JS_JSONStringify` (`jsEvalJson`), added `jsSetGlobalProperty`, fast-pathed empty pending-job drains (`JS_IsJobPending`), made OS thread-CPU clock sampling lazy until the first interrupt poll, switched bridge stat counters to relaxed atomics, cached an isolate-local UTF-8 scratch buffer, stored direct `func_data` opaque IDs in host callbacks, and eliminated FFI calls for Float64 tag checks.
  * Introduced fused single-FFI call frames (`jsEvalFast` / `jsCallFast` with a re-entrant native frame pool), direct QuickJS Latin-1 / UTF-16 string codecs (`jsNewStringLatin1`, `jsNewStringUtf16`, `jsGetStringRaw`) bypassing UTF-8 conversion round-trips, and deferred `DartObject` finalization (`jsRuntimeFreedCountPtr` / `jsDrainFreedDartObjects`) enabling `isLeaf: true` across hot FFI bindings.
* **Perf (iterative single-FFI binary wire codec for arrays, objects & maps):**
  * Added an iterative C-to-Dart binary wire serializer (`qjs_encode_wire` inside QuickJS) and matching Dart-to-JS container wire encoder supporting dense `Int32`/`Float64` array chunks, direct `JSShape` enumerable property walks, key atom interning, cycle/back-reference preservation, interrupt polling, and arbitrary nesting depth without stack recursion.
  * Direct `eval()` on `QuickJsRuntime` now outperforms `evalJson()` on both large arrays (**2.4×** faster in Debug / **2.7×** in Release) and large nested objects (**2.4×** faster in Debug / **1.7×** in Release).
* **Perf (zero-copy JS→Dart TypedArray ownership steal, external buffer pool & multiplexed isolate IPC):**
  * Exclusively owned top-level JS `TypedArray` / `ArrayBuffer` values (`>= 16 KiB`, non-shared, non-resizable, non-scrubbed, slack `<= 64 KiB`) now transfer backing-buffer ownership directly to Dart GC with **0 copies / 0 `memcpy`** (`qjs_steal_array_buffer`), detaching the ephemeral JS buffer safely while preserving full JS mutation isolation and post-`dispose()` Dart ownership.
  * Added a bounded mutex-guarded native external buffer pool (`JsExternalBufferPool`, drained by `trimNativeHeap()` and process exit) for repeated non-stealable `>= 16 KiB` JS→Dart copies, eliminating cold `mmap`/page-fault churn (**2.3×** faster on 1 MiB retained JS `Uint8Array` → Dart).
  * Optimized `JsIsolateRuntime` IPC with copy-on-write `_encodeData`/`_decodeData` (avoiding container cloning when no handles/errors are present) and reply multiplexing over the persistent isolate port (eliminating per-RPC `ReceivePort` allocation).
* **Benchmarks & tests (`benchmark_results/2.1.0/`, `BENCH_RUNS=32`):**
  * Debug native `.so` (apples-to-apples vs `2.0.0` `5f1e0f9` & `flutter_qjs` `3261eb4`): `eval tiny` **`3.5 / 3.4 us/op`** (1.5× vs `2.0.0`), `invoke host` **`0.4 us/op`** (**3.0×** vs `2.0.0`, **6.0×** vs `3261eb4`), `string Dart→JS→Dart` **`0.6 us/op`** (**3.8×** vs `2.0.0`, **5.3×** vs `3261eb4`), `small Map Dart→JS→Dart` **`7.6 us/op`** (**2.1×** vs `2.0.0`), `eval large array` **`1207.1 us/op`** (**2.0×** vs `2.0.0`), `eval large object` **`897.4 us/op`** (**3.1×** vs `2.0.0`, **6.6×** vs `3261eb4`), `JS allocate Uint8Array→Dart (16 MiB)` **`1640.5 us/op`** (**2.2×** vs `2.0.0`, zero-copy steal), `fixed JS Uint8Array→Dart (1 MiB)` **`141.0 us/op`** (**2.3×** vs `2.0.0`).
  * Release (`-O3`) native `.so` (32 seeds): `eval tiny` **`1.0 / 0.9 us/op`**, `invoke host` **`0.2 us/op`**, `string Dart→JS→Dart` **`0.3 us/op`**, `small Map` **`4.1 us/op`**, `eval large array` **`339.2 us/op`** (vs `evalJson` `924.0 us/op`), `eval large object` **`366.0 us/op`** (vs `evalJson` `607.8 us/op`), `Dart Uint8List→JS (1 MiB)` **`27.7 us/op` (`36.1 GiB/s`)**, `fixed JS Uint8Array→Dart (16 MiB)` **`1115.5 us/op` (`14.3 GiB/s`)**.
  * Added `example/test/bridge_fast_path_test.dart` covering Latin-1/UTF-16 strings, deferred `FREE_OBJECT`, iterative wire codec edge cases (cycles, 2000-level nesting, mutating getters, deferred handles, error cleanup), zero-copy steal post-`dispose()` safety, and `JsIsolateRuntime` multiplexed COW IPC.
* **Native:** synced all Apple SPM native copies (`sh scripts/sync-native.sh`); added 11 ABI-preserving FFI exports (`125` total, zero breaking changes, zero QuickJS/codec symbol leaks).

## 2.0.0

* **Breaking (entrypoints & legacy barrel removal):**
  * Removed all 10 deprecated 1.x compatibility barrels (`lib/flutter_qjs.dart`, `lib/javascript_runtime.dart`, `lib/quickjs/quickjs_runtime2.dart`, `lib/quickjs/ffi.dart`, `lib/js_engine_pool.dart`, `lib/js_module_bundle.dart`, `lib/js_eval_result.dart`, `lib/flutter_qjs_logger.dart`, `lib/web/web_apis.dart`, `lib/extensions/handle_promises.dart`) and internal `lib/src/handle_promises.dart`.
  * The package now exposes exactly two disjoint public entrypoints with zero symbol overlap:
    * **`package:flutter_qjs_next/flutter_qjs_next.dart`** (28 canonical symbols including `JsRef`, zero `dart:ffi` exports or public signatures)
    * **`package:flutter_qjs_next/diagnostics.dart`** (12 diagnostics, telemetry, native heap, and zero-copy TypedArray transfer symbols)
* **Breaking (removed `@Deprecated` aliases, wrappers, and legacy `flutter_js` shims):**
  * Removed all 13 deprecated type aliases (`JavascriptRuntime`, `QuickJsRuntime2`, `IsolateQjs`, `JSError`, `JSInvokable`, `JsEnginePool`, `JsEnginePoolConfig`, `EngineResetMode`, `FlutterQjsLogger`, `FlutterQjsLogLevel`, `FlutterQjsLogHandler`, `NativeHeapUsage`, `JSRef`), `getJavascriptRuntime(...)`, `JSEvalFlag`, `JSTypedArrayType`, `JsEvalResult`, `HandlePromises` extension (`enableHandlePromises`, `handlePromise`), `FlutterJsPlatformEmpty`, `readBridgeStats()`, and public `IsolateFunction` / `normalizeJsMemoryLimit` (now private).
  * Removed legacy wrapper methods and parameters on `JsRuntime` / `QuickJsRuntime` / `JsIsolateRuntime` / `JsRuntimePoolConfig` / `JsModuleBundle`: `evaluate`, `evaluateAsync`, `evaluateBytecode`, `evaluateAsyncBytecode`, `evaluateJson`, `evaluateJsonBatch`, `evaluateBundleEntry`, `callFunction`, `convertValue`, `jsonStringify`, `reinitialize`, `setupBridge`, `sendMessage`, `getEngineInstanceId`, `setInspectable`, `readResourceUsage`, `memoryUsage`, `timeout:` (ms), `resetOnRelease:`, `debugEnabled`, `localContext`, `dartContext`, and `channelFunctionsRegistered`.
  * Removed `@Deprecated` `JsTypedArrayTransfer.allocate({byteLength, type})` and `int get type`; `JsTypedArrayTransfer` now uses strongly typed `JsTypedArrayKind` directly (`JsTypedArrayTransfer.of(kind, elementCount)` — note element count instead of byte length — and `JsTypedArrayTransfer(pointer, byteLength, kind)`).
* **Breaking (immutability, encapsulation, & API consistency):**
  * Made all 5 fields of `JsError` (`message`, `stack`, `code`, `category`, `interruptReason`) `final` and removed all mutable setters; use `JsError.structured(...)` or `copyWith(..., clearCode:, clearCategory:, clearInterruptReason:)`.
  * Enforced Dart 3 class modifiers: `abstract interface class JsRuntime`, `abstract final class JsLogger`, and `final class` on immutable data/config/handle types (`JsError`, `JsInterruptHandle`, `JsMemoryUsage`, `JsResourceUsage`, `JsNativeHeapUsage`, `JsBridgeStats`, `JsRuntimePoolConfig`, `JsModuleBundle`, `JsWebApis`, `JsWebModule`, `JsFetchOptions`, `JsFetchRequest`, `JsFetchResponse`, `JsTypedArrayTransfer`).
  * Privatized internal lifecycle hooks (`init`, `createWebNatives`, `initChannelFunctions`, `releaseHostCaches`, `disposeChannelFunctions`), `QuickJsRuntime.port` (replaced for production loop control by `QuickJsRuntime.stopDispatch()` and exposed for tests via `QuickJsRuntimeDiagnostics.debugEventLoopPort`), `JsRef.runtimeRefId` (with `JsRef.destroy()` marked `@protected`), and FFI-only `JsInterruptHandle` members (`address`, `fromAddress`, `attachToRuntime`, `detachFromRuntime`), ensuring zero `dart:ffi` types on any public signature of `flutter_qjs_next.dart`.
  * Normalized `stackSize` and `memoryLimit` to `final int` on both `QuickJsRuntime` and `JsIsolateRuntime`; changed `JsIsolateRuntime.close()` from `Future<dynamic>?` to `Future<void>`; renamed `JsRuntimePool.withEngine` → `withRuntime`, `JsRuntimePool.idleEngines` → `idleRuntimes`, and `JsTypedArrayTransfer.transferred` → `isTransferred`; wrapped `jsAllocBuffer` / `jsFreeBuffer` / `jsMemcpy` with named Dart parameters; and standardized parameter names (`code`, `args`) across evaluation and invocation APIs.
* **Feat & Fix (runtime polish, isolate teardown & `JsIsolateRuntime` parity):**
  * `createJsRuntime(...)` now returns `QuickJsRuntime` directly, eliminating unnecessary downcasts for `hasPendingJobs`, `autoExecutePendingJobs`, `dispatch()`, `stopDispatch()`, `close()`, and `takeInterruptReason()`.
  * Added `JsRuntime.removeChannel(channelName)` to unregister individual channels without resetting JS state.
  * Added `QuickJsRuntime.stopDispatch()`, made the internal event-loop `ReceivePort` lazy/recreatable, guarded concurrent `dispatch()` calls with `StateError` without disrupting the active loop, and closed the port automatically in `QuickJsRuntime.close()` / `hardReset()`.
  * Added `JsIsolateRuntime.evalJson()`, `evalJsonBatch()`, and `runGC()` for parity with `JsRuntime` (`evalJson` transfers a single JSON string across isolates and decodes once on the caller's isolate, with a primitive fast-path in `_encodeData`/`_decodeData` avoiding Map allocation and string hashing).
  * Fixed `JsIsolateRuntime` worker teardown closing `_IsolateFunction`'s static invoke `ReceivePort` and releasing local handlers before `qjs.close()` (fixing 2 s `close()` hangs and zombie worker isolates when returning `JsInvokable` across isolates), made control ref-count messages fire-and-forget without leaking reply ports, and preserved constructor-supplied `hostFunctions:` across `close()` + reopen.
  * Hardened `_JSFunction.invoke` against re-entrant `dispose()` and partial argument conversion failures, normalized `evalJson` / `invoke` / context creation errors to `JsError`, avoided allocating a 4 ms `Timer` in `awaitPromise()` when the Promise is already settled, fixed `QuickJsRuntime.evalJson()` skipping `_maybeDrainJobs()` on non-string `JSON.stringify` results, and fixed `evalJsonBatch()` when an expression ends with a single-line `//` comment.
  * Unified sub-millisecond ceiling rounding (positive `< 1 ms` rounds up to `1 ms`) across `JsInterruptHandle.setDeadlineIn` / `resetBudget` and `JsIsolateRuntime.wallDeadline` / `executionBudget`, and tightened `JsTypedArrayTransfer.of` overflow validation to signed 64-bit `maxInt`.
* **Perf (JS→Dart TypedArray / ArrayBuffer copies):**
  * Accelerated `JS TypedArray` / `ArrayBuffer` → Dart conversions (`>= 16 KiB`) using native `malloc` + `jsMemcpy` + `malloc.nativeFree`-backed external `Uint8List` (bypassing Dart old-space zero-fill and GC page-fault stalls while preserving full Dart ownership, JS mutation isolation, and cross-isolate sendability) plus reused isolate-local FFI out-parameter probe slots and `isLeaf: true` metadata probes. In 32-seed benchmarks (`5f1e0f9`), `JS Uint8Array→Dart steady (1 MiB)` dropped from `616.2` to `136.7 us/op` (**4.5×** faster, **7136×** vs `flutter_qjs` `3261eb4`), `fixed JS Uint8Array→Dart (16 MiB)` reached `1220.6 us/op` (**13.1 GiB/s**, **3.1×** faster), and `JS Float64Array→Dart (10000)` dropped from `45.9` to `26.3 us/op` (**298×** vs `3261eb4`).
* **Migration, benchmarks & tooling:**
  * Updated `lib/fix_data.yaml` with `replacedBy` rules for `JsRef`/`JSRef` (automatically inserting `flutter_qjs_next.dart` imports even in `diagnostics.dart`-only files) plus automated `dart fix --apply` rules for all 13 renamed types and 10 identical-signature renamed members (`withEngine` → `withRuntime`, `idleEngines` → `idleRuntimes`, `transferred` → `isTransferred`, etc.).
  * Added comprehensive English migration guide in `doc/wiki/guides/migration-1-x-to-2-0.md`, archived 32-seed `2.0.0` micro-benchmarks (`5f1e0f9`) against the `flutter_qjs` baseline (`3261eb4`) in `benchmark_results/2.0.0/`, updated `README.md` and the full `doc/wiki/` for `2.0.0`, and hardened `example/test/main_entry_no_ffi_test.dart` to enforce disjoint entrypoints, zero `@Deprecated` annotations, and zero `dart:ffi` public signatures across `lib/`.

## 1.7.0

* **Feat (public API convergence & three-tier entrypoints — source-compatible for 1.6.x):**
  * Moved all implementation files under `lib/src/` and introduced a clean, FFI-free primary entrypoint **`package:flutter_qjs_next/flutter_qjs_next.dart`** (27 canonical symbols: `createJsRuntime`, `JsRuntime`, `QuickJsRuntime`, `JsIsolateRuntime`, `JsEvalMode`, `JsInvokable`, `JsError`, `JsErrorCode`, `JsInterruptHandle`, `JsInterruptReason`, `JsRuntimePool`, `JsRuntimePoolConfig`, `JsResetMode`, `JsModuleBundle`, `JsWebApis`, `JsWebModule`, `JsFetchOptions`, `JsFetchRequest`, `JsFetchResponse`, `JsFetchHandler`, `JsMemoryUsage`, `JsResourceUsage`, `JsLogger`, `JsLogLevel`, `JsLogHandler`, `kDefaultJsMemoryLimit`, `kDefaultJsStackSize`).
  * Added **`package:flutter_qjs_next/diagnostics.dart`** (14 symbols) for telemetry, native memory/bridge stats, and low-level transfer primitives (`JsTypedArrayTransfer`, `JsTypedArrayKind`, `JsBridgeStats`, `readBridgeStatsReport()`, `resetBridgeStats()`, `JsNativeHeapUsage`, `readNativeHeapUsage()`, `trimNativeHeap()`, `JsRef`, `QuickJsRuntimeDiagnostics` extension with `debugReferenceCount` / `debugEventLoopPort` / `evalRaw`, `jsAllocBuffer`, `jsFreeBuffer`, `jsMemcpy`, plus deprecated `readBridgeStats`).
  * Kept `package:flutter_qjs_next/flutter_qjs.dart` and all 9 legacy sub-barrels as `@Deprecated` forwarding shims (scheduled for removal in `2.0.0`) so existing `1.6.x` callers continue to compile and run unchanged.
* **Feat (unified evaluation, timeouts, promises, channels, and typed diagnostics):**
  * Added zero-wrapper `eval(code, {sourceUrl, evalMode})`, `evalBytecode(bytecode)`, `evalJson(code, {sourceUrl})`, `evalJsonBatch(codes)`, and `awaitPromise(valueOrFuture, {timeout})` (with cancellable 4 ms pump timer) directly on `JsRuntime` / `QuickJsRuntime`, plus `JsModuleBundle.eval(runtime)` and `JsIsolateRuntime.eval(...)` / `evalBundleEntry(...)` / `getResourceUsage()` / `getMemoryUsage()` / `dispose()` / `hostFunctions:`.
  * Added `Duration? callTimeout` across `createJsRuntime`, `QuickJsRuntime`, `JsIsolateRuntime`, and `const JsRuntimePoolConfig` (positive sub-millisecond durations round up to 1 ms; `null` or `<= Duration.zero` disables; passing both `callTimeout` and deprecated `timeout` throws `ArgumentError`).
  * Added `hardReset()`, `engineInstanceId`, `hasChannel(name)`, `registeredChannels`, and `bool onMessage(name, fn)` on `JsRuntime`, `JsInvokable.dispose()`, `JsTypedArrayKind` + `JsTypedArrayTransfer.of(kind, elementCount)`, and strongly typed `JsBridgeStats` via `readBridgeStatsReport()`.
* **Feat (`JsIsolateRuntime` Web APIs support):**
  * Added `webApis:` support to `JsIsolateRuntime` for all presets, custom module sets, and `fetch`. Module names and scalar `JsFetchOptions` fields cross `Isolate.spawn`, while `JsFetchOptions.allowUrl` is bridged asynchronously back to the host isolate (evaluated on initial URLs and every redirect hop, recreated on worker restart after `close()`, and cleaned up on teardown). Custom `JsFetchOptions.handler` callbacks are rejected synchronously with `ArgumentError`.
* **Fix (`JsError` / `Exception` & bridge encoding):**
  * `JsError` (legacy `JSError`) now implements `Exception`, adds `JsErrorCode`, `JsError.structured(...)`, and immutable `copyWith(...)`, and deprecates its mutable setters.
  * Fixed `_encodeData` (isolate bridge) and `_dartToJs` (QuickJS wrapper) checking `JsError` before `Exception` so structured `JsError` metadata (`code`, `category`, `interruptReason`, `stack`) is never flattened into a generic `Exception`.
* **Tooling, tests & docs:**
  * Shipped `lib/fix_data.yaml` so `dart fix --apply` automatically migrates identical-signature class and method renames.
  * Migrated `example/` (app, benchmarks, tools, and tests) and the full wiki/README to the 1.7.0 canonical API, and added dedicated test suites (`js_error_exception_test.dart`, `isolate_web_apis_test.dart`, `api_1_7_convergence_test.dart`, `legacy_1_6_compat_test.dart`, `main_entry_no_ffi_test.dart`) plus a 1.6.x → 1.7.0 migration guide.

## 1.6.1

* **Feat (per-container resource monitoring):** added `JsResourceUsage` and non-blocking O(1) per-container live memory + CPU inspection via `QuickJsRuntime2.getResourceUsage()`, `JavascriptRuntime.getResourceUsage()`, `IsolateQjs.readResourceUsage()`, and `JsInterruptHandle.readResourceUsage()`. Reports QuickJS allocator live/peak/limit bytes and allocation count, externally owned native ArrayBuffer/TypedArray live/peak bytes, worker OS thread CPU time (`CLOCK_THREAD_CPUTIME_ID` / `GetThreadTimes`, flushed at call boundaries and interrupt polls), cumulative active JS wall time, `isExecuting`, `evalCount`, and `interruptPollCount`.
* **Feat (memory usage):** expanded `JsMemoryUsage` to expose all 26 `JS_ComputeMemoryUsage` fields (13 newly added fields default to `0` for backward compatibility). `IsolateQjs.memoryUsage()` is now handled out-of-band on the worker so it responds immediately while an `evaluate` awaits a Promise.
* **Fix (interrupt & concurrency hardening):**
  * Made `JSInterruptHandle` thread-safe under a mutex (with atomic fast-stop) and switched to microsecond `std::chrono::steady_clock` across all platforms; fixed the double-counting race, removed write side effects from `jsInterruptHandleReason`, anchored `resetBudget` when active, and exposed `jsInterruptHandleExpireDeadline` so host wall-deadline timers trip the native handle immediately.
  * Prevented post-interrupt escapes: `__js_poll_interrupts` keeps `interrupt_counter = 1` on non-zero return, `qjs_force_interrupt_poll_rt` arms immediate polling on JS re-entry, and `JS_CallInternal` polls on JS-bytecode / generator entry while keeping native C error/rejection callbacks functional. Added interrupt polling to `BigInt` (`js_bigint_pow`, `js_bigint_to_string1`) and `js_parse_string` (with template-literal exception guard).
  * `IsolateQjs.interrupt()` and `wallDeadline` now send an out-of-band cancel message to abort unsettled pure-JS Promises and Web API timers, propagate custom cancel reason messages into `CancellationError`, and avoid deadlocking `interrupt()` + `close()`. `close()` resets interrupt state cleanly for worker recreation, and `terminate()` cleanly aborts in-flight startup without crashing or freeing handles prematurely.
  * Replaced the raw-pointer `moduleHandler` cross-isolate handoff and 1 ms sleep loop with a ref-counted mutex/condvar `JSModuleSlot` (`jsNewModuleSlot` / `jsModuleSlotResolve` / `jsModuleSlotReject` / `jsModuleSlotWait` / `jsFreeModuleSource`); host module I/O no longer drains `executionBudget` or `timeout`, cancellation reports `CancellationError`, and module sources are scrubbed before `free()` when `scrub_memory_on_free` is enabled.
  * Deferred `QuickJsRuntime2` interrupt-handle attachment until after `init()` / `softReset()` so pre-cancelled handles do not crash engine bootstrap.
* **Fix (stability & memory/FFI safety):**
  * Fixed `jsFreeRuntime` teardown order (`opaque->channel = nullptr`, flush open call window, run `JS_FreeRuntime` while tracker remains alive, then free tracker/opaque).
  * Replaced JS `.constructor.name` lookup in `jsGetTypedArrayData` with internal O(1) `qjs_get_typed_array_type`, clearing pending exceptions and validating buffer bounds; hardened `js_web_utf8_*` argument counts and `len * 3` overflow check; fixed `jsComputeMemoryUsage` parameter validation order.
  * Pre-captured native `JSON.stringify` at context creation so `evaluateJson` is immune to scripts tampering with `globalThis.JSON`.
  * Fixed `HandlePromises.handlePromise` leaking a 4 ms pump timer on timeout, `JsEnginePool.release()` `_leased` leak on failed reset and post-dispose counter inflation, `compile()` truncation on embedded U+0000 (`jsCompileLen`), `JsTypedArrayTransfer` `memoryLimit` enforcement and `jsFreeBuffer` accounting, `IsolateFunction._refCount` shadowing, and FFI `JSValue`/atom/cstring cleanup paths in `wrapper.dart` and `quickjs_runtime2.dart`.
* **Native:** synced all Apple SPM native copies (`sh scripts/sync-native.sh`); added 10 ABI-preserving exports (`114` total, zero breaking changes to 1.6.0). Verified multi-threaded native stress paths under ASan + UBSan + LSan and TSan.
* **Build/CI:** fixed iOS/macOS CocoaPods podspec `pod_target_xcconfig` evaluation when `FLUTTER_QJS_CUSTOM_CODEC_HEADER` is set, and updated example Android Gradle/AGP/Kotlin versions and analyzer compatibility for Flutter 3.50.

## 1.6.0

* **Build/Native:** compile-time custom bytecode codec hook plumbing (`FLUTTER_QJS_CUSTOM_CODEC_HEADER`) forwarded through CMake, Gradle, SwiftPM, CocoaPods and CI, plus lower-level native contracts (`jsHasCustomCodec`, `jsRegisterCustomModule`, ABI-preserving `jsNewRuntimeEx` with optional scrubbing allocator, `jsSecureZero`) and hidden QuickJS symbol validation. Public Dart/`IsolateQjs` codec integration and custom dispatch remain staged in `doc/design/custom-bytecode-codec-implementation.md`.
* **Feat:** atomic native `JsInterruptHandle` (`jsNewInterruptHandle`, `jsSetInterruptHandle`, cancel / monotonic relative deadline / cumulative execution budget / reason) shared between the host isolate and a worker runtime. `QuickJsRuntime2` accepts an optional `interruptHandle`; `JsInterruptReason` and `JSError.interruptReason` / `code` / `category` preserve structured failure reasons across isolates.
* **Feat:** `IsolateQjs` lifecycle: `wallDeadline` and `executionBudget` constructor options, `interrupt()`, idempotent `close()`, `terminate({grace})` with forced-kill fallback, `onError`/`onExit` cleanup, per-session host-function registries with pending-call cancellation, worker command serialization, and per-evaluate `moduleSources` (plus stable `module_not_found` tagging). Added `memoryUsage()`, `pendingHostCallCount`, and `lastInterruptReason`.
* **Fix:** QuickJS now polls `js_poll_interrupts` in the JSON parser/stringifier and source tokenizer as well as the interpreter/regexp engine, so `timeout` / deadlines / cancellation can interrupt large `JSON.parse`, `JSON.stringify`, and compilation instead of running to completion. `JSON.parse`/`JSON.stringify` timeouts report `JsInterruptReason.timeout`.
* **Fix:** host-function failures preserve `code` / `category` / `interruptReason` across the isolate bridge and JS `Error` objects instead of degrading to an empty-name generic `Error`; `IsolateQjs.timeout`'s doc comment now describes the timeout instead of the stack size.
* **Docs:** verified and corrected `doc/design/elecon-runtime-integration.md`, and documented the new interrupt/lifecycle APIs.

## 1.5.2

* **Breaking:** the minimum Flutter version is now `3.44.0` (was `3.0.0`), matching the Swift Package Manager path, which is the primary iOS/macOS build. CocoaPods remains supported as a secondary path: both podspecs ship with the package, their `s.version` tracks `pubspec.yaml` (`scripts/check-package-metadata.sh` checks it in CI), and CocoaPods 1.17.0 was verified to build the example and to run the podspecs' `prepare_command`.
* **Fix:** strings built by concatenation (a right operand longer than 512 characters makes QuickJS return a rope, `JS_TAG_STRING_ROPE`) no longer arrive in Dart as `null` — as an `evaluate` result, inside objects and arrays, or as a host function argument. `evaluateJson` accepts a rope result as well.
* **Fix (behavior):** JS → Dart object conversion keeps enumerable string keys only, like `Object.keys`. Symbol keys used to become Dart `null` keys and overwrite each other; they are now skipped.
* **Fix (Android):** `trimNativeHeap()` resolves `mallopt` through `dlsym` instead of referencing it directly. bionic only provides `mallopt` from API 26 (`M_PURGE` from API 28), so the direct reference did not belong in a `minSdk 21` library; devices without the symbol now report "no trim" and API 28+ devices keep the purge.
* **Fix (Windows):** Windows builds again, and now runs. The QuickJS upgrade to `2026-06-04` had overwritten `cxx-windows/` — which was a *patched* older QuickJS, not a copy — with the unpatched upstream sources, so the plugin had not compiled since. Beyond the compile errors, two defects made a Windows build useless even once it linked: `JSClosureVar.closure_type` is an enum bitfield, which MSVC makes **signed**, so a 3-bit field read `JS_CLOSURE_GLOBAL` back as `-3` and the first global variable reference in any script (`globalThis`, `String(1)`, …) killed the process; and the default 1 MiB JS stack limit equals a Windows thread's whole stack, so a deeply nested value overflowed the real stack instead of raising `InternalError: stack overflow`.
* **Fix:** `kDefaultJsStackSize` — the default QuickJS C-stack limit is now 256 KiB on Windows and stays 1 MiB elsewhere. `stackSize` is nullable everywhere it is accepted (`getJavascriptRuntime`, `QuickJsRuntime2`, `JsEnginePoolConfig`, `IsolateQjs`); passing a value still overrides it.
* **Build:** Windows builds QuickJS and the FFI bridge from `cxx/`, like Android and Linux; the `cxx-windows/` copy is gone. `cxx/` is the only place to edit native code: `scripts/sync-native.sh` regenerates the iOS/macOS Swift Package Manager trees from it, and CI (`scripts/check-native-sync.sh`) fails when they differ. MSVC support lives in `cxx/quickjs/msvc-compat.h` plus a handful of marked `#ifdef _MSC_VER` lines in the upstream files; `doc/wiki/guides/platforms.md` lists every one of them and what to re-apply after a QuickJS upgrade.
* **Removed:** the unused `lib/quickjs/qjs_typedefs.dart` (tag values from an older QuickJS, e.g. `JS_TAG_FLOAT64 = 7`) and `lib/quickjs/utf8_null_terminated.dart`, which only it imported.

## 1.5.1

* **Docs:** Web API guidance reworked — new `doc/wiki/recipes/choosing-web-apis.md`, refreshed API pages, and a clearer statement that a module's optional modules (`blob`, `encoding`) are never installed on its behalf and that modules are a functional split, not a sandbox. The README and getting-started guide link the recipe.
* **Docs:** performance and risk sections synced — `doc/wiki/guides/performance.md` documents the 1.5.0 call-cost win (`invoke` 2.2× faster; ~4× over millions of calls) with the new `benchmark_results/87a7363/` artifacts, `soak-rss-analysis.md` corrects the non-fetch RSS peak, and the production checklist states the real network contract (`fetch` is opt-in through `JsFetchOptions`; no Flutter Web target, no XHR).
* **Example:** the demo restricts `fetch` to `raw.githubusercontent.com` through `JsFetchOptions(allowUrl: ...)`.
* **Chore:** explicit `dynamic` parameter types in `lib/quickjs/object.dart`; benchmark artifacts for `87a7363` added under `benchmark_results/`.

## 1.5.0

* **Breaking (Web APIs):** optional module dependencies. A module's `optional` modules are never installed on its behalf; when they are installed anyway they come first and enable extra features. `streams` no longer pulls in `encoding` (`TextEncoderStream` / `TextDecoderStream` appear only with `encoding`), `blob` no longer pulls in `streams` (`Blob.prototype.stream` only with `streams`), and `http` no longer pulls in `blob` (`blob()` / `formData()` and Blob/FormData bodies only with `blob`). So `JsWebApis(modules: {JsWebModule.http})` no longer defines `Blob`, and `JsWebApis(fetch: ...)` alone has no `response.blob()`; add `JsWebModule.blob` or use `JsWebApis.standard(...)`, which is unchanged. `fetch` now declares its direct dependency on `events`.
* **Breaking (Web APIs):** `JsWebModule.capability` is renamed `hostConfig` (value `'JsFetchOptions'`). Modules are documented as a functional split, not a permission model: leaving a module out does not sandbox a script; host access is governed by `JsFetchOptions`, bridges, `memoryLimit` and `timeout`.
* **Internal:** `core` exposes `has(name)` and default `isAbortSignal` / `isBlob` / `isFormData` brand checks that `events` / `blob` replace. Modules read `internal` only through one leading destructuring; `example/test/web_apis_internal_names_test.dart` checks that every name read comes from a declared dependency and that optional ones are guarded by `has()`.
* **Fix:** `jsCall` no longer posts a wake-up message to the event-loop port when no `dispatch()` loop is running, so the port no longer buffers one message per call for the life of the runtime.

## 1.4.0

* **Feat:** `JsModuleBundle` — compile an ES module graph to bytecode once and register it in a context, so imports resolve locally instead of through the module loader. `IsolateQjs(bundle: ...)` ships the bundle with the spawn message and `evaluateBundleEntry()` runs it, which removes the per-module cross-isolate round trip (the worker used to park in 1 ms `sleep` steps while the spawning isolate resolved each module) and the per-load parse. `IsolateQjs(moduleSources: {...})` is the same round-trip-free path without precompiling.
* **Feat:** `JavascriptRuntime.compile(..., asModule: true)` and `registerModuleBytecode(bytecode, resolve: false)`.
* **Feat:** `readNativeHeapUsage()` / `trimNativeHeap()` — C heap accounting (arena / in use / free / mmapped) and a request to return free pages to the OS. These tell allocator residency apart from a real leak; see `doc/wiki/guides/soak-rss-analysis.md`.
* **Fix:** every call from JS into a Dart host function leaked the 16-byte `JSValue` box holding the return value (`js_channel` never freed the pointer the host handed back).
* **Fix:** the `ArrayBuffer` / `TypedArray` probes in `_jsToDart` left a pending `TypeError` ("not an ArrayBuffer" / "not a TypedArray") on the context for every plain object converted. The next unrelated exception check reported it instead of the real failure.
* **Fix:** a module that cannot be loaded now throws `ReferenceError: could not load module '<name>'` instead of failing with no exception, and `_parseJSException` never returns `null`.
* **Native:** new exports `jsCompile`, `jsReadModuleBytecode`, `jsTrimNativeHeap`, `jsNativeHeapUsage`; `EvaluateBytecode` resolves a module's imports before evaluating it (all platform copies synchronized).
* **Tests:** `SOAK_PROFILE=op:<opName>` pins the soak to a single operation, and `soak_metrics.jsonl` records `nativeHeap` (C heap arena / in use / free / mmapped) next to `rss`. Together they identify what grows without guessing: process RSS under `web_fetch` is the **Dart** heap (C arena flat at ~30 MB, `malloc_trim` recovers ~24 MB of 540), and inside `web_fetch` it is `fetchAbort` alone — 5.1 MB/s against ≤0.26 MB/s for every other fetch operation. `example/test/http_control_test.dart` reproduces it with no QuickJS in the process (`CONTROL_MODE=abort`: 150 → 1206 MB over 30 k requests; `read` / `cancel` / `cancelpaused` all plateau), so the retention is in `dart:io`'s aborted-request path, not in this package. Findings and how to re-run: `doc/wiki/guides/soak-rss-analysis.md`.
* **Tests:** the soak's `/slow` endpoint no longer parks a server handler forever when the client aborts (it watches `response.done` and bounds `flush`/`close`); 6682 handlers were stuck after 10 k aborted requests.
* **Fix:** `initChannelFunctions` reports the engine's own message when bridge setup fails instead of an opaque cast error, and frees the setter even if installing the bridge throws.
* **Build:** opening a native library older than the Dart code now fails with the missing symbol and how to rebuild, instead of surfacing much later as a masked `JSError` during value conversion.

## 1.3.0

* **Feat:** Web platform APIs (a WinterTC subset), installed per module with their dependency closure — see `doc/wiki/api/web-apis.md`. Modules: `core` (default: timers, `queueMicrotask`, `reportError`, `console`, `performance`, `structuredClone`, `atob`/`btoa`, `DOMException`, `crypto.getRandomValues`/`randomUUID`), `events`, `encoding`, `url`, `crypto`, `navigator`, `streams`, `blob`, `http`, `fetch`. Presets: `JsWebApis.none()`, `JsWebApis()` (core only), `JsWebApis.standard()`, or `JsWebApis(modules: {JsWebModule.url})` to name your own — dependencies are resolved and ordered for you.
* **Feat:** `fetch` (`JsWebApis(fetch: JsFetchOptions(...))`, off by default). It is the only module that carries a capability, and it cannot be installed without that policy object — `JsWebApis(modules: {JsWebModule.fetch})` alone throws `ArgumentError`. Per-hop `allowUrl` policy, runtime-side redirect handling, `maxResponseBytes`, back-pressured response streaming, `AbortSignal`, and a replaceable `JsFetchHandler` (default: `dart:io` `HttpClient`, closed with the engine).
* **Feat:** `crypto.subtle` with SHA-1/256/384/512 `digest` and HMAC (`generateKey` / `importKey` / `exportKey` / `sign` / `verify`); other algorithms reject with `NotSupportedError`.
* **Feat (behavior):** `console` now formats like `util.format` / `util.inspect` (`%s`/`%d`/`%o`, BigInt, `Map`/`Set`, TypedArrays, cycles, getters, `Error` stacks) and adds `debug`, `trace`, `assert`, `dir`, `group`, `count`, `time`. It calls the logger directly: the internal `ConsoleLog` channel is gone.
* **Feat (behavior):** timers gained `setInterval` / `clearInterval` and extra callback arguments; `clearTimeout` / `clearInterval` now really cancel the Dart `Timer`; callback errors are reported through `reportError` instead of being swallowed; a timer callback is followed by a microtask checkpoint. The internal `SetTimeout` channel and the `__NATIVE_FLUTTER_JS__*` globals are gone, and Web API globals are non-enumerable.
* **Fix:** JS→Dart strings no longer lose a leading BOM (`Utf8Decoder` silently drops U+FEFF).
* **Behavior:** installing the `core` module needs roughly 320 KiB of `memoryLimit` (about 1 MiB for `JsWebApis.standard()`). Engines with a tighter budget can install fewer modules (`{JsWebModule.url}` is 224 KiB) or pass `JsWebApis.none()` for a bare context (no `console`, no timers).
* **API:** `JsWebApis` (`.none()` / `.standard()` / `modules:`, with `resolvedModules` and `installs()`), `JsWebModule`, `JsFetchOptions`, `JsFetchRequest`, `JsFetchResponse`, `JsFetchHandler`; `webApis` on `QuickJsRuntime2`, `getJavascriptRuntime` and `JsEnginePoolConfig`; `JavascriptRuntime.compile(..., stripSource: false)`.
* **Native:** new exports `jsNewWebNatives` (UTF-8 encode/decode, monotonic clock) and `jsSetStripInfo` / `jsGetStripInfo` (all platform copies synchronized).
* **Perf:** `_DartFunction` resolves its `thisVal` parameter once instead of running a regular expression on every host call.
* **Removed:** `assets/js/fetch.js` (an unused XHR-based polyfill) and the package `assets/` declaration.
* **Tests:** the soak runner gained Web API workloads (`web_core`, `web_url`, `web_encoding`, `web_blob`, `web_streams`, `web_crypto`, `web_fetch`, `web_all`, `mixed_all`) driven against an in-process HTTP server, plus open-file-descriptor / Dart-handle / engine-heap ceilings, an optional cooldown phase that makes RSS interpretable, and a stubbed-network control (`SOAK_FETCH_STUB`). Experiment design and pilot results: `doc/design/2026-09-16-web-apis-soak.md`.
* **Tests / docs:** `example/test/web_apis_*_test.dart` (module closure and capability enforcement, core, standard library, URL, streams, Blob/FormData, HTTP types, crypto, fetch), with expectations cross-checked against Node.js 24; new wiki page `doc/wiki/api/web-apis.md`; design notes in `doc/design/2026-09-13-web-apis.md`.

## 1.2.2

* **Fix:** `compile()` crashed (`free(): invalid pointer`) — bytecode buffer is now released with `js_free`.
* **Fix:** Dart→JS conversion read freed memory when the same `List` / `Map` appeared more than once (non-cyclic shared references).
* **Fix (behavior):** `softReset()` now replaces the `JSContext` on the same `JSRuntime`. Global `var` / `let` / `const` / `class` bindings and builtin prototype changes no longer survive, and builtins such as `AggregateError`, `Iterator`, `Float16Array` are no longer deleted. Native heap and engine instance id are kept.
* **Fix (behavior):** `timeout` now also covers JS run while converting results (getters, Proxy traps). A throwing or interrupted getter makes the whole result an error (`evaluate` → `isError`, `JSInvokable.invoke` → throws `JSError`) instead of silently becoming `null`.
* **Fix:** strings containing U+0000 are no longer truncated in either direction (native `jsNewString` / `jsToCString` take explicit lengths).
* **Fix:** a Dart host function that throws no longer leaks its `JSRef` arguments.
* **Fix:** the `DartObject` class id is allocated once per process instead of per context, removing per-engine `class_array` growth and the ~65k engine-creation limit.
* **Native:** new exports `jsBeginCall` / `jsEndCall`; `jsNewString` and `jsToCString` signatures changed (all platform copies synchronized).
* **Tests / docs:** `example/test/review_regression_test.dart`; review notes in `doc/review/2026-09-13-code-review.md`.

## 1.2.1

* **Lint:** add missing type annotations on `JSError` constructor parameters (`lib/quickjs/object.dart`).
* **macOS/iOS build:** avoid ObjC `BOOL` clash with QuickJS `cutils.h` (`#if !defined(__OBJC__)`).
* **Apple plugins:** pure Objective-C registration (drop Swift) so SPM can compile C/C++ + ObjC in one target.
* **SPM:** depend on Flutter’s `FlutterFramework`; public headers only under `Sources/.../include/`.
* **CocoaPods:** public headers limited to `Classes/`; QuickJS headers private; header search path for `cxx/`.
* **macOS SPM:** rename QuickJS `VERSION` → `VERSION.txt` (APFS case-insensitive clash with C++ `#include <version>`).

## 1.2.0

* **Pool default:** `JsEnginePoolConfig.resetOnRelease` is now **`false`** (warm reuse; better process RSS under churn). Multi-tenant: prefer `resetMode: soft` (not hard as an RSS fix).
* **Soft wipe:** `JavascriptRuntime.softReset()` + `EngineResetMode` (`none` / `soft` / `hard`) on `JsEnginePoolConfig.resetMode`. Prefer `soft` for multi-tenant isolation without full native rebuild; `resetOnRelease: true` still maps to `hard`.
* Document soak RSS analysis: process RSS growth is dominated by hard reinitialize churn, not QJS heap / bridge counters.
* **Docs:** production integration checklist (`doc/wiki/guides/production-checklist.md`), multi-tenant recipe updates, and example `ProductionTenantWorker` + tests.

## 1.1.1

* Fix `QuickJsRuntime2.close` reference leak: release runtime refs via `jsReleaseRuntimeRefs` before freeing the `JSContext`.

## 1.1.0

* **Perf:** `JsTypedArrayTransfer` and native owned-buffer paths for TypedArray / ArrayBuffer bridging.
* **Perf:** `evaluateJsonBatch` for bulk JSON evaluate and bulk result copy.
* Optimize object reference tables on the FFI boundary.
* Fix `Uint8ClampedArray` double-copy path; expand TypedArray benchmarks (sizes, element types, non-zero offset, both directions).
* **Feat:** native bridge allocation / copy counters (`readBridgeStats` / `jsBridgeStats*`) on all platforms.
* Expand micro-benchmarks, soak/stress coverage, and performance wiki docs (measured results, standard `benchmark_results/` layout).

## 1.0.2

* Add a complete Flutter example application and include it in the published package.
* Improve the GitHub Actions pub.dev publishing workflow for version tags.
* Expand example-based test and stress-test coverage for package validation.
* Add static analysis configuration and update development dependencies.
* Bump embedded QuickJS to **2026-06-04** (all platforms: `cxx/`, `cxx-windows/`, iOS/macOS SPM trees).

## 1.0.1
* Publish automatically from Github Action
* Fix Non Linux and Windows head file problem

## 1.0.0

* Package name: `flutter_qjs_next` (QuickJS engine bindings for Flutter).
* QuickJS **2025-09-13** on all platforms; Windows tree aligned with Unix (`dtoa`, same sources).
* TypedArray detection no longer depends on hard-coded `JS_CLASS_*` numeric IDs (constructor name + element size).
* `dart:ffi` bindings for Android, iOS, macOS, Linux, Windows.
* Array / TypedArray marshalling fast paths, `evaluateJson`, timeout/memory/stack limits, console logger, safer `setTimeout` channel (cached invokable runner).
* Default `memoryLimit` **64 MiB** (`kDefaultJsMemoryLimit`); pass `0` for unlimited.
* Multi-engine: `JsEnginePool` / `JsEnginePoolConfig` with **`resetOnRelease`** via `JavascriptRuntime.reinitialize()`.
* Unique engine instance ids: `qjs-<isolateHash>-<serial>-<us>` (not `identityHashCode`).
* `QuickJsRuntime2.autoExecutePendingJobs` (default true) drains Promise jobs after evaluate / call / bytecode / evaluateJson; documented in README.
* Isolate module load: 1ms wait on `IntPtr` slot instead of 1µs pointer spin.
* Dispose hardening: idempotent `dispose`, `runtimeOpaques` entry removed on free, disposed engines refuse re-init.
* Rename residues: `FLUTTER_QJS_NEXT_LIBRARY` (legacy `FLUTTER_QJS_ES2023_LIBRARY` still accepted).
