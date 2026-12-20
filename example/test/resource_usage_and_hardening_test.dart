import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_qjs_next/flutter_qjs.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Per-container resource usage (memory + CPU)', () {
    test(
        'QuickJsRuntime2.getResourceUsage tracks heap, peak, external buffers, and CPU',
        () {
      final js = QuickJsRuntime2(
        memoryLimit: 16 * 1024 * 1024,
        webApis: const JsWebApis.none(),
      );
      addTearDown(js.dispose);

      final initial = js.getResourceUsage();
      expect(initial, isNotNull);
      expect(initial!.mallocBytes, greaterThan(0));
      expect(initial.mallocLimit, 16 * 1024 * 1024);
      expect(
          initial.peakMallocBytes, greaterThanOrEqualTo(initial.mallocBytes));
      expect(initial.mallocCount, greaterThan(0));
      expect(initial.isExecuting, isFalse);

      // Allocate a sizable JS array, measure peak, then release + GC.
      final allocRes = js.evaluate('''
        globalThis.buf = new Uint8Array(2 * 1024 * 1024);
        globalThis.buf.fill(7);
        let acc = 0;
        for (let i = 0; i < 200000; i++) acc += i;
        acc;
      ''');
      expect(allocRes.isError, isFalse);

      final afterAlloc = js.getResourceUsage()!;
      expect(afterAlloc.mallocBytes, greaterThan(2 * 1024 * 1024));
      expect(afterAlloc.peakMallocBytes,
          greaterThanOrEqualTo(afterAlloc.mallocBytes));
      expect(afterAlloc.cpuTime.inMicroseconds, greaterThan(0));
      expect(afterAlloc.activeWallTime.inMicroseconds, greaterThan(0));
      expect(afterAlloc.evalCount, greaterThan(initial.evalCount));
      expect(afterAlloc.interruptPollCount, greaterThan(0));

      js.evaluate('globalThis.buf = null;');
      js.runGC();
      final afterGc = js.getResourceUsage()!;
      expect(afterGc.mallocBytes, lessThan(afterAlloc.mallocBytes));
      expect(afterGc.peakMallocBytes,
          greaterThanOrEqualTo(afterAlloc.mallocBytes));

      // Verify external owned buffers (Dart Uint8List -> JS TypedArray) are tracked.
      final setter = js.evaluate('(b) => { globalThis.ext = b; }').rawResult
          as JSInvokable;
      try {
        setter.invoke([Uint8List(512 * 1024)]);
      } finally {
        setter.free();
      }
      final withExternal = js.getResourceUsage()!;
      expect(withExternal.externalOwnedBytes, greaterThanOrEqualTo(512 * 1024));
      expect(withExternal.peakExternalOwnedBytes,
          greaterThanOrEqualTo(512 * 1024));
      expect(
        withExternal.totalTrackedBytes,
        withExternal.mallocBytes + withExternal.externalOwnedBytes,
      );

      // Round-trip serialization preserves all fields.
      final roundTrip = JsResourceUsage.fromMap(withExternal.toMap());
      expect(roundTrip.mallocBytes, withExternal.mallocBytes);
      expect(roundTrip.peakMallocBytes, withExternal.peakMallocBytes);
      expect(roundTrip.externalOwnedBytes, withExternal.externalOwnedBytes);
      expect(roundTrip.cpuTime, withExternal.cpuTime);
      expect(roundTrip.activeWallTime, withExternal.activeWallTime);
      expect(roundTrip.evalCount, withExternal.evalCount);

      // Releasing external buffer brings externalOwnedBytes back to 0.
      js.evaluate('globalThis.ext = null;');
      js.runGC();
      final afterExternalGc = js.getResourceUsage()!;
      expect(afterExternalGc.externalOwnedBytes, 0);
      expect(afterExternalGc.peakExternalOwnedBytes,
          greaterThanOrEqualTo(512 * 1024));

      // Extended JsMemoryUsage fields are populated.
      js.evaluate('globalThis.sampleFn = (x) => x + 1;');
      final detailed = js.getMemoryUsage()!;
      expect(detailed.shapeCount, greaterThan(0));
      expect(detailed.jsFuncCount, greaterThan(0));
      expect(detailed.cFuncCount, greaterThan(0));
      expect(detailed.arrayCount, greaterThanOrEqualTo(0));
      expect(JsMemoryUsage.fromMap(detailed.toMap()).shapeSize,
          detailed.shapeSize);

      js.dispose();
      expect(js.getResourceUsage(), isNull);
    });

    test(
        'IsolateQjs.readResourceUsage is live and non-blocking during a tight JS loop',
        () async {
      final qjs = IsolateQjs(memoryLimit: 16 * 1024 * 1024);
      expect(qjs.readResourceUsage(), isNull);

      final evalFuture = qjs.evaluate('''
        globalThis.arr = new Uint8Array(1024 * 1024);
        let x = 0;
        while (true) { x = (x + 1) | 0; }
      ''');
      final evalDone = expectLater(evalFuture, throwsA(isA<JSError>()));

      // Wait until the worker enters the synchronous loop.
      JsResourceUsage? sample1;
      for (var i = 0; i < 40; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        final usage = qjs.readResourceUsage();
        if (usage != null &&
            usage.isExecuting &&
            usage.cpuTime.inMicroseconds > 0) {
          sample1 = usage;
          break;
        }
      }
      expect(sample1, isNotNull,
          reason: 'expected live non-blocking sample while loop runs');
      expect(sample1!.isExecuting, isTrue);
      expect(sample1.mallocBytes, greaterThan(1024 * 1024));
      expect(sample1.mallocLimit, 16 * 1024 * 1024);
      expect(sample1.interruptPollCount, greaterThan(0));

      await Future<void>.delayed(const Duration(milliseconds: 40));
      final sample2 = qjs.readResourceUsage()!;
      expect(sample2.isExecuting, isTrue);
      expect(sample2.cpuTime, greaterThan(sample1.cpuTime));
      expect(sample2.activeWallTime, greaterThan(sample1.activeWallTime));
      expect(
          sample2.interruptPollCount, greaterThan(sample1.interruptPollCount));

      qjs.interrupt('done sampling');
      await evalDone;
      await qjs.terminate(grace: const Duration(milliseconds: 200));
      expect(qjs.readResourceUsage(), isNull);
    });

    test(
        'IsolateQjs.memoryUsage responds immediately while an async evaluate awaits',
        () async {
      final qjs = IsolateQjs();
      final gate = Completer<int>();
      qjs.setHostFunctions({'waitGate': () => gate.future});
      try {
        final evalFuture = qjs.evaluate('(async () => await waitGate())()');
        await Future<void>.delayed(const Duration(milliseconds: 40));

        // Out-of-band #memory must complete while waitGate() is still pending.
        final sw = Stopwatch()..start();
        final usage =
            await qjs.memoryUsage().timeout(const Duration(milliseconds: 500));
        expect(usage, isNotNull);
        expect(usage!.mallocSize, greaterThan(0));
        expect(usage.shapeCount, greaterThan(0));
        expect(sw.elapsedMilliseconds, lessThan(400));

        // Idle await must not report isExecuting or burn CPU.
        final res1 = qjs.readResourceUsage()!;
        expect(res1.isExecuting, isFalse);
        await Future<void>.delayed(const Duration(milliseconds: 30));
        final res2 = qjs.readResourceUsage()!;
        expect(res2.cpuTime, res1.cpuTime);

        gate.complete(99);
        expect(await evalFuture, 99);
      } finally {
        await qjs.close();
      }
    });
  });

  group('Interruption hardening & anti-escape', () {
    test('try/catch around a host call cannot escape wallDeadline', () async {
      final qjs = IsolateQjs(wallDeadline: const Duration(milliseconds: 60));
      final never = Completer<dynamic>();
      qjs.setHostFunctions({'wait': () => never.future});
      Object? error;
      try {
        await qjs.evaluate('''
          (async () => {
            try {
              await wait();
            } catch (e) {
              return 'escaped';
            }
            return 'normal';
          })()
        ''').timeout(const Duration(seconds: 2));
      } catch (e) {
        error = e;
      } finally {
        await qjs.terminate(grace: const Duration(milliseconds: 200));
      }
      expect(error, isA<JSError>());
      expect(
          (error as JSError).interruptReason, JsInterruptReason.wallDeadline);
    });

    test('wallDeadline aborts a pure JS unsettled Promise', () async {
      final qjs = IsolateQjs(wallDeadline: const Duration(milliseconds: 60));
      final sw = Stopwatch()..start();
      Object? error;
      try {
        await qjs
            .evaluate('new Promise(() => {})')
            .timeout(const Duration(seconds: 2));
      } catch (e) {
        error = e;
      } finally {
        await qjs.terminate(grace: const Duration(milliseconds: 200));
      }
      expect(error, isA<JSError>());
      expect(
          (error as JSError).interruptReason, JsInterruptReason.wallDeadline);
      expect(sw.elapsedMilliseconds, lessThan(1000));
    });

    test(
        'interrupt() stops pure JS Promise, preserves reason, blocks follow-up eval, and does not deadlock close()',
        () async {
      final qjs = IsolateQjs();
      final evalFuture = qjs.evaluate('new Promise(() => {})');
      Object? evalError;
      final evalDone = evalFuture.then<void>(
        (_) {},
        onError: (Object e) => evalError = e,
      );
      await Future<void>.delayed(const Duration(milliseconds: 40));

      qjs.interrupt('user_navigated_away');
      await evalDone.timeout(const Duration(seconds: 1));
      expect(evalError, isA<JSError>());
      expect(
          (evalError as JSError).interruptReason, JsInterruptReason.cancelled);
      expect(evalError.toString(), contains('user_navigated_away'));

      // Follow-up short evaluate must be rejected immediately with the custom reason.
      Object? followUpError;
      try {
        await qjs.evaluate('1 + 1').timeout(const Duration(seconds: 1));
      } catch (e) {
        followUpError = e;
      }
      expect(followUpError, isA<JSError>());
      expect(
          (followUpError as JSError).message, contains('user_navigated_away'));

      // Graceful close() must complete promptly without deadlocking, and reset
      // interrupt state so a fresh worker can run again.
      expect(
        await qjs.close()!.timeout(const Duration(seconds: 2)),
        isTrue,
      );
      expect(qjs.lastInterruptReason, JsInterruptReason.none);
      expect(await qjs.evaluate('2 + 3'), 5);
      await qjs.close();
    });

    test(
        'interrupted remote moduleHandler reports CancellationError, not module_not_found',
        () async {
      final pending = Completer<String>();
      final qjs = IsolateQjs(moduleHandler: (name) => pending.future);
      final evalFuture = qjs.evaluate(
        "import { x } from './mod.js'; globalThis.x = x;",
        name: 'entry.js',
        evalFlags: JSEvalFlag.MODULE,
      );
      Object? error;
      final done = evalFuture.then<void>(
        (_) {},
        onError: (Object e) => error = e,
      );
      await Future<void>.delayed(const Duration(milliseconds: 40));
      qjs.interrupt('cancelled_during_import');
      await done.timeout(const Duration(seconds: 2));

      expect(error, isA<JSError>());
      final jsErr = error as JSError;
      expect(jsErr.code, 'cancelled');
      expect(jsErr.category, 'CancellationError');
      expect(jsErr.interruptReason, JsInterruptReason.cancelled);

      // Late host resolution after interruption must be safely ignored.
      pending.complete('export const x = 1;');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await qjs.terminate(grace: const Duration(milliseconds: 200));
    });

    test('remote moduleHandler wait does not drain executionBudget', () async {
      final qjs = IsolateQjs(
        executionBudget: const Duration(milliseconds: 60),
        moduleHandler: (name) async {
          await Future<void>.delayed(const Duration(milliseconds: 110));
          return 'export const answer = 42;';
        },
      );
      try {
        await qjs.evaluate(
          "import { answer } from './slow.js'; globalThis.ans = answer;",
          name: 'entry.js',
          evalFlags: JSEvalFlag.MODULE,
        );
        expect(await qjs.evaluate('globalThis.ans'), 42);
      } finally {
        await qjs.close();
      }
    });

    test(
        'immediate terminate during worker spawn fails cleanly without worker crash',
        () async {
      final qjs = IsolateQjs();
      final evalFuture = qjs.evaluate('1 + 1');
      Object? caught;
      final done = evalFuture.then<void>(
        (_) {},
        onError: (Object e) => caught = e,
      );
      await qjs.terminate(grace: const Duration(milliseconds: 300));
      await done.timeout(const Duration(seconds: 1));
      expect(caught, isA<JSError>());
      expect((caught as JSError).interruptReason, JsInterruptReason.cancelled);
    });

    test(
        'pre-cancelled JsInterruptHandle initializes runtime cleanly and interrupts first eval',
        () {
      final handle = JsInterruptHandle.create();
      handle.cancel();
      final js = QuickJsRuntime2(interruptHandle: handle);
      try {
        final r = js.evaluate('1 + 1');
        expect(r.isError, isTrue);
        expect(r.rawResult, isA<JSError>());
        expect((r.rawResult as JSError).interruptReason,
            JsInterruptReason.cancelled);
      } finally {
        js.dispose();
        handle.dispose();
      }
    });

    test(
        'reading JsInterruptHandle.reason has no side effects and does not double-count budget',
        () {
      final handle = JsInterruptHandle.create();
      handle.resetBudget(const Duration(milliseconds: 500));
      final js = QuickJsRuntime2(
        interruptHandle: handle,
        webApis: const JsWebApis.none(),
      );
      try {
        for (var i = 0; i < 50; i++) {
          final r = js.evaluate(
            '(() => { let s = 0; for (let j = 0; j < 200; j++) s += j; return s; })()',
          );
          expect(r.isError, isFalse);
          expect(handle.reason, JsInterruptReason.none);
        }
      } finally {
        js.dispose();
        handle.dispose();
      }
    });

    test('timeout interrupts giant BigInt exponentiation / stringification',
        () {
      final js = QuickJsRuntime2(timeout: 30, memoryLimit: 64 * 1024 * 1024);
      addTearDown(js.dispose);
      final sw = Stopwatch()..start();
      final r = js.evaluate('(10n ** 250000n).toString().length');
      sw.stop();
      expect(r.isError, isTrue);
      expect(r.rawResult, isA<JSError>());
      expect(
          (r.rawResult as JSError).interruptReason, JsInterruptReason.timeout);
      expect(sw.elapsedMilliseconds, lessThan(1500));
    });
  });

  group('Stability & boundary hardening', () {
    test('handlePromise timeout stops background job polling timer', () async {
      var jobCalls = 0;
      final js = _CountingRuntime(() => jobCalls++);
      addTearDown(js.dispose);

      final evalRes = js.evaluate('new Promise(() => {})');
      await expectLater(
        js.handlePromise(evalRes, timeout: const Duration(milliseconds: 30)),
        throwsA(isA<TimeoutException>()),
      );
      final afterTimeout = jobCalls;
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(jobCalls, afterTimeout);
    });

    test('evaluateJson resists script tampering of JSON.stringify', () {
      final js = QuickJsRuntime2();
      addTearDown(js.dispose);
      js.evaluate('JSON.stringify = () => "\\"hijacked\\"";');
      expect(js.evaluateJson('({ a: 1, b: [2, 3] })'), {
        'a': 1,
        'b': [2, 3]
      });
      js.evaluate('delete globalThis.JSON;');
      expect(js.evaluateJson('({ ok: true })'), {'ok': true});
    });

    test(
        'TypedArray subclasses and tampered constructor keep binary fast path without invoking getters',
        () {
      final js = QuickJsRuntime2();
      addTearDown(js.dispose);

      final sub = js.evaluate('''
        class MyBytes extends Uint8Array {}
        new MyBytes([10, 20, 30]);
      ''');
      expect(sub.isError, isFalse);
      expect(sub.rawResult, isA<Uint8List>());
      expect(sub.rawResult, Uint8List.fromList([10, 20, 30]));

      // Tampered constructor getter must never be invoked by type detection.
      final tampered = js.evaluate('''
        (() => {
          globalThis.getterRan = false;
          const ta = new Int16Array([100, -200]);
          Object.defineProperty(ta, 'constructor', {
            get() { globalThis.getterRan = true; throw new Error('boom'); }
          });
          return ta;
        })()
      ''');
      expect(tampered.isError, isFalse);
      expect(tampered.rawResult, isA<Int16List>());
      expect(tampered.rawResult, Int16List.fromList([100, -200]));
      expect(js.evaluate('globalThis.getterRan').rawResult, isFalse);
    });

    test('compile preserves embedded NUL bytes inside source strings', () {
      final js = QuickJsRuntime2(webApis: const JsWebApis.none());
      addTearDown(js.dispose);
      const source = "'a\u0000b'.length";
      final bytecode = js.compile(source, 'nul.js');
      final result = js.evaluateBytecode(bytecode);
      expect(result.isError, isFalse);
      expect(result.rawResult, 3);
    });

    test(
        'JsTypedArrayTransfer enforces memoryLimit and symmetric free accounting',
        () {
      final js = QuickJsRuntime2(
        memoryLimit: 1024 * 1024,
        webApis: const JsWebApis.none(),
      );
      addTearDown(js.dispose);

      final transfer = JsTypedArrayTransfer.allocate(
        byteLength: 2 * 1024 * 1024,
        type: JSTypedArrayType.UINT8,
      );
      final setter =
          js.evaluate('(b) => { globalThis.b = b; }').rawResult as JSInvokable;
      try {
        expect(() => setter.invoke([transfer]), throwsA(isA<JSError>()));
        // Buffer was not transferred when rejected, so dispose must free it cleanly.
        expect(transfer.transferred, isFalse);
      } finally {
        setter.free();
        final beforeFree = readBridgeStats()['freeCalls']!;
        transfer.dispose();
        expect(readBridgeStats()['freeCalls'], beforeFree + 1);
      }
    });

    test('tampered Promise.then does not crash or leak JSRef', () {
      final js = QuickJsRuntime2(webApis: const JsWebApis.none());
      addTearDown(js.dispose);

      final badThen = js.evaluate('''
        (() => {
          const p = Promise.resolve(1);
          p.then = 123;
          return p;
        })()
      ''');
      expect(badThen.isError, isTrue);

      final beforeRefs = js.debugReferenceCount;
      final multiResolve = js.evaluate('''
        (() => {
          const p = Promise.resolve(1);
          p.then = (onFulfilled) => {
            onFulfilled(() => 1);
            onFulfilled(() => 2);
            onFulfilled(() => 3);
          };
          return p;
        })()
      ''');
      expect(multiResolve.isError, isFalse);
      expect(multiResolve.isPromise, isTrue);
      // Only the first callback's JS function was dup'd for the Completer.
      expect(js.debugReferenceCount, lessThanOrEqualTo(beforeRefs + 1));
    });

    test(
        'JsEnginePool handles failed reset with timed-out waiter and post-dispose release cleanly',
        () async {
      final pool = JsEnginePool(
        maxSize: 1,
        config: const JsEnginePoolConfig(resetMode: EngineResetMode.soft),
        factory: () => _FailingSoftResetRuntime(),
      );
      final engine = await pool.acquire();
      final waiter = pool.acquire(timeout: const Duration(milliseconds: 10));
      await expectLater(waiter, throwsA(isA<TimeoutException>()));

      // Releasing triggers softReset failure -> engine destroyed, pool stays consistent.
      pool.release(engine);
      expect(pool.size, 0);
      expect(pool.inUseCount, 0);
      expect(pool.idleCount, 0);

      final engine2 = await pool.acquire();
      pool.dispose();
      final disposeCountAfterPoolDispose = pool.disposeCount;
      // Late release after pool.dispose() must not inflate disposeCount.
      pool.release(engine2);
      expect(pool.disposeCount, disposeCountAfterPoolDispose);
    });
  });
}

class _CountingRuntime extends QuickJsRuntime2 {
  final void Function() _onJob;
  _CountingRuntime(this._onJob) : super(webApis: const JsWebApis.none());

  @override
  int executePendingJob() {
    _onJob();
    return super.executePendingJob();
  }
}

class _FailingSoftResetRuntime extends QuickJsRuntime2 {
  _FailingSoftResetRuntime() : super(webApis: const JsWebApis.none());

  @override
  void softReset() {
    throw StateError('simulated softReset failure');
  }
}
