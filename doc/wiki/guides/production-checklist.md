# Production integration checklist

**English** · [简体中文](production-checklist.zh-CN.md)

Use this before shipping multi-tenant or high-churn QuickJS work. Library micro-benchmarks are already strong; **production pain is usually process RSS, UI jank, and misuse** — not us/op on tiny expressions.

See also: [Performance](performance.md) · [Memory & lifecycle](memory-and-lifecycle.md) · [Soak RSS analysis](soak-rss-analysis.md) · [Multi-tenant pool](../recipes/multi-tenant-pool.md)

---

## Decision tree

| Workload | Prefer |
|----------|--------|
| Long-lived single feature (same globals OK) | **One** reused `JsRuntime` |
| Many short / concurrent / multi-tenant scripts | **`JsRuntimePool`** with modest `maxSize` |
| Untrusted or isolation-required tenants | Pool + **`resetMode: JsResetMode.soft`** (or `hard` only if soft is insufficient) |
| Large arrays & nested objects on `QuickJsRuntime` | **`eval`** (single-FFI binary wire codec since `2.1.0`; faster than `evalJson`) |
| Large JSON-like results across isolates (`JsIsolateRuntime`) or batched expressions | **`evalJson`** / **`evalJsonBatch`** (transfers a single JSON string across isolates) |
| Binary / buffers | **TypedArray / `Uint8List`**, not `number[]` |
| Same script many times | `compile` once + **`evalBytecode`** |
| Heavy sync work / whole-run budgets | **`JsIsolateRuntime`** (off-UI isolate with `wallDeadline` / `executionBudget` / `interrupt()`) |

**Anti-patterns (avoid in hot paths)**

1. `createJsRuntime()` **per request** / per frame  
2. Pool **`JsResetMode.hard` as a “memory fix”** (it rebuilds the engine on every release: ~19 % less throughput, no lower RSS)  
3. Passing giant multi-MiB graphs across isolates via `JsIsolateRuntime.eval` instead of `evalJson` / `TypedData`  
4. Binary as nested JS number arrays  
5. Creating a new function value every call without caching `JsInvokable`  
6. Ignoring **process RSS**; only watching QJS `getMemoryUsage()`  
7. Blocking the **UI isolate** with multi‑ms / multi‑MiB eval  

---

## 1. Engine ownership

- [ ] Own runtimes are **`dispose()`d** exactly once at shutdown (or never leaked in a loop).  
- [ ] Hot path uses **one runtime** or a **pool**, not create/destroy per call.  
- [ ] Pool **`maxSize`** matches real concurrency (not “as large as possible”).  
- [ ] Budget: rough QuickJS heap upper bound ≈ **`maxSize × memoryLimit`**, plus Dart / Flutter / FFI overhead and process RSS outside `memoryLimit`.

```dart
// Trusted same-tenant warm reuse (default)
final pool = JsRuntimePool(
  maxSize: 4,
  config: const JsRuntimePoolConfig(
    callTimeout: Duration(seconds: 3),
    memoryLimit: 64 * 1024 * 1024,
    // resetMode: JsResetMode.none  // default
  ),
);

// Multi-tenant: soft wipe between leases (prefer over hard)
final tenantPool = JsRuntimePool(
  maxSize: 4,
  config: const JsRuntimePoolConfig(
    callTimeout: Duration(seconds: 2),
    memoryLimit: 32 * 1024 * 1024,
    resetMode: JsResetMode.soft,
  ),
);
```

| `resetMode` | Isolation | Cost per release | When |
|-------------|-----------|------------------|------|
| `none` (default) | No | None | Same tenant / trusted reuse |
| `soft` | Clears globals / channels / timers | New context | Multi-tenant default |
| `hard` | Full native rebuild | New runtime + context; ~19 % less throughput in the soak, RSS no lower | Only when soft is not enough |

Re-register bridges **inside** each `withRuntime` lease when using soft/hard.

---

## 2. Evaluate paths

- [ ] Objects, arrays, mixed results, and callables on `QuickJsRuntime` → **`eval`** (uses the single-FFI binary wire codec; faster than `evalJson`).  
- [ ] Cross-isolate JSON trees (`JsIsolateRuntime`), batched expressions, or strict JSON normalization → **`evalJson`** / **`evalJsonBatch`** (throws `JsError` on error; no functions/Promises in tree).  
- [ ] Binary → **TypedArray / `TypedData`** both directions.  
- [ ] Hot functions: cache **`JsInvokable`**, call many times, then **`dispose()`**.

```dart
// Objects & arrays on QuickJsRuntime (single-FFI binary wire codec)
final data = js.eval('buildReport()');

// Cross-isolate JSON tree or batched expressions
final batch = js.evalJsonBatch(['buildSummary()', 'buildCounts()']);

// Binary (prefer)
final bytes = js.eval('new Uint8Array(buf)') as Uint8List;

// Callable cache
final fn = js.eval('(a,b)=>a+b') as JsInvokable;
try {
  for (final x in inputs) {
    fn.invoke([x, 1]);
  }
} finally {
  fn.dispose();
}
```

- [ ] Cap **Dart → JS** large buffer frequency and size (bridge copies unless using `JsTypedArrayTransfer.of`).  
- [ ] Prefer one bulk transfer over many tiny marshals when possible.

---

## 3. UI isolate / latency

