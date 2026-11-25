# Design & Implementation Plan: Compile-Time Custom Bytecode Codec Hook

- **Status:** Build plumbing implemented; runtime hooks and codec contract proposed (platform CI validation pending)
- **Target baseline:** Embedded QuickJS `2026-06-04` (`flutter_qjs_next` >= `1.6.0`)
- **Scope:** Generic compile-time extensibility hooks, FFI/Isolate module registration plumbing, symbol visibility hardening, and standalone CI stability verification.

Implementation sequencing, specification clarifications, and validation status are tracked in [custom-bytecode-codec-implementation.md](custom-bytecode-codec-implementation.md).

> **Note:** This document lives under `doc/design/` (outside `doc/wiki/`) so `scripts/sync-wiki.sh` does not publish unreleased API documentation to the public GitHub Wiki before implementation and testing are complete.

---

## 1. Motivation & Package Boundary

`flutter_qjs_next` already supports standard QuickJS bytecode compilation and module registration (`compile`, `evaluateBytecode`, `registerModuleBytecode`, and `JsModuleBundle`).

Some embedders need custom binary module containers, custom bytecode encodings, or specialized dispatch loops while still keeping standard ES modules, `IsolateQjs`, and Web APIs intact. Hardcoding any specific cipher, container format, or custom opcode layout inside `flutter_qjs_next` would violate this package's boundary as a general-purpose QuickJS binding—and publishing fixed obfuscation logic in an open repository would defeat its purpose for downstream users.

Following the `SQLITE_HAS_CODEC` pattern from SQLite:
- **`flutter_qjs_next` provides only the mechanism:** optional compile-time `#ifdef` hooks, build-system header forwarding across all 5 platforms, a clean FFI/Dart registration entry point, optional zeroing allocator hooks, and strict native symbol hiding.
- **Default builds remain 100% unchanged:** when `FLUTTER_QJS_CUSTOM_CODEC_HEADER` is not set, generated machine code, binary size, and runtime performance are identical to upstream QuickJS.
- **Downstream hosts supply the policy:** an embedder may point `FLUTTER_QJS_CUSTOM_CODEC_HEADER` at a host-generated C header during native compilation.

---

## 2. Technical Specification

### 2.1 Build-System Forwarding & Symbol Visibility Hardening

1. **Optional header macro (`FLUTTER_QJS_CUSTOM_CODEC_HEADER`):**
   - `cxx/quickjs.cmake`: accept an optional CMake cache or environment variable `FLUTTER_QJS_CUSTOM_CODEC_HEADER`. Validate that the resolved file exists at configure time; if set, pass `-DQJS_CUSTOM_CODEC_HEADER="<path>"` to `quickjs` and plugin targets.
   - `android/build.gradle`: forward Gradle property `flutterQjsCustomCodecHeader` (falling back to `System.getenv("FLUTTER_QJS_CUSTOM_CODEC_HEADER")`) into `externalNativeBuild.cmake.arguments`.
   - `linux/CMakeLists.txt` & `windows/CMakeLists.txt`: inherit `FLUTTER_QJS_CUSTOM_CODEC_HEADER` via `quickjs.cmake`.
   - `ios/flutter_qjs_next.podspec` & `macos/flutter_qjs_next.podspec`: inspect `ENV['FLUTTER_QJS_CUSTOM_CODEC_HEADER']` and append `QJS_CUSTOM_CODEC_HEADER` to `pod_target_xcconfig['GCC_PREPROCESSOR_DEFINITIONS']`.

2. **Preventing internal `JS_*` symbol leakage:**
   - Add `-fvisibility=hidden` (GCC/Clang) to the `quickjs` static library target in `cxx/quickjs.cmake` so internal QuickJS functions are hidden even before linking.
   - Add `-Wl,--exclude-libs,ALL` to Android and Linux shared library link flags so symbols from `libquickjs.a` are never re-exported in `.dynsym`. Only explicit `DLLEXPORT` FFI entry points in `cxx/ffi.cpp` remain visible.

### 2.2 Surgical Hooks in `cxx/quickjs/quickjs.c`

To avoid merge conflicts on future QuickJS upgrades, `quickjs.c` must not rewrite the ~2,200-line `JS_CallInternal` body. Only four minimal `#ifdef QJS_CUSTOM_CODEC_HEADER` touchpoints are introduced:

