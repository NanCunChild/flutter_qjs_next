# Platforms

**English** · [简体中文](platforms.zh-CN.md)

## Supported

| Platform | Plugin tree |
|----------|-------------|
| Android | `android/` |
| iOS | `ios/` |
| macOS | `macos/` |
| Linux | `linux/` |
| Windows | `windows/` |

Native code: C/C++ FFI bridge under `cxx/`, embedded QuickJS under `cxx/quickjs/`. `cxx/` is the only place to edit native code. Android, Linux and Windows build it directly through `cxx/quickjs.cmake`; platform differences live in `#if` blocks in `ffi.cpp` and in each platform's build file, never in a separate copy of the sources.

## Windows: the MSVC compatibility layer

Upstream QuickJS is written for GCC and Clang, and Flutter builds Windows plugins with MSVC. Everything that bridges the two lives in **`cxx/quickjs/msvc-compat.h`**, which `cutils.h` includes and which expands to nothing off MSVC: the GCC builtins (`__builtin_expect`, `__builtin_clz*`, `__builtin_ctz*`, `__builtin_frame_address`), `__attribute__` as a no-op, `gettimeofday` / `clock_gettime`, the `pthread_mutex_t` / `pthread_cond_t` subset that `Atomics.wait` and `JS_NewClassID` use (SRW locks and condition variables), and `alloca`, which quickjs.c calls but only declares on Linux and the BSDs.

The upstream files themselves carry only small marked changes. `grep -n '_MSC_VER\|JS_VALUE_UNCONST\|JS_VALUE_CONST\|JS_FLOAT64_INF' cxx/quickjs/*.c cxx/quickjs/*.h` lists all of them:

| Where | Why |
|-------|-----|
| `quickjs.c`, `dtoa.c` | `<sys/time.h>` and `<pthread.h>` do not exist on MSVC; `msvc-compat.h` supplies what they provide |
| `quickjs.c` `DIRECT_DISPATCH` | MSVC has no computed goto, so the interpreter uses the `switch` dispatch |
| `quickjs.c` `JS_FLOAT64_INF` | MSVC rejects the constant `1.0 / 0.0` as a division by zero |
| `quickjs.h` `JS_VALUE_UNCONST` / `JS_VALUE_CONST` | MSVC's C compiler rejects a cast between two struct types even when they are the same type |
| `cutils.h` `#pragma pack` | `__attribute__((packed))` is gone with `__attribute__`; these three structs read unaligned integers out of byte buffers |
| `quickjs.c` `JSClosureVar.closure_type` | **Not a style fix.** MSVC gives an enum bitfield a *signed* underlying type, so this 3-bit field read `JS_CLOSURE_GLOBAL` (5) back as `-3`, no case of the switch in `js_closure2()` matched, and the first global variable reference in any script took the process down. The other enum bitfields in the file are 8 bits wide, so they still hold every value their enums define. |

Interrupt polling & bridge helper patches (all platforms): `quickjs.c` / `quickjs.h` carry the following targeted patches on top of upstream QuickJS — keep all of them when re-applying upstream updates:

