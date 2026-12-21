# 日志

[English](logging.md) · **简体中文**

## `JsLogger`

```dart
enum JsLogLevel { debug, info, warning, error }

JsLogger.enabled = true;
JsLogger.level = JsLogLevel.debug;

JsLogger.handler = (level, message, error) {
  // custom sink
};

JsLogger.info('hello');
JsLogger.error('failed', exception);
```

默认接收器：`dart:developer` 的 `log`，名称为 `flutter_qjs_next`。

低于 `level` 的消息会被丢弃。设置 `enabled = false` 可静音所有日志。

> 从 1.x 升级？`FlutterQjsLogger`、`FlutterQjsLogLevel` 和 `FlutterQjsLogHandler` 在 `2.0.0` 中已重命名为 `JsLogger`、`JsLogLevel` 和 `JsLogHandler`（见[迁移指南：1.x 到 2.0.0](../guides/migration-1-x-to-2-0.zh-CN.md)）。

## JS `console`

在初始化时安装（见 [Web API](web-apis.zh-CN.md)）：

```js
console.log('%s scored %d', name, score);   // util.format-style substitution
console.info(obj);                          // util.inspect-style formatting
console.warn(...); console.error(...); console.debug(...); console.trace(...);
console.group(...); console.groupEnd();
console.count(label); console.time(label); console.timeEnd(label);
console.assert(condition, ...); console.dir(value); console.table(value);
```

值在 JS 中格式化（BigInt、`Map` / `Set`、TypedArray、循环引用、getter 和 `Error` 栈）并直接交给 `JsLogger`：

| 方法 | 级别 |
|--------|-------|
| `error`、`assert` 失败 | `error` |
| `warn` | `warning` |
| `debug`、`trace` | `debug` |
| 其他所有 | `info` |

旧的 `ConsoleLog` 通道已移除；无需注册任何东西。

## 包何时记录日志

示例：未处理的 Promise 拒绝（如果没有自定义处理器）、待处理任务失败、模块处理器错误、释放失败、缺少通道警告。