1. **`JSFunctionBytecode` extension slot & cleanup:**
   ```c
   typedef struct JSFunctionBytecode {
       JSGCObjectHeader header; /* must come first */
       /* ... existing upstream fields ... */
   #ifdef QJS_CUSTOM_CODEC_HEADER
       uint8_t custom_flags;
       void *custom_opaque;
   #endif
   } JSFunctionBytecode;
   ```
   In `free_function_bytecode(JSRuntime *rt, JSFunctionBytecode *b)`, invoke `qjs_custom_free_bytecode(rt, b)` when `b->custom_flags != 0` before freeing `b`.

2. **3-line fast-path delegation at the top of `JS_CallInternal`:**
   ```c
   #ifdef QJS_CUSTOM_CODEC_HEADER
       if (js_unlikely(b->custom_flags != 0)) {
           return qjs_custom_call_internal(caller_ctx, func_obj, this_val,
                                           new_target, argc, argv, flags);
       }
   #endif
   ```
   - Standard JS modules and Web APIs have `custom_flags == 0` and run on the untouched upstream `dispatch_table`.
   - Generator / `async` resumptions (`async_func_resume` -> `JS_CallInternal`) automatically re-enter `qjs_custom_call_internal` with the saved bytecode offset in `JSAsyncFunctionState`.
   - `try / catch / finally` unwinding uses `JS_TAG_CATCH_OFFSET` values on the runtime operand stack `sp` rather than scanning `byte_code_buf`.

3. **Optional zeroing allocator mode (`JS_NewRuntime2`):**
   - Allow `jsNewRuntime` (or an extended `jsNewRuntimeEx` FFI entry) to opt into a scrubbing `JSMallocFunctions` table that zeroes freed blocks (`explicit_bzero` on Linux/Android, `memset_s` on Apple, `SecureZeroMemory` on Windows) before releasing memory to the system allocator, including owned `ArrayBuffer` backing stores.
   - Off by default so high-throughput `JsEnginePool` workloads pay zero scrubbing cost unless requested.

4. **Single tail `#include` in `cxx/quickjs/quickjs.c`:**
   - Include `QJS_CUSTOM_CODEC_HEADER` at the end of `quickjs.c` (with `extern "C"` linkage exports only for the internal bridge functions consumed by `cxx/ffi.cpp`).
   - Because it is compiled as part of `quickjs.c`'s translation unit, the custom header can call internal static helpers (`js_closure`, `JS_GetPropertyInternal`, `js_poll_interrupts`, `__JS_NewAtomInit`, etc.) without exposing them outside the object file, and can provide both Clang/GCC computed-goto (`#if !defined(_MSC_VER)`) and MSVC `switch` dispatch paths.

### 2.3 FFI & Dart Runtime Surface

1. **Native FFI (`cxx/ffi.h` & `cxx/ffi.cpp`):**
   - Add `DLLEXPORT int32_t jsRegisterCustomModule(JSContext *ctx, const uint8_t *buf, size_t len, int32_t flags, int32_t resolve)`.
   - Wrap execution in `js_begin_call(rt)` / `js_end_call(rt)` so interrupt timeouts apply during module initialization/resolution.
   - When built without `QJS_CUSTOM_CODEC_HEADER`, throw a `TypeError` (`"custom bytecode codec is not enabled in this build"`) and return `-1`.
   - Add `DLLEXPORT int32_t jsHasCustomCodec(void)` returning `1` when compiled with `QJS_CUSTOM_CODEC_HEADER` and `0` otherwise.

2. **Dart API (`QuickJsRuntime2` & `IsolateQjs`):**
   - `bool get hasCustomCodec`
   - `void registerCustomModule(Uint8List bytes, {int flags = 0, bool resolve = true, bool zeroInput = false})`:
     - Copies `bytes` into native scratch memory, calls `jsRegisterCustomModule`, zeroes the native scratch buffer with a compiler-barrier wipe before `calloc.free`, and optionally zeroes `bytes` in Dart when `zeroInput: true`.
     - Mirrors `registerModuleBytecode` semantics: belongs to the active `JSContext` (cleared on `softReset()` / `reinitialize()` / `dispose()`), allowing standard plaintext ES modules evaluated via `evaluate(..., evalFlags: JSEvalFlag.MODULE)` to `import` exports from the custom module seamlessly.
   - `IsolateQjs`: support pre-registering custom module payloads on the worker isolate before evaluating entry source, without round-tripping through the UI isolate's `moduleHandler`.
   - Optional `scrubMemoryOnFree: bool = false` runtime constructor flag wired to the scrubbing allocator.

