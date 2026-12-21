# Dart ↔ JS Bridge

**English** · [简体中文](bridge.zh-CN.md)

## Register a Dart Handler

```dart
final registered = js.onMessage('log', (args) {
  print(args); // often List or Map after JSON decode
});
```

- `onMessage` returns `true` when the channel is registered, or `false` if the channel name is **already** registered on this runtime instance.
- Inspect or unregister channels with **`js.hasChannel('log')`**, **`js.registeredChannels`** (unmodifiable `Set<String>`), and **`js.removeChannel('log')`** (returns `true` if removed, allowing clean re-registration without resetting JS state).
- `dispose()`, `softReset()`, and `hardReset()` clear channel registrations for this runtime.

## Call from JavaScript

```js
sendMessage('log', JSON.stringify([1, 2, 3]));
// or a non-JSON string; Dart keeps the raw string if JSON decode fails
```

`sendMessage` is installed on `globalThis` automatically when the runtime is initialized or reset.

## Handler Signature and Return Values

```dart
dynamic Function(dynamic args) // may be sync or async (Future)
```

If the Dart handler **returns a value**, it is marshalled back to the JS `sendMessage` call site (including `Future` → Promise). Returning a rejected `Future` or throwing rejects the JS Promise with the error.

See recipe: [Async bridge + Promise](../recipes/async-bridge.md).

## Host Functions on `JsIsolateRuntime`

For background-isolate runtimes, register host functions via the constructor or `setHostFunctions` before the first `eval`:

```dart
final qjs = JsIsolateRuntime(
  hostFunctions: {
    'fetchSecret': (String key) async => await lookup(key),
  },
);
```

Host functions are exposed as globals inside the worker context, scoped to the worker session, and automatically cancelled on `interrupt()` / `terminate()` / `dispose()`.

## Security Notes

- Channel names and payloads from user scripts are **untrusted**.
- Do not expose privileged host APIs on open channel names.
- Validate `args` explicitly before acting on them.
- Never concatenate untrusted strings into JS evaluation (the legacy Dart-to-JS `sendMessage(channelName:, args:)` string-eval helper was removed in `2.0.0`).

More: [Security](../guides/security.md).
