# Security

**English** · [简体中文](security.zh-CN.md)

QuickJS is a full language runtime. **flutter_qjs_next is not a complete sandbox.** You are responsible for capability control, resource limits, and what host APIs you expose.

## Threat model (typical)

| Asset | Risk if untrusted JS runs |
|-------|---------------------------|
| CPU / UI jank | Infinite loops, heavy allocation |
| Memory | Large heaps, many runtimes |
| Host secrets | Bridged channels that return tokens, files, network |
| Other tenants | Shared `globalThis` if you reuse engines without reset |

## Recommended defaults for untrusted scripts

```dart
final js = createJsRuntime(
  callTimeout: const Duration(seconds: 2), // wall-clock interrupt; null/Duration.zero = off
  memoryLimit: 64 * 1024 * 1024,           // default already 64 MiB; avoid 0 (unlimited)
  stackSize: 1024 * 1024,
);
```

- Prefer a **positive `callTimeout`** for third-party or user-edited scripts. It is
  per outermost call; for cumulative limits across `await`s / host calls use
  `JsIsolateRuntime(executionBudget: ...)` (or `wallDeadline:`), and
  `interrupt()` / `terminate()` for host-driven cancellation. QuickJS
  interpreter, JS-bytecode call entry, regexp, parser/tokenizer (including
  string/template literals), JSON parse/stringify, and BigInt (`pow` /
  `toString`) poll the native interrupt handler. Once interrupted, the interrupt
  counter stays armed (`1`) so `try { ... } catch {}` handlers or subsequent
  continuations cannot claim another 10,000 free instructions before aborting,
  and `JsIsolateRuntime.interrupt()` / `wallDeadline` also abort unsettled pure-JS
  Promises and Web API timers.
- `evalJson` invokes QuickJS's native `JS_JSONStringify` C entry point directly
  rather than looking up `globalThis.JSON`, so untrusted scripts modifying or
  deleting `globalThis.JSON` cannot hijack result serialization (standard
  ECMA-262 `toJSON` methods and property getters on returned objects still
  execute under the active interrupt budget).
- Keep the **default `memoryLimit`** unless you have a measured reason to raise it.  
- Treat `memoryLimit` as a per-runtime QuickJS heap budget, not a process RSS
  limit. For multiple engines, account for the aggregate budget and pool
  overhead separately.
- The Web APIs need heap of their own: about **320 KiB** for the default `core`
  module and about **1 MiB** for `JsWebApis.standard()`. Install only the modules
  you need, or `const JsWebApis.none()` for a bare engine.
- Prefer **`JsRuntimePool` with `resetMode: JsResetMode.soft` (or `JsResetMode.hard`)**
  between tenants — pool default is warm reuse (`JsResetMode.none`), which is not multi-tenant safe.

## Capability control

- **Do not** register bridges that expose privileged host operations under names scripts can guess.  
- Validate and authorize every `onMessage` payload.  
- **Web API modules are a functional split, not a permission model.** Choosing modules controls
  which APIs exist and what they cost; it does not sandbox anything. Host access is governed by the
  objects you pass in (`JsFetchOptions`, bridges, `onMessage` handlers) and by `memoryLimit` /
  `callTimeout`.
- **Network is off unless you ask for it.** `fetch` exists only when the runtime is built with
  `webApis: JsWebApis(fetch: JsFetchOptions(...))`; it cannot be installed without that
  configuration object. When you enable it, set `allowUrl` (checked for
  the first URL **and every redirect hop**, including on `JsIsolateRuntime`), keep `maxResponseBytes` finite, and consider a custom
  `handler` (in-isolate) that routes through your own HTTP stack. See [Web APIs](../api/web-apis.md).
- The other modules open no sockets or files, but some do reach the host: `core` schedules Dart
  timers, writes `console` output to `JsLogger` and reads the system random source; `navigator`
  reports the configured user agent. `const JsWebApis.none()` installs none of them.
- Module loading (`moduleHandler`) returns source you supply; treat requested module names as untrusted input.

## What limits do *not* provide

| Control | Does **not** mean |
|---------|-------------------|
| `allowUrl` | Protection against a malicious *handler*, DNS rebinding, or SSRF through hosts you allowed |
| `callTimeout` / `executionBudget` | Full fairness under arbitrary host/native callbacks; `callTimeout` alone is per outer call, not cumulative across async chunks |
| `memoryLimit` | A cap on Dart heap, Flutter memory, process RSS, or all bridge allocations |
| Bytecode | Integrity or authenticity of code |
| Separate runtimes | Isolation of host process or OS credentials |

## Lifecycle hygiene

- Always `dispose()` runtimes you own.  
- Dispose `JsInvokable` handles you create (`fn.dispose()`).  
- Do not keep using an engine after `pool.release`.  
- After `softReset()` / `hardReset()`, re-register any app channels you still need.

## Eval safety

Avoid building JS source from untrusted strings when a bridge can pass data instead. The legacy Dart-side `sendMessage(channelName:, args:)` string-eval helper was removed in `2.0.0` for this reason.

For a hard process-level memory boundary, an in-process runtime or Dart
isolate is insufficient: use a separately managed helper process with an
OS-level memory policy. This is substantially more complex and is not provided
by `memoryLimit`.

## Report issues

For supported versions, `v1.x` end-of-life status, and private vulnerability reporting instructions, see the repository [Security Policy (`SECURITY.md`)](https://github.com/NanCunChild/flutter_qjs_next/blob/main/SECURITY.md) ([简体中文](https://github.com/NanCunChild/flutter_qjs_next/blob/main/SECURITY.zh-CN.md)). Do not file public GitHub issues for undisclosed security vulnerabilities.
