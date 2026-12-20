# Types & marshalling

Conversion lives in `lib/src/quickjs/wrapper.dart` (`_dartToJs` / `_jsToDart`).

## Primitives & collections

| JS | Dart (typical) |
|----|----------------|
| `null` / `undefined` | `null` |
| boolean / number / string | `bool` / `int`/`double` / `String` |
| `BigInt` | `BigInt` |
| Array | `List` |
| plain Object | `Map` (enumerable string keys only) |
| Error | `JsError` (implements `Exception`) |
| Promise | `Future` (thenable path) |
| Function | `JsInvokable` |

Exact numeric typing follows QuickJS tags and conversion helpers.

## Functions: `JsInvokable`

```dart
final fn = js.eval('(a, b) => a + b') as JsInvokable;
try {
  final sum = fn.invoke([2, 3]); // → 5
} finally {
  fn.dispose(); // required when you keep a handle
}
```

- Cache invokables for hot paths (benchmarks do this).  
- Always **`dispose()`** when finished (replaces legacy `free()`); do not dispose package-owned handles.  
- Host Dart functions can be passed into JS and become callable from JS (wrapped).

## TypedArray / ArrayBuffer (fast paths)

### Dart → JS

`TypedData` views map to matching TypedArrays via bulk buffer copy (`jsNewTypedArrayOwned`):

`Int8List`, `Uint8List`, `Uint8ClampedList`, `Int16List`, `Uint16List`, `Int32List`, `Uint32List`, `Float32List`, `Float64List`, `Int64List`, `Uint64List`.

`ByteBuffer` → JS `ArrayBuffer`.

For native-buffer handoff without an intermediate Dart copy, see `JsTypedArrayTransfer.of(JsTypedArrayKind.uint8, count)` in `package:flutter_qjs_next/diagnostics.dart`.

### JS → Dart

TypedArrays convert to the matching Dart typed lists; `ArrayBuffer` surfaces as `Uint8List` of the buffer bytes.

Detection uses QuickJS's internal O(1) `qjs_get_typed_array_type` (immune to tampered `.constructor` getters and works for TypedArray subclasses).

## Performance implications

| Path | Notes |
|------|-------|
| Full `eval` + deep `jsToDart` | Correct for graphs with functions / nested objects; cost grows with size |
| `evalJson` / `evalJsonBatch` | Native `JSON.stringify` + `jsonDecode`; best for pure data |
| TypedArray bulk | Orders-of-magnitude faster than per-element (see README bench table) |

Recipe: [TypedArrays](../recipes/typed-arrays.md), [evalJson](../recipes/evaluate-json.md).  
Guide: [Performance](../guides/performance.md).

## Errors (`JsError` & `JsErrorCode`)

`JsError` implements `Exception`, so standard `try { ... } on JsError catch (e)` and `on Exception` handlers both catch JS exceptions from `eval`, `evalJson`, `evalBytecode`, `compile`, `JsInvokable.invoke`, and `JsIsolateRuntime.eval`.

```dart
try {
  js.eval('throw new TypeError("nope")');
} on JsError catch (e) {
  print('${e.category} (${e.code}): ${e.message}');
  print(e.stack);
  print(e.interruptReason); // JsInterruptReason.none / timeout / cancelled / ...
}
```

- Construct structured errors from Dart host functions with `JsError.structured(message: ..., code: ..., category: ..., interruptReason: ...)` or transform existing ones immutably with `e.copyWith(...)`.
- Standard error-code constants live on `JsErrorCode`: `JsErrorCode.timeout`, `JsErrorCode.cancelled`, `JsErrorCode.wallDeadline`, `JsErrorCode.executionBudget`, `JsErrorCode.moduleNotFound`, `JsErrorCode.jsException`, `JsErrorCode.hostError`.
