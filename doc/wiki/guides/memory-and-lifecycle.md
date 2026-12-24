# Memory & lifecycle

**English** · [简体中文](memory-and-lifecycle.zh-CN.md)

## Memory limits

Default: **`kDefaultJsMemoryLimit` = 64 MiB** per QuickJS engine.

```dart
createJsRuntime(memoryLimit: 32 * 1024 * 1024);
createJsRuntime(memoryLimit: 0); // unlimited — avoid for multi-engine / untrusted
```

`memoryLimit` applies to the QuickJS heap of one runtime. `0` means unlimited;
`null` and negative values use the 64 MiB default. It is not a process-level
memory cap. Dart objects, Flutter memory, all native/plugin allocations and
process RSS are outside this limit. Oversized single `TypedData` and
`ByteBuffer` bridge payloads are rejected, but cumulative bridge allocations
and Dart-side result allocations are not fully accounted for.

`getMemoryUsage()` returns a full 26-field QuickJS heap breakdown (`JsMemoryUsage`) when the engine is live; `null` if disposed / not ready.

For real-time per-container memory **and CPU** monitoring, use **`getResourceUsage()`** (unified on `QuickJsRuntime`, `JsRuntime`, `JsIsolateRuntime`, and `JsInterruptHandle`):

```dart
// On a JsIsolateRuntime worker (synchronous, O(1), non-blocking even during a tight JS loop):
final usage = qjs.getResourceUsage();
if (usage != null) {
  print('QJS heap: ${usage.mallocBytes} / ${usage.mallocLimit} B '
      '(peak ${usage.peakMallocBytes} B), '
      'owned buffers: ${usage.externalOwnedBytes} B, '
      'CPU: ${usage.cpuTime.inMilliseconds} ms, '
      'active wall: ${usage.activeWallTime.inMilliseconds} ms, '
      'executing: ${usage.isExecuting}');
}

// Same-isolate QuickJsRuntime:
final rtUsage = js.getResourceUsage();
```

| API | Scope | Blocks on JS loop / `await`? | What it reports |
|-----|-------|------------------------------|-----------------|
| `JsIsolateRuntime.getResourceUsage()` / `JsInterruptHandle.getResourceUsage()` / `QuickJsRuntime.getResourceUsage()` | Single container | **No** (O(1) native atomic read; live mid-loop) | QuickJS live/peak/limit bytes, allocation count, owned native ArrayBuffer/TypedArray live/peak bytes, worker OS thread CPU time (`CLOCK_THREAD_CPUTIME_ID` / `GetThreadTimes`), active JS wall time, `isExecuting`, `evalCount`, `interruptPollCount` |
| `JsIsolateRuntime.getMemoryUsage()` / `QuickJsRuntime.getMemoryUsage()` | Single container | Out-of-band during idle `await`; waits if worker is in a tight sync loop | Full 26-field QuickJS `JS_ComputeMemoryUsage` breakdown (atoms, strings, objects, properties, shapes, JS/C functions, bytecode/pc2line, arrays, binary objects) |
| `readNativeHeapUsage()` / `trimNativeHeap()` (`diagnostics.dart`) | Whole process | No | Process-wide C allocator arena / in-use / free / mmapped bytes (glibc ≥ 2.33) |

```dart
js.runGC(); // force QuickJS GC
```

Process RSS includes Dart, Flutter, native and plugin heaps. Monitor it
separately; a QuickJS heap limit alone cannot enforce a process RSS ceiling.

Soak evidence (RSS climb vs flat QJS / balanced bridge): see
[Soak RSS analysis](soak-rss-analysis.md).

### Native (C) heap

`getMemoryUsage()` covers one engine's QuickJS heap. For the whole process's C
allocator — every engine, the bridge buffers, the allocator's free lists — import
`package:flutter_qjs_next/diagnostics.dart` and use `readNativeHeapUsage()`:

```dart
import 'package:flutter_qjs_next/diagnostics.dart';

final heap = readNativeHeapUsage();
if (heap.isSupported) {
  print('arena ${heap.arenaBytes >> 20} MiB, in use ${heap.inUseBytes >> 20} MiB, '
      'free ${heap.freeBytes >> 20} MiB');
}
if (trimNativeHeap()) {
  // the allocator returned free pages to the OS
}
```

