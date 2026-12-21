# Recipe: Multi-tenant pool

**English** · [简体中文](multi-tenant-pool.zh-CN.md)

## Goal

Run many short scripts with a hard cap on engines and a clean global between tenants — without paying hard-reset cost unless you need it.

## Recommended (production)

```dart
final pool = JsRuntimePool(
  maxSize: 4, // match real concurrency; each engine has its own memoryLimit
  config: const JsRuntimePoolConfig(
    callTimeout: Duration(seconds: 2), // wall-clock JS work; set for untrusted scripts
    memoryLimit: 32 * 1024 * 1024,
    resetMode: JsResetMode.soft, // replace JSContext, clear globals/channels/timers; keep native heap
  ),
);

Future<Object?> runTenant(String code) {
  return pool.withRuntime((js) async {
    // Re-register bridges every lease when using soft/hard reset.
    // js.onMessage('log', ...);

    // Data-only results: prefer evalJson over eval.
    return js.eval(code); // throws JsError on JS exception
  });
}

// await runTenant('1+1');
// ...
// pool.dispose();
```

### When to use which `resetMode`

| Mode | Isolation | Process RSS under churn | Use |
|------|-----------|-------------------------|-----|
| `JsResetMode.none` (default) | None | Best | Same tenant / trusted warm reuse |
| **`JsResetMode.soft`** | Globals, channels, timers | Good | **Multi-tenant default** |
| `JsResetMode.hard` | Full native rebuild | Costs throughput (~19 % less) | Only if soft is not enough |

Do **not** use `JsResetMode.hard` as a generic “lower memory” switch. See [Soak RSS analysis](../guides/soak-rss-analysis.md).

## Notes

- Do not use a runtime after `release` / after `withRuntime` returns.  
- Re-register channels inside `withRuntime` after soft/hard reset.  
- Cap `maxSize`: aggregate QuickJS heap ≈ `maxSize × memoryLimit`, plus Dart/native RSS outside the limit.  
- Prefer `evalJson` for large JSON-like results; TypedArray for binary.  
- Cache `JsInvokable` for hot callables; `dispose()` when done.  
- Cap large Dart→JS buffer size (bridge copies unless using `JsTypedArrayTransfer.of` from `diagnostics.dart`).  
- Keep heavy work off the UI isolate (`JsIsolateRuntime`) when latency matters.  
- Log process RSS together with `getMemoryUsage()` / `getResourceUsage()` / optional `readBridgeStatsReport()`.  

Full checklist: [Production integration checklist](../guides/production-checklist.md).  
Reference class: `example/lib/production_tenant_worker.dart` (budget, JSON, TypedArray, invokable cache, diagnostics).  
Soak: `example/test/soak_stress_test.dart`.
