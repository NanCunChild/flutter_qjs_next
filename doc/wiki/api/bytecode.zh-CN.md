# 字节码

[English](bytecode.md) · **简体中文**

QuickJS 可以把源码编译成字节码，以后再求值。

## 编译

```dart
Uint8List compile(
  String code,
  String fileName, {
  bool stripSource = false,
  bool asModule = false,
});
```

- 需要一个存活的引擎。  
- 失败时抛出 `JsError`（从上下文解析）。  
- 返回的字节是原生缓冲区的 Dart 副本。  
- `asModule: true` 编译 ES 模块；`fileName` 成为导入方解析时使用的名称。QuickJS 在**编译模块时**解析其导入，因此引擎的 `moduleHandler` 必须能够访问每个依赖。对于依赖图，请使用 `JsModuleBundle` 而不是直接调用此方法。

## 求值字节码

```dart
dynamic evalBytecode(Uint8List bytecode);
```

与 `eval()` 相同的直接返回和异常语义（返回封送后的值，或对 Promise 返回 `Future`；JS 异常时抛出 `JsError`；并遵循 `autoExecutePendingJobs`）。

## <a id="module-bundles"></a>模块包

`JsModuleBundle` 一次性编译整个导入图，并在加载时完全不调用模块加载器。这一点对 `JsIsolateRuntime` 最为重要：QuickJS 同步解析导入，因此避免跨 isolate 的模块获取可以省去宿主往返和运行时解析。

```dart
final bundle = JsModuleBundle.compileSources(
  entry: 'main.js',
  sources: {
    'main.js': "import {greet} from './lib/greet.js'; globalThis.out = greet();",
    'lib/greet.js': "export const greet = () => 'hi';",
  },
);

// In-process engine.
final js = createJsRuntime();
await js.awaitPromise(bundle.eval(js));

// Worker isolate: the bundle travels with the spawn message, so the worker
// resolves everything locally.
final qjs = JsIsolateRuntime(bundle: bundle);
await qjs.evalBundleEntry();
```

- 键是 `import` 解析到的说明符。QuickJS 仅针对导入模块的名称规范化开头的 `./` / `../`，因此请使用相对于同一公共根的路径（`'main.js'`、`'lib/util.js'`）。
- 当依赖图不完整时，`compileSources` 会以 `JsError` 失败，并指出导入模块和缺失的说明符；`verify()` 会重新检查加载路径。
- `toBytes()` / `JsModuleBundle.fromBytes()` 序列化整个模块包，例如将其作为资源发布，或缓存在构建它的应用版本旁边。
- `install(runtime)` 在**当前上下文**中注册模块。在 `softReset()` / `hardReset()` 之后它们会消失；请重新安装。
- 当源码已知但未预编译时，`JsIsolateRuntime(moduleSources: {...})` 是更便宜的折中方案：worker 自己解析它们（无往返），但每次加载仍然要解析。

### 注册单个模块

`JsModuleBundle.install` 建立在 `registerModuleBytecode` 之上，当你直接管理模块字节码时可以自己调用它——例如一个被许多入口脚本导入的库模块：

```dart
// Compile in a scratch engine: compiling also registers the module there.
final scratch = QuickJsRuntime(webApis: const JsWebApis.none());
final lib = scratch.compile('export const answer = 42;', 'lib.js', asModule: true);
scratch.dispose();

final js = QuickJsRuntime();
js.registerModuleBytecode(lib); // registered, not run
final pending = js.eval(
  "import {answer} from 'lib.js'; globalThis.out = answer;",
  sourceUrl: 'main.js',
  evalMode: JsEvalMode.module,
);
await js.awaitPromise(pending); // module evaluation is a promise
js.eval('out');                 // 42
```

- 在导入它们的模块之前注册依赖。`resolve: true` 会立即链接模块的导入，因此缺少依赖会在这里失败，而不是在第一次 `import` 时失败。
- 注册属于当前上下文：在 `softReset()` / `hardReset()` 之后需要重新注册。

## 何时使用

- 启动时加载/编译一次；多次求值  
- 发布预编译的二进制 blob，而不是大型源码字符串（仍然不是安全边界）  
- 为热脚本提供略快的加载路径（请用你的脚本测量）

## 注意事项

- 字节码与本包中嵌入的 **QuickJS 版本**（2026-06-04）绑定。更换引擎后需重新构建。  
- 不是沙箱：字节码能做源码能做的一切。  
- 对于不可信载荷，与源码一样优先使用 `callTimeout` / `memoryLimit`。

## 示例

```dart
final js = createJsRuntime();
final bc = js.compile('function add(a,b){return a+b;} add(2,3);', 'add.js');
final value = js.evalBytecode(bc);
print(value); // 5
js.dispose();
```
