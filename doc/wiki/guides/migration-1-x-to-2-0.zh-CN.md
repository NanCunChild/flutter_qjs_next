# 迁移指南：1.x 到 2.0.0

[English](migration-1-x-to-2-0.md) · **简体中文**

`flutter_qjs_next` **2.0.0** 完成了自 `1.7.0` 开始的公共 API 收敛。所有 `@Deprecated` 的 1.x 兼容 barrel、旧版别名、`flutter_js` shim，以及在主入口（entrypoint）上泄漏的 `dart:ffi` 符号均已移除。

该包现在只暴露**两个**互不相交的公共 Dart 入口（entrypoint），且符号零重叠：

- **`package:flutter_qjs_next/flutter_qjs_next.dart`** —— 主运行时 API（28 个符号，包含 `JsRef`，零 `dart:ffi` 类型或导出）
- **`package:flutter_qjs_next/diagnostics.dart`** —— 遥测、原生堆工具、桥接计数器、零拷贝 TypedArray 传输以及测试探针（12 个符号）

---

## 升级路径

### 推荐：两步升级（`1.6.x` → `1.7.0` → `2.0.0`）

1. 先升级到 `flutter_qjs_next: ^1.7.0`（与 `1.6.x` 源码兼容，第 5 节中的行为说明除外）。
2. 运行 `dart fix --apply`，自动重写签名完全一致的类型和方法重命名。
3. 使用下表中的信息解决 `flutter analyze` 报告的剩余 `deprecated_member_use` 提示，直至 `flutter analyze` 报告 **0 issues**。
4. 如果你的代码库对 `JsRuntime` / `QuickJsRuntime` 进行了子类化并重写了内部引导钩子，请检查第 4a 节（这些钩子在 `1.7.0` 中未被标注 `@Deprecated`，并在 `2.0.0` 中被私有化）。
5. 将依赖约束升级到 `flutter_qjs_next: ^2.0.0`。

### 直接升级（`1.6.x` / `1.7.0` → `2.0.0`）

1. 将所有旧版 `import` 语句替换为 `package:flutter_qjs_next/flutter_qjs_next.dart`（如有需要，再加上 `package:flutter_qjs_next/diagnostics.dart`）。
2. 运行 `dart fix --apply`（使用随包发布的 `lib/fix_data.yaml`，Dart 会直接在 `2.0.0` 上自动重写重命名的类型、移出 `diagnostics.dart` 的 `JsRef`/`JSRef`，以及签名一致的已重命名成员——注意，对已移除的 `1.6.x` 类名（如 `const JsEnginePoolConfig(...)`）的 `const` 构造调用在直接升级时会报告 `creation_with_non_type`，必须手动重命名；两步升级 `1.6.x → 1.7.0 → 2.0.0` 会自动重写它们）。
3. 执行下文的语义迁移（`eval*`、`callTimeout`、`awaitPromise`、`JsError` 不可变性、`JsTypedArrayTransfer.of`、`stopDispatch` 等），直至 `flutter analyze` 报告 **0 issues**。

---

## 1. 已移除的入口（entrypoint）与旧版 barrel

全部 10 个旧版导入路径已在 `2.0.0` 中移除：

| 2.0.0 中已移除 | 2.0.0 中的替代方案 |
|---|---|
| `package:flutter_qjs_next/flutter_qjs.dart` | `package:flutter_qjs_next/flutter_qjs_next.dart`（如有需要再加上 `diagnostics.dart`） |
| `package:flutter_qjs_next/javascript_runtime.dart` | `package:flutter_qjs_next/flutter_qjs_next.dart` |
| `package:flutter_qjs_next/quickjs/quickjs_runtime2.dart` | `package:flutter_qjs_next/flutter_qjs_next.dart` |
| `package:flutter_qjs_next/js_engine_pool.dart` | `package:flutter_qjs_next/flutter_qjs_next.dart` |
| `package:flutter_qjs_next/js_module_bundle.dart` | `package:flutter_qjs_next/flutter_qjs_next.dart` |
| `package:flutter_qjs_next/js_eval_result.dart` | `package:flutter_qjs_next/flutter_qjs_next.dart`（`JsEvalMode`；`JsEvalResult` 已移除） |
| `package:flutter_qjs_next/flutter_qjs_logger.dart` | `package:flutter_qjs_next/flutter_qjs_next.dart` |
| `package:flutter_qjs_next/web/web_apis.dart` | `package:flutter_qjs_next/flutter_qjs_next.dart` |
| `package:flutter_qjs_next/extensions/handle_promises.dart` | 已移除；请使用 `flutter_qjs_next.dart` 中的 `JsRuntime.awaitPromise(...)` |
| `package:flutter_qjs_next/quickjs/ffi.dart` | `package:flutter_qjs_next/diagnostics.dart`（或对于 `JsRef`、`JsInterruptHandle`、`JsInterruptReason`、`JsMemoryUsage`、`JsResourceUsage` 使用 `flutter_qjs_next.dart`） |

