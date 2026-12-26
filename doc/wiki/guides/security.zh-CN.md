# 安全

[English](security.md) · **简体中文**

QuickJS 是一个完整的语言运行时。**flutter_qjs_next 不是完整的沙箱。** 能力控制、资源限制以及你暴露哪些宿主 API 都由你负责。

## 威胁模型（典型情况）

| 资产 | 不可信 JS 运行时的风险 |
|------|------------------------|
| CPU / UI 卡顿 | 无限循环、大量分配 |
| 内存 | 大型堆、大量运行时 |
| 宿主机密 | 返回令牌、文件、网络访问的桥接通道 |
| 其他租户 | 在不重置的情况下复用引擎会共享 `globalThis` |

## 不可信脚本的推荐默认值

```dart
final js = createJsRuntime(
  callTimeout: const Duration(seconds: 2), // wall-clock interrupt; null/Duration.zero = off
  memoryLimit: 64 * 1024 * 1024,           // default already 64 MiB; avoid 0 (unlimited)
  stackSize: 1024 * 1024,
);
```

- 对第三方或用户编辑的脚本，优先设置**为正的 `callTimeout`**。它作用于每个最外层调用；如需跨 `await` / 宿主调用的累积限制，请使用
  `JsIsolateRuntime(executionBudget: ...)`（或 `wallDeadline:`），并用
  `interrupt()` / `terminate()` 实现宿主驱动的取消。QuickJS 的解释器、JS 字节码调用入口、regexp、解析器/分词器（包括字符串/模板字面量）、JSON 解析/字符串化以及 BigInt（`pow` / `toString`）都会轮询原生中断处理器。一旦被中断，中断计数器保持武装状态（`1`），因此 `try { ... } catch {}` 处理器或后续续体无法在被中止前再领取 10,000 条免费指令，并且 `JsIsolateRuntime.interrupt()` / `wallDeadline` 也会中止未完成的纯 JS Promise 和 Web API 定时器。
- `evalJson` 直接调用 QuickJS 原生 C 接口 `JS_JSONStringify` 而非查找 `globalThis.JSON`，因此修改或删除 `globalThis.JSON` 的不可信脚本无法劫持结果序列化（返回对象上的标准 ECMA-262 `toJSON` 方法与属性 getter 仍会在当前中断/超时预算下执行）。
- 除非有实测理由需要调高，否则保持**默认 `memoryLimit`**。  
- 将 `memoryLimit` 视为每个运行时的 QuickJS 堆预算，而不是进程 RSS 上限。使用多个引擎时，需要单独考虑总预算和池开销。
- Web API 需要自己的堆：默认 `core` 模块约 **320 KiB**，`JsWebApis.standard()` 约 **1 MiB**。只安装你需要的模块，或者使用 `const JsWebApis.none()` 获得裸引擎。
- 在租户之间优先使用 **`JsRuntimePool` 配合 `resetMode: JsResetMode.soft`（或 `JsResetMode.hard`）**——池默认是热复用（`JsResetMode.none`），这在多租户场景下不安全。

## 能力控制

- **不要**注册以脚本可以猜到的名字暴露特权宿主操作的桥接。  
- 校验并授权每一个 `onMessage` 载荷。  
- **Web API 模块是功能划分，不是权限模型。** 选择模块控制存在哪些 API 及其开销；它并不沙箱化任何东西。宿主访问由你传入的对象（`JsFetchOptions`、桥接、`onMessage` 处理器）以及 `memoryLimit` / `callTimeout` 决定。
- **除非你主动请求，网络是关闭的。** 只有当运行时以 `webApis: JsWebApis(fetch: JsFetchOptions(...))` 构建时才存在 `fetch`；没有该配置对象就无法安装它。启用时，请设置 `allowUrl`（对第一个 URL **以及每一次重定向跳转**都进行检查，包括在 `JsIsolateRuntime` 上），保持 `maxResponseBytes` 有限，并考虑使用自定义 `handler`（isolate 内）通过你自己的 HTTP 栈路由。参见 [Web API](../api/web-apis.zh-CN.md)。
- 其他模块不打开套接字或文件，但有些会触及宿主：`core` 调度 Dart 定时器、将 `console` 输出写入 `JsLogger` 并读取系统随机源；`navigator` 报告配置的 User-Agent。`const JsWebApis.none()` 不安装其中任何一个。
- 模块加载（`moduleHandler`）返回你提供的源码；将请求的模块名视为不可信输入。

## 限制**不能**提供什么

| 控制项 | **不**意味着 |
|--------|--------------|
| `allowUrl` | 防止恶意 *handler*、DNS 重绑定，或通过你允许的宿主实施 SSRF |
| `callTimeout` / `executionBudget` | 在任意宿主/原生回调下的完全公平；仅 `callTimeout` 是每次外层调用，不跨异步块累积 |
| `memoryLimit` | Dart 堆、Flutter 内存、进程 RSS 或所有桥接分配的上限 |
| 字节码 | 代码的完整性或真实性 |
| 分离的运行时 | 宿主进程或操作系统凭据的隔离 |

## 生命周期卫生

- 始终 `dispose()` 你自己拥有的运行时。  
- 销毁你创建的 `JsInvokable` 句柄（`fn.dispose()`）。  
- 在 `pool.release` 之后不要继续使用引擎。  
- 在 `softReset()` / `hardReset()` 之后，重新注册你仍需要的任何应用通道。

## 求值（eval）安全

当桥接可以传递数据时，避免用不可信字符串构造 JS 源码。出于此原因，旧有的 Dart 侧 `sendMessage(channelName:, args:)` 字符串求值辅助函数已在 `2.0.0` 中移除。

对于硬性的进程级内存边界，进程内运行时或 Dart isolate 是不够的：请使用由操作系统内存策略管理、单独管理的辅助进程。这要复杂得多，且 `memoryLimit` 不提供这种能力。

## 报告问题

有关受支持的版本、`v1.x` 生命支持末尾说明与安全漏洞私密报告流程，请参见仓库根目录的[安全策略（`SECURITY.zh-CN.md`）](https://github.com/NanCunChild/flutter_qjs_next/blob/main/SECURITY.zh-CN.md)（[English](https://github.com/NanCunChild/flutter_qjs_next/blob/main/SECURITY.md)）。请勿通过公开 GitHub Issue 披露未修复的安全漏洞。
