# Web API（WinterTC 子集）

[English](web-apis.md) · **简体中文**

`flutter_qjs_next` 会向每个 JS 上下文安装 Web 平台 API 的一个子集。它**不是**符合 WinterTC 的运行时：QuickJS 没有 `WebAssembly`，而 Minimum Common API 要求必须有它。

设计说明：`doc/design/2026-09-13-web-apis.md`。面向任务的演练（选择哪些模块、带策略的 `fetch`、从 1.4 升级）：
[配方：选择 Web API](../recipes/choosing-web-apis.zh-CN.md)。

## 模块

Web API 按模块安装。你指定想要的模块，运行时会按依赖顺序安装它们的**依赖闭包**。某个模块需要从另一个模块获得什么，是该模块自己的事，不是你需要操心的事。

模块是**功能性**划分，而不是权限划分：它们让上下文只为它用到的 API 付费。省略某个模块不是沙箱，而且除 `fetch` 之外的模块也会接触宿主（`core` 有定时器、`console` 和系统随机源；`navigator` 报告配置的用户代理）。脚本可以在堆之外做什么，由 `JsFetchOptions` 等宿主对象以及 `memoryLimit` / `callTimeout` 设定；见[安全](../guides/security.zh-CN.md)。

**可选**依赖绝不会代表某个模块被安装。如果你无论如何都安装了它们，它们会排在前面，并且所列功能会出现。

| 模块 | 依赖 | 可选 | 全局对象 |
|---|---|---|---|
| `core` | — | — | `setTimeout` / `clearTimeout` / `setInterval` / `clearInterval`, `queueMicrotask`, `reportError`, `console`, `performance`, `structuredClone`, `atob` / `btoa`, `DOMException`, `crypto.getRandomValues` / `crypto.randomUUID` |
| `events` | `core` | — | `Event`, `CustomEvent`, `EventTarget`, `AbortController`, `AbortSignal` |
| `encoding` | `core` | — | `TextEncoder`, `TextDecoder` |
| `url` | `core` | — | `URL`, `URLSearchParams` |
| `crypto` | `core` | — | `crypto.subtle`, `SubtleCrypto`, `CryptoKey` |
| `navigator` | `core` | — | `Navigator`, `navigator` |
| `streams` | `core`, `events` | `encoding` → `TextEncoderStream`, `TextDecoderStream` | `ReadableStream`, `WritableStream`, `TransformStream`, 以及各种排队策略 |
| `blob` | `core` | `streams` → `Blob.prototype.stream()` | `Blob`, `File`, `FormData` |
| `http` | `core`, `url`, `events`, `streams` | `blob` → 在 `Request` / `Response` 上提供 `blob()` / `formData()`，以及 `Blob` 和 `FormData` 请求体/响应体 | `Headers`, `Request`, `Response` |
| `fetch` | `core`, `http`, `events`, `streams` | — | `fetch` — **需要 `JsFetchOptions`**，见下文 |

```dart
// Presets.
const JsWebApis.none();       // nothing at all: plain ECMAScript
const JsWebApis();            // core only (the default)
const JsWebApis.standard();   // every module except fetch
JsWebApis.standard(fetch: JsFetchOptions(...));

// Or name what you need; dependencies come along.
const JsWebApis(modules: {JsWebModule.url});   // core + url, 224 KiB
const JsWebApis(modules: {JsWebModule.http});  // pulls url, events and streams;
                                               // add blob for blob()/formData()
```

`createJsRuntime(webApis: ...)`、`QuickJsRuntime(webApis: ...)`、
`JsRuntimePoolConfig(webApis: ...)` 和 `JsIsolateRuntime(webApis: ...)` 都
接受同一个对象。`JsWebApis.resolvedModules` 返回有序闭包，
`installs(module)` 回答某个模块是否最终包含在其中。

### `fetch` 需要其宿主配置

`fetch` 不能仅靠名字启用：只有当——且仅当——你传入 `JsFetchOptions` 时它才会被安装，`JsFetchOptions` 携带网络策略
（`allowUrl`、`maxResponseBytes`、`handler`、…）。

```dart
JsWebApis(modules: {JsWebModule.fetch})              // ArgumentError
JsWebApis(fetch: JsFetchOptions(...))                // fetch + its closure, no blob
JsWebApis.standard(fetch: JsFetchOptions(...))       // everything
```

