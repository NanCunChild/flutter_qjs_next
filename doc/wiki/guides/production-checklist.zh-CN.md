# 生产环境集成检查清单

[English](production-checklist.md) · **简体中文**

在发布多租户或高周转的 QuickJS 任务前使用本清单。库的微基准测试已经足够强；**生产环境的痛点通常是进程 RSS、UI 卡顿和误用**，而不是微小表达式上的 us/op。

参见：[性能](performance.zh-CN.md) · [内存与生命周期](memory-and-lifecycle.zh-CN.md) · [浸泡测试 RSS 分析](soak-rss-analysis.zh-CN.md) · [多租户池](../recipes/multi-tenant-pool.zh-CN.md)

---

## 决策树

| 工作负载 | 优先选择 |
|----------|----------|
| 长期存活的单一功能（共享全局变量也可以） | **一个**复用的 `JsRuntime` |
| 大量短时 / 并发 / 多租户脚本 | 使用**适中的 `maxSize`** 的 **`JsRuntimePool`** |
| 不可信或需要隔离的租户 | 池 + **`resetMode: JsResetMode.soft`**（仅在 soft 不足时才用 `hard`） |
| `QuickJsRuntime` 上的大数组与嵌套对象 | **`eval`**（`2.1.0` 起采用单次 FFI 二进制线缆编解码器，快于 `evalJson`） |
| `JsIsolateRuntime` 跨 isolate 大型类 JSON 结果或批量表达式 | **`evalJson`** / **`evalJsonBatch`**（跨 isolate 仅传单条 JSON 字符串） |
| 二进制 / 缓冲区 | **TypedArray / `Uint8List`**，而不是 `number[]` |
| 同一脚本运行多次 | 先 `compile` 一次，再 **`evalBytecode`** |
| 大量同步工作 / 整次运行预算 | **`JsIsolateRuntime`**（脱离 UI 的 isolate，带 `wallDeadline` / `executionBudget` / `interrupt()`） |

**反模式（热路径中应避免）**

1. **每个请求** / 每帧调用 `createJsRuntime()`  
2. 把池的 **`JsResetMode.hard` 当作“内存修复”**（每次释放都会重建引擎：吞吐量约降低 19 %，RSS 并不会更低）  
3. 在 `JsIsolateRuntime` 上把数 MiB 深层对象图通过 `eval` 跨 isolate 递归传输，而不是用 `evalJson` 或 `TypedData`  
4. 把二进制数据表示为嵌套的 JS 数字数组  
5. 每次调用都新建函数值，而不缓存 `JsInvokable`  
6. 忽略**进程 RSS**；只盯着 QJS 的 `getMemoryUsage()`  
7. 用耗时数毫秒 / 数 MiB 的 eval 阻塞 **UI isolate**  

---

## 1. 引擎所有权

- [ ] 自己拥有的运行时在关闭时**恰好 `dispose()` 一次**（或者绝不在循环中泄漏）。  
- [ ] 热路径使用**一个运行时**或一个**池**，而不是每次调用都创建/销毁。  
- [ ] 池的 **`maxSize`** 与真实并发度匹配（不是“尽量大”）。  
- [ ] 预算：QuickJS 堆上限的大致量级为 **`maxSize × memoryLimit`**，再加上 Dart / Flutter / FFI 开销以及 `memoryLimit` 之外的进程 RSS。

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

| `resetMode` | 隔离 | 每次释放的开销 | 适用场景 |
|-------------|------|----------------|----------|
| `none`（默认） | 无 | 无 | 同一租户 / 可信复用 |
| `soft` | 清除全局变量 / 通道 / 定时器 | 新建上下文 | 多租户默认 |
| `hard` | 完整原生重建 | 新建运行时 + 上下文；浸泡测试中吞吐量约降低 19 %，RSS 并不会更低 | 仅当 soft 不足时 |

使用 soft/hard 时，在每次 `withRuntime` 租约**内部**重新注册桥接。

---

## 2. 求值路径

- [ ] `QuickJsRuntime` 上的对象、数组、混合结果与可调用对象 → **`eval`**（单次 FFI 二进制线缆编解码，快于 `evalJson`）。  
- [ ] `JsIsolateRuntime` 跨 isolate JSON 树、批量表达式或需要严格 JSON 语义归一化 → **`evalJson`** / **`evalJsonBatch`**（出错时抛出 `JsError`；结果树中不含函数 / Promise）。  
- [ ] 二进制 → 双向使用 **TypedArray / `TypedData`**。  
- [ ] 热点函数：缓存 **`JsInvokable`**，多次调用，然后 **`dispose()`**。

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

- [ ] 限制 **Dart → JS** 大缓冲区的传输频率和大小（除非使用 `JsTypedArrayTransfer.of`，否则桥接会复制）。  
- [ ] 尽可能优先使用一次批量传输，而不是多次细小的封送。

