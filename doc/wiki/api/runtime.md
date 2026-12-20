# Runtime API

## `getJavascriptRuntime`

```dart
JavascriptRuntime getJavascriptRuntime({
  bool forceJavascriptCoreOnAndroid = false, // ignored
  bool xhr = true,                           // ignored
  Map<String, dynamic>? extraArgs = const {},
  int? stackSize,                            // default: kDefaultJsStackSize
  int? timeout,
  int? memoryLimit = kDefaultJsMemoryLimit,  // 64 MiB; 0 = unlimited
  JsWebApis webApis = const JsWebApis(),
});
```

`extraArgs` may override: `stackSize`, `timeout`, `memoryLimit` (same keys as named parameters).

Creates a `QuickJsRuntime2`, then `enableHandlePromises()`.

## `QuickJsRuntime2` constructor

```dart
QuickJsRuntime2({
  String Function(String name)? moduleHandler,
  int? stackSize,                            // default: kDefaultJsStackSize
  int? timeout,
  JsInterruptHandle? interruptHandle,
  int? memoryLimit = kDefaultJsMemoryLimit,
  void Function(dynamic reason)? hostPromiseRejectionHandler,
  bool autoExecutePendingJobs = true,
  JsWebApis webApis = const JsWebApis(),
});
```

Calls `init()` (channels and the [Web APIs](web-apis.md)).

### Memory-limit semantics

`memoryLimit` is a **per-runtime QuickJS heap limit**, not a limit for the
whole Flutter process. The contract is:

| Value | Meaning |
|-------|---------|
| positive integer | QuickJS heap limit in bytes |
| `0` | Unlimited QuickJS heap (not recommended for untrusted code) |
| `null` or negative | Falls back to `kDefaultJsMemoryLimit` (64 MiB) |

The limit does not include the Dart heap, Flutter allocations, process RSS, or
all native/plugin allocations. A single `TypedData` or `ByteBuffer` bridge
payload larger than the runtime limit is rejected, but this is not a complete
process-memory quota. Use `getMemoryUsage()` for QuickJS metrics and bound pool
size when multiple runtimes are live.

### `timeout` semantics

`timeout` is wall-clock milliseconds checked by QuickJS's interrupt handler for
each outermost engine call (`jsEval`, `jsCall`, `jsExecutePendingJob`, and
top-level result conversion). Each Promise job / host re-entry gets a fresh
window, so it is **per-call**, not cumulative across async chunks. QuickJS
parser/tokenizer (including string/template literals), JSON parse/stringify,
BigInt (`pow` / `toString`), interpreter, JS-bytecode call entry, and regexp
paths poll interrupts; use `IsolateQjs(executionBudget: ...)` or
`wallDeadline:` for whole-run limits across awaits.

### `timeout` / `interruptHandle`

`QuickJsRuntime2` also accepts an optional `JsInterruptHandle` (created with
`JsInterruptHandle.create()`, owned by the caller; the runtime only borrows it
and attaches it after internal initialization completes). The handle supports
thread-safe `cancel()`, `expireDeadline()`, relative `setDeadlineIn(...)`,
`resetBudget(...)`, read-only `reason`, and O(1) non-blocking
`readResourceUsage()`. `JsInterruptReason` is available in
`JSError.interruptReason` (alongside optional `code` and `category`) when a
runtime interrupts execution.

## Evaluate

```dart
JsEvalResult evaluate(String code, {String? sourceUrl});
// QuickJsRuntime2 also: name, evalFlags

Future<JsEvalResult> evaluateAsync(String code, {String? sourceUrl});
// Currently: Future.value(evaluate(...))

dynamic evaluateJson(String code, {String? sourceUrl});
```

### `evaluateJson`

Runs the script, then calls the native `JSON.stringify` captured at context
creation (immune to script tampering of `globalThis.JSON`) and `jsonDecode` in
Dart.

- **Fast** for large arrays/objects  
- Result must be JSON-serializable (functions, Promises, cycles dropped / `null` as with `JSON.stringify`)  
- Throws on JS exception (unlike `evaluate`, which returns `isError: true`)

## Jobs / GC / metrics

```dart
int executePendingJob();                 // one job; ≤0 if none / error
int executePendingJobs({int maxJobs = 10000});
bool hasPendingJobs;                     // QuickJsRuntime2
bool autoExecutePendingJobs;             // QuickJsRuntime2, default true

void runGC();
JsMemoryUsage? getMemoryUsage();         // full 26-field QuickJS heap breakdown
JsResourceUsage? getResourceUsage();     // live per-container memory + CPU snapshot
```