---

## 2. 已重命名的顶层符号

标记为 **Auto（`dart fix`）** 的符号会在切换导入后由 `dart fix --apply` 自动重写。

| 1.x 符号 | 2.0.0 符号 | 入口（entrypoint） | 迁移方式 |
|---|---|---|---|
| `JavascriptRuntime` | `JsRuntime` | `flutter_qjs_next.dart` | Auto（`dart fix`） |
| `QuickJsRuntime2` | `QuickJsRuntime` | `flutter_qjs_next.dart` | Auto（`dart fix`） |
| `IsolateQjs` | `JsIsolateRuntime` | `flutter_qjs_next.dart` | Auto（`dart fix`） |
| `JSError` | `JsError` | `flutter_qjs_next.dart` | Auto（`dart fix`） |
| `JSInvokable` | `JsInvokable` | `flutter_qjs_next.dart` | Auto（`dart fix`） |
| `JSRef` | `JsRef` | `flutter_qjs_next.dart` | Auto（`dart fix`，通过 `replacedBy` —— 同时会迁移仅导入 `diagnostics.dart` 文件中的 `JsRef`/`JSRef` 并自动添加主导入） |
| `JsEnginePool` | `JsRuntimePool` | `flutter_qjs_next.dart` | Auto（`dart fix`） |
| `JsEnginePoolConfig` | `JsRuntimePoolConfig` | `flutter_qjs_next.dart` | Auto（`dart fix`）—— 在直接 `1.6.x → 2.0.0` 升级时，`const JsEnginePoolConfig(...)` 会报告 `creation_with_non_type`，必须手动重命名（经由 `1.7.0` 的两步升级会自动修复） |
| `EngineResetMode` | `JsResetMode` | `flutter_qjs_next.dart` | Auto（`dart fix`） |
| `FlutterQjsLogger` | `JsLogger` | `flutter_qjs_next.dart` | Auto（`dart fix`） |
| `FlutterQjsLogLevel` | `JsLogLevel` | `flutter_qjs_next.dart` | Auto（`dart fix`） |
| `FlutterQjsLogHandler` | `JsLogHandler` | `flutter_qjs_next.dart` | Auto（`dart fix`） |
| `NativeHeapUsage` | `JsNativeHeapUsage` | `diagnostics.dart` | Auto（`dart fix`；在直接 `1.6.x → 2.0.0` 升级时需手动重命名 `const NativeHeapUsage(...)`） |
| `getJavascriptRuntime(...)` | `createJsRuntime(...)` | `flutter_qjs_next.dart` | 手动 —— 现在直接返回 `QuickJsRuntime`；移除了无操作的 `forceJavascriptCoreOnAndroid`、`xhr`、`extraArgs`；`timeout` → `callTimeout` |
| `JSEvalFlag`（`GLOBAL`、`MODULE`） | `JsEvalMode`（`global`、`module`） | `flutter_qjs_next.dart` | 手动 —— 类型安全枚举；如需原始 QuickJS 位掩码，请使用 `diagnostics.dart` 中的 `QuickJsRuntimeDiagnostics.evalRaw` |
| `JSTypedArrayType`（`UINT8`，…） | `JsTypedArrayKind`（`uint8`，…） | `diagnostics.dart` | 手动 —— 带 `bytesPerElement` 的类型安全枚举 |

---

## 3. 已移除的顶层符号

| 2.0.0 中已移除 | 原因与替代方案 |
|---|---|
| `JsEvalResult` | 替换为在 `eval()`、`evalBytecode()`、`evalJson()` 和 `JsModuleBundle.eval()` 上直接返回值并在出错时抛出 `JsError`。消除了每次调用时 `JsEvalResult` 包装对象的分配以及急切的 `.toString()` 序列化（避免对 `_JSObject` 句柄进行额外的 `jsToCString` FFI 调用，以及大型结果的 Dart 字符串化）。参见 `benchmark_results/2.0.0/`。 |
| `HandlePromises` 扩展（`enableHandlePromises`、`handlePromise`） | 替换为内置的 `JsRuntime.awaitPromise(value, {timeout})`。`enableHandlePromises()` 本就是无操作，直接删除即可。 |
| `FlutterJsPlatformEmpty` | 未使用的 `flutter_js` 桩；已移除。 |
| `IsolateFunction` | 内部跨 isolate 可调用包装器；现在为库私有（`_IsolateFunction`）。将句柄作为 `JsInvokable` 处理，并通过 `JsIsolateRuntime(hostFunctions: ...)` 或 `setHostFunctions(...)` 注册宿主回调。 |
| `normalizeJsMemoryLimit` | 内部辅助函数；现在为包私有。运行时在构造时会自动规范化 `memoryLimit`。 |
| `readBridgeStats()`（`Map<String, int>`） | 替换为 `diagnostics.dart` 中返回强类型 `JsBridgeStats` 的 `readBridgeStatsReport()`（带有 `.toMap()` 和 `.toJson()`）。 |

