# Runtime API

## `createJsRuntime`

```dart
JsRuntime createJsRuntime({
  String Function(String name)? moduleHandler,
  int? stackSize,                            // default: kDefaultJsStackSize
  Duration? callTimeout,                     // per-call wall-clock interrupt; null/<=0 = off
  JsInterruptHandle? interruptHandle,
  int? memoryLimit = kDefaultJsMemoryLimit,  // 64 MiB; 0 = unlimited
  void Function(dynamic reason)? hostPromiseRejectionHandler,
  bool autoExecutePendingJobs = true,
  JsWebApis webApis = const JsWebApis(),
});
```

Creates and initializes a `QuickJsRuntime`.

## `QuickJsRuntime` constructor

```dart
QuickJsRuntime({
  String Function(String name)? moduleHandler,
  int? stackSize,                            // default: kDefaultJsStackSize
  Duration? callTimeout,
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
process-memory quota. Use `getMemoryUsage()` / `getResourceUsage()` for QuickJS
metrics and bound pool size when multiple runtimes are live.

### `callTimeout` semantics

`callTimeout` is a wall-clock `Duration` checked by QuickJS's interrupt handler
for each outermost engine call (`jsEval`, `jsCall`, `jsExecutePendingJob`, and
top-level result conversion). Positive sub-millisecond durations round up to
`1 ms`; `null` or `<= Duration.zero` disables the timeout. Each Promise job /
host re-entry gets a fresh window, so it is **per-call**, not cumulative across
async chunks. QuickJS parser/tokenizer (including string/template literals),
JSON parse/stringify, BigInt (`pow` / `toString`), interpreter, JS-bytecode call
entry, and regexp paths poll interrupts; use
`JsIsolateRuntime(executionBudget: ...)` or `wallDeadline:` for whole-run limits
across awaits.

> Passing both `callTimeout` and the deprecated `timeout` (ms) throws
> `ArgumentError`.

### `interruptHandle`

`QuickJsRuntime` also accepts an optional `JsInterruptHandle` (created with
`JsInterruptHandle.create()`, owned by the caller; the runtime only borrows it
and attaches it after internal initialization completes). The handle supports
thread-safe `cancel()`, `expireDeadline()`, relative `setDeadlineIn(...)`,
`resetBudget(...)`, read-only `reason`, and O(1) non-blocking
`getResourceUsage()`. `JsInterruptReason` is available in
`JsError.interruptReason` (alongside optional `code` and `category`) when a
runtime interrupts execution.

## Evaluate

```dart
dynamic eval(
  String code, {
  String? sourceUrl,
  JsEvalMode evalMode = JsEvalMode.global,
});

dynamic evalBytecode(Uint8List bytecode);

dynamic evalJson(String code, {String? sourceUrl});
List<dynamic> evalJsonBatch(List<String> codes);

Future<dynamic> awaitPromise(
  dynamic valueOrFuture, {
  Duration? timeout,
});
```

- **`eval`** converts and returns the JS value directly (or a Dart `Future` for a JS Promise) and **throws `JsError`** on JS exceptions. Use `evalMode: JsEvalMode.module` for ES modules or `JsEvalMode.strict` for strict mode.
- **`evalJson`** runs the script, calls the native `JSON.stringify` captured at context creation (immune to script tampering of `globalThis.JSON`), and `jsonDecode`s in Dart.
  - **Fast** for large JSON-serializable arrays/objects
  - Result must be JSON-serializable (functions, Promises, cycles dropped / `null` as with `JSON.stringify`)
  - Throws `JsError` on JS exception
- **`evalJsonBatch`** evaluates multiple expressions in one native round trip and decodes the resulting JSON list.
- **`awaitPromise`** passes non-`Future` values through immediately, or awaits a `Future` returned by `eval` while pumping QuickJS jobs every 4 ms with a cancellable timer.

> Legacy 1.6.x wrappers (`evaluate`, `evaluateAsync`, `evaluateBytecode`,
> `evaluateJson`, `evaluateJsonBatch`, `JsEvalResult`, `handlePromise`) remain
> available as `@Deprecated` shims through 1.x and will be removed in 2.0.0.

## Jobs / GC / metrics

```dart
int executePendingJob();                 // one job; ≤0 if none / error
int executePendingJobs({int maxJobs = 10000});
bool hasPendingJobs;                     // QuickJsRuntime
bool autoExecutePendingJobs;             // QuickJsRuntime, default true

