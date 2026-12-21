# Dart ↔ JS 桥接

[English](bridge.md) · **简体中文**

## 注册 Dart 处理器

```dart
final registered = js.onMessage('log', (args) {
  print(args); // often List or Map after JSON decode
});
```

- 当通道注册成功时 `onMessage` 返回 `true`；如果该通道名称在此运行时实例上**已经**注册，则返回 `false`。
- 使用 **`js.hasChannel('log')`**、**`js.registeredChannels`**（不可修改的 `Set<String>`）和 **`js.removeChannel('log')`**（若已移除则返回 `true`，允许在不重置 JS 状态的情况下干净地重新注册）检查或注销通道。
- `dispose()`、`softReset()` 和 `hardReset()` 会清除此运行时的通道注册。

## 从 JavaScript 调用

```js
sendMessage('log', JSON.stringify([1, 2, 3]));
// or a non-JSON string; Dart keeps the raw string if JSON decode fails
```

`sendMessage` 在运行时初始化或重置时自动安装到 `globalThis` 上。

## 处理器签名与返回值

```dart
dynamic Function(dynamic args) // may be sync or async (Future)
```

如果 Dart 处理器**返回一个值**，它会被封送回落 JS `sendMessage` 调用点（包括 `Future` → Promise）。返回被拒绝的 `Future` 或抛出异常会以该错误拒绝 JS Promise。

见配方：[异步桥接 + Promise](../recipes/async-bridge.zh-CN.md)。

## `JsIsolateRuntime` 上的宿主函数

对于后台 isolate 运行时，请在构造函数中或首次 `eval` 之前通过 `setHostFunctions` 注册宿主函数：

```dart
final qjs = JsIsolateRuntime(
  hostFunctions: {
    'fetchSecret': (String key) async => await lookup(key),
  },
);
```

宿主函数在 worker 上下文内作为全局量暴露，作用域限定于 worker 会话，并在 `interrupt()` / `terminate()` / `dispose()` 时自动取消。

## 安全说明

- 来自用户脚本的通道名称和载荷是**不可信**的。
- 不要在开放的通道名称上暴露有特权的宿主 API。
- 在对 `args` 采取行动之前显式验证它们。
- 永远不要把不可信字符串拼接到 JS 求值中（旧版 Dart 到 JS 的 `sendMessage(channelName:, args:)` 字符串求值辅助函数已在 `2.0.0` 中移除）。

更多：[安全](../guides/security.zh-CN.md)。
