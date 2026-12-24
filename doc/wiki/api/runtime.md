# Runtime API

**English** · [简体中文](runtime.zh-CN.md)

## `createJsRuntime`

```dart
QuickJsRuntime createJsRuntime({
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

Creates and initializes a `QuickJsRuntime` directly (which implements `JsRuntime`).

> **Note on `JsRuntime` subclassing:** `JsRuntime` is the public engine contract implemented by `QuickJsRuntime`, not a third-party runtime-wiring base class. Web API installation and `sendMessage` channel setup live privately inside `QuickJsRuntime`. In app code, prefer composition, `onMessage`, and `JsWebApis`; for test fakes, use `implements JsRuntime`.

## `QuickJsRuntime` Constructor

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

Installs the `sendMessage` channel bridge and the configured [Web APIs](web-apis.md) during construction.

### Memory-Limit Semantics

`memoryLimit` is a **per-runtime QuickJS heap limit**, not a limit for the
whole Flutter process:

| Value | Meaning |
|---|---|
| positive integer | QuickJS heap limit in bytes |
| `0` | Unlimited QuickJS heap (not recommended for untrusted code) |
| `null` or negative | Falls back to `kDefaultJsMemoryLimit` (64 MiB) |

The limit does not include the Dart heap, Flutter allocations, process RSS, or
all native/plugin allocations. A single `TypedData` or `ByteBuffer` bridge
payload larger than the runtime limit is rejected, but this is not a complete
process-memory quota. Use `getMemoryUsage()` / `getResourceUsage()` for QuickJS
metrics and bound pool size when multiple runtimes are live.

### `callTimeout` Semantics

`callTimeout` is a wall-clock `Duration` checked by QuickJS's interrupt handler
for each outermost engine call (`jsEval`, `jsCall`, `jsExecutePendingJob` /
`jsExecutePendingJobs`, and top-level result conversion). Positive
sub-millisecond durations round up to `1 ms`; `null` or `<= Duration.zero`
disables the timeout. Each Promise job (including inside batched
`executePendingJobs()`) or host re-entry gets a fresh window, so it is
**per-call**, not cumulative across async chunks. QuickJS parser/tokenizer
(including string/template literals), JSON parse/stringify, BigInt (`pow` /
`toString`), interpreter, JS-bytecode call entry, and regexp paths poll
interrupts. Use `JsIsolateRuntime(executionBudget: ...)` or `wallDeadline:` for
whole-run limits across awaits.

### `interruptHandle`

`QuickJsRuntime` and `createJsRuntime` accept an optional `JsInterruptHandle`
(created with `JsInterruptHandle.create()`, owned by the caller; the runtime
only borrows it and attaches it after internal initialization completes). The
handle supports thread-safe `cancel()`, `expireDeadline()`, relative
`setDeadlineIn(...)`, `resetBudget(...)`, read-only `reason`, and O(1)
non-blocking `getResourceUsage()`. Just like `callTimeout`, positive
sub-millisecond durations passed to `setDeadlineIn` or `resetBudget` round up
to `1 ms`, while `null` or `<= Duration.zero` disables the limit.
`JsInterruptReason` is available in `JsError.interruptReason` (alongside
optional `code` and `category`) when a runtime interrupts execution.

## Evaluate

```dart
dynamic eval(
  String code, {
  String? sourceUrl,
  JsEvalMode evalMode = JsEvalMode.global,
});

dynamic evalBytecode(Uint8List bytecode);

dynamic evalJson(String code, {String? sourceUrl});
List<dynamic> evalJsonBatch(Iterable<String> expressions, {String? sourceUrl});

Future<dynamic> awaitPromise(
  Object? value, {
  Duration? timeout,
});
```

- **`eval`** converts and returns the JS value directly (or a Dart `Future` for a JS Promise) and **throws `JsError`** on JS exceptions. Use `evalMode: JsEvalMode.global` (default) for classic scripts or `evalMode: JsEvalMode.module` for ES modules.
- **`evalJson`** runs the script, calls QuickJS's native `JS_JSONStringify` (immune to script tampering of `globalThis.JSON`), and `jsonDecode`s in Dart.
  - On `QuickJsRuntime`, direct `eval()` (binary wire codec since `2.1.0`) is typically faster for large arrays and nested objects; prefer `evalJson` / `evalJsonBatch` when you need JSON-normalized output, batched expressions, or single-string cross-isolate transfer on `JsIsolateRuntime`
  - Result must be synchronous and JSON-serializable (functions / `undefined` decode to `null`, Promises serialize as empty objects `{}`, cyclic references throw `JsError`)
  - Throws `JsError` on JS exception
- **`evalJsonBatch`** evaluates multiple expressions in one native round trip (safely handling expressions ending with `//` single-line comments) and decodes the resulting JSON list.
- **`awaitPromise`** returns non-`Future` values immediately, or awaits a `Future` returned by `eval` while pumping QuickJS jobs every 4 ms with a cancellable timer. When `timeout` elapses, the 4 ms timer stops immediately and the returned `Future` fails with `TimeoutException`, without cancelling the underlying JS Promise (pair with `JsInterruptHandle.cancel()` or `JsIsolateRuntime.interrupt()` to abort JS work).