- [ ] Default `eval` on `QuickJsRuntime` is **synchronous FFI on the calling isolate** — long work freezes UI.  
- [ ] Move multi‑ms scripts or multi‑MiB transfers off the UI isolate (`JsIsolateRuntime`) when jank matters.  
- [ ] Set a wall-clock **`callTimeout`** (`Duration`) for untrusted or unbounded scripts.  
- [ ] Leave **`autoExecutePendingJobs: true`** (default) unless you intentionally pump jobs yourself.  
- [ ] Ensure the isolate runs Dart timers so **`setTimeout`** / Promises can complete.

---

## 4. Memory & monitoring

- [ ] Treat **`memoryLimit` as per-engine QuickJS heap**, not process RSS.  
- [ ] Monitor **process RSS** (and crash/OOM rate) in production; pair with `getMemoryUsage()` / `getResourceUsage()` for JS heap & CPU.  
- [ ] Do **not** use hard reset as the primary RSS control: it does not lower RSS — see [Soak RSS analysis](soak-rss-analysis.md).  
- [ ] On versions before **1.5.0**, pooled engines that call into JS (`JsInvokable.invoke`, `evalJson`) grow RSS by at least 32 B per call for the life of the process; upgrade.  
- [ ] Dispose **`JsInvokable`**, dispose owned engines / pool, avoid unbounded channel name growth.  
- [ ] Optional idle **`runGC()`** after large one-shot jobs (does not reclaim all process RSS).

```dart
final m = js.getMemoryUsage();
final r = js.getResourceUsage();
// Log m & r alongside process RSS from your host metrics.
```

---

## 5. Security (untrusted scripts)

- [ ] Set **`callTimeout`** (or `executionBudget` / `wallDeadline` on `JsIsolateRuntime`) and a finite **`memoryLimit`**.  
- [ ] Do not expose privileged Dart bridges without auth/validation.  
- [ ] Treat channel names and payloads as untrusted.  
- [ ] Soft/hard reset between tenants so `globalThis` does not leak state.  

Details: [Security](security.md).

---

## 6. Shutdown

- [ ] `pool.dispose()` at app/feature teardown.  
- [ ] No use of engines after `release` / after `withRuntime` returns.  
- [ ] Single owned runtime: always `dispose()` when done.

---

## Copy-paste: tenant worker

Runnable reference in the example app: `example/lib/production_tenant_worker.dart`
(tests: `example/test/production_tenant_worker_test.dart`).

That class also shows app-layer guards: payload size budget, `evalJson`,
TypedArray push/pull, `JsInvokable` cache via `mapWithCachedFunction`, and
`diagnostics()` (pair `getMemoryUsage()` + `readBridgeStatsReport()` from `diagnostics.dart` with process RSS).

```dart
// App code: copy example/lib/production_tenant_worker.dart or depend on the example package.
// import 'package:your_app/production_tenant_worker.dart';

final worker = ProductionTenantWorker(
  maxSize: 4,
  timeoutMs: 2000,
  memoryLimit: 32 * 1024 * 1024,
  // resetMode: JsResetMode.soft (default for this helper)
);

// Data-only:
// final data = await worker.run(source, asJson: true);

// Hot callable:
// final out = await worker.mapWithCachedFunction('(a,b)=>a+b', [[1,2],[3,4]]);

// Binary:
// await worker.pushBytes(bytes);
// final u8 = await worker.pullBytes('new Uint8Array(buf)');

// Metrics (plus your process RSS):
// final d = await worker.diagnostics(runGc: true);

// App / feature teardown:
// worker.dispose();
```

Minimal pool-only form:

```dart
final JsRuntimePool tenantPool = JsRuntimePool(
  maxSize: 4,
  config: const JsRuntimePoolConfig(
    callTimeout: Duration(seconds: 2),
    memoryLimit: 32 * 1024 * 1024,
    resetMode: JsResetMode.soft,
  ),
);

Future<Object?> runTenantScript(String source, {bool asJson = false}) {
  return tenantPool.withRuntime((js) async {
    if (asJson) return js.evalJson(source);
    return js.eval(source); // throws JsError on JS exception
  });
}
// tenantPool.dispose();
```

---

## Verify before release

```bash
cd example
flutter test test/production_tenant_worker_test.dart
flutter test test/leak_and_stress_test.dart
# Optional soak (long): see test/soak_stress_test.dart and guides/soak-rss-analysis.md
```

| Symptom | Check |
|---------|--------|
| RSS climbs under load | Version before 1.5.0 (event-loop port leak)? Per-request engines? Large Dart→JS copies? Aborted `fetch` requests (`dart:io`)? |
| UI jank | Sync eval on UI isolate? Script size? |
| Cross-tenant state | `resetMode` still `none`? Bridges re-registered? |
| Pool `TimeoutException` | `maxSize`, work duration, `acquire` timeout |
| Slow large results | Using `evalJson` instead of `eval` (native binary wire codec) on `QuickJsRuntime`, deep object graphs via `eval` instead of `evalJson` / `evalJsonBatch` across `JsIsolateRuntime`, or `number[]` instead of `TypedArray` / `TypedData`? |

---

## What this checklist does **not** fix

Pool-wide RSS budgets are **host/application work** (see performance / soak docs). This page is **integration posture** — the highest ROI before code changes in the binding layer.
