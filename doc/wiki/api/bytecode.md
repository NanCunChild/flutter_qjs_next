# Bytecode

**English** · [简体中文](bytecode.zh-CN.md)

QuickJS can compile source to bytecode and evaluate it later.

## Compile

```dart
Uint8List compile(
  String code,
  String fileName, {
  bool stripSource = false,
  bool asModule = false,
});
```

- Requires a live engine.  
- On failure, throws `JsError` (parsed from the context).  
- Returned bytes are a Dart copy of the native buffer.  
- `asModule: true` compiles an ES module; `fileName` becomes the name its
  importers resolve to. QuickJS resolves a module's imports **while compiling
  it**, so the engine's `moduleHandler` must be able to reach every dependency.
  Use `JsModuleBundle` instead of calling this directly for a graph.

## Evaluate bytecode

```dart
dynamic evalBytecode(Uint8List bytecode);
```

Same direct-return and exception semantics as `eval()` (returns the marshalled value or `Future` for Promises, throws `JsError` on JS exceptions, and respects `autoExecutePendingJobs`).

## Module bundles

`JsModuleBundle` compiles a whole import graph once and loads it without ever
calling the module loader. That matters most for `JsIsolateRuntime`: QuickJS
resolves imports synchronously, so avoiding cross-isolate module fetches removes
both host round trips and runtime parsing.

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

- Keys are the specifiers `import` resolves to. QuickJS normalizes only a
  leading `./` / `../` against the importing module's name, so use paths
  relative to one common root (`'main.js'`, `'lib/util.js'`).
- `compileSources` fails with `JsError` naming the importing module and the
  missing specifiers when the graph is incomplete; `verify()` re-checks the load
  path.
- `toBytes()` / `JsModuleBundle.fromBytes()` serialize the whole bundle, e.g.
  to ship it as an asset or cache it next to the app version that built it.
- `install(runtime)` registers the modules in the **current context**. After
  `softReset()` / `hardReset()` they are gone; install again.
- `JsIsolateRuntime(moduleSources: {...})` is the cheaper middle ground when the
  sources are known but not precompiled: the worker resolves them itself (no
  round trip) but still parses on every load.

### Registering single modules

`JsModuleBundle.install` is built on `registerModuleBytecode`, which you can
call yourself when you manage module bytecode directly — for example one
library module that many entry scripts import:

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

- Register dependencies before the modules that import them. `resolve: true`
  links the module's imports immediately, so a missing dependency fails here
  instead of at the first `import`.
- A registration belongs to the current context: after `softReset()` /
  `hardReset()` register again.

## When to use

- Load/compile once at startup; evaluate many times  
- Ship precompiled blobs instead of large source strings (still not a security boundary)  
- Slightly faster load path for hot scripts (measure with your scripts)

## Caveats

- Bytecode is tied to the **QuickJS version** embedded in this package (2026-06-04). Rebuild if you change engines.  
- Not a sandbox: bytecode can do anything source could do.  
- Prefer `callTimeout` / `memoryLimit` for untrusted payloads the same as source.

## Example

```dart
final js = createJsRuntime();
final bc = js.compile('function add(a,b){return a+b;} add(2,3);', 'add.js');
final value = js.evalBytecode(bc);
print(value); // 5
js.dispose();
```