> Looking for `evaluate()`, `JsEvalResult`, or `handlePromise()` from 1.x? Those were removed in `2.0.0`; see [Migration Guide: 1.x to 2.0.0](../guides/migration-1-x-to-2-0.md).

## Jobs / GC / Metrics

```dart
int executePendingJob();                 // one job; ≤0 if none / error
int executePendingJobs({int maxJobs = 10000});
bool hasPendingJobs;                     // QuickJsRuntime
bool autoExecutePendingJobs;             // QuickJsRuntime, default true
JsInterruptReason takeInterruptReason(); // QuickJsRuntime

void runGC();
JsMemoryUsage? getMemoryUsage();         // full 26-field QuickJS heap breakdown
JsResourceUsage? getResourceUsage();     // live per-container memory + CPU snapshot
```

- `JsMemoryUsage` exposes all 26 QuickJS `JS_ComputeMemoryUsage` fields (malloc/heap sizes, atoms, strings, objects, properties, shapes, JS/C functions, bytecode/pc2line, arrays, binary objects).
- `JsResourceUsage` provides an O(1) live per-container snapshot of QuickJS allocator bytes (`mallocBytes`, `mallocLimit`, `peakMallocBytes`, `mallocCount`), externally owned native ArrayBuffer/TypedArray bytes (`externalOwnedBytes`, `peakExternalOwnedBytes`, `totalTrackedBytes`), worker OS thread CPU time (`cpuTime`), cumulative active JS wall time (`activeWallTime`), `isExecuting`, `evalCount`, and `interruptPollCount`.

## `JsIsolateRuntime`

