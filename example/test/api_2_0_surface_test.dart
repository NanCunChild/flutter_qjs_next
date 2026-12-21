import 'dart:async';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:flutter_qjs_next/diagnostics.dart';
import 'package:flutter_qjs_next/flutter_qjs_next.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('2.0.0 canonical public API (flutter_qjs_next.dart)', () {
    test('createJsRuntime, eval*, awaitPromise, channels, hardReset', () async {
      final QuickJsRuntime rt = createJsRuntime(
        callTimeout: const Duration(seconds: 2),
        webApis: const JsWebApis(),
      );
      addTearDown(rt.dispose);
      expect(rt.stackSize, greaterThan(0));
      expect(rt.memoryLimit, kDefaultJsMemoryLimit);
      expect(rt.hasPendingJobs, isFalse);

      expect(rt.eval('20 + 22'), 42);
      expect(
        () => rt.eval('throw new TypeError("direct throw")'),
        throwsA(
          isA<JsError>().having(
            (e) => e.message,
            'message',
            contains('direct throw'),
          ),
        ),
      );
      // Returning an Error object (not throwing) returns JsError as a value.
      final returnedErr = rt.eval('new Error("value only")');
      expect(returnedErr, isA<JsError>());
      expect((returnedErr as JsError).message, contains('value only'));

      // evalBytecode & JsModuleBundle.eval.
      final bc = rt.compile('6 * 7', 'mul.js');
      expect(rt.evalBytecode(bc), 42);
      expect(
        () => rt.evalBytecode(Uint8List.fromList([1, 2, 3])),
        throwsA(isA<JsError>()),
      );

      final bundle = JsModuleBundle.compileSources(
        entry: 'main.js',
        sources: {
          'main.js': "import { x } from './dep.js'; globalThis.res = x * 2;",
          'dep.js': 'export const x = 21;',
        },
      );
      await rt.awaitPromise(bundle.eval(rt));
      expect(rt.eval('globalThis.res'), 42);

      // eval with JsEvalMode.module.
      await rt.awaitPromise(
        rt.eval(
          "import { x } from './dep.js'; globalThis.modVal = x + 1;",
          sourceUrl: 'inline.mjs',
          evalMode: JsEvalMode.module,
        ),
      );
      expect(rt.eval('globalThis.modVal'), 22);

      // evalJson & evalJsonBatch (including trailing // comment and job drain on undefined).
      expect(rt.evalJson('({ok: true, n: 3})'), {'ok': true, 'n': 3});
      expect(
        rt.evalJson(
          'Promise.resolve().then(() => { globalThis.__jsonDrained = 1; }); undefined',
        ),
        isNull,
      );
      expect(rt.eval('globalThis.__jsonDrained'), 1);
      expect(rt.evalJsonBatch(['1 + 1 // trailing comment', '"ok"', '[3]']), [
        2,
        'ok',
        [3],
      ]);

      // awaitPromise on non-Promise and Promise rejection.
      expect(await rt.awaitPromise(123), 123);
      expect(
        await rt.awaitPromise(rt.eval('Promise.resolve("done")')),
        'done',
      );
      await expectLater(
        rt.awaitPromise(rt.eval('Promise.reject(new Error("async boom"))')),
        throwsA(isA<JsError>()),
      );

      // Channel inspection & bool onMessage return value.
      final id1 = rt.engineInstanceId;
      expect(rt.registeredChannels, isEmpty);
      expect(rt.hasChannel('ping'), isFalse);
      expect(rt.onMessage('ping', (args) => 'pong:$args'), isTrue);
      expect(rt.onMessage('ping', (_) => 'dup'), isFalse);
      expect(rt.hasChannel('ping'), isTrue);
      expect(rt.registeredChannels, {'ping'});
      expect(() => rt.registeredChannels.add('x'), throwsUnsupportedError);
      expect(rt.eval('sendMessage("ping", "hi")'), 'pong:hi');

      // removeChannel unregisters a single channel without resetting JS state.
      rt.eval('globalThis.__kept = 777;');
      expect(rt.removeChannel('missing'), isFalse);
      expect(rt.removeChannel('ping'), isTrue);
      expect(rt.hasChannel('ping'), isFalse);
      expect(rt.onMessage('ping', (args) => 'pong2:$args'), isTrue);
      expect(rt.eval('sendMessage("ping", "hi")'), 'pong2:hi');
      expect(rt.eval('globalThis.__kept'), 777);

      // softReset preserves engineInstanceId and clears channels.
      rt.softReset();
      expect(rt.engineInstanceId, id1);
      expect(rt.hasChannel('ping'), isFalse);
      expect(rt.registeredChannels, isEmpty);

      // hardReset rotates engineInstanceId and clears state.
      rt.onMessage('ch2', (_) {});
      rt.hardReset();
      expect(rt.engineInstanceId, isNot(id1));
      expect(rt.hasChannel('ch2'), isFalse);
    });

    test('callTimeout sub-millisecond ceiling and zero disable', () {
      // Sub-millisecond positive duration rounds up to 1 ms and interrupts busy loop.
      final subMs = QuickJsRuntime(
        callTimeout: const Duration(microseconds: 500),
        webApis: const JsWebApis.none(),
      );
      addTearDown(subMs.dispose);
      expect(subMs.callTimeout, const Duration(microseconds: 500));
      expect(
        () => subMs.eval('while (true) {}'),
        throwsA(
          isA<JsError>().having(
            (e) => e.interruptReason,
            'interruptReason',
            JsInterruptReason.timeout,
          ),
        ),
      );

      // Non-positive callTimeout disables timeout cleanly.
      final off = QuickJsRuntime(
        callTimeout: Duration.zero,
        webApis: const JsWebApis.none(),
      );
      addTearDown(off.dispose);
      expect(off.eval('1 + 1'), 2);
    });

    test('awaitPromise timeout stops 4 ms pump timer immediately', () async {
      var jobCalls = 0;
      final js = _CountingRuntime(() => jobCalls++);
      addTearDown(js.dispose);

      final promise = js.eval('new Promise(() => {})');
      await expectLater(
        js.awaitPromise(promise, timeout: const Duration(milliseconds: 30)),
        throwsA(isA<TimeoutException>()),
      );
      final afterTimeout = jobCalls;
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(jobCalls, afterTimeout);
    });

    test('JsInvokable.dispose() and JsRef from primary entrypoint', () {
      final js = QuickJsRuntime(webApis: const JsWebApis.none());
      addTearDown(js.dispose);

      final before = js.debugReferenceCount;
      final fn = js.eval('(x) => x + 1') as JsInvokable;
      expect(fn, isA<JsRef>());
      expect(js.debugReferenceCount, before + 1);
      expect(fn.invoke([41]), 42);
      fn.dispose();
      expect(js.debugReferenceCount, before);

      // JsRef.freeRecursive releases nested references.
      final list = js.eval('[() => 1, () => 2]') as List;
      expect(js.debugReferenceCount, before + 2);
      JsRef.freeRecursive(list);
      expect(js.debugReferenceCount, before);
    });

    test(
        'QuickJsRuntime.stopDispatch() and close() manage dispatch port cleanly',
        () async {
      final js = createJsRuntime(webApis: const JsWebApis.none());
      addTearDown(js.dispose);
      js.autoExecutePendingJobs = false;

      // Start dispatch, resolve a microtask via dispatch, then stop without disposing.
      final loop1 = js.dispatch();
      js.eval('Promise.resolve().then(() => { globalThis.__step = 1; });');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(js.eval('globalThis.__step'), 1);

      js.stopDispatch();
      await loop1;

      // Runtime remains fully usable after stopDispatch() and can dispatch again.
      expect(js.eval('20 + 22'), 42);
      final loop2 = js.dispatch();
      js.eval('Promise.resolve().then(() => { globalThis.__step = 2; });');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(js.eval('globalThis.__step'), 2);

      // close() stops active dispatch() cleanly and recreates engine on next eval().
      js.close();
      await loop2;
      expect(js.eval('6 * 7'), 42);
    });

    test(
      'concurrent dispatch() throws StateError without disrupting running loop',
      () async {
        final js = createJsRuntime(webApis: const JsWebApis.none());
        addTearDown(js.dispose);
        js.autoExecutePendingJobs = false;

        final loop1 = js.dispatch();
        await expectLater(js.dispatch(), throwsStateError);

        // First loop must remain active and continue draining pending jobs.
        js.eval(
            'Promise.resolve().then(() => { globalThis.__afterDup = 99; });');
        await Future<void>.delayed(const Duration(milliseconds: 25));
        expect(js.eval('globalThis.__afterDup'), 99);

        js.stopDispatch();
        await loop1;
      },
    );

    test(
      'JsInvokable.invoke handles re-entrant dispose and failed arg conversion cleanly',
      () {
        final js = QuickJsRuntime(
          memoryLimit: 1024 * 1024,
          webApis: const JsWebApis.none(),
        );
        addTearDown(js.dispose);

        // Re-entrant dispose() during host callback must not trigger null-check error.
        late JsInvokable selfDisposing;
        js.onMessage('disposeFn', (_) {
          selfDisposing.dispose();
          return 'disposed';
        });
        selfDisposing =
            js.eval('() => sendMessage("disposeFn", "")') as JsInvokable;
        expect(selfDisposing.invoke(const []), 'disposed');

        // Partial argument conversion failure must free earlier converted args.
        final beforeRefs = js.debugReferenceCount;
        final twoArgs = js.eval('(a, b) => a') as JsInvokable;
        try {
          final oversized = Uint8List(2 * 1024 * 1024);
          expect(
            () => twoArgs.invoke([
              {'k': 'v'},
              oversized,
            ]),
            throwsA(isA<JsError>()),
          );
        } finally {
          twoArgs.dispose();
        }
        expect(js.debugReferenceCount, beforeRefs);
      },
    );

    test('JsError.copyWith supports clearing nullable fields explicitly', () {
      final err = JsError.structured(
        message: 'boom',
        stack: 'at test:1',
        code: JsErrorCode.cancelled,
        category: 'CancellationError',
        interruptReason: JsInterruptReason.cancelled,
      );

      final kept = err.copyWith(message: 'boom2');
      expect(kept.message, 'boom2');
      expect(kept.code, JsErrorCode.cancelled);
      expect(kept.category, 'CancellationError');
      expect(kept.interruptReason, JsInterruptReason.cancelled);

      final cleared = err.copyWith(
        clearCode: true,
        clearCategory: true,
        clearInterruptReason: true,
      );
      expect(cleared.message, 'boom');
      expect(cleared.stack, 'at test:1');
      expect(cleared.code, isNull);
      expect(cleared.category, isNull);
      expect(cleared.interruptReason, isNull);
    });

    test(
        'JsInterruptHandle sub-millisecond deadline and budget round up to 1 ms',
        () {
      // Sub-ms deadline rounds up to 1 ms rather than truncating to 0 (disabled).
      final deadlineHandle = JsInterruptHandle.create();
      addTearDown(deadlineHandle.dispose);
      final rt1 = QuickJsRuntime(
        interruptHandle: deadlineHandle,
        webApis: const JsWebApis.none(),
      );
      addTearDown(rt1.dispose);
      deadlineHandle.setDeadlineIn(const Duration(microseconds: 500));
      expect(
        () => rt1.eval('while (true) {}'),
        throwsA(
          isA<JsError>().having(
            (e) => e.interruptReason,
            'interruptReason',
            JsInterruptReason.wallDeadline,
          ),
        ),
      );

      // Sub-ms budget rounds up to 1 ms rather than truncating to 0 (disabled).
      final budgetHandle = JsInterruptHandle.create();
      addTearDown(budgetHandle.dispose);
      final rt2 = QuickJsRuntime(
        interruptHandle: budgetHandle,
        webApis: const JsWebApis.none(),
      );
      addTearDown(rt2.dispose);
      budgetHandle.resetBudget(const Duration(microseconds: 500));
      expect(
        () => rt2.eval('while (true) {}'),
        throwsA(
          isA<JsError>().having(
            (e) => e.interruptReason,
            'interruptReason',
            JsInterruptReason.executionBudget,
          ),
        ),
      );
    });

    test(
      'JsRuntimePool with const JsRuntimePoolConfig(callTimeout:)',
      () async {
        const config = JsRuntimePoolConfig(
          callTimeout: Duration(seconds: 2),
          resetMode: JsResetMode.hard,
          webApis: JsWebApis.none(),
        );
        expect(config.callTimeout, const Duration(seconds: 2));
        expect(config.resetMode, JsResetMode.hard);

        final pool = JsRuntimePool(maxSize: 1, config: config);
        addTearDown(pool.dispose);
        final v = await pool.withRuntime((js) => js.eval('3 * 14'));
        expect(v, 42);
        expect(pool.idleRuntimes.length, 1);
        expect(pool.resetCount, 1);
      },
    );

    test(
      'JsIsolateRuntime canonical eval, hostFunctions, metrics, and dispose',
      () async {
        final bundle = JsModuleBundle.compileSources(
          entry: 'entry.js',
          sources: {'entry.js': 'globalThis.fromBundle = 99;'},
        );
        final iso = JsIsolateRuntime(
          bundle: bundle,
          callTimeout: const Duration(seconds: 2),
          hostFunctions: {'add': (int a, int b) => a + b},
        );
        expect(iso.stackSize, kDefaultJsStackSize);
        expect(iso.memoryLimit, kDefaultJsMemoryLimit);

        // Before worker startup, runGC() is a safe no-op.
        await iso.runGC();

        await iso.evalBundleEntry();
        expect(await iso.eval('globalThis.fromBundle'), 99);
        expect(await iso.eval('add(19, 23)'), 42);
        expect(
            await iso.evalJson('({ sum: 19 + 23, list: [1, true, "ok"] })'), {
          'sum': 42,
          'list': [1, true, 'ok'],
        });
        expect(await iso.evalJson('undefined'), isNull);
        expect(
          await iso.evalJsonBatch(['1 + 1 // trailing comment', '"hi"', '[3]']),
          [
            2,
            'hi',
            [3],
          ],
        );
        expect(await iso.evalJsonBatch(const []), isEmpty);
        await expectLater(
          iso.evalJson('throw new TypeError("json boom")'),
          throwsA(
            isA<JsError>().having(
              (e) => e.message,
              'message',
              contains('json boom'),
            ),
          ),
        );
        await iso.runGC();
        expect(
          await iso.eval(
            "import { v } from './m.js'; globalThis.mv = v;",
            sourceUrl: 'run.mjs',
            evalMode: JsEvalMode.module,
            moduleSources: {'m.js': 'export const v = 5;'},
          ),
          isNull,
        );
        expect(await iso.eval('globalThis.mv'), 5);
        expect(iso.getResourceUsage(), isNotNull);
        expect(await iso.getMemoryUsage(), isNotNull);

        // dispose() is terminal (cannot reopen, unlike close()).
        await iso.dispose(grace: const Duration(milliseconds: 300));
        await expectLater(iso.eval('1'), throwsStateError);
        await expectLater(iso.evalJson('1'), throwsStateError);
        await expectLater(iso.evalJsonBatch(['1']), throwsStateError);
        await iso.runGC();
      },
    );

    test('JsIsolateRuntime binds hostFunctions when evalJson is first call',
        () async {
      final iso = JsIsolateRuntime(
        hostFunctions: {'ping': () => 'pong'},
      );
      addTearDown(iso.dispose);
      expect(await iso.evalJson('({ hasPing: typeof ping === "function" })'), {
        'hasPing': true,
      });
      expect(await iso.eval('ping()'), 'pong');
    });

    test('JsInterruptHandle.getResourceUsage and JsLogger', () {
      final handle = JsInterruptHandle.create();
      addTearDown(handle.dispose);
      final js = QuickJsRuntime(
        interruptHandle: handle,
        webApis: const JsWebApis.none(),
      );
      addTearDown(js.dispose);
      expect(js.eval('1 + 2'), 3);
      final usage = handle.getResourceUsage();
      expect(usage.mallocBytes, greaterThan(0));

      final captured = <String>[];
      final prevHandler = JsLogger.handler;
      final prevLevel = JsLogger.level;
      JsLogger.level = JsLogLevel.debug;
      JsLogger.handler = (JsLogLevel lvl, String msg, Object? _) =>
          captured.add('${lvl.name}:$msg');
      try {
        JsLogger.info('hello');
      } finally {
        JsLogger.handler = prevHandler;
        JsLogger.level = prevLevel;
      }
      expect(captured, ['info:hello']);
    });
  });

  group('2.0.0 diagnostics entrypoint (diagnostics.dart)', () {
    test(
      'JsBridgeStats, resetBridgeStats, JsTypedArrayKind, JsTypedArrayTransfer',
      () {
        expect(JsTypedArrayKind.uint8Clamped.bytesPerElement, 1);
        expect(JsTypedArrayKind.int8.bytesPerElement, 1);
        expect(JsTypedArrayKind.uint8.bytesPerElement, 1);
        expect(JsTypedArrayKind.int16.bytesPerElement, 2);
        expect(JsTypedArrayKind.uint16.bytesPerElement, 2);
        expect(JsTypedArrayKind.int32.bytesPerElement, 4);
        expect(JsTypedArrayKind.uint32.bytesPerElement, 4);
        expect(JsTypedArrayKind.bigInt64.bytesPerElement, 8);
        expect(JsTypedArrayKind.bigUint64.bytesPerElement, 8);
        expect(JsTypedArrayKind.float16.bytesPerElement, 2);
        expect(JsTypedArrayKind.float32.bytesPerElement, 4);
        expect(JsTypedArrayKind.float64.bytesPerElement, 8);

        resetBridgeStats();
        final transfer = JsTypedArrayTransfer.of(JsTypedArrayKind.int32, 4);
        expect(transfer.kind, JsTypedArrayKind.int32);
        expect(transfer.byteLength, 16);
        transfer.bytes.buffer.asInt32List().setAll(0, [10, 20, 30, 40]);

        final js = QuickJsRuntime(webApis: const JsWebApis.none());
        addTearDown(js.dispose);
        final fn = js.eval('(a) => [a instanceof Int32Array, a[0] + a[3]]')
            as JsInvokable;
        try {
          expect(fn.invoke([transfer]), [true, 50]);
          expect(transfer.isTransferred, isTrue);
        } finally {
          fn.dispose();
        }

        // Direct pointer constructor also takes typed JsTypedArrayKind.
        final rawPtr = jsAllocBuffer(4);
        final direct = JsTypedArrayTransfer(rawPtr, 4, JsTypedArrayKind.uint8);
        expect(direct.kind, JsTypedArrayKind.uint8);
        direct.dispose();

        final stats = readBridgeStatsReport();
        expect(stats.allocCalls, greaterThanOrEqualTo(2));
        expect(stats.allocBytes, greaterThanOrEqualTo(20));
        expect(stats.ownedTypedArrayCalls, greaterThanOrEqualTo(1));
        expect(stats.toMap(), stats.toJson());
        expect(stats, readBridgeStatsReport());

        expect(
          () => JsTypedArrayTransfer.of(JsTypedArrayKind.float64, -1),
          throwsArgumentError,
        );
        expect(
          () => JsTypedArrayTransfer.of(
            JsTypedArrayKind.float64,
            0x1000000000000000,
          ),
          throwsArgumentError,
        );
      },
    );

    test(
      'QuickJsRuntimeDiagnostics: debugReferenceCount, debugEventLoopPort, evalRaw',
      () {
        final js = QuickJsRuntime(webApis: const JsWebApis.none());
        addTearDown(js.dispose);

        expect(js.debugReferenceCount, greaterThanOrEqualTo(1));
        expect(js.debugEventLoopPort, isNotNull);
        expect(js.evalRaw('10 + 32', rawEvalFlags: 0), 42);
      },
    );

    test('jsAllocBuffer / jsMemcpy / jsFreeBuffer & JsNativeHeapUsage', () {
      resetBridgeStats();
      final src = jsAllocBuffer(64);
      final dst = jsAllocBuffer(64);
      try {
        src.asTypedList(64).fillRange(0, 64, 0x5A);
        jsMemcpy(dst, src, 64);
        expect(dst.asTypedList(64).every((b) => b == 0x5A), isTrue);
      } finally {
        jsFreeBuffer(src);
        jsFreeBuffer(dst);
      }
      final stats = readBridgeStatsReport();
      expect(stats.allocCalls, 2);
      expect(stats.freeCalls, 2);
      expect(stats.memcpyCalls, 1);
      expect(stats.memcpyBytes, 64);

      final JsNativeHeapUsage heap = readNativeHeapUsage();
      expect(heap.arenaBytes, greaterThanOrEqualTo(0));
      trimNativeHeap();
    });
  });
}

class _CountingRuntime extends QuickJsRuntime {
  final void Function() _onJob;
  _CountingRuntime(this._onJob) : super(webApis: const JsWebApis.none());

  @override
  int executePendingJob() {
    _onJob();
    return super.executePendingJob();
  }
}
