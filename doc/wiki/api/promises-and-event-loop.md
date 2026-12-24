# Promises & event loop

**English** · [简体中文](promises-and-event-loop.zh-CN.md)

## Job queue

QuickJS schedules Promise reactions and similar work as **jobs**.

### Auto drain (default)

`QuickJsRuntime.autoExecutePendingJobs` defaults to **`true`**.

After `eval`, `evalJson`, `evalBytecode`, and `evalRaw`, the runtime calls `executePendingJobs()` (note: `JsInvokable.invoke()` does not auto-drain jobs; call `executePendingJobs()` or `awaitPromise()` when invoking async JS functions directly).

Implications:

- Sync scripts that only schedule microtasks often settle without an extra manual drain.  
- Ordering can differ from engines that only run jobs when you pump explicitly.  
- Small cost when jobs are pending.

Disable for explicit control:

```dart
final js = createJsRuntime(autoExecutePendingJobs: false);
// or toggle on an existing QuickJsRuntime:
js.autoExecutePendingJobs = false;
```

### Manual drain

```dart
js.executePendingJob();           // one
js.executePendingJobs();          // batched native drain up to maxJobs (default 10000)
js.hasPendingJobs;
```

## `awaitPromise`

Built directly onto `JsRuntime` (no extension or `enableHandlePromises()` call required):

```dart
final pending = js.eval('Promise.resolve(1)');
final value = await js.awaitPromise(
  pending,
  timeout: const Duration(seconds: 5),
);
```

- If `value` is already a non-`Future` value, `awaitPromise` returns it directly.  
- If it is a Dart `Future` (a marshalled JS Promise), `awaitPromise` awaits it while periodically calling `executePendingJobs()` every 4 ms, cancelling the timer cleanly as soon as the `Future` settles or times out.  
- Rejections propagate as `JsError` (or the rejected Dart value); timeouts throw `TimeoutException`.
- Note: a `timeout` on `awaitPromise` cancels the 4 ms pump timer immediately and rejects the Dart `Future`, but does **not** abort the underlying JS Promise or scheduled timers. Pair with `JsInterruptHandle.cancel()` or `JsIsolateRuntime.interrupt()` to cancel ongoing JS execution.

> Upgrading from 1.x? The `HandlePromises` extension (`enableHandlePromises`, `handlePromise`) was removed in `2.0.0` in favor of `JsRuntime.awaitPromise`; see [Migration Guide: 1.x to 2.0.0](../guides/migration-1-x-to-2-0.md).

## Timers

`setTimeout` / `setInterval` / `clearTimeout` / `clearInterval` are backed by
Dart `Timer`s (see [Web APIs](web-apis.md)):

1. JS stores the callback and calls a host function.
2. Dart starts a `Timer` (`Timer.periodic` for intervals).
3. On fire, Dart invokes a cached JS dispatcher, then runs the **microtask
   checkpoint** — promises resolved inside the callback continue without a
   manual pump (unless `autoExecutePendingJobs` is `false`).

`clearTimeout` / `clearInterval` cancel the Dart `Timer` itself. Callback
exceptions go to `reportError` (logged at error level), not silence.

Host wall-clock timers still require the Dart event loop to run (normal in Flutter).

## `dispatch()` and `stopDispatch()`

```dart
// QuickJsRuntime — long-lived pump
final loop = js.dispatch();
// ... later, stop the loop without disposing the runtime:
js.stopDispatch();
await loop;
```

Lazily opens an internal `ReceivePort`, drains any jobs queued before startup, and consumes coalesced wake-ups until `stopDispatch()`, `close()`, `hardReset()`, or `dispose()` closes the port (re-arming if a failing job throws so remaining queued jobs still run). Only one `dispatch()` loop may run at a time (concurrent calls throw `StateError` without affecting the active loop). Use only when native/async paths notify the port and you need continuous job execution. Do not start `dispatch()` if you only use sync `eval`, `setTimeout`, `fetch`, or `awaitPromise` — when unused, no `ReceivePort` is allocated at all.

## Typical async eval pattern

```dart
final pending = js.eval('fetchLike().then(x => x)');
final result = await js.awaitPromise(
  pending,
  timeout: const Duration(seconds: 5),
);
```

See [Async bridge recipe](../recipes/async-bridge.md) and `example/lib/main.dart`.

## Unhandled rejections

Optional `hostPromiseRejectionHandler` on `QuickJsRuntime`. Default: log a warning via `JsLogger`.
