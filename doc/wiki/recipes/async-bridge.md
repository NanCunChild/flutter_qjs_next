# Recipe: Async bridge + Promise

**English** · [简体中文](async-bridge.zh-CN.md)

## Goal

JS calls Dart via `sendMessage`, Dart returns async data, JS `await`s a Promise, Dart awaits the final value with `awaitPromise`.

Pattern from `example/lib/main.dart`.

```dart
final js = createJsRuntime(callTimeout: const Duration(seconds: 10));

js.onMessage('getDataAsync', (args) async {
  await Future.delayed(const Duration(milliseconds: 50));
  final count = args is Map ? (args['count'] as num?)?.toInt() ?? 0 : 0;
  return List.generate(count, (i) => {'key$i': i});
});

js.onMessage('asyncWithError', (_) async {
  await Future.delayed(const Duration(milliseconds: 10));
  return Future.error('Some error');
});

Future<Object?> run() async {
  final pending = js.eval('''
    async function test() {
      var asyncResult = await sendMessage(
        "getDataAsync",
        JSON.stringify({"count": 3})
      );
      var err;
      try {
        await sendMessage("asyncWithError", "{}");
      } catch (e) {
        err = e.message || e;
      }
      return { asyncResult: asyncResult, expectedError: err };
    }
    test();
  ''');
  return js.awaitPromise(pending, timeout: const Duration(seconds: 5));
}

// later:
// js.dispose();
```

## Notes

- Prefer JSON strings for structured args (auto-decoded in the bridge).  
- `awaitPromise` pumps QuickJS pending jobs automatically every 4 ms and cancels the pump cleanly on completion or timeout.  
- Always pass a `timeout` to `awaitPromise` for safety.  
