# 配方：Hello eval

[English](hello-evaluate.md) · **简体中文**

## 目标

运行一个表达式并读取结果。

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

在 Flutter 中，将创建和释放放在 `State` 或某个服务中（参见 [快速上手](../getting-started.zh-CN.md)）。

## 检查清单

- [ ] 已添加依赖，执行 `flutter pub get`  
- [ ] 导入 `package:flutter_qjs_next/flutter_qjs_next.dart`  
- [ ] 已调用 `dispose()`  
- [ ] 冒烟测试：在 Flutter 应用 / `example/` 下，用一个简单的 `eval` 运行 `flutter test`  