- A growing `arenaBytes` with flat `inUseBytes` is pages the allocator keeps
  for reuse, not a leak. A growing `inUseBytes` is live C memory.
- If RSS grows while `arenaBytes` stays flat, the growth is outside the C heap
  (usually the Dart heap); look there instead.
- `trimNativeHeap()` drains the process-wide native external / raw large buffer
  pool and asks the allocator to return free pages to the OS. Call it after
  churning many engines (`dispose()`, hard resets), not per operation. It uses
  `malloc_trim` (glibc), `mallopt(M_PURGE)` (Android, resolved at runtime; a
  no-op before Android 9) or `malloc_zone_pressure_relief` (Apple), and returns
  `false` when nothing was released or on other platforms (Windows).
- Only glibc ≥ 2.33 (Linux) reports usage numbers; elsewhere every field is 0
  and `isSupported` is `false`.

## Runtime lifecycle

```text
create → eval… → (optional close / softReset / hardReset) → dispose
```

| Call | Effect |
|------|--------|
| `close()` | Free native rt/ctx; caches released; may recreate on next eval |
| `softReset()` | Replace `JSContext`; clear globals / channels / timers; keep native heap + `engineInstanceId` |
| `hardReset()` | `close()` + clear channel registry + rotate `engineInstanceId` + reinitialize (pool `JsResetMode.hard`) |
| `dispose()` | Final: no reopen; port closed; channels removed |

### `JsIsolateRuntime` lifecycle

`JsIsolateRuntime` creates one worker isolate per lifecycle:

- **`close()`** is graceful and idempotent: it drains pending commands, resets interrupt state, shuts down the worker isolate, and allows a later `eval()` to spawn a fresh worker.
- **`terminate({grace})`** and **`dispose({grace})`** (identical terminal teardown) cancel the shared native handle, reject pending host calls, wait up to `grace`, fall back to `Isolate.kill(priority: Isolate.immediate)`, and enter a terminal state that cannot be reopened.
- Host-function handlers (and bridged `allowUrl` callbacks) are scoped to the worker session and released on close/terminate even if the worker never sends its final `#free` messages.

- `await qjs.getMemoryUsage()` returns the worker's QuickJS `JsMemoryUsage` (null
  when no worker is running); `getMemoryUsage()` on `QuickJsRuntime` is the
  synchronous equivalent on the same isolate.
- `pendingHostCallCount` reports host-function calls currently awaited by the
  bridge; `lastInterruptReason` reports the last `JsInterruptReason`.
- `readNativeHeapUsage()` / `trimNativeHeap()` (`diagnostics.dart`) are **process-wide**. They are
  not per-isolate metrics; use them alongside `getMemoryUsage()` when diagnosing
  repeated create/destroy cycles.

## Common leak / RSS patterns

1. Never calling **`dispose()`** on owned runtimes  
2. Creating engines in a loop without a pool cap (`createJsRuntime` per request)  
3. Holding **`JsInvokable`** without **`dispose()`**  
4. Registering many unique channel names without dispose/reset  
5. `resetMode: JsResetMode.none` (the default) with dirty globals between tenants  
6. Using **`JsResetMode.hard` hoping to “free memory”** under multi-tenant load — it does not lower process RSS and costs throughput; prefer **`JsResetMode.soft`** first  
7. Watching only QJS `getMemoryUsage()` while **process RSS** climbs (Dart + Flutter + FFI + OS heaps are outside `memoryLimit`)
8. Staying on a version before **1.5.0** with long-lived engines that call into JS: every `JsInvokable.invoke` / `evalJson` queued a message on the engine's event-loop port, at least 32 B per call that was never released (more while a synchronous loop keeps the isolate busy)

## Pool

- `maxSize` caps concurrent engines.  
- Each engine has its own heap limit; the pool's aggregate QuickJS usage can be
  roughly `maxSize * memoryLimit`, before Dart and native overhead.
- Default **`resetMode: JsResetMode.none`** reuses warm engines (better process RSS under
  churn). For tenants use **`JsResetMode.soft`** first; **`JsResetMode.hard`**
  only when you need a full native rebuild.
- Integration checklist: [Production integration checklist](production-checklist.md).

## Stress testing

```bash
cd example
flutter test test/leak_and_stress_test.dart
flutter test test/soak_stress_test.dart
```

See [Testing & benchmarks](../testing-and-benchmarks.md).
