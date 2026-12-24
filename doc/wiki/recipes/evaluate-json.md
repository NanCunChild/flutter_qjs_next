# Recipe: evalJson

**English** · [简体中文](evaluate-json.zh-CN.md)

## Goal

Evaluate expressions with strict native `JSON.stringify` semantics, batch multiple expressions in one round trip, or transfer a single JSON string across isolates on `JsIsolateRuntime`.

> Note: Since `2.1.0`, direct `QuickJsRuntime.eval()` uses a single-FFI binary wire codec that is faster than `evalJson()` on both large arrays and large objects. Use `evalJson()` / `evalJsonBatch()` when you specifically want JSON normalization, expression batching, or cross-isolate single-string transfer.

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

## Rules

- No functions / Promises in the result tree (same as `JSON.stringify`).  
- Immune to script tampering of `globalThis.JSON` (uses the native `JSON.stringify` captured at context init).  
- Throws `JsError` on JS exception (same as `eval`).  
- Use for analytics blobs, schema data, AJV-like output, etc.

Compare speed: [Performance](../guides/performance.md).
