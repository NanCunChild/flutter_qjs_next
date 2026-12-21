# ES modules

**English** · [简体中文](modules.zh-CN.md)

Module loading is available on **`QuickJsRuntime`** via `moduleHandler`.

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

Both `createJsRuntime(moduleHandler: ...)` and `QuickJsRuntime(moduleHandler: ...)` accept a module handler.

## Precompiled bundles (preferred for a known graph)

QuickJS resolves imports **synchronously, while compiling**, so every module a
handler serves blocks the engine. `JsModuleBundle` moves that work to build
time: compile the graph once, register the bytecode in the context, and the
loader is never called.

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

Keys are the specifiers `import` resolves to (QuickJS normalizes a leading
`./` / `../` against the importing module's name). `compileSources` reports the
importing module and the missing specifiers if the graph is incomplete.

`install(runtime)` registers into the **current context**: after `softReset()`
or `hardReset()` the modules are gone, so install again. `toBytes()` /
`JsModuleBundle.fromBytes()` serialize the bundle. Details and caveats:
[Bytecode](../api/bytecode.md).

## Modules on `JsIsolateRuntime`

An async `moduleHandler` on `JsIsolateRuntime` runs on the **spawning** isolate
while the worker waits on a native condition variable until the answer arrives.
Two ways to avoid cross-isolate module round trips entirely:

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

For sources that become known only per invocation, pass them to `eval` (or
`evalBundleEntry`):

```dart
await qjs.eval(
  "import { answer } from './util.js'; globalThis.out = answer;",
  sourceUrl: 'main.js',
  evalMode: JsEvalMode.module,
  moduleSources: {'util.js': 'export const answer = 42;'},
);
```

The sources are installed in the worker before evaluation and remain available
to later imports in the same worker lifecycle. Keep `moduleHandler` for
specifiers that genuinely cannot be known up front; it is consulted only when
none of the local source maps has an entry for the name, and host module I/O
does not drain `executionBudget` (while `interrupt()` / `terminate()` unblock a
stuck module request cleanly). Missing modules surface with
`JsError.code == JsErrorCode.moduleNotFound` (`'module_not_found'`) and
`category == 'ModuleError'`.

## Behavior notes

- Missing handler → module load fails (`No ModuleHandler`).  
- Handler errors are logged; native side returns null.  
- There is **no** Node/npm resolution — you map names to source (assets, network, embed).  
- Prefer loading known module graphs you control.

## Security

Module names come from JS `import`. Do not map arbitrary names to filesystem paths without allowlists.