void runGC();
JsMemoryUsage? getMemoryUsage();         // full 26-field QuickJS heap breakdown
JsResourceUsage? getResourceUsage();     // live per-container memory + CPU snapshot
```

- `JsMemoryUsage` exposes all 26 QuickJS `JS_ComputeMemoryUsage` fields (malloc/heap sizes, atoms, strings, objects, properties, shapes, JS/C functions, bytecode/pc2line, arrays, binary objects).
- `JsResourceUsage` provides an O(1) live per-container snapshot of QuickJS allocator bytes (`mallocBytes`, `mallocLimit`, `peakMallocBytes`, `mallocCount`), externally owned native ArrayBuffer/TypedArray bytes (`externalOwnedBytes`, `peakExternalOwnedBytes`, `totalTrackedBytes`), worker OS thread CPU time (`cpuTime`), cumulative active JS wall time (`activeWallTime`), `isExecuting`, `evalCount`, and `interruptPollCount`.

## `JsIsolateRuntime`

`JsIsolateRuntime` runs QuickJS on a background isolate and serializes commands.

```dart
final qjs = JsIsolateRuntime(
  callTimeout: const Duration(seconds: 2),            // per-call timeout
  wallDeadline: const Duration(seconds: 5),           // whole-run deadline
  executionBudget: const Duration(milliseconds: 500), // cumulative JS time
  webApis: JsWebApis.standard(
    fetch: JsFetchOptions(allowUrl: (url) => url.host == 'api.example.com'),
  ),
  hostFunctions: {'greet': (String name) => 'hi $name'},
);

final value = await qjs.eval('await greet("world")');
qjs.interrupt('cancelled by user');                   // stops sync loop or unsettled Promise
await qjs.terminate(grace: const Duration(seconds: 1)); // cancel + forced fallback
final live = qjs.getResourceUsage();                  // O(1) non-blocking memory + CPU (works mid-loop)
final usage = await qjs.getMemoryUsage();             // out-of-band 26-field QuickJS heap snapshot
qjs.pendingHostCallCount;                             // in-flight host bridge calls
qjs.lastInterruptReason;                              // JsInterruptReason
```

- **`webApis:`**: supports `JsWebApis.none()`, `JsWebApis()`, `JsWebApis.standard(...)`, custom `modules:`, and `fetch:` with host-bridged `allowUrl` (invoked on the host isolate per request and redirect hop). Custom `JsFetchOptions.handler` callbacks cannot cross isolates and are rejected synchronously in the constructor with `ArgumentError`.
- **`interrupt()`** sets the native atomic cancel flag, rejects pending host calls with a structured `CancellationError` carrying your custom reason, and sends an out-of-band cancel signal that aborts unsettled pure-JS Promises and Web API timers. **`terminate()`** adds grace waiting, `Isolate.kill(priority: Isolate.immediate)` fallback, cleanup of handlers/ports/module waits, and a terminal state.
- **`close()`** (and **`dispose()`**, which delegates to `close()`) is graceful, idempotent while in progress, waits for the current eval via the worker command queue, resets interrupt state, and lets a later `eval()` recreate the worker. `close()` after `terminate()` is a no-op.
- **`getResourceUsage()`** reads the shared native metrics block directly on the host isolate (synchronous, O(1), non-blocking even while JS is stuck in a tight synchronous loop). **`await getMemoryUsage()`** is handled out-of-band on the worker isolate so it responds even while an `eval` is suspended on an `await` (for a blocked tight loop, prefer `getResourceUsage()`).
- **`eval(..., sourceUrl: ..., evalMode: ..., moduleSources: {...})`** and **`evalBundleEntry(moduleSources: {...})`** install module sources before evaluation, avoiding a `moduleHandler` round trip. Missing modules carry `code: JsErrorCode.moduleNotFound` (`'module_not_found'`) / `category: 'ModuleError'`.
- **`wallDeadline`** starts at the first eval; a host timer expires the native deadline and abandons pending host calls and unsettled JS Promises at the deadline even while JS is idle. **`executionBudget`** counts only active JS windows between `jsBeginCall`/`jsEndCall`, excluding host waits and remote `moduleHandler` I/O.
- Host functions (registered via the `hostFunctions:` constructor parameter or `setHostFunctions(...)`) are scoped to one worker session; late resolutions after termination are ignored, and `JsError` preserves `code` / `category` / `interruptReason` across the JS bridge.
- Native heap accounting (`readNativeHeapUsage()` / `trimNativeHeap()`) and `readBridgeStatsReport()` live in `package:flutter_qjs_next/diagnostics.dart` and remain process-wide APIs.

## Lifecycle

| Method / Property | Meaning |
|-------------------|---------|
| `engineInstanceId` | Unique engine id (`qjs-<isolate>-<serial>-<us>`) |
| `close()` | Free native runtime/context; next eval may recreate (unless disposed) |
| `dispose()` | Idempotent: mark disposed, close port, free native, drop channels; **cannot reopen** |
| `softReset()` | Replace `JSContext` on the same `JSRuntime`; clear globals / channels / timers; keep native heap + `engineInstanceId` (pool `JsResetMode.soft`) |
| `hardReset()` | `close()` + clear channels + new `engineInstanceId` + `init()` again (pool `JsResetMode.hard`; replaces deprecated `reinitialize()`) |

Always call **`dispose()`** when you own a runtime and are done.

## Dispatch loop

```dart
// QuickJsRuntime
Future<void> dispatch() async {
  await for (final _ in port) {
    _executePendingJob();
  }
}
```

Listen on the engine’s `ReceivePort` and drain jobs. Closing the port (via `dispose()`) ends the loop. Never needed for normal sync eval, `setTimeout`, `fetch`, or `awaitPromise()`.

## Related

- [Promises & event loop](promises-and-event-loop.md)  
- [Bytecode](bytecode.md)  
- [Engine pool](engine-pool.md)  
