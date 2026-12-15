# Elecon integration suggestions: interruption, termination, and per-call lifecycle

Status: suggestion note from integrating `flutter_qjs_next` in a Flutter host that runs each trusted school script in a fresh background `IsolateQjs`. Verified against the 1.5.2 source tree; corrections and implementation constraints are folded in below. The interrupt handle, deterministic lifecycle, structured errors, per-evaluate module sources, and metrics described here are implemented in the current tree (see `CHANGELOG.md`).

## Usage profile

The host deliberately creates one `IsolateQjs` per capability invocation and destroys it after the call. Scripts are ESM modules loaded from a signed package; the host exposes a small async bridge through `setHostFunctions`, constrains memory/time/output, and must cancel in-flight calls when the user leaves a page, switches profile/school/identity, or revokes a package. Host functions may await network, storage, UI input, or browser interaction.

This note focuses on what would make that integration safer and more deterministic without adding keys, bytecode scrambling, or business logic to the package.

## Observed gaps

1. **Timeout is per outermost engine call, wall-clock based.**
   `RuntimeOpaque.timeout` is checked by `js_interrupt_handler` against `start_ms`, and `js_begin_call`/`js_end_call` resets `start_ms` whenever `call_depth` returns to zero. In practice every `evaluate()` or Promise job / host re-entry gets a fresh timeout. A script can execute near the timeout in each async chunk and stay under the per-call limit while consuming far more total wall or CPU time. `QuickJsRuntime2.timeout` and the README/docs describe it as wall-clock milliseconds, but neither states clearly that it is per outermost call rather than cumulative, and `IsolateQjs.timeout` is documented by mistake as "Max stack size".

2. **External cancellation cannot preempt a synchronous JS loop.**
   Cancellation is driven by the Dart host via a `Future.any` race and checks at host-call boundaries. If QuickJS is inside `while (true) {}`, the worker thread never reads a Dart `close` message and `IsolateQjs.close()` can only wait until the native interrupt fires. With a 5-second timeout this occupies a scheduler slot for roughly five seconds after the user already cancelled. QuickJS's interpreter and regexp engine (`lre_check_timeout`) poll the native interrupt handler, so an atomic cancel flag fixes those paths; however the current QuickJS JSON parser/stringifier and source parser do not call `js_poll_interrupts` at all, so even the existing `timeout` cannot interrupt a large `JSON.parse`, `JSON.stringify`, or compilation. Those paths need QuickJS patches in addition to the shared handle.

3. **`close()` has no force/cancel state distinction.**
   `close()` sends `#close` to the worker port. That message is queued behind the running `#evaluate`; if it never finishes, the close future never completes. There is no public `interrupt()`/`terminate()` operation that can set an atomic flag from the spawning isolate before requesting close, and no documented guarantee for `Isolate.kill` fallback or cleanup of pending host-function refs. The current worker also handles messages with an `async` listener without serialization: if `#evaluate` is suspended on a Promise, `#close` can be processed concurrently and destroy the runtime underneath it. `Isolate.spawn` has no `onError`/`onExit` handling, so a worker crash leaves pending callers hanging, and host-function handlers live in a static registry that is only cleaned by worker `#free` messages (a forced kill leaks them). Note that `Isolate.kill` cannot guarantee stopping a thread stuck in a non-polling native FFI call; the cooperative native cancel path is the primary mechanism.

4. **Module loading for dynamic/package graphs still round-trips through the host isolate.**
   `JsModuleBundle` / `moduleSources` solve known static graphs, which is excellent. A signed package with dynamic imports or host-supplied virtual modules still uses `moduleHandler`, which parks the worker in 1 ms sleeps while the host resolves sources. `moduleSources` is fixed at construction time and cannot be supplied per `evaluate`. A lower-latency path for host-supplied modules or an incrementally supplied source map per run would help (while preserving the bundle fast path). Because QuickJS's module loader is a synchronous C callback, a Dart `moduleSourceProvider` callback on the host isolate still requires a blocking round trip; truly polling-free dynamic resolution needs either pre-supplied sources or an asynchronous module-loader change. The raw `slot` pointer protocol also has to be cancelled/guarded on termination so a late host resolution never writes to a freed worker allocation, and module waits are not interruptible by the current JS timeout.