---

## 4. 各类的成员变更

### `JsRuntime` 与 `QuickJsRuntime`

| 1.x 成员 | 2.0.0 状态 | 替代方案 / 说明 |
|---|---|---|
| `evaluate(code, {sourceUrl, name, evalFlags})` | **已移除** | `eval(code, {sourceUrl, evalMode = JsEvalMode.global})` —— 直接返回 Dart 值并抛出 `JsError` |
| `evaluateAsync(code, {sourceUrl})` | **已移除** | `eval(code, ...)`（1.x 方法只是 `Future.value(evaluate(...))`），或使用 `JsIsolateRuntime.eval(...)` 获得真正的线程外异步执行 |
| `evaluateBytecode(bytes)` | **已移除** | `evalBytecode(bytes)` —— 直接返回 Dart 值并抛出 `JsError` |
| `evaluateAsyncBytecode(bytes)` | **已移除** | `evalBytecode(bytes)` |
| `evaluateJson(code, {sourceUrl})` | **已重命名**（`dart fix`） | `evalJson(code, {sourceUrl})`（即使结果为 `undefined` 也会排空待处理任务（job）） |
| `evaluateJsonBatch(exprs, {sourceUrl})` | **已重命名**（`dart fix`） | `evalJsonBatch(exprs, {sourceUrl})`（可安全处理以 `//` 行注释结尾的表达式） |
| `handlePromise(res, {timeout})` | **已移除** | `awaitPromise(value, {timeout})`（内置于 `JsRuntime`） |
| `reinitialize()` | **已重命名**（`dart fix`） | `hardReset()` |
| `getEngineInstanceId()` | **已移除** | `engineInstanceId` 属性 getter |
| `setupBridge(name, fn)` | **已移除** | `onMessage(name, fn)` —— 返回 `bool`（若已注册则返回 `false`）；使用 `removeChannel(name)` 注销单个通道 |
| `JsRuntime.channelFunctionsRegistered` | **已私有化** | 实例作用域的 `hasChannel(name)`、`removeChannel(name)`，以及只读 `Set<String> get registeredChannels` |
| `sendMessage({channelName, args, uuid})` | **已移除** | 不安全的字符串求值（eval）辅助方法；请使用 `onMessage` 桥接或 `JsInvokable.invoke` |
| `callFunction(Pointer, Pointer)` | **已移除** | 使用 `JsInvokable.invoke(...)`（从 `JsRuntime` 中移除 `dart:ffi`） |
| `convertValue<T>(res)` / `jsonStringify(res)` | **已移除** | 直接对 `eval(...)` 的结果做类型转换，或使用 `jsonEncode(eval(...))` |
| `setInspectable(bool)` | **已移除** | 无操作的旧版方法 |
| `localContext` / `dartContext` | **已移除** | 将应用状态存储在你自己的 Dart 对象中 |
| `JsRuntime.debugEnabled` | **已移除** | `JsLogger.level = JsLogLevel.debug`（注意第 5 节中更广的作用范围） |
| `QuickJsRuntime(timeout: ms)` / `.timeout` | **已移除** | `QuickJsRuntime(callTimeout: Duration(...))` / `.callTimeout` |
| `QuickJsRuntime.stackSize` / `.memoryLimit` | **已加固** | 现在为 `final int`（规范化后的非空值） |
| `QuickJsRuntime.port` | **已私有化** | 使用 `QuickJsRuntime.stopDispatch()` 停止活动中的 `dispatch()` 循环而无需释放（dispose）（`close()` 和 `hardReset()` 也会干净地停止它）；`QuickJsRuntimeDiagnostics`（`diagnostics.dart`，`@visibleForTesting`）上的 `debugEventLoopPort` 在读取时惰性创建端口，在 `stopDispatch()` / `close()` / `hardReset()` 后返回新端口，在 `dispose()` 后抛出 `StateError` |
| `QuickJsRuntime.debugReferenceCount` | **已移动** | `diagnostics.dart` 中 `QuickJsRuntimeDiagnostics` 上的扩展 getter |
| `init()`、`createWebNatives()`、`initChannelFunctions()`、`releaseHostCaches()`、`disposeChannelFunctions()` | **已私有化** | 参见下文第 4a 节（`JsRuntime` 现在是 `abstract interface class JsRuntime`） |