- `JsMemoryUsage` exposes all 26 QuickJS `JS_ComputeMemoryUsage` fields (malloc/heap sizes, atoms, strings, objects, properties, shapes, JS/C functions, bytecode/pc2line, arrays, binary objects).
- `JsResourceUsage` provides an O(1) live per-container snapshot of QuickJS allocator bytes (`mallocBytes`, `mallocLimit`, `peakMallocBytes`, `mallocCount`), externally owned native ArrayBuffer/TypedArray bytes (`externalOwnedBytes`, `peakExternalOwnedBytes`, `totalTrackedBytes`), worker OS thread CPU time (`cpuTime`), cumulative active JS wall time (`activeWallTime`), `isExecuting`, `evalCount`, and `interruptPollCount`. See `lib/quickjs/ffi.dart`.

## `IsolateQjs`

`IsolateQjs` runs QuickJS on a background isolate and serializes commands.
Besides the existing `timeout` / `memoryLimit` / `bundle` / `moduleSources`:

```dart
final qjs = IsolateQjs(
  timeout: 2000,                          // legacy per-call timeout (ms)
  wallDeadline: const Duration(seconds: 5), // whole-run deadline
  executionBudget: const Duration(milliseconds: 500), // cumulative JS time
);
qjs.interrupt();                          // stops a sync loop or unsettled Promise promptly
await qjs.terminate(grace: const Duration(seconds: 1)); // cancel + forced fallback
final live = qjs.readResourceUsage();     // O(1) non-blocking memory + CPU (works mid-loop)
final usage = await qjs.memoryUsage();    // out-of-band 26-field QuickJS heap snapshot
qjs.pendingHostCallCount;                 // in-flight host bridge calls
qjs.lastInterruptReason;                  // JsInterruptReason
```

- `interrupt()` sets the native atomic cancel flag, rejects pending host calls
  with a structured `CancellationError` carrying your custom reason, and sends
  an out-of-band cancel signal that aborts unsettled pure-JS Promises and Web
  API timers. `terminate()` adds grace waiting,
  `Isolate.kill(priority: Isolate.immediate)` fallback, cleanup of
  handlers/ports/module waits, and a terminal state.
- `close()` is graceful, idempotent while in progress, waits for the current
  evaluate via the worker command queue, resets interrupt state, and lets a
  later `evaluate()` recreate the worker. `close()` after `terminate()` is a
  no-op.
- `readResourceUsage()` reads the shared native metrics block directly on the
  host isolate (synchronous, O(1), non-blocking even while JS is stuck in a
  tight synchronous loop). `await memoryUsage()` is handled out-of-band on the
  worker isolate so it responds even while an `evaluate` is suspended on an
  `await` (for a blocked tight loop, prefer `readResourceUsage()`).
- `evaluate(..., moduleSources: {...})` and
  `evaluateBundleEntry(moduleSources: {...})` install module sources before
  evaluation, avoiding a `moduleHandler` round trip. Missing modules carry
  `code: 'module_not_found'` / `category: 'ModuleError'`.
- `wallDeadline` starts at the first evaluate; a host timer expires the native
  deadline and abandons pending host calls and unsettled JS Promises at the
  deadline even while JS is idle. `executionBudget` counts only active JS
  windows between `jsBeginCall`/`jsEndCall`, excluding host waits and remote
  `moduleHandler` I/O.
- Host functions are scoped to one worker session; late resolutions after
  termination are ignored, and `JSError` preserves `code` / `category` /
  `interruptReason` across the JS bridge.
- Native heap accounting (`readNativeHeapUsage()` / `trimNativeHeap()`) and
  `readBridgeStats()` remain process-wide APIs.

## Lifecycle

| Method | Meaning |
|--------|---------|
| `close()` | Free native runtime/context; next evaluate may recreate (unless disposed) |
| `dispose()` | Idempotent: mark disposed, close port, free native, drop channels; **cannot reopen** |
| `softReset()` | Clear globals / channels / timers; keep native heap + engine id (pool `soft`) |
| `reinitialize()` | `close` + clear contexts + new engine id + `init()` again (pool `hard`) |

Always call **`dispose()`** when you own a runtime and are done.

```dart
String getEngineInstanceId();
void setInspectable(bool inspectable); // no-op today
```

## Call / convert / stringify

```dart
JsEvalResult callFunction(Pointer fn, Pointer obj);
T? convertValue<T>(JsEvalResult jsValue);
String jsonStringify(JsEvalResult jsValue); // jsonEncode(rawResult)
```

`callFunction` is low-level FFI; most apps use `evaluate` or `JSInvokable.invoke`.

## Dispatch loop

```dart
// QuickJsRuntime2
Future<void> dispatch() async {
  await for (final _ in port) {
    _executePendingJob();
  }
}
```

Listen on the engine’s `ReceivePort` and drain jobs. Closing the port (via `dispose`) ends the loop.

## Related

- [Promises & event loop](promises-and-event-loop.md)  
- [Bytecode](bytecode.md)  
- [Engine pool](engine-pool.md)  