`JsWebModule.fetch.hostConfig` 指明该对象（`'JsFetchOptions'`）；对于其他每个模块，它是 `null`。

仅 `JsWebApis(fetch: ...)` 不会安装 `blob`，因此 `response.blob()` 和
`response.formData()` 不会存在；请添加 `JsWebModule.blob` 或使用 `standard`。
没有 `JsFetchOptions`，引擎就完全没有网络。

### `JsIsolateRuntime` 支持（自 1.7.0 起）

`JsIsolateRuntime(webApis: ...)` 支持所有预设、模块集合和 `fetch`：

- 模块名称和标量 `JsFetchOptions` 字段（`userAgent`、`maxResponseBytes`、`maxRedirects`、`connectionTimeout`）会通过 `Isolate.spawn` 发送。
- 由于 `WebApiHost` **按 isolate** 缓存已编译的 Web API 字节码，每个新生成的 worker isolate 都会在首次初始化时编译一次它选定的 Web API 模块（每个 worker isolate 支付一次编译成本，不跨 isolate 共享）。
- `JsFetchOptions.allowUrl` 会异步桥接回宿主 isolate（在生成它的 isolate 上针对初始 URL 和每次重定向跳转调用，在 `close()` 和 worker 重建后仍然存在，并遵循取消/拆除语义）。
- 自定义 `JsFetchOptions.handler` 回调不能跨 isolate，且会在 `JsIsolateRuntime` 构造函数中同步抛出 `ArgumentError`。

## 每个模块的开销

在 Linux x64（debug 构建）上按引擎测量：`heap` 是构造后的
`getMemoryUsage().memoryUsedSize`，`own` 是该模块在自身依赖之上新增的部分，而 `create` 是包含安装过程的引擎构造耗时。

| 已安装模块 | own | heap | create |
|---|---|---|---|
| *(`JsWebApis.none()`)* | — | 77 KiB | 0.22 ms |
| `core` | 84 KiB | 161 KiB | 0.90 ms |
| `+ navigator` | 3 KiB | 163 KiB | 0.84 ms |
| `+ encoding` | 7 KiB | 167 KiB | 0.89 ms |
| `+ crypto` | 22 KiB | 181 KiB | 0.95 ms |
| `+ events` | 30 KiB | 190 KiB | 1.04 ms |
| `+ url` | 64 KiB | 224 KiB | 1.09 ms |
| `+ events, encoding, streams` | 89 KiB | 286 KiB | 1.45 ms |
| `+ …, blob` | 23 KiB | 310 KiB | 1.53 ms |
| `+ …, url, http` | 51 KiB | 425 KiB | 2.10 ms |
| `JsWebApis.standard()` | — | 451 KiB | 2.28 ms |
| `JsWebApis.standard(fetch: …)` | 8 KiB | 459 KiB | 2.35 ms |

选择一个模块只会安装其必需的闭包；可选模块不计算在内：

| 已选择 | 已安装 | heap | create |
|---|---|---|---|
| `{blob}` | `core`, `blob` | 183 KiB | 0.98 ms |
| `{streams}` | `core`, `events`, `streams` | 279 KiB | 1.50 ms |
| `{http}` | `core`, `url`, `events`, `streams`, `http` | 397 KiB | 1.90 ms |
| 仅 `fetch:` | 包含 `http` 的闭包 + `fetch` | 405 KiB | 1.95 ms |

在 1.5 之前，这些可选模块是硬依赖：`{streams}` 也会安装 `encoding`（286 KiB），`{blob}` 也会安装 `events`、`encoding` 和 `streams`（310 KiB，1.60 ms），而 `{http}` / `fetch:` 也会安装 `blob` 和 `encoding`（425 / 433 KiB，2.2 ms）。

一个上下文安装 `core` 大约需要 **320 KiB** 的 `memoryLimit`，安装完整的 `standard()` 集大约需要 **1 MiB**；低于该值，构造会以 `InternalError: out of memory` 失败。选择更少的模块会同时降低这两个数字——仅 URL 的引擎不到 `standard()` 引擎大小的一半。

模块源码**每个 isolate 编译一次**为字节码（在一个临时引擎中编译，因此编译峰值不会计入你的 `memoryLimit`），然后由该 isolate 中的所有引擎共享。你从未选择的模块永远不会被编译，其源码是一个 `const String`，AOT 编译器可以把它从二进制中删掉。

