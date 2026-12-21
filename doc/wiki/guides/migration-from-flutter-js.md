# Migration from `flutter_js` / Older `flutter_qjs`

**English** · [简体中文](migration-from-flutter-js.zh-CN.md)

> Upgrading from `flutter_qjs_next` **1.x** to **2.0.0**? See the dedicated
> **[Migration Guide: 1.x to 2.0.0](migration-1-x-to-2-0.md)** for the full list
> of removed entrypoints, renamed symbols, and breaking changes.

## Package & Import

| Before | After (2.0.0) |
|---|---|
| `flutter_js` | `flutter_qjs_next` |
| Older `flutter_qjs` forks | `package:flutter_qjs_next/flutter_qjs_next.dart` |

```bash
flutter pub add flutter_qjs_next
```

```dart
import 'package:flutter_qjs_next/flutter_qjs_next.dart';
```

## Concept Mapping from `flutter_js`

| `flutter_js` | `flutter_qjs_next` 2.0.0 |
|---|---|
| `getJavascriptRuntime(...)` | `createJsRuntime(callTimeout: ..., memoryLimit: ..., webApis: ...)` |
| `JavascriptRuntime` | `JsRuntime` (concrete implementation: `QuickJsRuntime`) |
| `final r = js.evaluate(code); r.rawResult` | `final value = js.eval(code);` (returns Dart value directly; throws `JsError` on JS exceptions) |
| `js.evaluateAsync(code)` + `js.handlePromise(r)` | `await js.awaitPromise(js.eval(code), timeout: ...)` (or `JsIsolateRuntime` for off-UI execution) |
| `js.setupBridge('ch', fn)` | `js.onMessage('ch', fn)` (returns `bool`) |
| `js.getEngineInstanceId()` | `js.engineInstanceId` |
| `js.dispose()` | `js.dispose()` |

## Behavioral Differences from `flutter_js`

| Topic | `flutter_qjs_next` 2.0.0 |
|---|---|
| Engine on Android | **Always QuickJS** (no JavaScriptCore backend) |
| XHR / `fetch` | No XHR ever. `fetch` is opt-in via `webApis: JsWebApis(fetch: JsFetchOptions(...))` |
| Default QuickJS heap | **64 MiB per runtime** (`kDefaultJsMemoryLimit`) unless you override `memoryLimit` |
| Evaluation errors | `eval()` returns the converted Dart value directly and throws immutable `JsError` (`implements Exception`) |
| Promise jobs | `autoExecutePendingJobs: true` by default |
| Promise awaiting | Built-in `js.awaitPromise(...)` with a cancellable 4 ms pump timer (no 20 ms polling registry) |
| Multi-engine pool | `JsRuntimePool`; for multi-tenant workloads prefer `resetMode: JsResetMode.soft` |
| Off-UI execution | `JsIsolateRuntime` with `wallDeadline`, `executionBudget`, `interrupt()`, `webApis:`, and `bundle:` |
| Logging | `JsLogger` (replaces bare `print` / `ConsoleLog` channels) |

## Fetch

`flutter_js` shipped an XHR-based `fetch`. Here `fetch` is native to the package
but disabled unless you pass a policy; the demo in `example/lib/main.dart` uses
`JsWebApis.standard(fetch: JsFetchOptions(allowUrl: ...))`, which allows only
the host it reads. `response.blob()` / `formData()` also need
`JsWebModule.blob` (included in `standard`). See
[Choosing Web APIs](../recipes/choosing-web-apis.md).

## Native Library Override (Advanced)

Set `FLUTTER_QJS_NEXT_LIBRARY` to the path of a native library build to load it
instead of the one bundled with the app (for example in tooling or when running
tests against a specific build). A library older than the Dart code fails at
load with the missing symbol and instructions on how to rebuild.

## Checklist

1. Replace the dependency and import `package:flutter_qjs_next/flutter_qjs_next.dart`.
2. Remove assumptions about JSC-only APIs or XHR.
3. Replace `evaluate(...)` / `JsEvalResult` with `eval(...)` + `try / on JsError`.
4. Replace `enableHandlePromises()` / `handlePromise(...)` with `awaitPromise(...)`.
5. Set `callTimeout` and keep the default `memoryLimit` (64 MiB) for untrusted scripts.
6. Replace any XHR-dependent scripts with `onMessage` host bridges or opt-in `fetch`.

The default heap limit is not a process-memory limit. If the migrated app uses
large Dart buffers, many runtimes, or untrusted bridge payloads, add explicit
payload validation and keep the pool size bounded.
