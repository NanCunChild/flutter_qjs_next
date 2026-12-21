# 从 `flutter_js` / 旧版 `flutter_qjs` 迁移

[English](migration-from-flutter-js.md) · **简体中文**

> 从 `flutter_qjs_next` **1.x** 升级到 **2.0.0**？请参阅专门的
> **[迁移指南：1.x 到 2.0.0](migration-1-x-to-2-0.zh-CN.md)**，获取已移除
> 入口点、重命名符号和破坏性变更的完整列表。

## 包与导入

| 之前 | 之后（2.0.0） |
|---|---|
| `flutter_js` | `flutter_qjs_next` |
| 旧版 `flutter_qjs` fork | `package:flutter_qjs_next/flutter_qjs_next.dart` |

```bash
flutter pub add flutter_qjs_next
```

```dart
import 'package:flutter_qjs_next/flutter_qjs_next.dart';
```

## 来自 `flutter_js` 的概念映射

| `flutter_js` | `flutter_qjs_next` 2.0.0 |
|---|---|
| `getJavascriptRuntime(...)` | `createJsRuntime(callTimeout: ..., memoryLimit: ..., webApis: ...)` |
| `JavascriptRuntime` | `JsRuntime`（具体实现：`QuickJsRuntime`） |
| `final r = js.evaluate(code); r.rawResult` | `final value = js.eval(code);`（直接返回 Dart 值；在 JS 异常时抛出 `JsError`） |
| `js.evaluateAsync(code)` + `js.handlePromise(r)` | `await js.awaitPromise(js.eval(code), timeout: ...)`（或用于脱离 UI 执行的 `JsIsolateRuntime`） |
| `js.setupBridge('ch', fn)` | `js.onMessage('ch', fn)`（返回 `bool`） |
| `js.getEngineInstanceId()` | `js.engineInstanceId` |
| `js.dispose()` | `js.dispose()` |

## 与 `flutter_js` 的行为差异

| 主题 | `flutter_qjs_next` 2.0.0 |
|---|---|
| Android 上的引擎 | **始终是 QuickJS**（没有 JavaScriptCore 后端） |
| XHR / `fetch` | 从不提供 XHR。`fetch` 通过 `webApis: JsWebApis(fetch: JsFetchOptions(...))` 选择启用 |
| 默认 QuickJS 堆 | 除非覆盖 `memoryLimit`，否则为**每个运行时 64 MiB**（`kDefaultJsMemoryLimit`） |
| 求值错误 | `eval()` 直接返回转换后的 Dart 值，并抛出不可变的 `JsError`（`implements Exception`） |
| Promise 任务 | 默认 `autoExecutePendingJobs: true` |
| Promise 等待 | 内置 `js.awaitPromise(...)`，带可取消的 4 ms 泵定时器（没有 20 ms 轮询注册表） |
| 多引擎池 | `JsRuntimePool`；对于多租户工作负载，优先使用 `resetMode: JsResetMode.soft` |
| 脱离 UI 执行 | `JsIsolateRuntime`，带 `wallDeadline`、`executionBudget`、`interrupt()`、`webApis:` 和 `bundle:` |
| 日志 | `JsLogger`（替代裸 `print` / `ConsoleLog` 通道） |

## Fetch

`flutter_js` 提供了一个基于 XHR 的 `fetch`。在这里 `fetch` 是包原生的，
但除非传入策略否则处于禁用状态；`example/lib/main.dart` 中的演示使用
`JsWebApis.standard(fetch: JsFetchOptions(allowUrl: ...))`，只允许它读取的宿主。`response.blob()` / `formData()` 还需要
`JsWebModule.blob`（已包含在 `standard` 中）。参见
[选择 Web API](../recipes/choosing-web-apis.zh-CN.md)。

## 原生库覆盖（高级）

将 `FLUTTER_QJS_NEXT_LIBRARY` 设置为某个原生库构建的路径，以便加载它
而不是应用捆绑的那个（例如在工具链中，或针对特定构建运行测试时）。比 Dart 代码更旧的原生库会在加载时因缺少符号而失败，并给出重新构建的说明。

## 检查清单

1. 替换依赖并导入 `package:flutter_qjs_next/flutter_qjs_next.dart`。
2. 移除关于仅 JSC API 或 XHR 的假设。
3. 用 `eval(...)` + `try / on JsError` 替换 `evaluate(...)` / `JsEvalResult`。
4. 用 `awaitPromise(...)` 替换 `enableHandlePromises()` / `handlePromise(...)`。
5. 对不可信脚本设置 `callTimeout` 并保持默认 `memoryLimit`（64 MiB）。
6. 将任何依赖 XHR 的脚本替换为 `onMessage` 宿主桥接或选择启用的 `fetch`。

默认堆限制不是进程内存限制。如果迁移后的应用使用
大型 Dart 缓冲区、大量运行时或不可信的桥接载荷，请加入显式的
载荷校验并保持池大小有界。
