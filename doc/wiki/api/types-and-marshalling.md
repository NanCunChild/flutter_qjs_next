# Types & Marshalling

**English** · [简体中文](types-and-marshalling.zh-CN.md)

Conversion lives in `lib/src/quickjs/wrapper.dart` (`_dartToJs` / `_jsToDart`).

## Primitives & Collections

| JS | Dart (typical) |
|---|---|
| `null` / `undefined` | `null` |
| boolean / number / string | `bool` / `int` / `double` / `String` |
| `BigInt` | `BigInt` |
| `Array` | `List` |
| plain `Object` | `Map` (enumerable string keys only) |
| `Error` | `JsError` (immutable, `implements Exception`) |
| `Promise` | `Future` (thenable path) |
| `Function` | `JsInvokable` |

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
- Always call **`dispose()`** when finished; do not dispose package-owned handles. `dispose()` delegates to `JsRef.free()` (reference-counted), so if you called `dup()` to retain an additional reference, pair each retention with a matching `dispose()` / `free()`.
- `JsRef` (with `dup()`, `free()`, `JsRef.dupRecursive()`, and `JsRef.freeRecursive()`) is exported directly from `package:flutter_qjs_next/flutter_qjs_next.dart`.
- Host Dart functions can be passed into JS and become callable from JS.

## TypedArray / ArrayBuffer (Fast Paths)

### Dart → JS

`TypedData` views map to matching TypedArrays via bulk buffer copy (`jsNewTypedArrayOwned`):

`Int8List`, `Uint8List`, `Uint8ClampedList`, `Int16List`, `Uint16List`, `Int32List`, `Uint32List`, `Float32List`, `Float64List`, `Int64List`, `Uint64List`.

`ByteBuffer` → JS `ArrayBuffer`.

For native-buffer handoff without an intermediate Dart copy, use `JsTypedArrayTransfer.of(JsTypedArrayKind.uint8, count)` from `package:flutter_qjs_next/diagnostics.dart`.

### JS → Dart

TypedArrays convert to the matching Dart typed lists; `ArrayBuffer` surfaces as `Uint8List` of the buffer bytes.

Detection uses QuickJS's internal O(1) `qjs_get_typed_array_type` (immune to tampered `.constructor` getters and works for TypedArray subclasses).

## Performance Implications

| Path | Notes |
|---|---|
| `eval` (binary wire codec) | Fastest path on `QuickJsRuntime` since `2.1.0` for primitives, large arrays, nested objects, cycles, and mixed graphs with functions |
| `evalJson` / `evalJsonBatch` | Native `JS_JSONStringify` + `jsonDecode`; best for strict JSON normalization, batched expressions, or cross-isolate `JsIsolateRuntime` payloads |
| TypedArray bulk | Orders-of-magnitude faster than per-element (see README bench table) |

Recipe: [TypedArrays](../recipes/typed-arrays.md), [evalJson](../recipes/evaluate-json.md).
Guide: [Performance](../guides/performance.md).

## Errors (`JsError` & `JsErrorCode`)

`JsError` is an **immutable** class (`final` fields) that `implements Exception`, so both `on JsError` and `on Exception` catch JS exceptions from `eval`, `evalJson`, `evalJsonBatch`, `evalBytecode`, `compile`, `JsInvokable.invoke`, and `JsIsolateRuntime.eval`.

```dart
try {
  js.eval('throw new TypeError("nope")');
} on JsError catch (e) {
  print('${e.category} (${e.code}): ${e.message}');
  print(e.stack);
  print(e.interruptReason); // JsInterruptReason.none / timeout / cancelled / wallDeadline / executionBudget
}
```

- Construct structured errors from Dart host functions with `JsError.structured(message: ..., stack: ..., code: ..., category: ..., interruptReason: ...)` or derive modified copies with `e.copyWith(..., clearCode: true, clearCategory: true, clearInterruptReason: true)` when clearing nullable fields explicitly.
- Standard machine-readable error codes on `JsErrorCode`:
  - `JsErrorCode.cancelled` (`'cancelled'`)
  - `JsErrorCode.moduleNotFound` (`'module_not_found'`)
  - `JsErrorCode.isolateExited` (`'isolate_exited'`)
  - `JsErrorCode.isolateSpawnFailed` (`'isolate_spawn_failed'`)
  - `JsErrorCode.isolateInitFailed` (`'isolate_init_failed'`)
  - `JsErrorCode.isolateError` (`'isolate_error'`)
- Interruption causes are represented separately by the `JsInterruptReason` enum (`none`, `timeout`, `cancelled`, `wallDeadline`, `executionBudget`) on `e.interruptReason`.