5. **Minimal lifecycle observability on `IsolateQjs`.**
   `IsolateQjs` does not expose per-engine memory usage, pending host-call counts, or interrupt reason. `QuickJsRuntime2.getMemoryUsage()` exists, while `readNativeHeapUsage()`, `trimNativeHeap()`, and `readBridgeStats()` are already exported as **process-wide** top-level APIs and can be called alongside `IsolateQjs`. Native heap accounting is not per runtime/isolate, so a synchronous `int get nativeHeapUsage` on `IsolateQjs` would be misleading; QuickJS heap metrics need an async RPC to the worker, and native heap/trim should remain documented as process-wide.

6. **Small API/documentation rough edges.**
   The `timeout` field in `IsolateQjs` is documented as "Max stack size". Host-function failures across the async isolate bridge become a rejected JS Promise whose reason is a generic `Error` with an empty name (only message/stack survive `JSError._encode`/`_decode`); the literal `InternalError: host call failed` is only the native NULL-reply fallback, while timeout is `InternalError: interrupted` from `JS_ThrowInterrupted`. There is limited ability for the host to reject a pending call with a structured cancellation reason, and errors caused by host cancellation vs timeout vs ordinary JS exception are not distinguishable at the Dart API level.

## Proposed API and native shape

### 1. Shared atomic interrupt handle

Allocate a small native control block per runtime (owned by the Dart `IsolateQjs`), passed by address in the spawn message and attached with an explicit setter so `jsNewRuntime`/`jsNewRuntimeEx` ABI stays unchanged:

```c
typedef struct JSInterruptHandle JSInterruptHandle;
JSInterruptHandle *jsNewInterruptHandle(void);
void jsFreeInterruptHandle(JSInterruptHandle *handle);
void jsSetInterruptHandle(JSRuntime *rt, JSInterruptHandle *handle);

/* Safe to call from the spawning isolate while JS is running on the worker. */
void jsInterruptHandleCancel(JSInterruptHandle *handle);
void jsInterruptHandleSetDeadlineIn(JSInterruptHandle *handle, int64_t delay_ms);
void jsInterruptHandleResetBudget(JSInterruptHandle *handle, int64_t budget_ms);
int32_t jsInterruptHandleReason(JSInterruptHandle *handle);
```

The deadline is a **relative delay** in the native monotonic clock domain (`GetTickCount64` on Windows / `CLOCK_MONOTONIC` elsewhere), not a Dart/epoch timestamp. The handle must stay alive until the worker runtime is freed and the isolate has exited (or its exit is confirmed after a forced kill); the host frees it only then so a concurrent `js_interrupt_handler` cannot observe freed memory. Interruption reasons are sticky until reset, and the first reason wins.

`RuntimeOpaque` holds a pointer to this block. `js_interrupt_handler` checks:

- `cancel_requested` (atomic load): interrupt immediately with a distinct cancellation reason;
- optional cumulative execution budget: accumulate only between `js_begin_call`/`js_end_call` (or track JS polling intervals) so async host waits do not consume CPU budget;
- optional absolute wall deadline.

The host calls `jsInterruptHandleCancel` through FFI from the Dart isolate; no message needs to pass through the blocked QuickJS isolate. This also lets the host distinguish user/lifecycle cancellation from timeout when the worker returns. QuickJS still throws an uncatchable `InternalError: interrupted`; the Dart layer attaches the structured reason from the handle rather than relying on the message text. `js_interrupt_handler` also has to stay armed after one trigger until the run is reset = no catch/resume bypass, and JSON/source parser paths need `js_poll_interrupts` calls (see gap 2).

Implemented Dart surface:

```dart
class IsolateQjs {
  IsolateQjs({
    int? timeout,                  // existing per-call wall-clock timeout (ms)
    Duration? wallDeadline,        // whole-run wall deadline from first evaluate
    Duration? executionBudget,     // cumulative JS execution budget across awaits
  });

  /// Immediately requests cooperative interruption from the host isolate.
  void interrupt([String reason = 'cancelled']);

  /// Interrupts any running JS, rejects pending host calls, waits for close,
  /// and force-kills the worker as a fallback within the grace period.
  Future<void> terminate({Duration grace = const Duration(seconds: 1)});

  Future<JsMemoryUsage?> memoryUsage();
  int get pendingHostCallCount;
  JsInterruptReason get lastInterruptReason;
}
```