#### 4a. 在 2.0.0 中被私有化的未弃用 1.x 子类化钩子

> [!IMPORTANT]
> 以下 `JavascriptRuntime` / `QuickJsRuntime2` 上的五个 protected/internal 生命周期方法在 `1.7.0` 中**未**标注 `@Deprecated`，因此重写它们的自定义子类在 `1.7.0` 上可以正常编译，但在 `2.0.0` 上将编译失败：
> - `init()`
> - `createWebNatives()`
> - `initChannelFunctions()`
> - `releaseHostCaches()`
> - `disposeChannelFunctions()`

在 `2.0.0` 中，`JsRuntime` 是由 `QuickJsRuntime` 实现的公共引擎契约——它不是供第三方进行运行时装配的基类。Web API 安装和 `sendMessage` 通道设置私有地存在于 `QuickJsRuntime` 内部。

- **在应用代码中扩展运行时行为：** 优先使用包装 `QuickJsRuntime` 的组合方式，通过 `onMessage(...)` 注册 Dart 桥接，并通过 `JsWebApis` 配置平台全局对象。
- **编写单元测试的 fake 或 spy：** 使用 `implements JsRuntime`（或者仅在需要重写 `executePendingJob` 等公共 `JsRuntime` 方法时扩展 `QuickJsRuntime`）。

### `JsIsolateRuntime`（原 `IsolateQjs`）

| 1.x 成员 | 2.0.0 状态 | 替代方案 / 说明 |
|---|---|---|
| `evaluate(code, {name, evalFlags, moduleSources})` | **已移除** | `eval(code, {sourceUrl, evalMode = JsEvalMode.global, moduleSources})` |
| `evaluateBundleEntry({moduleSources})` | **已重命名**（`dart fix`） | `evalBundleEntry({moduleSources})` |
| `readResourceUsage()` | **已重命名**（`dart fix`） | `getResourceUsage()`（同步、O(1)、非阻塞） |
| `memoryUsage()` | **已重命名**（`dart fix`） | `getMemoryUsage()`（异步、带外） |
| `timeout:` / `.timeout` | **已移除** | `callTimeout: Duration(...)` / `.callTimeout` |
| `stackSize` / `memoryLimit` | **已加固** | 现在为规范化后的非空 `final int`（与 `QuickJsRuntime` 一致；构造参数仍接受 `int?`） |
| `close()` | **已变更** | 现在返回非空 `Future<void>`（原为 `Future<dynamic>?`）；未运行或终止后为幂等且无操作 |
| *（新增）* `evalJson(code, {sourceUrl})` | **已添加** | 在 worker 中求值，跨 isolate 传输单个 JSON 字符串，并在调用方 isolate 上解码一次（仅同步 JSON —— 不接受 `moduleSources`/`evalMode`，也不等待 Promise） |
| *（新增）* `evalJsonBatch(expressions, {sourceUrl})` | **已添加** | 在一次跨 isolate 的 JSON 往返中求值多个可 JSON 序列化的表达式 |
| *（新增）* `runGC()` | **已添加** | 在 worker isolate 内触发一次 QuickJS GC 过程（未启动 / 正在关闭 / 已终止时为无操作） |
| *（新增）* `webApis:` 构造参数 | **已添加** | 支持所有 `JsWebApis` 预设/模块，以及带宿主桥接 `allowUrl` 的 `fetch`（自定义 `JsFetchOptions.handler` 会抛出 `ArgumentError`） |
| *（新增）* `hostFunctions:` 构造参数 | **已添加** | 在 `close()` + 重新打开过程中自动保留并重新绑定（不同于按会话的 `setHostFunctions(...)`） |
| *（新增）* `dispose({grace})` | **已添加** | `terminate({grace})` 的终态别名 —— 无法重新打开（不同于 `close()`，后者允许后续 `eval()` 重新创建 worker） |

#### <a id="jsruntime--quickjsruntime-vs-jsisolateruntime-capability-matrix"></a>JsRuntime / QuickJsRuntime 与 JsIsolateRuntime 能力矩阵

