# ES 模块

[English](modules.md) · **简体中文**

通过 `moduleHandler`，**`QuickJsRuntime`** 上可以进行模块加载。

```dart
final js = QuickJsRuntime(
  moduleHandler: (name) {
    // Return full JS source for the requested module name.
    // This string is converted to native UTF-8; ownership is taken by the
    // native module loader (freed there).
    if (name == 'util') {
      return 'export const answer = 42;';
    }
    throw StateError('Unknown module: $name');
  },
  callTimeout: const Duration(seconds: 3),
);
```

`createJsRuntime(moduleHandler: ...)` 和 `QuickJsRuntime(moduleHandler: ...)` 都接受模块处理器。

## 预编译模块包（已知依赖图时首选）

QuickJS 会在**编译时同步解析** import，因此处理器提供的每个模块都会阻塞引擎。`JsModuleBundle` 将这项工作移到构建期：只编译一次依赖图，将字节码注册到上下文中，加载器永远不会被调用。

```dart
final bundle = JsModuleBundle.compileSources(
  entry: 'main.js',
  sources: {
    'main.js': "import {answer} from './util.js'; globalThis.out = answer;",
    'util.js': 'export const answer = 42;',
  },
);

final js = createJsRuntime();
await js.awaitPromise(bundle.eval(js));      // registers + runs the entry
```

键是 `import` 解析到的说明符（QuickJS 会依据导入模块的名称规范化前导
`./` / `../`）。如果依赖图不完整，`compileSources` 会报告导入方模块和缺失的说明符。

`install(runtime)` 注册到**当前上下文**：在 `softReset()`
或 `hardReset()` 之后模块会消失，因此需要重新安装。`toBytes()` /
`JsModuleBundle.fromBytes()` 用于序列化模块包。详情与注意事项：
[字节码](../api/bytecode.zh-CN.md)。

## `JsIsolateRuntime` 上的模块

`JsIsolateRuntime` 上的异步 `moduleHandler` 运行在**生成它的** isolate 上，
同时 worker 在原生条件变量上等待答案到达。
有两种方式完全避免跨 isolate 的模块往返：

```dart
// Precompiled: nothing is parsed or resolved at runtime.
final qjs = JsIsolateRuntime(bundle: bundle);
await qjs.evalBundleEntry();

// Sources only: the worker resolves them itself, still no round trip.
final qjs = JsIsolateRuntime(moduleSources: {'util.js': 'export const answer = 42;'});
await qjs.eval(
  "import {answer} from './util.js'; globalThis.out = answer;",
  sourceUrl: 'main.js',
  evalMode: JsEvalMode.module,
);
```

对于仅在每次调用时才知道的源码，请将其传给 `eval`（或
`evalBundleEntry`）：

```dart
await qjs.eval(
  "import { answer } from './util.js'; globalThis.out = answer;",
  sourceUrl: 'main.js',
  evalMode: JsEvalMode.module,
  moduleSources: {'util.js': 'export const answer = 42;'},
);
```

这些源码会在求值前安装到 worker 中，并在此后的同一 worker 生命周期内对后续 import 保持可用。对于确实无法预先得知的说明符，请保留 `moduleHandler`；仅当所有本地源码映射都没有该名称的条目时才会咨询它，并且宿主模块 I/O 不会消耗 `executionBudget`（而 `interrupt()` / `terminate()` 能干净地解除卡住的模块请求）。缺失的模块会表现为
`JsError.code == JsErrorCode.moduleNotFound`（`'module_not_found'`）且
`category == 'ModuleError'`。

## 行为说明

- 缺少处理器 → 模块加载失败（`No ModuleHandler`）。  
- 处理器错误会被记录；原生侧返回 null。  
- **没有** Node/npm 解析——由你将名称映射到源码（assets、网络、内嵌）。  
- 优先加载你能够控制的已知模块依赖图。

## 安全

模块名来自 JS 的 `import`。没有允许列表时，不要将任意名称映射到文件系统路径。
