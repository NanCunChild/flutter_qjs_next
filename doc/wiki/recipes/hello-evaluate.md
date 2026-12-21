# Recipe: Hello eval

**English** · [简体中文](hello-evaluate.zh-CN.md)

## Goal

Run one expression and read the result.

```dart
import 'package:flutter_qjs_next/flutter_qjs_next.dart';

void main() {
  final js = createJsRuntime(callTimeout: const Duration(seconds: 3));
  try {
    final value = js.eval('Math.trunc(Math.random() * 100)');
    print('value=$value');
  } on JsError catch (e) {
    print('error=${e.message}');
  } finally {
    js.dispose();
  }
}
```

In Flutter, put create/dispose on a `State` or service (see [Getting Started](../getting-started.md)).

## Checklist

- [ ] Dependency added, `flutter pub get`  
- [ ] Import `package:flutter_qjs_next/flutter_qjs_next.dart`  
- [ ] `dispose()` called  
- [ ] Smoke test: `flutter test` with a tiny `eval` (under a Flutter app / `example/`)  