| 能力 | `QuickJsRuntime`（`JsRuntime`） | `JsIsolateRuntime` |
|---|---|---|
| 执行线程 | 调用方 isolate（同步） | 专用后台 Dart `Isolate`（异步） |
| `eval` / `evalJson` / `evalJsonBatch` | 同步（`evalJson` 仅同步 JSON） | `Future`（`eval` 接受 `moduleSources`/`evalMode` 并等待 Promise；`evalJson*` 传输单个 JSON 字符串，不等待 Promise，也不接受 `moduleSources`） |
| `evalBytecode` / `compile` / `registerModuleBytecode` | 支持 | 使用 `bundle: JsModuleBundle` + `evalBundleEntry()` |
| Promise | `awaitPromise(val, {timeout})` 或 `dispatch()` / `stopDispatch()` | 由 `eval` / `evalBundleEntry` 自动等待 |
| 宿主桥接 | `onMessage(channel, fn)`（JS 中为 `sendMessage`） | `hostFunctions:` / `setHostFunctions(...)`（一次性注入） |
| Web API（`webApis:`） | 完整支持，包括自定义 `JsFetchOptions.handler` | 完整支持，包括宿主桥接 `allowUrl`；自定义 `handler` 抛出 `ArgumentError` |
| 限制与取消 | `callTimeout`、`memoryLimit`、`stackSize`、共享 `JsInterruptHandle` | 另有 `wallDeadline`、`executionBudget`、`interrupt([reason])` |
| 指标与 GC | `runGC()`、`getMemoryUsage()`、`getResourceUsage()` | `await runGC()`、`await getMemoryUsage()`、同步 `getResourceUsage()` |
| 重置 / 拆除 | `softReset()`、`hardReset()`、`close()`（可重新打开）、`dispose()`（终态） | `close()`（可重新打开）、`terminate()` / `dispose()`（终态） |

### `JsError`（原 `JSError`）与 `JsErrorCode`

| 变更 | 1.x | 2.0.0 |
|---|---|---|
| 类型层次结构 | 未实现 `Exception`（直到 1.7.0） | `implements Exception` —— 可同时被 `on JsError` 和 `on Exception` 捕获 |
| 可变性 | 可变字段（`err.message = ...` 等） | 全部 5 个字段（`message`、`stack`、`code`、`category`、`interruptReason`）均为 **`final`**；setter 已移除 |
| 构造与克隆 | 仅位置构造函数 | 位置构造函数 `JsError(...)`、命名构造函数 `JsError.structured(message: ..., ...)`，以及不可变的 `copyWith(..., clearCode:, clearCategory:, clearInterruptReason:)` |
| 机器可读错误码 | 原始字符串 | `JsErrorCode` 常量（`cancelled`、`moduleNotFound`、`isolateExited`、`isolateSpawnFailed`、`isolateInitFailed`、`isolateError`） |

### `JsRuntimePool` 与 `JsRuntimePoolConfig`（原 `JsEnginePool*`）

| 1.x 成员 | 2.0.0 状态 | 替代方案 |
|---|---|---|
| `JsRuntimePool.withEngine(...)` | **已重命名**（`dart fix`） | `JsRuntimePool.withRuntime(...)` |
| `JsRuntimePool.idleEngines` | **已重命名**（`dart fix`） | `JsRuntimePool.idleRuntimes` |
| `timeout:` / `.timeout` | **已移除** | `callTimeout: Duration(...)` / `.callTimeout` |
| `resetOnRelease:` / `.resetOnRelease` | **已移除** | `resetMode: JsResetMode.hard`（多租户隔离建议使用 `JsResetMode.soft`） |

### `JsInterruptHandle`

| 1.x 成员 | 2.0.0 状态 | 替代方案 / 说明 |
|---|---|---|
| `readResourceUsage()` | **已重命名**（`dart fix`） | `getResourceUsage()` |
| `setDeadlineIn(delay)` / `resetBudget(budget)` | **行为修复** | 正的亚毫秒时长现在会向上舍入到 `1 ms`（与 `callTimeout` 一致），而不是截断为 `0`（禁用） |
| `address`、`fromAddress(int)`、`attachToRuntime(Pointer)`、`detachFromRuntime(Pointer)` | **已私有化** | 仅内部 FFI 辅助方法；将 `JsInterruptHandle` 直接传递给 `QuickJsRuntime(interruptHandle: ...)` 或 `createJsRuntime(interruptHandle: ...)` |

### `JsModuleBundle`、`JsRef`、`JsInvokable` 与 `JsTypedArrayTransfer`

