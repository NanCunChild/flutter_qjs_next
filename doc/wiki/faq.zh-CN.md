# FAQ

[English](faq.md) · **简体中文**

### 是否支持 Flutter Web？

不支持。它使用 `dart:ffi` 和原生 QuickJS 库。

### 它与 `flutter_js` 相同吗？

不相同。`flutter_qjs_next` 2.0.0 提供专用、无 FFI 的 QuickJS API（`package:flutter_qjs_next/flutter_qjs_next.dart`：`createJsRuntime`、`JsRuntime`、`QuickJsRuntime`、`JsIsolateRuntime`、`eval`、`awaitPromise`）。它始终使用 QuickJS，不随附 XHR，并在 2.0.0 中移除了旧版 `flutter_js` 兼容层。参见[从 `flutter_js` 迁移](guides/migration-from-flutter-js.zh-CN.md)和[迁移指南：1.x 到 2.0.0](guides/migration-1-x-to-2-0.zh-CN.md)。

### 为什么我的 `fetch` 失败？

`fetch` 仅在创建运行时时传入
`webApis: JsWebApis(fetch: JsFetchOptions(...))` 才会安装，并且每个 URL（包括每个
重定向跳转）都必须通过 `allowUrl`。这同时适用于 `QuickJsRuntime` 和 `JsIsolateRuntime`。参见 [Web API](api/web-apis.zh-CN.md)。

### 默认内存限制是多少？

**每个 QuickJS 运行时 64 MiB**（`kDefaultJsMemoryLimit`）。传入 `memoryLimit: 0`
可获得无限制的 QuickJS 堆（不建议用于不可信或多引擎
场景）。这不会限制 Dart/Flutter/原生内存或进程 RSS。

### 我应该每次调用都创建一个运行时吗？

不应该——复用同一个运行时或使用 `JsRuntimePool`。

### 为什么需要 `evalJson`？

在 `QuickJsRuntime` 上，`2.1.0` 起直接 `eval()`（单次 FFI 二进制线缆编解码器）在大数组与大对象上均已快于 `evalJson()`。`evalJson()` / `evalJsonBatch()` 适用于需要严格 `JSON.stringify` 语义、单次往返批量表达式，或在 `JsIsolateRuntime` 上以单条 JSON 字符串跨 isolate 传输的场景。

### 我需要释放（dispose）从 JS 返回的函数吗？

需要——当你拥有它们时，转换为 `JsInvokable` 并调用 **`dispose()`**。包自身持有的句柄（定时器和 `fetch` 回调）会在 `dispose()` / 重置时释放。

### 我可以安全地运行不可信的用户脚本吗？

只有在设置谨慎的限制（`callTimeout` / `executionBudget` / `wallDeadline`、`memoryLimit`）并且**没有特权桥接**的情况下才可以。参见[安全](guides/security.zh-CN.md)。这不是多租户 OS 沙箱。

### 为什么 `dart run` 会崩溃？

较新的 Dart 编译器在编译某些 FFI 回调模式时可能崩溃。优先使用 **`flutter test`** / **`flutter run`**。

### 如何加载 ES 模块？

使用 `JsModuleBundle.compileSources(...)`（在 `QuickJsRuntime` 和 `JsIsolateRuntime` 上都可用）、`JsIsolateRuntime(moduleSources: ...)`，或 `QuickJsRuntime(moduleHandler: ...)`。参见 [ES 模块](guides/modules.zh-CN.md)。

### 变更记录在哪里？

仓库根目录的 [CHANGELOG.md](../../CHANGELOG.md)。
