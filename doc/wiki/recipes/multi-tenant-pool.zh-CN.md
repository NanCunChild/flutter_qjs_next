# 配方：多租户池

[English](multi-tenant-pool.md) · **简体中文**

## 目标

在引擎数量有硬上限的前提下运行大量短脚本，并在租户之间保持干净的全局环境 —— 除非确有需要，否则不必付出硬重置的代价。

## 推荐做法（生产环境）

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

### 何时使用哪种 `resetMode`

| 模式 | 隔离范围 | 频繁更替下的进程 RSS | 用途 |
|------|-----------|-------------------------|-----|
| `JsResetMode.none`（默认） | 无 | 最佳 | 同一租户 / 可信的预热复用 |
| **`JsResetMode.soft`** | 全局对象、通道、定时器 | 良好 | **多租户默认选择** |
| `JsResetMode.hard` | 完整原生重建 | 吞吐量有代价（约降低 19%） | 仅在软重置不够时使用 |

不要将 `JsResetMode.hard` 当作通用的“降低内存”开关。参见 [Soak RSS 分析](../guides/soak-rss-analysis.zh-CN.md)。

## 说明

- 不要在 `release` 之后 / `withRuntime` 返回之后继续使用运行时。  
- 在软/硬重置后，需在 `withRuntime` 内重新注册通道。  
- 限制 `maxSize`：QuickJS 堆总量 ≈ `maxSize × memoryLimit`，此外还有超出限制的 Dart/原生 RSS。  
- 对大型类 JSON 结果优先使用 `evalJson`；对二进制数据使用 TypedArray。  
- 为高频调用的可调用对象缓存 `JsInvokable`；用完后调用 `dispose()`。  
- 限制较大的 Dart→JS 缓冲区大小（除非使用 `diagnostics.dart` 中的 `JsTypedArrayTransfer.of`，否则桥接会复制）。  
- 延迟敏感时，将重负载工作移出 UI isolate（`JsIsolateRuntime`）。  
- 将进程 RSS 与 `getMemoryUsage()` / `getResourceUsage()` / 可选的 `readBridgeStatsReport()` 一起记录。  

完整检查清单：[生产集成检查清单](../guides/production-checklist.zh-CN.md)。  
参考类：`example/lib/production_tenant_worker.dart`（预算、JSON、TypedArray、invokable 缓存、诊断信息）。  
浸泡测试：`example/test/soak_stress_test.dart`。
