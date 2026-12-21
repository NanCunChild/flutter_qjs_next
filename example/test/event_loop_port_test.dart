// jsCall / jsEval must only post to the event-loop port while dispatch() is
// running. Otherwise every call queues a message on a ReceivePort nobody
// listens to, and the port's buffer grows for the life of the runtime (pool
// engines are never disposed, so for the life of the process). Found by the
// 1 h `profile=all` soak: ~22 B/op of `_DelayedData` on the Dart heap.
import 'package:flutter_qjs_next/diagnostics.dart';
import 'package:flutter_qjs_next/flutter_qjs_next.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const calls = 1000;

  /// Messages already waiting on [js]'s event-loop port.
  Future<int> backlog(QuickJsRuntime js) async {
    var count = 0;
    final subscription = js.debugEventLoopPort.listen((_) => count++);
    // Buffered messages are delivered on the next event-loop turns.
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await subscription.cancel();
    return count;
  }

  test('JsInvokable.invoke without dispatch leaves nothing on the port',
      () async {
    final js = QuickJsRuntime(webApis: const JsWebApis.none());
    addTearDown(js.dispose);
    js.debugEventLoopPort;
    final fn = js.eval('(x) => x + 1') as JsInvokable;
    addTearDown(fn.dispose);
    for (var i = 0; i < calls; i++) {
      expect(fn.invoke([i]), i + 1);
    }
    expect(await backlog(js), 0);
  });

  test('evalJson without dispatch leaves nothing', () async {
    final js = QuickJsRuntime(webApis: const JsWebApis.none());
    addTearDown(js.dispose);
    js.debugEventLoopPort;
    for (var i = 0; i < calls; i++) {
      expect(js.evalJson('[$i]'), [i]);
    }
    expect(await backlog(js), 0);
  });

  test('eval without dispatch leaves nothing', () async {
    final js = QuickJsRuntime(webApis: const JsWebApis.none());
    addTearDown(js.dispose);
    js.debugEventLoopPort;
    for (var i = 0; i < calls; i++) {
      js.eval('$i');
    }
    expect(await backlog(js), 0);
  });
}
