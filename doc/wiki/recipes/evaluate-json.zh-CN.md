# 配方：evalJson

[English](evaluate-json.md) · **简体中文**

## 目标

以严格的原生 `JSON.stringify` 语义求值、单次往返批量执行多个表达式，或在 `JsIsolateRuntime` 上以单条 JSON 字符串跨 isolate 传输纯数据。

> 说明：自 `2.1.0` 起，`QuickJsRuntime.eval()` 使用单次 FFI 二进制线缆编解码器，在大数组和大对象上均已快于 `evalJson()`。仅在需要 JSON 归一化语义、批量表达式或跨 isolate 单字符串传输时优先选择 `evalJson()` / `evalJsonBatch()`。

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