- `__js_poll_interrupts`: keeps `ctx->interrupt_counter = 1` when `rt->interrupt_handler` returns non-zero (instead of resetting to `10000`), preventing `try/catch` or subsequent JS entries from getting 10,000 free instructions.
- `qjs_force_interrupt_poll_rt` (`quickjs.h` / `quickjs.c`, hidden visibility): sets `ctx->interrupt_counter = 1` on all contexts in `rt->context_list` when entering JS or attaching an already-tripped handle.
- `JS_CallInternal`: polls `js_poll_interrupts(caller_ctx)` at the two JS-bytecode entry paths (`JS_CALL_FLAG_GENERATOR` and `JS_CLASS_BYTECODE_FUNCTION`, *after* non-bytecode C-function dispatch so exception stringification and Promise rejection callbacks keep working after an interrupt).
- Additional `js_poll_interrupts` sites: source tokenizer (`next_token`), string/template literal scanner (`js_parse_string`, plus `JS_HasException` check in `js_parse_template`), JSON tokenizer/parser/string scanner (`json_next_token`, `json_parse_value`, `json_parse_string`), JSON stringifier (`JS_ToQuotedString`, `js_json_to_str`), and BigInt (`js_bigint_pow`, `js_bigint_to_string1`), in addition to upstream interpreter and regexp polls.
- `qjs_get_typed_array_type` (`quickjs.h` / `quickjs.c`, hidden visibility): O(1) internal `class_id` lookup for TypedArrays (including subclasses), avoiding JS `.constructor.name` reads.
- `qjs_encode_wire` / `qjs_steal_array_buffer` / Latin-1 & UTF-16 helpers (`quickjs.h` / `quickjs.c`, hidden visibility): iterative binary wire codec, zero-copy TypedArray steal helpers (`QJS_STEAL_LIBC` recycles into the unified raw large pool via `jsReleaseRawBuffer` / finalizer kind `4`), and unaligned `const void *` UTF-16 string/atom constructors (`qjs_new_string_utf16` / `qjs_new_atom_utf16`) used by `cxx/ffi.cpp`.
- Tier 1 VM inline fast paths (`quickjs.c` `JS_CallInternal`): inline TypedArray element get/put (`GET_ARRAY_EL_INLINE`, `OP_get_array_el3`, `OP_put_array_el`) and non-numeric fast-array/TypedArray field skip + TypedArray/String `.length` fast path in `GET_FIELD_INLINE`.
- Tier 2 standalone VM fast paths (**`cxx/quickjs/qjs_opt_vm.h`**): all C-function direct dispatch (`Math.*`, `Array.push/pop`, `String.charCodeAt`, `Map.get/has`, `Set.has`, and general `JS_CLASS_C_FUNCTION`), primitive string prototype lookup, and interned-atom `dict[key]` / `str[i]` fast paths live in `qjs_opt_vm.h` with **6 macro hooks** inside `JS_CallInternal` (zero struct/GC/serialization changes; toggleable with `-DQJS_OPT_VM=0`). See the hook inventory comment at the top of `qjs_opt_vm.h`.

Build flags (`cxx/quickjs.cmake`, `windows/CMakeLists.txt`): the QuickJS C library needs `/std:c11 /experimental:c11atomics` for `<stdatomic.h>` behind `Atomics.*`, and the plugin needs C++20, because `quickjs.h` builds JSValues with compound literals that MSVC's C++ front end only accepts from C++20 on.

A QuickJS upgrade overwrites these files. Re-apply the marked changes and check that `flutter build windows --debug` still runs a script, not only that it links — a Windows build that compiles can still fail on the first line of JavaScript, which is how this went unnoticed before (see `doc/review/2026-09-22-code-review.md`, S3).

Windows threads get a 1 MiB stack, against 8 MiB on Linux and Apple, so [`kDefaultJsStackSize`](../../../lib/src/runtime_base.dart) is 256 KiB there: QuickJS has to reach *its* limit while real stack is left, or a deeply nested value takes the process down instead of raising `InternalError: stack overflow`. Converting a value to Dart recurses once per level in `_jsToDart`, and that recursion has no such guard — around 20 000 levels exhausts the stack of a Windows test isolate.

## Apple (iOS / macOS) source layout

