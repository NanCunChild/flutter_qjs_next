# 配方：evalJson

[English](evaluate-json.md) · **简体中文**

## 目标

从 JS 中取出大型可 JSON 序列化的结构，而无需深度遍历 FFI 对象图。

```dart
final js = createJsRuntime();

final list = js.evalJson(
  'Array.from({length: 1000}, (_, i) => ({ i: i, v: i * i }))',
);
// list is List<dynamic> of Map-like entries

final obj = js.evalJson('({ a: 1, b: [true, null, "x"] })');

// Multiple expressions in one native round trip:
final batch = js.evalJsonBatch(['1 + 1', '({ ok: true })']);

js.dispose();
```

## 规则

- 结果树中不能包含函数 / Promise（与 `JSON.stringify` 相同）。  
- 不受脚本篡改 `globalThis.JSON` 的影响（使用在上下文初始化时捕获的原生 `JSON.stringify`）。  
- 遇到 JS 异常时抛出 `JsError`（与 `eval` 相同）。  
- 适用于分析数据块、schema 数据、类 AJV 输出等。

对比速度：[性能](../guides/performance.zh-CN.md)。