`JsIsolateRuntime` runs QuickJS on a background Dart `Isolate` and serializes commands.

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
final json = await qjs.evalJson('({ count: 42 })');   // single JSON string crosses isolate boundary
final batch = await qjs.evalJsonBatch(['1 + 1', '"ok"']);
await qjs.runGC();                                    // trigger worker GC pass
qjs.interrupt('cancelled by user');                   // stops sync loop or unsettled Promise
final live = qjs.getResourceUsage();                  // O(1) non-blocking memory + CPU (works mid-loop)
final usage = await qjs.getMemoryUsage();             // out-of-band 26-field QuickJS heap snapshot
qjs.pendingHostCallCount;                             // in-flight host bridge calls
qjs.lastInterruptReason;                              // JsInterruptReason
await qjs.dispose(grace: const Duration(seconds: 1)); // terminal teardown (alias of terminate())
```

- **`evalJson` / `evalJsonBatch`**: evaluates inside the worker isolate, runs QuickJS's native `JSON.stringify`, transfers a single `String` across the isolate boundary (avoiding recursive Dart object-graph serialization), and calls `jsonDecode` once on the caller's isolate. Unlike `eval`, `evalJson` does not accept `moduleSources` / `evalMode` and does not await Promises (`Promise` serializes to `{}`).
- **`runGC()`**: runs QuickJS garbage collection inside the worker isolate (no-op if no worker has started or the runtime is closing/terminated).
- **`webApis:`**: supports `JsWebApis.none()`, `JsWebApis()`, `JsWebApis.standard(...)`, custom `modules:`, and `fetch:` with host-bridged `allowUrl` (invoked asynchronously on the host isolate per request and redirect hop). Each worker isolate compiles selected Web API bytecode once per isolate. Custom `JsFetchOptions.handler` callbacks cannot cross isolates and are rejected synchronously in the constructor with `ArgumentError`.
- **`interrupt([reason])`** sets the native atomic cancel flag, rejects pending host calls with a structured `CancellationError` carrying your custom reason, and sends an out-of-band cancel signal that aborts unsettled pure-JS Promises and Web API timers.
- **`close()`** returns `Future<void>`, is graceful and idempotent while in progress: it waits for the current `eval` via the worker command queue, resets interrupt state, tears down the worker isolate cleanly, and lets a later `eval()` spawn a fresh worker (preserving constructor-supplied `bundle`, `moduleSources`, `moduleHandler`, `webApis`, and `hostFunctions`). Calling `close()` when not running or after `terminate()` / `dispose()` is a no-op.
- **`terminate({grace})`** and **`dispose({grace})`** (identical terminal teardown) immediately cancel the shared native handle, reject pending host calls, wait up to `grace`, fall back to `Isolate.kill(priority: Isolate.immediate)`, and enter a **terminal state** that cannot be reopened by subsequent `eval()` calls.
- **`getResourceUsage()`** reads the shared native metrics block directly on the host isolate (synchronous, O(1), non-blocking even while JS is stuck in a tight synchronous loop). **`await getMemoryUsage()`** is handled out-of-band on the worker isolate so it responds even while an `eval` is suspended on an `await` (for a blocked tight loop, prefer `getResourceUsage()`).
- **`eval(..., sourceUrl: ..., evalMode: ..., moduleSources: {...})`** and **`evalBundleEntry(moduleSources: {...})`** install module sources before evaluation, avoiding a `moduleHandler` round trip. Missing modules carry `code: JsErrorCode.moduleNotFound` (`'module_not_found'`) / `category: 'ModuleError'`.
- **`wallDeadline`** starts at the first `eval`; positive sub-millisecond durations round up to `1 ms` (matching `callTimeout`), and a host timer expires the native deadline and abandons pending host calls and unsettled JS Promises at the deadline even while JS is idle. **`executionBudget`** counts only active JS windows between `jsBeginCall`/`jsEndCall`, excluding host waits and remote `moduleHandler` I/O (also rounding positive sub-millisecond durations up to `1 ms`).
- Host functions passed to the constructor `hostFunctions:` parameter are preserved across `close()` + reopen; additional calls to `setHostFunctions(...)` merge by key for the current session before the first `eval`. Late resolutions after termination are ignored, and `JsError` preserves `code` / `category` / `interruptReason` across the JS bridge.
- Process-wide C heap accounting (`readNativeHeapUsage()` / `trimNativeHeap()`) and `readBridgeStatsReport()` live in `package:flutter_qjs_next/diagnostics.dart`.
- For a side-by-side comparison of `QuickJsRuntime` and `JsIsolateRuntime`, see the [Capability Matrix](../guides/migration-1-x-to-2-0.md#jsruntime--quickjsruntime-vs-jsisolateruntime-capability-matrix).

## Lifecycle (`JsRuntime` / `QuickJsRuntime`)

| Method / Property | Meaning |
|---|---|
| `engineInstanceId` | Unique engine id (`qjs-<isolate>-<serial>-<us>`) |
| `stopDispatch()` *(QuickJsRuntime)* | Stop an active `dispatch()` loop and close its `ReceivePort` without disposing the runtime |
| `close()` *(QuickJsRuntime)* | Stop any active `dispatch()` loop and free native runtime/context; next `eval` recreates the engine (unless disposed) |
| `dispose()` | Idempotent terminal teardown: mark disposed, stop dispatch, free native heap, drop channels; **cannot reopen** |
| `softReset()` | Replace `JSContext` on the same `JSRuntime`; clear globals / channels / timers; keep native heap + `engineInstanceId` (pool `JsResetMode.soft`) |
| `hardReset()` | `close()` (stops any active `dispatch()` loop) + clear channels + rotate `engineInstanceId` + reinitialize bridges & Web APIs (pool `JsResetMode.hard`) |

Always call **`dispose()`** when you own a runtime and are done.

## Dispatch Loop

```dart
// QuickJsRuntime
final loop = qjs.dispatch();
// ...
qjs.stopDispatch(); // stops the loop cleanly while keeping qjs usable
await loop;
```

Lazily opens an internal `ReceivePort`, drains any pre-queued QuickJS pending jobs on startup, and coalesces subsequent wake-ups until `stopDispatch()`, `close()`, `hardReset()`, or `dispose()` closes the port (re-arming after a failing job throws so remaining queued jobs are never stranded). Only one `dispatch()` loop may run at a time (calling `dispatch()` concurrently throws `StateError` without disrupting the active loop). Never needed for normal sync `eval`, `setTimeout`, `fetch`, or `awaitPromise()` (and when unused, no `ReceivePort` is allocated at all).

## Related

- [Promises & event loop](promises-and-event-loop.md)
- [Bytecode](bytecode.md)
- [Engine pool](engine-pool.md)