| Path | Role |
|------|------|
| `cxx/` | **Source of truth** for `ffi.*` + `quickjs/` |
| `cxx/prebuild.sh` | CocoaPods `prepare_command`: copies `cxx/` → `ios/cxx` or `macos/cxx` (flattened headers). See [CocoaPods](#cocoapods-secondary-path) |
| `ios/Classes`, `macos/Classes` | CocoaPods plugin entry (ObjC only) |
| `ios/flutter_qjs_next/`, `macos/flutter_qjs_next/` | Swift Package Manager trees (`Package.swift` + `Sources/…`) |
| `ios/.../Sources/.../{ffi.*,quickjs/}`, `macos/...` | SPM copies generated from `cxx/`: do not edit them by hand |

Plugin registration is pure **Objective-C** so SPM can mix ObjC + C/C++ in one target (Swift + C/C++ in the same SPM target is rejected).

`Package.swift` depends on Flutter’s generated `FlutterFramework` package (Flutter 3.44+ SPM path).

After changing anything under `cxx/` (including a QuickJS upgrade), regenerate the SPM trees and check them:

```bash
sh scripts/sync-native.sh      # copies cxx/ffi.* and cxx/quickjs/, sets CONFIG_VERSION in both Package.swift
sh scripts/check-native-sync.sh
```

CI (`.github/workflows/ci.yml`) runs the check and fails when the trees differ from `cxx/`. Replacing the copies with small forwarding sources that `#include` the files in `cxx/` is planned. It has to be verified on a Mac first, because SwiftPM only compiles sources inside the package directory.

On Apple, QuickJS `cutils.h` must not redefine `BOOL` under Objective-C (`#if !defined(__OBJC__)`).

QuickJS version string lives in `VERSION.txt` (not `VERSION`): macOS/iOS APFS is often **case-insensitive**, so a file named `VERSION` is treated as the C++ standard header `<version>` and breaks libc++ (`ptrdiff_t` cascade).

## CocoaPods (secondary path)

**Status (2026-09-26): supported, best effort.** Swift Package Manager (Flutter 3.44+) is the primary Apple build path, and `pubspec.yaml` requires Flutter 3.44.0 to match it. CocoaPods stays usable for consumers who disable SPM: both podspecs ship with the package and their `s.version` tracks `pubspec.yaml` (checked by `scripts/check-package-metadata.sh`).

The build was verified on macOS 14.8.9 (Xcode 16.2, Flutter 3.47.5, CocoaPods 1.17.0, x86_64): with `flutter config --no-enable-swift-package-manager`, `flutter build macos --debug` built the example successfully (`✓ Built …/flutter_qjs_example.app`), including after deleting `example/macos/Pods` and `Podfile.lock`. `pod install` ran the podspec's `prepare_command` (`sh ../cxx/prebuild.sh`): `macos/cxx/` appeared with `quickjs.c` starting with `CONFIG_VERSION "2026-06-04"` / `DUMP_LEAKS` and no `VERSION.txt`, and Xcode compiled those sources. The earlier claim that `prepare_command` does not run for Flutter's `:path` pods did not reproduce on CocoaPods 1.17.0 (`PodSourcePreparer#run_prepare_command` has no such branch).

Two practical notes: `pod` has to be on `PATH` (a non-login SSH shell on this Mac needed `/opt/local/bin`), and Flutter 3.47 performs one-time project upgrades on the first build (analysis excludes, macOS deployment target 12.0 in `Podfile` and `project.pbxproj`), which the verification left uncommitted. The non-blocking `apple-cocoapods` CI job keeps recording CocoaPods results. Not done: pointing `source_files` at the SPM `Sources/` tree — the podspecs keep `prepare_command` until the planned forwarding sources exist (S1-3).

## Not supported

- **Web** — `dart:ffi` and native shared libraries are required.  
- Pure Dart VM without the Flutter plugin registration path may fail to locate the library; use Flutter apps / `flutter test`.

## Tooling requirements

- Dart `^3.10.0`, Flutter `>=3.44.0`  
- Platform SDKs as required by Flutter for your target  
- iOS/macOS: Xcode; Swift Package Manager (Flutter 3.44+) is the primary path, [CocoaPods](#cocoapods-secondary-path) is supported as a secondary one

## Build notes

- Example and tests load the plugin through Flutter’s build system.  
- Prefer:

```bash
cd example
flutter run -d <device>
flutter test
```

over bare `dart run` for anything that touches FFI callbacks.

## Desktop

Linux/Windows/macOS are first-class for development and CI-style tests when the corresponding Flutter desktop embedding is enabled:

```bash
flutter config --enable-linux-desktop   # if needed
flutter devices
```
