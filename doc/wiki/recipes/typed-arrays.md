# Recipe: TypedArrays

**English** · [简体中文](typed-arrays.zh-CN.md)

## Goal

Move binary data without per-element marshalling.

## JS → Dart

```dart
final bytes = js.eval('new Uint8Array([1, 2, 255, 0])') as Uint8List;
// [1, 2, 255, 0]
```

## Dart → JS

```dart
import 'dart:typed_data';

final data = Uint8List.fromList([9, 8, 7]);
final lenFn = js.eval('(v) => v.length') as JsInvokable;
try {
  final n = lenFn.invoke([data]);
  // n == 3
} finally {
  lenFn.dispose();
}
```

## Native-buffer zero-copy handoff (`diagnostics.dart`)

```dart
import 'package:flutter_qjs_next/diagnostics.dart';

final transfer = JsTypedArrayTransfer.of(JsTypedArrayKind.uint8, 4096);
try {
  transfer.bytes.fillRange(0, 4096, 7);
  consumeFn.invoke([transfer]); // transfers ownership to QuickJS
} finally {
  transfer.dispose(); // no-op if already transferred; frees native buffer on error
}
```

## Tests

```bash
cd example
flutter test test/typed_array_test.dart
```

See [Types & marshalling](../api/types-and-marshalling.md).
