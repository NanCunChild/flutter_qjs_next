# 配方：选择 Web API

[English](choosing-web-apis.md) · **简体中文**

## 目标

只为上下文提供其脚本会使用的 Web API，不提供其他内容。参考
（模块表、`fetch` 选项、差异说明）：[Web API](../api/web-apis.zh-CN.md)。

模块是一种功能拆分：省略某个模块会让上下文更小，但并不会对脚本进行沙箱隔离。限制来自 `JsFetchOptions`、你的桥接、
`memoryLimit` 和 `callTimeout` —— 参见 [安全性](../guides/security.zh-CN.md)。

## 选择起点

| 脚本需要 | `webApis:` | 已安装 |
|---|---|---|
| 纯 ECMAScript，无 `console`，无定时器 | `const JsWebApis.none()` | 无 |
| `console`、定时器、`structuredClone`、`atob` … | `const JsWebApis()`（默认） | `core` |
| 仅 `URL` | `const JsWebApis(modules: {JsWebModule.url})` | `core`、`url` |
| `Headers` / `Request` / `Response` | `const JsWebApis(modules: {JsWebModule.http})` | `core`、`url`、`events`、`streams`、`http` |
| 同上，另需 `blob()` / `formData()` | `const JsWebApis(modules: {JsWebModule.http, JsWebModule.blob})` | … + `blob` |
| `fetch` | `JsWebApis(fetch: JsFetchOptions(...))` | `http` 依赖闭包 + `fetch` |
| 全部功能 | `JsWebApis.standard(fetch: JsFetchOptions(...))` | 所有模块 |

同一个对象可传给所有构造函数（包括 `JsIsolateRuntime`）：

```dart
final js = createJsRuntime(
  webApis: const JsWebApis(modules: {JsWebModule.url}),
);

final pool = JsRuntimePool(
  maxSize: 4,
  config: const JsRuntimePoolConfig(
    webApis: JsWebApis(modules: {JsWebModule.url}),
  ),
);

final worker = JsIsolateRuntime(
  webApis: JsWebApis.standard(
    fetch: JsFetchOptions(allowUrl: (url) => url.host == 'api.example.com'),
  ),
);
```

## 带策略的 `fetch`

只有传入 `JsFetchOptions` 时才会存在 `fetch`。其 `allowUrl` 会在请求本身以及每一次重定向跳转时接受检查：

```dart
final js = createJsRuntime(
  webApis: JsWebApis(
    modules: {JsWebModule.blob}, // for response.blob() / formData()
    fetch: JsFetchOptions(
      allowUrl: (url) => url.scheme == 'https' && url.host == 'api.example.com',
      maxResponseBytes: 8 << 20,
      connectionTimeout: const Duration(seconds: 10),
    ),
  ),
  callTimeout: const Duration(seconds: 5),
);

final data = await js.awaitPromise(js.eval('''
  fetch('https://api.example.com/v1/items').then((res) => res.json())
'''));
```

在 isolate 内测试（`QuickJsRuntime`）中，可用 `handler` 替代网络（单次交换，无重定向）：

```dart
JsFetchOptions(handler: (request) async => JsFetchResponse(
  status: 200,
  headers: const [MapEntry('content-type', 'application/json')],
  body: Stream.value(utf8.encode('{"stub":true}')),
))
```

## 可选功能

某些模块在另一个模块也已安装时会增加功能，但绝不会自动为你安装该模块：

| 已安装 | 同时已安装 | 新增功能 |
|---|---|---|
| `streams` | `encoding` | `TextEncoderStream`、`TextDecoderStream` |
| `blob` | `streams` | `Blob.prototype.stream()` |
| `http`（因而包括 `fetch`） | `blob` | `Request` / `Response` 上的 `blob()` / `formData()`；`Blob` 和 `FormData` 请求体 |

当脚本的 `response.blob()` 因 `blob` 为 `undefined` 而抛出 `TypeError` 时，请添加 `JsWebModule.blob`。

## 检查上下文获得了哪些内容

在 Dart 中，创建任何对象之前：

```dart
const apis = JsWebApis(modules: {JsWebModule.http});
apis.resolvedModules.map((m) => m.name); // (core, url, events, streams, http)
apis.installs(JsWebModule.blob);         // false
JsWebModule.http.requires;               // [core, url, events, streams]
JsWebModule.http.optional;               // [blob]
JsWebModule.fetch.hostConfig;            // 'JsFetchOptions'
```

在脚本中，像在浏览器里一样进行特性检测：

```js
if (typeof Response.prototype.blob === 'function') { /* blob installed */ }
```

## 从 1.4 升级

| 1.4 | 1.5+ |
|---|---|
| `JsWebApis(modules: {JsWebModule.http})` 同时安装 `blob` | 为 `Blob`、`FormData`、`blob()` / `formData()` 添加 `JsWebModule.blob` |
| `JsWebApis(fetch: ...)` 带有 `response.blob()` | 添加 `JsWebModule.blob`，或使用 `JsWebApis.standard(fetch: ...)` |
| `{JsWebModule.streams}` 同时安装 `encoding` | 为 `TextEncoderStream` / `TextDecoderStream` 添加 `JsWebModule.encoding` |
| `{JsWebModule.blob}` 同时安装 `streams` | 为 `Blob.prototype.stream()` 添加 `JsWebModule.streams` |
| `JsWebModule.capability` | `JsWebModule.hostConfig` |

`JsWebApis()` 和 `JsWebApis.standard(...)` 安装的模块与之前相同。