| 1.x 成员 | 2.0.0 状态 | 替代方案 / 说明 |
|---|---|---|
| `JsModuleBundle.evaluate(runtime)` | **已移除** | `JsModuleBundle.eval(runtime)`（直接返回值 / Promise `Future`，抛出 `JsError`） |
| `JsRef.runtimeRefId` / `JsRef.destroy()` | **已加固** | `runtimeRefId` 已私有化；`destroy()` 标记为 `@protected`（请改用 `dispose()` 或 `free()`） |
| `JsInvokable.free()` | **保留** | 优先使用 `JsInvokable.dispose()`（`JsRef.free()` 的引用计数别名，与 `dup()` 配对） |
| `JsTypedArrayTransfer.allocate({byteLength, type})` | **已移除** | `JsTypedArrayTransfer.of(JsTypedArrayKind kind, int elementCount)`（`diagnostics.dart`）—— **是元素个数，不是字节数！** |
| `JsTypedArrayTransfer.type`（`int`） | **已移除** | `JsTypedArrayTransfer.kind`（`JsTypedArrayKind`） |
| `JsTypedArrayTransfer.transferred` | **已重命名**（`dart fix`） | `JsTypedArrayTransfer.isTransferred` |
| `JsTypedArrayTransfer(ptr, byteLength, int type)` | **已变更** | `JsTypedArrayTransfer(ptr, byteLength, JsTypedArrayKind kind)` |

> [!WARNING]
> **`JsTypedArrayTransfer.allocate` → `JsTypedArrayTransfer.of` 的单位变化：**
> 在 `1.x` 中，`JsTypedArrayTransfer.allocate(byteLength: N, type: ...)` 接受的是**字节长度**。
> 在 `2.0.0` 中，`JsTypedArrayTransfer.of(kind, elementCount)` 接受的是**元素个数**，并分配 `elementCount * kind.bytesPerElement` 个字节。
>
> 对于单字节类型（`uint8`、`int8`、`uint8Clamped`），数值恰好一致，**但对于多字节类型（`int16`、`uint16`、`float16`、`int32`、`uint32`、`float32`、`float64`、`bigInt64`、`bigUint64`），直接传入原始 `byteLength` 会悄无声息地分配多出 `2×` 到 `8×` 的内存！** 请除以 `kind.bytesPerElement`（例如，`4096` 字节的 `Float64Array` 是 `512` 个元素：`JsTypedArrayTransfer.of(JsTypedArrayKind.float64, 512)`）。

---

## 5. 行为与语义变更（`1.6.x` → `2.0.0`）

除了编译期的重命名之外，从 `1.6.x` 升级时请检查以下运行时的行为差异：

1. **`JsError` 现在 `implements Exception`** *（引入于 1.7.0）*：
   - 在 `1.6.x` 中，`JSError` 未实现 `Exception`，因此 `catch (e)` 可以捕获它，而 `on Exception catch (e)` 会漏过它。
   - 在 `2.0.0` 中，`on Exception catch (e)` **会捕获 `JsError`**。如果你在 JS 调用上方有一个宽泛的 `on Exception` 处理器，并希望单独处理 `JsError`，请把 `on JsError` 放在 `on Exception` 之前。
2. **`JsRuntime.debugEnabled` → `JsLogger.level = JsLogLevel.debug`**：
   - 旧的 `JavascriptRuntime.debugEnabled` 布尔值只控制冗长的 `handlePromise` 打印。设置 `JsLogger.level = JsLogLevel.debug` 会启用包级全局的调试日志（包括 JS `console.debug` 和原生诊断）。在生产环境的热路径中请保持 `JsLogLevel.warning` 或 `JsLogLevel.error`。
3. **移除 `JsEvalResult.stringResult`**：
   - `eval(...)` 直接返回转换后的 Dart 值，而不是 `JsEvalResult(rawResult, stringResult)`。如果你的代码之前依赖 `.stringResult`，请显式调用 `value.toString()`（或 `jsonEncode(value)` / `evalJson(...)`）。
4. **`JsInvokable.dispose()` 是引用计数的**：
   - `JsInvokable.dispose()` 委托给 `JsRef.free()`，将引用计数减一，并在计数低于零时释放原生句柄。如果你调用过 `dup()` 以保留额外引用，请为每个 `dup()` 配对一个对应的 `dispose()` / `free()`。
5. **`QuickJsRuntime.port.close()` → `QuickJsRuntime.stopDispatch()`**：
   - 现在通过 `js.stopDispatch()` 来停止正在运行的 `dispatch()` 循环而无需释放运行时，而不是访问私有端口。内部事件循环 `ReceivePort` 在调用 `dispatch()` 时惰性创建，并由 `stopDispatch()`、`close()` 和 `dispose()` 自动关闭。
