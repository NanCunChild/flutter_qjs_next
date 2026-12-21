# Logging

**English** · [简体中文](logging.zh-CN.md)

## `JsLogger`

```dart
enum JsLogLevel { debug, info, warning, error }

JsLogger.enabled = true;
JsLogger.level = JsLogLevel.debug;

JsLogger.handler = (level, message, error) {
  // custom sink
};

JsLogger.info('hello');
JsLogger.error('failed', exception);
```

Default sink: `dart:developer` `log` with name `flutter_qjs_next`.

Messages below `level` are dropped. Set `enabled = false` to silence all.

> Upgrading from 1.x? `FlutterQjsLogger`, `FlutterQjsLogLevel`, and `FlutterQjsLogHandler` were renamed to `JsLogger`, `JsLogLevel`, and `JsLogHandler` in `2.0.0` (see [Migration Guide: 1.x to 2.0.0](../guides/migration-1-x-to-2-0.md)).

## JS `console`

Installed on init (see [Web APIs](web-apis.md)):

```js
console.log('%s scored %d', name, score);   // util.format-style substitution
console.info(obj);                          // util.inspect-style formatting
console.warn(...); console.error(...); console.debug(...); console.trace(...);
console.group(...); console.groupEnd();
console.count(label); console.time(label); console.timeEnd(label);
console.assert(condition, ...); console.dir(value); console.table(value);
```

Values are formatted in JS (BigInt, `Map` / `Set`, TypedArrays, cycles, getters
and `Error` stacks) and handed to `JsLogger` directly:

| Method | Level |
|--------|-------|
| `error`, `assert` failure | `error` |
| `warn` | `warning` |
| `debug`, `trace` | `debug` |
| everything else | `info` |

The old `ConsoleLog` channel is gone; nothing needs to be registered.

## When the package logs

Examples: unhandled promise rejection (if no custom handler), pending job failures, module handler errors, dispose failures, missing channel warnings.