## 事件循环

定时器回调和 `fetch` 数据是宿主任务：运行时先调用 JS，然后执行微任务检查点，因此在定时器回调中 resolve 的 Promise 无需手动 pump 就能继续。

```js
setTimeout(() => { Promise.resolve().then(() => { done = true; }); }, 5);
```

当 `QuickJsRuntime.autoExecutePendingJobs` 为 `false` 时，检查点留给你自己处理，与 `eval` 一样。

`clearTimeout` / `clearInterval` 取消 Dart `Timer`。定时器回调、`queueMicrotask` 回调或事件监听器抛出的异常会通过 `reportError` 报告，它经由 `JsLogger` 以 error 级别记录日志。

## `fetch`

```dart
JsFetchOptions(
  allowUrl: (url) => url.scheme == 'https' && url.host.endsWith('.example.com'),
  handler: myHandler,           // optional (in-isolate only): replace the network implementation
  maxResponseBytes: 64 << 20,   // 0 = unlimited
  maxRedirects: 20,
  connectionTimeout: Duration(seconds: 10),
)
```

- `allowUrl` 会对初始 URL **以及每次重定向跳转**进行检查。
- 仅支持 `http:` 和 `https:`。
- 响应体采用流式传输：Dart 订阅会保持暂停，直到脚本读取下一个块，因此背压可以传递到套接字。
- 重定向由运行时而非 handler 跟随：`303`，以及 `POST` 上的 `301`/`302`，会变成无响应体的 `GET`，并且当源（origin）变化时会丢弃 `Authorization`。
- 自定义 `handler` 只执行一次交换，并且不得跟随重定向（仅限 isolate 内的 `QuickJsRuntime`）。用它接入你自己的 HTTP 栈或测试桩：

```dart
JsFetchOptions(handler: (request) async => JsFetchResponse(
  status: 200,
  headers: const [MapEntry('content-type', 'application/json')],
  body: Stream.value(utf8.encode('{"stub":true}')),
));
```

没有 `JsFetchOptions` 时，`fetch` 根本未定义——引擎没有网络。见[安全](../guides/security.zh-CN.md)。

## 差异

- **URL**：没有完整的 UTS #46 / IDNA 映射。非 ASCII 主机经过 NFC、小写和 Punycode 处理。
- **Streams**：字节流（`type: 'bytes'`）和 BYOB 读取器会抛出 `TypeError`。拉取调度可能与其他引擎相差一个微任务。
- **`TextDecoder`**：仅支持 UTF-8；其他标签会抛出 `RangeError`。
- **`crypto.subtle`**：仅支持 `digest`（SHA-1/256/384/512）和 HMAC（`generateKey` / `importKey` / `exportKey` / `sign` / `verify`）。其他一切都会以 `NotSupportedError` 拒绝。
- **`fetch`**：没有 cookie 存储、没有 CORS、没有缓存。`ReadableStream` 请求体在发送前会被缓冲。`redirect: 'manual'` 返回真实的 3xx 响应，而不是不透明响应。
- **未实现**：`WebAssembly`、`CompressionStream` / `DecompressionStream`、`URLPattern`、`XMLHttpRequest`、`WebSocket`。
- **`JsIsolateRuntime`**：支持所有 `JsWebApis` 模块和 `fetch`（包括宿主桥接的 `allowUrl`），但自定义 `JsFetchOptions.handler` 回调除外。

行为由 `example/test/web_apis_*_test.dart` 中的差分测试对照 Node.js 24 进行验证。在 Node 自身偏离规范的地方（`webkitRelativePath`、带单个 `CR` 的 `endings: 'native'`、克隆 `FormData`），本包遵循规范，并且测试中也说明了这一点。

## 兼容性说明

先前的 `console` / `setTimeout` 实现使用内部通道 `ConsoleLog` 和 `SetTimeout` 以及全局量 `__NATIVE_FLUTTER_JS__*`。两者都已移除：`console` 现在像 `util.format` / `util.inspect` 那样格式化（`%s`、`%d`、`%o`、BigInt、循环引用、`Error` 栈）并直接调用 `JsLogger`，全局 Web API 属性是不可枚举的，与浏览器中一样。