---

## 3. Phased Delivery & Standalone Verification Plan

All phases below must pass inside `flutter_qjs_next` **before** any downstream application integration begins.

### Phase 1: Symbol Visibility & Build Plumbing
- **Changes:** Update `cxx/quickjs.cmake`, `android/build.gradle`, `linux/CMakeLists.txt`, `windows/CMakeLists.txt`, and Apple podspecs for `-fvisibility=hidden`, `-Wl,--exclude-libs,ALL`, and `FLUTTER_QJS_CUSTOM_CODEC_HEADER` forwarding.
- **Verification:**
  - Default build succeeds on all platforms with `hasCustomCodec == false`.
  - Inspect produced shared library (`nm -D` / `readelf -Ws` on Linux & Android): verify zero `JS_*` symbols are exported in `.dynsym`, while all `js*` FFI symbols in `ffi.h` remain intact.

### Phase 2: Core Hooks, Scrubbing Allocator & FFI/Isolate Plumbing
- **Changes:** Add the four `#ifdef` hooks in `cxx/quickjs/quickjs.c`, scrubbing `JSMallocFunctions` option, `jsRegisterCustomModule` / `jsHasCustomCodec` in `cxx/ffi.cpp`, and Dart wrappers on `QuickJsRuntime2` + `IsolateQjs`.
- **Verification:**
  - Run full existing test suite (`cd example && flutter test`) with default build (`-DDUMP_LEAKS` active in Debug) — zero regressions and zero leak assertions.
  - Run `example/test/benchmark_test.dart` before and after to confirm no measurable overhead on unhooked `JS_CallInternal`.

### Phase 3: Reference Toy Codec Test Harness (Public, Vendor-Neutral)
To test every hook contract thoroughly in public CI without embedding any proprietary codec, add a minimal test-only fixture header under `example/test/fixtures/toy_xor_codec.h` (e.g., magic header check + deterministic byte-XOR + 16-bit inverted opcode table supporting both GCC/Clang computed-goto and MSVC `switch`).

- **Test matrix required to pass under `-DDUMP_LEAKS` (Debug) and Release:**
  1. **Language semantics:** closures, recursion, `TypedArray` views, `BigInt`, object/Map operations, and tail calls.
  2. **Async & promises:** `async` functions suspending across `await Promise` / `setTimeout` and resuming into `qjs_custom_call_internal` at the exact suspended offset; unhandled rejection tracking still fires.
  3. **Exception unwinding:** `try / catch / finally` inside custom modules, throwing across custom <-> standard ESM boundaries, and stripped debug backtraces (`JS_STRIP_SOURCE | JS_STRIP_DEBUG`).
  4. **Hybrid ESM interop:** registering a custom module via `registerCustomModule` and importing its functions from a standard UTF-8 ES module on both `QuickJsRuntime2` and `IsolateQjs`.
  5. **Interrupt & budget invariants:** an infinite loop inside `qjs_custom_call_internal` with `timeout: 50` ms must trigger `js_poll_interrupts`, abort cleanly within budget, and release all `JSValue` / `JSAtom` / custom buffers on `dispose()` (`DUMP_LEAKS` clean).
  6. **Malformed input resilience:** truncated buffers, bad magic/checksum, out-of-bounds constant-pool or local-slot indices, and unresolved imports fail closed with a clean `JSError` and zero memory leaks.
  7. **Cross-ABI & compiler portability:**
     - 64-bit (`x86_64` / `arm64-v8a`, 16-byte `JSValue`);
     - 32-bit (`armeabi-v7a`, 8-byte `JS_NAN_BOXING`);
     - Clang/GCC computed-goto path and MSVC (`windows-latest`) `switch` fallback path.

### Phase 4: Wiki Documentation & Release Cut
- Once Phases 1–3 are green across CI:
  - Document `hasCustomCodec`, `registerCustomModule`, `scrubMemoryOnFree`, and the `FLUTTER_QJS_CUSTOM_CODEC_HEADER` C contract in `doc/wiki/api/bytecode.md`, `doc/wiki/guides/security.md`, and `CHANGELOG.md`.
  - Dry-run `WIKI_DRY_RUN=1 bash scripts/sync-wiki.sh`.
  - Cut a pinned release of `flutter_qjs_next` ready for downstream consumption.