`timeout` keeps its existing per-call semantics and is documented as such. `JSError` now carries optional `code`, `category`, and `interruptReason` (`cancelled` / `wallDeadline` / `executionBudget` / `timeout` / `memoryLimit` / `stack`), and `JsInterruptHandle` is exported for native/runtime-level integration. `readNativeHeapUsage()` / `trimNativeHeap()` remain process-wide top-level APIs rather than per-isolate getters.

### 2. Deterministic `close`/`terminate` state machine

- Define explicit states (`idle`, `running`, `interrupting`, `closed`, `failed`) and make repeated `close()` idempotent.
- `close()` remains graceful (wait for current evaluate, then destroy runtime) for compatibility.
- `terminate()` performs: set cancel flag → send close → wait up to grace → if still running, `Isolate.kill(priority: Isolate.immediate)`-equivalent plus port/ref cleanup. Ensure queued host-function refs and receive ports are released.
- Emit a deterministic error/telemetry result when termination wins, so a host can release scheduler slots without waiting for the normal timeout.

### 3. Module loading and ESM fast paths

- Keep `bundle`/`moduleSources` as the first choice for fixed graphs.
- Add an option to register/update a module source map for a single `evaluate` (implemented as `evaluate(..., moduleSources: {...})` / `evaluateBundleEntry(moduleSources: {...})`; sources are installed before evaluation and retained for later imports in the same worker lifecycle). A host-side `moduleSourceProvider` callback still cannot avoid the synchronous-loader round trip without an asynchronous module-loader change. For dynamic package chunks, a direct source-injection message avoids `1 ms` polling sleeps and reduces compile latency variance.
- Make module-load failures produce a stable error code (`module_not_found` / `module_source_unavailable`) and check cancellation while waiting for host module resolution.

### 4. Host-function cancellation and structured errors

- Allow a host function to reject with a structured error that preserves `code`, `category`, and cancellation semantics across the async bridge. Implemented by extending `JSError` serialization and JS `Error` properties (`name`/`code`/`category`/`interruptReason`), including across isolate encode/decode.
- Ensure pending async host calls are abandoned promptly on `terminate()` and their Dart receive ports/refs are cleaned; late resolutions must not touch a destroyed runtime.
- Pending host calls are raced against the per-session cancellation signal so `interrupt()` / wall deadline / `terminate()` reject them promptly with a structured cancellation error. A dedicated per-call token API is still the next step if hosts need to pass caller-specific cancellation tokens into individual invocations.

### 5. Metrics and tests

Expose on `IsolateQjs` (or document the supported path):

- current QuickJS heap usage / limit via async worker RPC (`memoryUsage()`);
- native heap usage and trim (process-wide APIs `readNativeHeapUsage()` / `trimNativeHeap()`, documented as process-wide, not per isolate);
- pending host-call count (`pendingHostCallCount`);
- last interrupt reason (`lastInterruptReason`).

Regression matrix to add in `example/test`:

| Case | Expectation |
|---|---|
| External interrupt while `while(true){}` is running | returns promptly with cancelled reason, not after full timeout |
| Cumulative execution budget across many `await`/host-call chunks | eventually interrupts even when each chunk is below per-call timeout |
| Wall deadline while JS is idle waiting on a host Future | does not consume execution budget; define whether deadline also cancels the idle wait (host timer/race required) and host cancellation wins promptly |
| `terminate()` during a blocked promise/host call | worker stops within grace or is force-killed when possible; pending futures/ports/handlers are released; late resolutions are dropped |
| Long regexp/backtracking | interrupt handler remains responsive |
| Large JSON parse/stringify and compilation | interrupt handler remains responsive (requires QuickJS `js_poll_interrupts` patches) |
| `close()` called twice / after `terminate()` | idempotent, no late `handler released` races |
| Repeated create/run/interrupt/close | native heap and isolate count stay bounded |
| Module source fallback vs bundle | same errors and deterministic cancellation behavior |

## Compatibility note for Elecon

Package-side constraints are verified in this repository: `pubspec.yaml` is 1.5.2 with `sdk: ^3.10.0` and `flutter: >=3.44.0`, so Elecon's reported Flutter 3.47.9 / Dart 3.13.7 baseline satisfies them by semver, and the 1.5.0 Web API module changes only affect callers that install `JsWebApis`. Elecon's own pin, static analysis, test run, and non-use of `JsWebApis` are host-repository facts and cannot be verified from this package. The main integration value of a follow-up release is the atomic interruption/termination API above, not the Web API changes.
