# Troubleshooting

**English** · [简体中文](troubleshooting.zh-CN.md)

## Build / load

| Symptom | Likely cause | Fix |
|---------|--------------|-----|
| Web compile fails / no `dart:ffi` | Web unsupported | Use Android/iOS/desktop |
| Native library not found | Not using Flutter plugin build | `flutter run` / `flutter test` under an app with the dependency |
| `dart run` **crashes the compiler** | Known FFI `fromFunction` toolchain crash | Use `flutter test` / `flutter run` instead |
| Plugin not registered | Wrong package or incomplete pub get | `flutter pub get`, clean rebuild `flutter clean && flutter pub get` |
| macOS/iOS: `typedef redefinition` of `BOOL` (`int` vs `_Bool`) | QuickJS `cutils.h` vs Apple ObjC | Ensure `cutils.h` uses `#if !defined(__OBJC__)`; `flutter clean` + rebuild so CocoaPods re-runs `prebuild.sh` |
| SPM: missing Flutter / Swift+C same target | Old `Package.swift` or Swift plugin sources | Keep pure ObjC plugin + `FlutterFramework` dep; see [Platforms](guides/platforms.md) |
| Flutter warns plugin lacks SPM | Missing/invalid `ios\|macos/<pkg>/Package.swift` | Restore package layout; do not delete `Package.swift` long-term (required on Flutter 3.44+) |
| macOS: `quickjs/version: expected unqualified-id` + broken `ptrdiff_t` | Case-insensitive APFS: file `VERSION` shadows C++ `<version>` | Use `VERSION.txt` only; exclude it in `Package.swift`; never ship `quickjs/VERSION` on Apple |

## Runtime

| Symptom | Fix |
|---------|-----|
| Eval after dispose | Create a new runtime; `dispose()` is final |
| `TimeoutException` from pool | Increase `maxSize`, shorten work, or longer `acquire` timeout |
| Cross-tenant pollution | Set `resetMode: JsResetMode.soft` or `JsResetMode.hard` (default is warm reuse); re-register bridges after reset |
| Channel “already exists” | `onMessage` returns `false` if name taken; inspect with `hasChannel` / `registeredChannels`, reset, or pick a new name |
| `ArgumentError` with `JsIsolateRuntime(webApis: ...)` | Custom `JsFetchOptions.handler` callbacks cannot cross isolates; omit `handler` (use `allowUrl`) or run in-isolate with `QuickJsRuntime` |
| Missing `flutter_qjs.dart` / `getJavascriptRuntime` / `evaluate` after upgrading to 2.0 | Removed in `2.0.0`; switch to `package:flutter_qjs_next/flutter_qjs_next.dart` and see [Migration Guide: 1.x to 2.0.0](guides/migration-1-x-to-2-0.md) |

## Promises / timers

| Symptom | Fix |
|---------|-----|
| Promise never completes | `executePendingJob` / leave auto drain on; `await js.awaitPromise(...)`; ensure Dart event loop runs |
| `setTimeout` never fires | Flutter isolate must process timers (normal UI isolate); don’t block the isolate forever |
| Unhandled rejection logs | Provide `hostPromiseRejectionHandler` or fix JS |

## Memory / perf

| Symptom | Fix |
|---------|-----|
| OOM / allocate failures | Lower JS/payload size; raise per-runtime `memoryLimit` carefully; run `runGC`; use fewer engines |
| Slow large objects / binary | Prefer `TypedArray` for binary; on `QuickJsRuntime` use direct `eval()` (binary wire codec); on `JsIsolateRuntime` use `evalJson` for pure JSON trees |
| Growing RSS over time | Before 1.5.0, calls into JS on long-lived engines leaked at least 32 B each (upgrade). Otherwise: `memoryLimit` does not cap RSS; check `dispose()`, pool `maxSize`, bridge payloads and native/Dart allocations; `readNativeHeapUsage()` (`diagnostics.dart`) tells C heap from Dart heap; use leak tests |

## Modules

| Symptom | Fix |
|---------|-----|
| `No ModuleHandler` | Pass `moduleHandler` to `QuickJsRuntime`, or precompile with `JsModuleBundle` / `JsIsolateRuntime(moduleSources: ...)` |
| Module not found (`JsErrorCode.moduleNotFound`) | Handler / `moduleSources` must include source for that specifier |

## Still stuck

1. Minimal reproduce with `createJsRuntime` + one `eval`.  
2. Run `example/test/typed_array_test.dart`.  
3. Open an issue with platform, Flutter version, and snippet.  

See [FAQ](faq.md).
