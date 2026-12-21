# Recipe: evalJson

**English** · [简体中文](evaluate-json.zh-CN.md)

## Goal

Pull a large JSON-serializable structure out of JS without deep FFI graph walks.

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
