# Dart ↔ JS bridge

## Register a Dart handler

```dart
final registered = js.onMessage('log', (args) {
  print(args); // often List/Map after JSON decode
});
```

- `onMessage` returns `true` when the channel is registered, or `false` if the channel name is **already** registered for this engine id.  
- Inspect registrations with **`js.hasChannel('log')`** and **`js.registeredChannels`** (read-only `Set<String>`).  
- `dispose()` / `softReset()` / `hardReset()` clear registrations for this runtime.

> Legacy `setupBridge(...)` and `JsRuntime.channelFunctionsRegistered` remain available as `@Deprecated` shims through 1.x.

## Call from JavaScript

```js
sendMessage('log', JSON.stringify([1, 2, 3]));
// or a non-JSON string; Dart keeps the raw string if decode fails
```

`sendMessage` is installed on the JS global during runtime `init()`.

## Handler signature and return values

```dart
dynamic Function(dynamic args) // may be sync or async (Future)
```

If the Dart function **returns a value**, it is marshalled back to the JS `sendMessage` call site (including `Future` → Promise). Returning a rejected `Future` (or throwing) rejects the JS Promise with the error.

See recipe: [Async bridge + Promise](../recipes/async-bridge.md).

## Host functions on `JsIsolateRuntime`

For background-isolate runtimes, register host functions via the constructor or `setHostFunctions`:

```dart
final qjs = JsIsolateRuntime(
  hostFunctions: {
    'fetchSecret': (String key) async => await lookup(key),
  },
);
```

Host functions are exposed as globals inside the worker context, scoped to the worker session, and automatically cancelled on `interrupt()` / `terminate()`.

## Security notes

- Channel names and payloads from user scripts are **untrusted**.  
- Do not expose privileged host APIs on open channel names.  
- Prefer structured validation of `args` before use.  
- Do not build JS code strings from untrusted inputs (the legacy Dart-to-JS `sendMessage(channelName:, args:)` helper is deprecated for this reason).

More: [Security](../guides/security.md).
