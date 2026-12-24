# 概念

[English](concepts.md) · **简体中文**

**flutter_qjs_next** 的心智模型。请在阅读[入门](getting-started.zh-CN.md)之后阅读本文。

## 一个运行时 = 一个 QuickJS 引擎

`createJsRuntime()`（或 `QuickJsRuntime(...)`）会创建：

- 原生 `JSRuntime` + `JSContext`（QuickJS 堆）
- 以**唯一引擎实例 id**（`engineInstanceId`）为键的 Dart 通道映射
- 可选的 `ReceivePort`，仅在为持续事件循环泵送而调用 `dispatch()` 时惰性分配

引擎**不**共享 `globalThis`。仅在需要隔离时才创建多个；否则复用单个运行时或使用 [`JsRuntimePool`](api/engine-pool.zh-CN.md)。

引擎 id 形如：

```text
qjs-<isolateHash>-<serial>-<microseconds>
```

因此并行 isolate 不会在通道注册表中发生冲突。

## 分层

```text
Your Flutter / Dart app
        │
        ▼
lib/flutter_qjs_next.dart  (JsRuntime, QuickJsRuntime, JsIsolateRuntime, JsRuntimePool, JsWebApis, JsRef)
lib/diagnostics.dart       (JsTypedArrayTransfer, JsBridgeStats, native heap, debug probes)
lib/src/                   (internal implementation + dart:ffi marshalling)
        │  dart:ffi
        ▼
cxx/ffi.cpp   stable C ABI (heap-allocated JSValue*)
        │
        ▼
cxx/quickjs/  embedded QuickJS 2026-06-04
```

你几乎总是停留在 `package:flutter_qjs_next/flutter_qjs_next.dart` 上，它暴露零个 `dart:ffi` 类型。自行释放原始 `JSValue*` 是未定义行为；请使用包包装器（`JsInvokable.dispose()`、`runtime.dispose()` 等）。

## 构造时安装的内置功能

当构造 `QuickJsRuntime`（或 `createJsRuntime`）时，它会初始化：

| 功能 | 作用 |
|---------|------|
| [Web API](api/web-apis.zh-CN.md) `core` | `console`、定时器、`queueMicrotask`、`performance`、`structuredClone`、`atob`/`btoa`、`DOMException`、`crypto` 随机值 |
| [Web API](api/web-apis.zh-CN.md) 其他模块 | 默认关闭：`URL`、编码、事件、流、`Blob`、`Headers`/`Request`/`Response`、`crypto.subtle`、`navigator` 和 `fetch` |
| `sendMessage(channel, payload)` | 调用通过 `onMessage` 注册的 Dart 处理函数 |

这些会在 [`hardReset()`](api/runtime.zh-CN.md) 和 `softReset()`（池重置）之后重新安装。
Web API 按模块选择并按依赖闭包安装：
`const JsWebApis()` 仅安装 `core`，`const JsWebApis(modules: {JsWebModule.url})` 添加
URL 解析，`const JsWebApis.standard()` 安装除 `fetch` 外的所有模块，
而 `const JsWebApis.none()` 给出一个完全没有 Web API 的引擎。相同的 `webApis:` 选项在 `JsIsolateRuntime` 上同样适用。

## 求值代码

| API | 使用场景 |
|-----|----------|
| `eval` | 默认路径；`2.1.0` 起采用单次 FFI 迭代式二进制线缆编解码器，在 `QuickJsRuntime` 上对表达式、大数组与大对象均最快（JS 异常时抛出 `JsError`） |
| `evalJson` / `evalJsonBatch` | 原生 `JSON.stringify` + `jsonDecode`；适合 `JsIsolateRuntime` 跨 isolate 传输纯 JSON、批量表达式或需要严格 JSON 语义归一化 |
| `compile` + `evalBytecode` | 预编译一次，多次运行字节码 |
| `JsIsolateRuntime.eval` | 具有 `wallDeadline` / `executionBudget` / `interrupt()` 的非 UI isolate 异步求值 |

## 任务、Promise 与宿主循环

QuickJS Promise 反应和其他微任务位于**任务队列**上。

- 默认 **`autoExecutePendingJobs` 为 `true`**：在 `eval` / `evalJson` / `evalBytecode` 之后，运行时会清空待处理任务。
- 你也可以自行调用 `executePendingJob()` / `executePendingJobs()`。
- 定时器和 `fetch` 回调会自行运行微任务检查点；对于 `eval()` 返回的 Promise，使用 [`awaitPromise`](api/promises-and-event-loop.zh-CN.md) 等待（或为长期存活的事件循环通知运行 `dispatch()`）。

禁用自动排空在你需要显式控制或尽量少的调用后工作时很有用。

## Dart ↔ JS 值

封送会转换：

- 基本类型、列表、映射  
- 错误 → `JsError`（实现 `Exception`，带有 `code`、`category`、`interruptReason`、`copyWith`）  
- 函数 → `JsInvokable`（用 `invoke` 调用，完成后 **`dispose()`**）  
- `TypedData` ↔ TypedArray（批量拷贝快速路径）  
- `ByteBuffer` ↔ `ArrayBuffer`  

自 `2.1.0` 起，`QuickJsRuntime.eval` 通过单次 FFI 迭代式二进制线缆编解码器转换对象与数组图，在大数组与大对象上均已快于 `evalJson`；当需要严格 JSON 语义、批量求值或在 `JsIsolateRuntime` 上单字符串跨 isolate 传输时，可使用 `evalJson` / `evalJsonBatch`。

详情：[类型与封送](api/types-and-marshalling.zh-CN.md)。

## 桥接（宿主函数）

JS 调用 Dart：

```js
sendMessage('myChannel', JSON.stringify({ a: 1 }));
```

Dart 注册：

```dart
js.onMessage('myChannel', (args) { /* args often a List/Map from JSON */ });
```

如果脚本不可信，请将通道名称和负载视为**不可信**。对于宿主入口点，相比构建字符串再求值，更推荐使用桥接。

## 隔离策略

| 方法 | 使用场景 |
|----------|------|
| 单个长期存活的运行时 | 一个应用功能，可信脚本或经过谨慎门控的脚本 |
| 多个运行时 / `JsIsolateRuntime` | 功能/租户之间的硬隔离或非 UI 执行 |
| [`JsRuntimePool`](api/engine-pool.zh-CN.md) | 有界并发；默认热复用（`resetMode: JsResetMode.none`）；多租户优先使用 **`JsResetMode.soft`**（不要将 `hard` 当作 RSS 修复手段） |

上线多租户 / 高频变动代码时，请配合[生产检查清单](guides/production-checklist.zh-CN.md)。

## 从 1.x 或 `flutter_js` 升级

在 `2.0.0` 中，所有已弃用的 1.x 桶文件（`flutter_qjs.dart`、`javascript_runtime.dart`、`quickjs/quickjs_runtime2.dart`、`quickjs/ffi.dart` 等）以及 `flutter_js` shim（`getJavascriptRuntime`、`evaluate`、`JsEvalResult`、`handlePromise`）均已被移除。参见[迁移指南：1.x 到 2.0.0](guides/migration-1-x-to-2-0.zh-CN.md) 和[从 `flutter_js` 迁移](guides/migration-from-flutter-js.zh-CN.md)。

## 下一步

- [API 概览](api/overview.zh-CN.md)  
- [安全](guides/security.zh-CN.md)  
- [配方](recipes/hello-evaluate.zh-CN.md)  