6. **`JsRef` 提升至 `flutter_qjs_next.dart`**：
   - 你不再需要仅仅为了调用 `JsRef.freeRecursive(...)`、`JsRef.dupRecursive(...)` 或检查 `value is JsRef` 而导入 `package:flutter_qjs_next/diagnostics.dart`。
7. **`awaitPromise(value, timeout: ...)` 不会取消 JS 执行**：
   - 当 `timeout` 到期时，`awaitPromise` 会立即取消其 4 ms 的任务（job）泵 `Timer`，并以 `TimeoutException` 完成 Dart `Future`，但底层的 JS Promise 或宿主计时器不会被自动中止。请搭配 `JsInterruptHandle.cancel()` 或 `JsIsolateRuntime.interrupt()` 来取消 JS 工作。
8. **亚毫秒截止时间 / 预算向上舍入**：
   - 传递给 `callTimeout`、`JsInterruptHandle.setDeadlineIn`、`JsInterruptHandle.resetBudget`、`JsIsolateRuntime.wallDeadline` 或 `JsIsolateRuntime.executionBudget` 的短于 `1 ms` 的正时长现在会一致地向上舍入到 `1 ms`，而不是截断为 `0`（此前会悄无声息地禁用限制）。
9. **`hardReset()` 会停止活动中的 `dispatch()` 循环**：
   - `hardReset()` 委托给 `close()`，而 `close()` 现在会调用 `stopDispatch()` 以防止泄漏 `ReceivePort`。`softReset()` 会保留相同的 `JSRuntime` 和事件循环端口不变。如果你在配置为 `JsResetMode.hard` 的池化运行时上运行 `dispatch()`，请在 `release()` 后重新启动 `dispatch()`，或切换到 `JsResetMode.soft`。在循环已处于活动状态时并发调用 `dispatch()` 会抛出 `StateError`，且不会干扰正在运行的循环。
10. **Dart 3 类修饰符与 `evalJson` 的 Promise 语义**：
    - `JsRuntime` 现在是 `abstract interface class JsRuntime`（测试 fake 使用 `implements JsRuntime`），并且不可变的数据/配置/句柄类（`JsError`、`JsInterruptHandle`、`JsMemoryUsage`、`JsResourceUsage`、`JsNativeHeapUsage`、`JsBridgeStats`、`JsRuntimePoolConfig`、`JsModuleBundle`、`JsWebApis`、`JsWebModule`、`JsFetchOptions`、`JsFetchRequest`、`JsFetchResponse`、`JsTypedArrayTransfer`）均为 `final class`。
    - `evalJson()` 使用原生 `JSON.stringify` 而不等待 Promise，因此 JS `Promise` 会序列化为空的 `Map`（`{}`），而不是 `null`。每当求值异步代码时请使用 `eval()`（在 `QuickJsRuntime` 上还需加上 `awaitPromise()`）。另请注意，`autoExecutePendingJobs` 会在 `eval*` 之后排空微任务，而不是在 `JsInvokable.invoke()` 之后。

---

## 6. 迁移前 / 迁移后代码示例

### 基本求值（eval）与错误处理

```dart
// Before (1.6.x)
import 'package:flutter_qjs_next/flutter_qjs.dart';

final js = getJavascriptRuntime(timeout: 3000);
final r = js.evaluate('JSON.parse(input)');
if (r.isError) {
  print('Error: ${r.stringResult}');
} else {
  print(r.rawResult);
}
js.dispose();
```

```dart
// After (2.0.0)
import 'package:flutter_qjs_next/flutter_qjs_next.dart';

final js = createJsRuntime(callTimeout: const Duration(seconds: 3));
try {
  final value = js.eval('JSON.parse(input)');
  print(value);
} on JsError catch (e) {
  print('Error (${e.code}): ${e.message}');
} finally {
  js.dispose();
}
```

### Promise、`dispatch()` 与 `stopDispatch()`

```dart
// Before (1.6.x)
final pending = await js.evaluateAsync('fetchSomething()');
js.executePendingJob();
final done = await js.handlePromise(pending, timeout: const Duration(seconds: 5));
if (done.isError) throw StateError(done.stringResult);
final data = done.rawResult;
```

```dart
// After (2.0.0)
final data = await js.awaitPromise(
  js.eval('fetchSomething()'),
  timeout: const Duration(seconds: 5),
);

// Or when running a long-lived dispatch() loop on QuickJsRuntime:
final loop = js.dispatch();
// ... later, stop the loop without disposing the runtime:
js.stopDispatch();
await loop;
```

