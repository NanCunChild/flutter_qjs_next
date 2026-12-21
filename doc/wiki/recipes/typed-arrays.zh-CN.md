# 配方：TypedArray

[English](typed-arrays.md) · **简体中文**

## 目标

无需逐元素封送即可传输二进制数据。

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

## 原生缓冲区零拷贝交接（`diagnostics.dart`）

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

## 测试

```bash
cd example
flutter test test/typed_array_test.dart
```

参见 [类型与封送](../api/types-and-marshalling.zh-CN.md)。
