# 类型与封送

[English](types-and-marshalling.md) · **简体中文**

转换位于 `lib/src/quickjs/wrapper.dart`（`_dartToJs` / `_jsToDart`）。

## 原语与集合

| JS | Dart（典型） |
|---|---|
| `null` / `undefined` | `null` |
| boolean / number / string | `bool` / `int` / `double` / `String` |
| `BigInt` | `BigInt` |
| `Array` | `List` |
| 普通 `Object` | `Map`（仅可枚举字符串键） |
| `Error` | `JsError`（不可变，`implements Exception`） |
| `Promise` | `Future`（thenable 路径） |
| `Function` | `JsInvokable` |

精确的数值类型遵循 QuickJS 标签和转换辅助函数。

## 函数：`JsInvokable`

```dart
final fn = js.eval('(a, b) => a + b') as JsInvokable;
try {
  final sum = fn.invoke([2, 3]); // → 5
} finally {
  fn.dispose(); // required when you keep a handle
}
```

- 为热路径缓存 invokable（基准测试就是这样做的）。
- 完成后务必调用 **`dispose()`**；不要释放包所拥有的句柄。`dispose()` 委托给 `JsRef.free()`（引用计数），因此如果你曾调用 `dup()` 以保留额外引用，请为每次保留配对调用一次匹配的 `dispose()` / `free()`。
- `JsRef`（带有 `dup()`、`free()`、`JsRef.dupRecursive()` 和 `JsRef.freeRecursive()`）直接从 `package:flutter_qjs_next/flutter_qjs_next.dart` 导出。
- 宿主 Dart 函数可以传入 JS 并成为可从 JS 调用的函数。

## TypedArray / ArrayBuffer（快速路径）

### Dart → JS

`TypedData` 视图通过批量缓冲区拷贝（`jsNewTypedArrayOwned`）映射到匹配的 TypedArray：

`Int8List`, `Uint8List`, `Uint8ClampedList`, `Int16List`, `Uint16List`, `Int32List`, `Uint32List`, `Float32List`, `Float64List`, `Int64List`, `Uint64List`.

`ByteBuffer` → JS `ArrayBuffer`.

对于无需中间 Dart 拷贝的原生缓冲区移交，请使用 `package:flutter_qjs_next/diagnostics.dart` 中的 `JsTypedArrayTransfer.of(JsTypedArrayKind.uint8, count)`。

### JS → Dart

TypedArray 会转换为匹配的 Dart 类型化列表；`ArrayBuffer` 以缓冲区的字节 `Uint8List` 形式呈现。

检测使用 QuickJS 内部的 O(1) `qjs_get_typed_array_type`（不受被篡改的 `.constructor` getter 影响，且适用于 TypedArray 子类）。

## 性能影响

| 路径 | 说明 |
|---|---|
| `eval`（二进制线缆编解码） | `2.1.0` 起 `QuickJsRuntime` 上最快路径，支持基本类型、大数组、嵌套对象、循环引用与含函数的混合图 |
| `evalJson` / `evalJsonBatch` | 原生 `JS_JSONStringify` + `jsonDecode`；适合严格 JSON 归一化、批量表达式或 `JsIsolateRuntime` 跨 isolate 传输 |
| TypedArray 批量 | 比逐元素快几个数量级（见 README 基准表） |

配方：[TypedArray](../recipes/typed-arrays.zh-CN.md)、[evalJson](../recipes/evaluate-json.zh-CN.md)。
指南：[性能](../guides/performance.zh-CN.md)。

## 错误（`JsError` 与 `JsErrorCode`）

`JsError` 是**不可变**类（`final` 字段），它 `implements Exception`，因此 `on JsError` 和 `on Exception` 都能捕获来自 `eval`、`evalJson`、`evalJsonBatch`、`evalBytecode`、`compile`、`JsInvokable.invoke` 和 `JsIsolateRuntime.eval` 的 JS 异常。

```dart
try {
  js.eval('throw new TypeError("nope")');
} on JsError catch (e) {
  print('${e.category} (${e.code}): ${e.message}');
  print(e.stack);
  print(e.interruptReason); // JsInterruptReason.none / timeout / cancelled / wallDeadline / executionBudget
}
```

- 使用 `JsError.structured(message: ..., stack: ..., code: ..., category: ..., interruptReason: ...)` 从 Dart 宿主函数构造结构化错误，或者在需要显式清除可空字段时使用 `e.copyWith(..., clearCode: true, clearCategory: true, clearInterruptReason: true)` 派生修改后的副本。
- `JsErrorCode` 上标准的机器可读错误码：
  - `JsErrorCode.cancelled` (`'cancelled'`)
  - `JsErrorCode.moduleNotFound` (`'module_not_found'`)
  - `JsErrorCode.isolateExited` (`'isolate_exited'`)
  - `JsErrorCode.isolateSpawnFailed` (`'isolate_spawn_failed'`)
  - `JsErrorCode.isolateInitFailed` (`'isolate_init_failed'`)
  - `JsErrorCode.isolateError` (`'isolate_error'`)
- 中断原因由 `JsInterruptReason` 枚举单独表示（`none`、`timeout`、`cancelled`、`wallDeadline`、`executionBudget`），位于 `e.interruptReason`。