### ES 模块与模块包

```dart
// Before (1.6.x)
final started = js.evaluate(
  "import { v } from './lib.js'; globalThis.out = v;",
  name: 'entry.js',
  evalFlags: JSEvalFlag.MODULE,
);
await js.handlePromise(started);
await js.handlePromise(bundle.evaluate(js));
```

```dart
// After (2.0.0)
await js.awaitPromise(
  js.eval(
    "import { v } from './lib.js'; globalThis.out = v;",
    sourceUrl: 'entry.js',
    evalMode: JsEvalMode.module,
  ),
);
await js.awaitPromise(bundle.eval(js));
```

### 多租户池与通道检查

```dart
// Before (1.6.x)
final pool = JsEnginePool(
  maxSize: 4,
  config: const JsEnginePoolConfig(
    timeout: 2000,
    resetOnRelease: true,
  ),
);
final hasCh = JavascriptRuntime.channelFunctionsRegistered[js.getEngineInstanceId()]
    ?.containsKey('log') ?? false;
```

```dart
// After (2.0.0)
final pool = JsRuntimePool(
  maxSize: 4,
  config: const JsRuntimePoolConfig(
    callTimeout: Duration(seconds: 2),
    resetMode: JsResetMode.soft, // or JsResetMode.hard
  ),
);
final hasCh = js.hasChannel('log');
```

### Worker isolate（`JsIsolateRuntime`）

```dart
// Before (1.6.x)
final qjs = IsolateQjs(timeout: 2000, bundle: bundle);
qjs.setHostFunctions({'add': (int a, int b) => a + b});
await qjs.evaluateBundleEntry();
final res = await qjs.evaluate('add(1, 2)');
final live = qjs.readResourceUsage();
final mem = await qjs.memoryUsage();
await qjs.terminate();
```

```dart
// After (2.0.0)
final qjs = JsIsolateRuntime(
  callTimeout: const Duration(seconds: 2),
  bundle: bundle,
  hostFunctions: {'add': (int a, int b) => a + b},
  webApis: JsWebApis.standard(
    fetch: JsFetchOptions(allowUrl: (uri) => uri.host == 'api.example.com'),
  ),
);
await qjs.evalBundleEntry();
final res = await qjs.eval('add(1, 2)');
final json = await qjs.evalJson('({ total: 42 })');
await qjs.runGC();
final live = qjs.getResourceUsage();
final mem = await qjs.getMemoryUsage();
await qjs.dispose(); // terminal (alias of terminate()); use close() to allow reopen
```

### 诊断与 TypedArray 传输（多字节元素个数示例）

```dart
// Before (1.6.x) — 512 Float64 elements = 4096 bytes
import 'package:flutter_qjs_next/quickjs/ffi.dart';

final xfer = JsTypedArrayTransfer.allocate(
  byteLength: 4096,
  type: JSTypedArrayType.FLOAT64,
);
final stats = readBridgeStats();
print(stats['allocCalls']);
```

```dart
// After (2.0.0) — pass elementCount (512), NOT byteLength (4096)!
import 'package:flutter_qjs_next/diagnostics.dart';

final xfer = JsTypedArrayTransfer.of(JsTypedArrayKind.float64, 512);
assert(xfer.byteLength == 4096);
final stats = readBridgeStatsReport();
print(stats.allocCalls);
```

---

## 7. 迁移后验证清单

1. 如果是从 `1.6.x` 直接升级到 `2.0.0`，请 grep 是否仍有残留的 `const JsEnginePoolConfig(` 或 `const NativeHeapUsage(` 调用（`dart fix` 无法重写已移除类的 `const` 调用）。
2. `flutter analyze` 在你的项目范围内报告 **0 issues**。
3. 不再存在对 `flutter_qjs.dart`、`quickjs/ffi.dart` 或其他已移除的 1.x barrel 的导入。
4. 每个 `eval()`、`evalBytecode()`、`evalJson()` 和 `awaitPromise()` 调用都通过 `try / on JsError` 处理 `JsError`（并在需要单独处理时将 `on JsError` 放在 `on Exception` 之前）。
5. 每个迁移后的 `JsTypedArrayTransfer.of(kind, elementCount)` 调用传入的都是**元素个数**，而不是字节长度。
6. 所有你拥有的 `JsInvokable` 句柄都调用了 `dispose()`，所有你拥有的运行时/池都调用了 `dispose()`。
7. 使用 `flutter test` 运行你的测试套件。
