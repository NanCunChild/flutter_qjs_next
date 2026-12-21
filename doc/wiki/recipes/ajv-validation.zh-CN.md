# 配方：AJV 校验

[English](ajv-validation.md) · **简体中文**

## 目标

将大型 JS 库（AJV）加载到运行时中，并校验表单类数据。

参考实现：`example/lib/ajv_example.dart` + `example/assets/js/ajv.js`。

## 步骤（摘要）

1. 创建或复用 `JsRuntime`。  
2. 确保模块包所需的全局对象存在（按需提供 `window` / `global` / `globalThis`）。  
3. 调用 `rootBundle.loadString('assets/js/ajv.js')`，然后对源码进行一次 `eval`。  
4. 构造 `Ajv`、调用 `addSchema`、调用 `validate`。  
5. 在适用时，对大型校验结果树优先使用 **`evalJson`**。  
6. 整个会话保持使用同一个运行时，以便 AJV 只加载一次。

```dart
// Sketch — see example for full UI wiring
js.eval('var window = global = globalThis;');
js.eval(ajvSource);
js.eval('''
  var ajv = new global.Ajv({ allErrors: true, coerceTypes: true });
  // addSchema(...); validate(...)
''');
```

## 运行演示

```bash
cd example
flutter pub get
flutter run
# open "See Ajv Example"
```

## 提示

- 一次性加载：以 `typeof ajv === 'undefined'` 作为判断条件。  
- 内存：大型校验器和 schema 适合使用默认堆限制并只使用单个引擎。  