---

## 3. UI isolate / 延迟

- [ ] `QuickJsRuntime` 上默认的 `eval` 是**在调用方 isolate 上的同步 FFI**——长时间工作会冻结 UI。  
- [ ] 当卡顿敏感时，把耗时数毫秒的脚本或数 MiB 的传输移出 UI isolate（`JsIsolateRuntime`）。  
- [ ] 对不可信或无界脚本设置挂钟 **`callTimeout`**（`Duration`）。  
- [ ] 保持 **`autoExecutePendingJobs: true`**（默认值），除非你打算自己泵送任务。  
- [ ] 确保 isolate 运行 Dart 定时器，以便 **`setTimeout`** / Promise 能够完成。

---

## 4. 内存与监控

- [ ] 将 **`memoryLimit` 视为每个引擎的 QuickJS 堆**，而不是进程 RSS。  
- [ ] 在生产环境监控**进程 RSS**（以及崩溃 / OOM 率）；配合 `getMemoryUsage()` / `getResourceUsage()` 观察 JS 堆与 CPU。  
- [ ] **不要**把 hard 重置当作主要的 RSS 控制手段：它不会降低 RSS——参见[浸泡测试 RSS 分析](soak-rss-analysis.zh-CN.md)。  
- [ ] 在 **1.5.0** 之前的版本中，调用 JS 的池化引擎（`JsInvokable.invoke`、`evalJson`）会在进程整个生命周期内每次调用至少增长 32 B RSS；请升级。  
- [ ] 销毁 **`JsInvokable`**，销毁自己拥有的引擎 / 池，避免通道名称无界增长。  
- [ ] 可选：在大型一次性任务后执行空闲 **`runGC()`**（不会回收全部进程 RSS）。

```dart
final m = js.getMemoryUsage();
final r = js.getResourceUsage();
// Log m & r alongside process RSS from your host metrics.
```

---

## 5. 安全（不可信脚本）

- [ ] 设置 **`callTimeout`**（或在 `JsIsolateRuntime` 上设置 `executionBudget` / `wallDeadline`）以及有限的 **`memoryLimit`**。  
- [ ] 不要在未做认证 / 校验的情况下暴露特权 Dart 桥接。  
- [ ] 将通道名称和载荷视为不可信。  
- [ ] 在租户之间执行 soft/hard 重置，以免 `globalThis` 泄漏状态。  

详情：[安全](security.zh-CN.md)。

---

## 6. 关闭

- [ ] 在应用 / 功能拆除时调用 `pool.dispose()`。  
- [ ] 在 `release` 之后 / 在 `withRuntime` 返回之后不再使用引擎。  
- [ ] 单个自有运行时：完成后始终 `dispose()`。

---

## 复制即用：租户 worker

示例应用中可运行的参考：`example/lib/production_tenant_worker.dart`
（测试：`example/test/production_tenant_worker_test.dart`）。

该类还展示了应用层的防护措施：载荷大小预算、`evalJson`、
TypedArray 推送/拉取、通过 `mapWithCachedFunction` 缓存 `JsInvokable`，以及
`diagnostics()`（把 `diagnostics.dart` 的 `getMemoryUsage()` + `readBridgeStatsReport()` 与进程 RSS 配对）。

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

仅使用池的精简形式：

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

## 发布前验证

```bash
cd example
flutter test test/production_tenant_worker_test.dart
flutter test test/leak_and_stress_test.dart
# Optional soak (long): see test/soak_stress_test.dart and guides/soak-rss-analysis.md
```

| 症状 | 检查项 |
|------|--------|
| 负载下 RSS 攀升 | 是否低于 1.5.0 版本（事件循环端口泄漏）？是否按请求创建引擎？是否有大量 Dart→JS 复制？是否有被中止的 `fetch` 请求（`dart:io`）？ |
| UI 卡顿 | 是否在 UI isolate 上同步 eval？脚本大小？ |
| 跨租户状态 | `resetMode` 是否仍为 `none`？桥接是否已重新注册？ |
| 池 `TimeoutException` | `maxSize`、工作持续时间、`acquire` 超时 |
| 大型结果缓慢 | 在 `QuickJsRuntime` 上误用 `evalJson` 而非 `eval`（原生二进制线缆编解码）、在 `JsIsolateRuntime` 跨 isolate 传深层对象图未用 `evalJson` / `evalJsonBatch`，或用 `number[]` 而非 `TypedArray` / `TypedData`？ |

---

## 本清单**不能**解决的问题

池级别的 RSS 预算属于**宿主 / 应用层的工作**（参见性能 / 浸泡测试文档）。本页讲的是**集成姿态**——在改动绑定层代码之前性价比最高的部分。
