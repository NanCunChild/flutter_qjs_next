# 配方：异步桥接 + Promise

[English](async-bridge.md) · **简体中文**

## 目标

JS 通过 `sendMessage` 调用 Dart，Dart 返回异步数据，JS 对 Promise 使用 `await`，Dart 使用 `awaitPromise` 等待最终值。

模式来自 `example/lib/main.dart`。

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

## 说明

- 结构化参数请优先使用 JSON 字符串（桥接中会自动解码）。  
- `awaitPromise` 每 4 ms 自动驱动 QuickJS 的待处理任务（pending jobs），并在完成或超时时干净地取消驱动。  
- 为安全起见，请始终向 `awaitPromise` 传入 `timeout`。  
