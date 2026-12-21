# 引擎池

[English](engine-pool.md) · **简体中文**

`JsRuntimePool` 限制可存在的 `JsRuntime` 实例数量，并将它们分发给短期任务使用。

## 配置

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

| 模式 | `release` 时 | 适用场景 |
|------|--------------|------|
| `JsResetMode.none`（默认） | 不清理 | 可信 / 同租户热复用 |
| `JsResetMode.soft` | `softReset()` — 替换 `JSContext`，清除全局量/通道/定时器；保留原生堆 + `engineInstanceId` | 多租户（比 `hard` 便宜） |
| `JsResetMode.hard` | `hardReset()` — 完整原生重建 | 最强隔离 |

重置失败时引擎会被销毁。

`memoryLimit` 是按引擎计算的，而不是池范围或进程范围的限制。当
`maxSize: 4` 且限制为 64 MiB 时，池在 Dart、Flutter 和原生开销之前最多可能保留约 256 MiB 的
QuickJS 堆。请使用保守的 `maxSize`；池目前不强制执行总 RSS 预算。

## 用法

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

### API 表面

| 成员 | 含义 |
|--------|---------|
| `maxSize` | 存活引擎上限 |
| `size` / `idleCount` / `inUseCount` | 实时池计数 |
| `resetCount` / `disposeCount` | 累计重置和释放计数器 |
| `idleRuntimes` | 当前空闲运行时的不可修改视图（仅用于诊断检查） |
| `acquire` | 借用；若全部忙碌则等待；可选超时 → `TimeoutException` |
| `release` | 归还（+ 可选重置） |
| `withRuntime` | acquire → fn → release |
| `dispose` | 使等待者失败；释放所有引擎 |

### 自定义工厂

```dart
JsRuntimePool(
  maxSize: 2,
  factory: () => QuickJsRuntime(
    callTimeout: const Duration(seconds: 1),
    moduleHandler: myModuleHandler,
  ),
);
```

## 指导

- 对**多租户**或高换手率的脚本执行优先使用池。  
- 多租户：优先使用 **`resetMode: JsResetMode.soft`**。仅当软隔离不够时才使用 `JsResetMode.hard`——它会在每次归还时重建引擎，这会损失吞吐量且不会降低进程 RSS。  
- 关闭时仍要释放**池**。  
- 不要把池当作在 UI isolate 上执行数 MiB `eval` 的免费通行证。

配方：[多租户池](../recipes/multi-tenant-pool.zh-CN.md)。  
清单：[生产集成清单](../guides/production-checklist.zh-CN.md)。  
浸泡模式：`example/lib/soak_stress_runner.dart` · 参考 worker：`example/lib/production_tenant_worker.dart`。
