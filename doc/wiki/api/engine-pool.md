# Engine pool

**English** · [简体中文](engine-pool.zh-CN.md)

`JsRuntimePool` bounds how many `JsRuntime` instances exist and hands them out for short jobs.

## Config

```dart
enum JsResetMode { none, soft, hard }

class JsRuntimePoolConfig {
  final int? stackSize;            // default kDefaultJsStackSize
  final Duration? callTimeout;     // per-call wall-clock interrupt
  final int? memoryLimit;          // default kDefaultJsMemoryLimit (64 MiB)
  final JsResetMode resetMode;     // default JsResetMode.none
  final JsWebApis webApis;         // default const JsWebApis()
}
```

| Mode | On `release` | When |
|------|--------------|------|
| `JsResetMode.none` (default) | No wipe | Trusted / same-tenant warm reuse |
| `JsResetMode.soft` | `softReset()` — replace `JSContext`, clear globals/channels/timers; keep native heap + `engineInstanceId` | Multi-tenant (cheaper than `hard`) |
| `JsResetMode.hard` | `hardReset()` — full native rebuild | Strongest isolation |

On reset failure the engine is destroyed.

`memoryLimit` is per engine, not a pool-wide or process-wide limit. With
`maxSize: 4` and a 64 MiB limit, the pool may reserve up to roughly 256 MiB of
QuickJS heap before Dart, Flutter and native overhead. Use a conservative
`maxSize`; the pool currently does not enforce an aggregate RSS budget.

## Usage

```dart
final pool = JsRuntimePool(
  maxSize: 4,
  config: const JsRuntimePoolConfig(
    callTimeout: Duration(seconds: 3),
  ),
);

final out = await pool.withRuntime((js) async {
  return js.eval('1 + 1');
});

// or:
final eng = await pool.acquire(timeout: const Duration(seconds: 5));
try {
  // ...
} finally {
  pool.release(eng); // do not use eng after release
}

pool.dispose();
```

### API surface

| Member | Meaning |
|--------|---------|
| `maxSize` | Cap on live engines |
| `size` / `idleCount` / `inUseCount` | Live pool counts |
| `resetCount` / `disposeCount` | Cumulative reset and disposal counters |
| `idleRuntimes` | Unmodifiable view of currently idle runtimes (diagnostic inspection only) |
| `acquire` | Borrow; waits if all busy; optional timeout → `TimeoutException` |
| `release` | Return (+ optional reset) |
| `withRuntime` | acquire → fn → release |
| `dispose` | Fail waiters; dispose all engines |

### Custom factory

```dart
JsRuntimePool(
  maxSize: 2,
  factory: () => QuickJsRuntime(
    callTimeout: const Duration(seconds: 1),
    moduleHandler: myModuleHandler,
  ),
);
```

## Guidance

- Prefer the pool for **multi-tenant** or high-churn script execution.  
- Multi-tenant: prefer **`resetMode: JsResetMode.soft`**. Use `JsResetMode.hard` only when soft isolation is not enough — it rebuilds the engine on every release, which costs throughput and does not lower process RSS.  
- Still dispose the **pool** at shutdown.  
- Do not treat the pool as a free pass for multi‑MiB `eval` on the UI isolate.

Recipe: [Multi-tenant pool](../recipes/multi-tenant-pool.md).  
Checklist: [Production integration checklist](../guides/production-checklist.md).  
Soak patterns: `example/lib/soak_stress_runner.dart` · reference worker: `example/lib/production_tenant_worker.dart`.
