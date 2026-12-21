# 架构概览

[English](overview.md) · **简体中文**

## 技术栈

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

## 设计目标

1. **干净、无 FFI 的公开接口** — `flutter_qjs_next.dart` 暴露 28 个领域符号（包括 `JsRef`），没有 `dart:ffi` 泄漏；遥测和原生传输工具位于互不相交的 `diagnostics.dart`（12 个符号）。  
2. **稳定的 FFI ABI** — 值以堆分配的 `JSValue*` 传递，由 Dart 包装器拥有。  
3. **多引擎安全** — 唯一的 `engineInstanceId`；通道映射不会跨 isolate/引擎冲突。  
4. **运维默认值** — 64 MiB 堆、`Duration` 超时（`callTimeout`）、池重置模式、结构化 `JsError` + `JsLogger`。  
5. **性能调节项** — `evalJson` / `evalJsonBatch`、TypedArray 批量拷贝与 `JsTypedArrayTransfer.of`、invokable 缓存、字节码与 `JsModuleBundle`。

## 所有权与释放

- 运行时 `dispose()` 关闭原生 `JSRuntime`/`JSContext` 和 Dart `ReceivePort`。  
- 非包所拥有的 `JsInvokable` 句柄必须由调用方 `dispose()`。  
- 模块处理器字符串：UTF-8 缓冲区在加载后于原生模块路径上释放。

## 事件循环触点

| 组件 | 作用 |
|-------|------|
| QuickJS 任务队列 | Promise 微任务 |
| `autoExecutePendingJobs` | 在同步宿主入口点之后排空任务 |
| `setTimeout` / `setInterval` | Dart `Timer` + 缓存的 invokable |
| `dispatch()` / `stopDispatch()` | 惰性、端口驱动的持续排空（可停止而无需释放） |
| `awaitPromise()` | 等待 Future + 可取消的 4 ms 任务 pump |

## 测试面

- 单元/集成：`example/test/*`（包括 `api_2_0_surface_test.dart`、`main_entry_no_ffi_test.dart`、`isolate_web_apis_test.dart`、`js_error_exception_test.dart`）  
- UI：`example/lib/main.dart`  
- 浸泡辅助工具：`example/lib/soak_stress_runner.dart`  

## 相关文档

- [概念](../concepts.zh-CN.md)  
- [运行时 API](../api/runtime.zh-CN.md)  
- [安全](../guides/security.zh-CN.md)  
