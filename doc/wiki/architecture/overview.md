# Architecture overview

**English** · [简体中文](overview.zh-CN.md)

## Stack

```text
┌─────────────────────────────────────────────┐
│  App / example (Flutter)                    │
├─────────────────────────────────────────────┤
│  lib/flutter_qjs_next.dart                  │  main public API (FFI-free, 28 symbols)
│  lib/diagnostics.dart                       │  diagnostics, telemetry, low-level helpers (12 symbols)
├─────────────────────────────────────────────┤
│  lib/src/runtime_base.dart                  │  JsRuntime
│  lib/src/eval_mode.dart                     │  JsEvalMode + timeout helpers
│  lib/src/runtime_pool.dart                  │  JsRuntimePool + JsRuntimePoolConfig
│  lib/src/module_bundle.dart                 │  JsModuleBundle
│  lib/src/logger.dart                        │  JsLogger
│  lib/src/quickjs/quickjs_runtime.dart       │  QuickJsRuntime (+ parts isolate/object/wrapper)
│  lib/src/quickjs/ffi.dart                   │  dart:ffi bindings, JsInterruptHandle, transfer
│  lib/src/web/web_apis.dart                  │  JsWebApis (+ 13 module parts)
├─────────────────────────────────────────────┤
│  dart:ffi                                   │
├─────────────────────────────────────────────┤
│  cxx/ffi.cpp + headers                      │  stable C ABI, heap JSValue*
│  cxx/quickjs/                               │  QuickJS 2026-06-04
├─────────────────────────────────────────────┤
│  Platform plugins (android, ios, …)         │  package shared library
└─────────────────────────────────────────────┘
```

## Design goals

1. **Clean, FFI-free public surface** — `flutter_qjs_next.dart` exposes 28 domain symbols (including `JsRef`) with no `dart:ffi` leakage; telemetry and native transfer tools live in a disjoint `diagnostics.dart` (12 symbols).  
2. **Stable FFI ABI** — values cross as heap-allocated `JSValue*` owned by the Dart wrappers.  
3. **Multi-engine safety** — unique `engineInstanceId`s; channel maps do not collide across isolates/engines.  
4. **Operational defaults** — 64 MiB heap, `Duration` timeouts (`callTimeout`), pool reset modes, structured `JsError` + `JsLogger`.  
5. **Performance knobs** — `evalJson` / `evalJsonBatch`, TypedArray bulk copy & `JsTypedArrayTransfer.of`, invokable cache, bytecode & `JsModuleBundle`.

## Ownership & free

- Runtime `dispose()` closes native `JSRuntime`/`JSContext` and the Dart `ReceivePort`.  
- `JsInvokable` handles must be `dispose()`’d by the caller when not package-owned.  
- Module handler strings: UTF-8 buffers freed on the native module path after load.

## Event loop touchpoints

| Piece | Role |
|-------|------|
| QuickJS job queue | Promise microtasks |
| `autoExecutePendingJobs` | Drain after sync host entry points |
| `setTimeout` / `setInterval` | Dart `Timer` + cached invokable |
| `dispatch()` / `stopDispatch()` | Lazy port-driven continuous drain (stoppable without disposing) |
| `awaitPromise()` | Await Future + cancellable 4 ms job pump |

## Testing surfaces

- Unit/integration: `example/test/*` (including `api_2_0_surface_test.dart`, `main_entry_no_ffi_test.dart`, `isolate_web_apis_test.dart`, `js_error_exception_test.dart`)  
- UI: `example/lib/main.dart`  
- Soak helpers: `example/lib/soak_stress_runner.dart`  

## Related docs

- [Concepts](../concepts.md)  
- [Runtime API](../api/runtime.md)  
- [Security](../guides/security.md)  
