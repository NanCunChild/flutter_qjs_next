import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_qjs_next/diagnostics.dart';
import 'package:flutter_qjs_next/flutter_qjs_next.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Per-container resource usage (memory + CPU)', () {
    test(
      'QuickJsRuntime.getResourceUsage tracks heap, peak, external buffers, and CPU',
      () {
        final js = QuickJsRuntime(
          memoryLimit: 16 * 1024 * 1024,
          webApis: const JsWebApis.none(),
        );
        addTearDown(js.dispose);

        final initial = js.getResourceUsage();
        expect(initial, isNotNull);
        expect(initial!.mallocBytes, greaterThan(0));
        expect(initial.mallocLimit, 16 * 1024 * 1024);
        expect(
          initial.peakMallocBytes,
          greaterThanOrEqualTo(initial.mallocBytes),
        );
        expect(initial.mallocCount, greaterThan(0));
        expect(initial.isExecuting, isFalse);

        // Allocate a sizable JS array, measure peak, then release + GC.
        js.eval('''
          globalThis.buf = new Uint8Array(2 * 1024 * 1024);
          globalThis.buf.fill(7);
          let acc = 0;
          for (let i = 0; i < 200000; i++) acc += i;
          acc;
        ''');

        final afterAlloc = js.getResourceUsage()!;
        expect(afterAlloc.mallocBytes, greaterThan(2 * 1024 * 1024));
        expect(
          afterAlloc.peakMallocBytes,
          greaterThanOrEqualTo(afterAlloc.mallocBytes),
        );
        expect(afterAlloc.cpuTime.inMicroseconds, greaterThan(0));
        expect(afterAlloc.activeWallTime.inMicroseconds, greaterThan(0));
        expect(afterAlloc.evalCount, greaterThan(initial.evalCount));
        expect(afterAlloc.interruptPollCount, greaterThan(0));

        js.eval('globalThis.buf = null;');
        js.runGC();
        final afterGc = js.getResourceUsage()!;
        expect(afterGc.mallocBytes, lessThan(afterAlloc.mallocBytes));
        expect(
          afterGc.peakMallocBytes,
          greaterThanOrEqualTo(afterAlloc.mallocBytes),
        );

        // Verify external owned buffers (Dart Uint8List -> JS TypedArray) are tracked.
        final setter = js.eval('(b) => { globalThis.ext = b; }') as JsInvokable;
        try {
          setter.invoke([Uint8List(512 * 1024)]);
        } finally {
          setter.dispose();
        }
        final withExternal = js.getResourceUsage()!;
        expect(
          withExternal.externalOwnedBytes,
          greaterThanOrEqualTo(512 * 1024),
        );
        expect(
          withExternal.peakExternalOwnedBytes,
          greaterThanOrEqualTo(512 * 1024),
        );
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
        js.eval('globalThis.ext = null;');
        js.runGC();
        final afterExternalGc = js.getResourceUsage()!;
        expect(afterExternalGc.externalOwnedBytes, 0);
        expect(
          afterExternalGc.peakExternalOwnedBytes,
          greaterThanOrEqualTo(512 * 1024),
        );

        // Extended JsMemoryUsage fields are populated.
        js.eval('globalThis.sampleFn = (x) => x + 1;');
        final detailed = js.getMemoryUsage()!;
        expect(detailed.shapeCount, greaterThan(0));
        expect(detailed.jsFuncCount, greaterThan(0));
        expect(detailed.cFuncCount, greaterThan(0));
        expect(detailed.arrayCount, greaterThanOrEqualTo(0));
        expect(
          JsMemoryUsage.fromMap(detailed.toMap()).shapeSize,
          detailed.shapeSize,
        );

        js.dispose();
        expect(js.getResourceUsage(), isNull);
      },
    );

    test(
      'JsIsolateRuntime.getResourceUsage is live and non-blocking during a tight JS loop',
      () async {
        final qjs = JsIsolateRuntime(memoryLimit: 16 * 1024 * 1024);
        addTearDown(
          () => qjs.terminate(grace: const Duration(milliseconds: 200)),
        );
        expect(qjs.getResourceUsage(), isNull);

        final evalFuture = qjs.eval('''
          globalThis.arr = new Uint8Array(1024 * 1024);
          let x = 0;
          while (true) { x = (x + 1) | 0; }
        ''');
        final evalDone = expectLater(evalFuture, throwsA(isA<JsError>()));

        // Wait until the worker finishes parsing, allocates `arr`, and enters
        // the synchronous `while (true)` loop.
        JsResourceUsage? sample1;
        for (var i = 0; i < 100; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          final usage = qjs.getResourceUsage();
          if (usage != null &&
              usage.isExecuting &&
              usage.cpuTime.inMicroseconds > 0 &&
              usage.mallocBytes > 1024 * 1024 &&
              usage.interruptPollCount > 0) {
            sample1 = usage;
            break;
          }
        }
        expect(
          sample1,
          isNotNull,
          reason: 'expected live non-blocking sample while loop runs',
        );
        expect(sample1!.isExecuting, isTrue);
        expect(sample1.mallocBytes, greaterThan(1024 * 1024));
        expect(sample1.mallocLimit, 16 * 1024 * 1024);
        expect(sample1.interruptPollCount, greaterThan(0));

        await Future<void>.delayed(const Duration(milliseconds: 40));
        final sample2 = qjs.getResourceUsage()!;
        expect(sample2.isExecuting, isTrue);
        expect(sample2.cpuTime, greaterThan(sample1.cpuTime));
        expect(sample2.activeWallTime, greaterThan(sample1.activeWallTime));
        expect(
          sample2.interruptPollCount,
          greaterThan(sample1.interruptPollCount),
        );

        qjs.interrupt('done sampling');
        await evalDone;
        await qjs.terminate(grace: const Duration(milliseconds: 200));
        expect(qjs.getResourceUsage(), isNull);
      },
    );

    test(
      'JsIsolateRuntime.getMemoryUsage responds immediately while an async eval awaits',
      () async {
        final qjs = JsIsolateRuntime();
        final gate = Completer<int>();
        qjs.setHostFunctions({'waitGate': () => gate.future});
        try {
          final evalFuture = qjs.eval('(async () => await waitGate())()');
          await Future<void>.delayed(const Duration(milliseconds: 40));

          // Out-of-band #memory must complete while waitGate() is still pending.
          final sw = Stopwatch()..start();
          final usage = await qjs.getMemoryUsage().timeout(
                const Duration(milliseconds: 500),
              );
          expect(usage, isNotNull);
          expect(usage!.mallocSize, greaterThan(0));
          expect(usage.shapeCount, greaterThan(0));
          expect(sw.elapsedMilliseconds, lessThan(400));

          // Idle await must not report isExecuting or burn CPU.
          final res1 = qjs.getResourceUsage()!;
          expect(res1.isExecuting, isFalse);
          await Future<void>.delayed(const Duration(milliseconds: 30));
          final res2 = qjs.getResourceUsage()!;
          expect(res2.cpuTime, res1.cpuTime);

          gate.complete(99);
          expect(await evalFuture, 99);
        } finally {
          await qjs.close();
        }
      },
    );
  });

  group('Interruption hardening & anti-escape', () {
    test('try/catch around a host call cannot escape wallDeadline', () async {
      final qjs = JsIsolateRuntime(
        wallDeadline: const Duration(milliseconds: 60),
      );
      final never = Completer<dynamic>();
      qjs.setHostFunctions({'wait': () => never.future});
      Object? error;
      try {
        await qjs.eval('''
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
      expect(error, isA<JsError>());
      expect(
        (error as JsError).interruptReason,
        JsInterruptReason.wallDeadline,
      );
    });

    test('wallDeadline aborts a pure JS unsettled Promise', () async {
      final qjs = JsIsolateRuntime(
        wallDeadline: const Duration(milliseconds: 60),
      );
      final sw = Stopwatch()..start();
      Object? error;
      try {
        await qjs
            .eval('new Promise(() => {})')
            .timeout(const Duration(seconds: 2));
      } catch (e) {
        error = e;
      } finally {
        await qjs.terminate(grace: const Duration(milliseconds: 200));
      }
      expect(error, isA<JsError>());
      expect(
        (error as JsError).interruptReason,
        JsInterruptReason.wallDeadline,
      );
      expect(sw.elapsedMilliseconds, lessThan(1000));
    });

    test(
      'interrupt() stops pure JS Promise, preserves reason, blocks follow-up eval, and does not deadlock close()',
      () async {
        final qjs = JsIsolateRuntime();
        final evalFuture = qjs.eval('new Promise(() => {})');
        Object? evalError;
        final evalDone = evalFuture.then<void>(
          (_) {},
          onError: (Object e) => evalError = e,
        );
        await Future<void>.delayed(const Duration(milliseconds: 40));

        qjs.interrupt('user_navigated_away');
        await evalDone.timeout(const Duration(seconds: 1));
        expect(evalError, isA<JsError>());
        expect(
          (evalError as JsError).interruptReason,
          JsInterruptReason.cancelled,
        );
        expect(evalError.toString(), contains('user_navigated_away'));

        // Follow-up short eval must be rejected immediately with the custom reason.
        Object? followUpError;
        try {
          await qjs.eval('1 + 1').timeout(const Duration(seconds: 1));
        } catch (e) {
          followUpError = e;
        }
        expect(followUpError, isA<JsError>());
        expect(
          (followUpError as JsError).message,
          contains('user_navigated_away'),
        );

        // Graceful close() must complete promptly without deadlocking, and reset
        // interrupt state so a fresh worker can run again.
        await qjs.close().timeout(const Duration(seconds: 2));
        expect(qjs.lastInterruptReason, JsInterruptReason.none);
        expect(await qjs.eval('2 + 3'), 5);
        await qjs.close();
      },
    );

    test(
      'interrupted remote moduleHandler reports CancellationError, not module_not_found',
      () async {
        final pending = Completer<String>();
        final qjs = JsIsolateRuntime(moduleHandler: (name) => pending.future);
        final evalFuture = qjs.eval(
          "import { x } from './mod.js'; globalThis.x = x;",
          sourceUrl: 'entry.js',
          evalMode: JsEvalMode.module,
        );
        Object? error;
        final done = evalFuture.then<void>(
          (_) {},
          onError: (Object e) => error = e,
        );
        await Future<void>.delayed(const Duration(milliseconds: 40));
        qjs.interrupt('cancelled_during_import');
        await done.timeout(const Duration(seconds: 2));

        expect(error, isA<JsError>());
        final jsErr = error as JsError;
        expect(jsErr.code, JsErrorCode.cancelled);
        expect(jsErr.category, 'CancellationError');
        expect(jsErr.interruptReason, JsInterruptReason.cancelled);

        // Late host resolution after interruption must be safely ignored.
        pending.complete('export const x = 1;');
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await qjs.terminate(grace: const Duration(milliseconds: 200));
      },
    );

    test('remote moduleHandler wait does not drain executionBudget', () async {
      final qjs = JsIsolateRuntime(
        executionBudget: const Duration(milliseconds: 60),
        moduleHandler: (name) async {
          await Future<void>.delayed(const Duration(milliseconds: 110));
          return 'export const answer = 42;';
        },
      );
      try {
        await qjs.eval(
          "import { answer } from './slow.js'; globalThis.ans = answer;",
          sourceUrl: 'entry.js',
          evalMode: JsEvalMode.module,
        );
        expect(await qjs.eval('globalThis.ans'), 42);
      } finally {
        await qjs.close();
      }
    });

    test(
      'immediate terminate during worker spawn fails cleanly without worker crash',
      () async {
        final qjs = JsIsolateRuntime();
        final evalFuture = qjs.eval('1 + 1');
        Object? caught;
        final done = evalFuture.then<void>(
          (_) {},
          onError: (Object e) => caught = e,
        );
        await qjs.terminate(grace: const Duration(milliseconds: 300));
        await done.timeout(const Duration(seconds: 1));
        expect(caught, isA<JsError>());
        expect(
            (caught as JsError).interruptReason, JsInterruptReason.cancelled);
      },
    );

    test(
      'pre-cancelled JsInterruptHandle initializes runtime cleanly and interrupts first eval',
      () {
        final handle = JsInterruptHandle.create();
        handle.cancel();
        final js = QuickJsRuntime(interruptHandle: handle);
        try {
          expect(
            () => js.eval('1 + 1'),
            throwsA(
              isA<JsError>().having(
                (e) => e.interruptReason,
                'interruptReason',
                JsInterruptReason.cancelled,
              ),
            ),
          );
        } finally {
          js.dispose();
          handle.dispose();
        }
      },
    );

    test(
      'reading JsInterruptHandle.reason has no side effects and does not double-count budget',
      () {
        final handle = JsInterruptHandle.create();
        handle.resetBudget(const Duration(milliseconds: 500));
        final js = QuickJsRuntime(
          interruptHandle: handle,
          webApis: const JsWebApis.none(),
        );
        try {
          for (var i = 0; i < 50; i++) {
            js.eval(
              '(() => { let s = 0; for (let j = 0; j < 200; j++) s += j; return s; })()',
            );
            expect(handle.reason, JsInterruptReason.none);
          }
        } finally {
          js.dispose();
          handle.dispose();
        }
      },
    );

    test('callTimeout interrupts giant BigInt exponentiation / stringification',
        () {
      final js = QuickJsRuntime(
        callTimeout: const Duration(milliseconds: 30),
        memoryLimit: 64 * 1024 * 1024,
      );
      addTearDown(js.dispose);
      final sw = Stopwatch()..start();
      expect(
        () => js.eval('(10n ** 250000n).toString().length'),
        throwsA(
          isA<JsError>().having(
            (e) => e.interruptReason,
            'interruptReason',
            JsInterruptReason.timeout,
          ),
        ),
      );
      sw.stop();
      expect(sw.elapsedMilliseconds, lessThan(1500));
    });
  });

  group('Stability & boundary hardening', () {
    test('awaitPromise timeout stops background job polling timer', () async {
      var jobCalls = 0;
      final js = _CountingRuntime(() => jobCalls++);
      addTearDown(js.dispose);

      final pending = js.eval('new Promise(() => {})');
      await expectLater(
        js.awaitPromise(pending, timeout: const Duration(milliseconds: 30)),
        throwsA(isA<TimeoutException>()),
      );
      final afterTimeout = jobCalls;
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(jobCalls, afterTimeout);
    });

    test('evalJson resists script tampering of JSON.stringify', () {
      final js = QuickJsRuntime();
      addTearDown(js.dispose);
      js.eval('JSON.stringify = () => "\\"hijacked\\"";');
      expect(js.evalJson('({ a: 1, b: [2, 3] })'), {
        'a': 1,
        'b': [2, 3],
      });
      js.eval('delete globalThis.JSON;');
      expect(js.evalJson('({ ok: true })'), {'ok': true});
    });

    test(
      'TypedArray subclasses and tampered constructor keep binary fast path without invoking getters',
      () {
        final js = QuickJsRuntime();
        addTearDown(js.dispose);

        final sub = js.eval('''
          class MyBytes extends Uint8Array {}
          new MyBytes([10, 20, 30]);
        ''');
        expect(sub, isA<Uint8List>());
        expect(sub, Uint8List.fromList([10, 20, 30]));

        // Tampered constructor getter must never be invoked by type detection.
        final tampered = js.eval('''
          (() => {
            globalThis.getterRan = false;
            const ta = new Int16Array([100, -200]);
            Object.defineProperty(ta, 'constructor', {
              get() { globalThis.getterRan = true; throw new Error('boom'); }
            });
            return ta;
          })()
        ''');
        expect(tampered, isA<Int16List>());
        expect(tampered, Int16List.fromList([100, -200]));
        expect(js.eval('globalThis.getterRan'), isFalse);
      },
    );

    test('compile preserves embedded NUL bytes inside source strings', () {
      final js = QuickJsRuntime(webApis: const JsWebApis.none());
      addTearDown(js.dispose);
      const source = "'a\u0000b'.length";
      final bytecode = js.compile(source, 'nul.js');
      expect(js.evalBytecode(bytecode), 3);
    });

    test(
      'JsTypedArrayTransfer enforces memoryLimit and symmetric free accounting',
      () {
        final js = QuickJsRuntime(
          memoryLimit: 1024 * 1024,
          webApis: const JsWebApis.none(),
        );
        addTearDown(js.dispose);

        final transfer = JsTypedArrayTransfer.of(
          JsTypedArrayKind.uint8,
          2 * 1024 * 1024,
        );
        final setter = js.eval('(b) => { globalThis.b = b; }') as JsInvokable;
        try {
          expect(() => setter.invoke([transfer]), throwsA(isA<JsError>()));
          // Buffer was not transferred when rejected, so dispose must free it cleanly.
          expect(transfer.isTransferred, isFalse);
        } finally {
          setter.dispose();
          final beforeFree = readBridgeStatsReport().freeCalls;
          transfer.dispose();
          expect(readBridgeStatsReport().freeCalls, beforeFree + 1);
        }
      },
    );

    test('tampered Promise.then does not crash or leak JSRef', () {
      final js = QuickJsRuntime(webApis: const JsWebApis.none());
      addTearDown(js.dispose);

      expect(
        () => js.eval('''
          (() => {
            const p = Promise.resolve(1);
            p.then = 123;
            return p;
          })()
        '''),
        throwsA(isA<JsError>()),
      );

      final beforeRefs = js.debugReferenceCount;
      final multiResolve = js.eval('''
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
      expect(multiResolve, isA<Future>());
      // Only the first callback's JS function was dup'd for the Completer.
      expect(js.debugReferenceCount, lessThanOrEqualTo(beforeRefs + 1));
    });

    test(
      'JsRuntimePool handles failed reset with timed-out waiter and post-dispose release cleanly',
      () async {
        final pool = JsRuntimePool(
          maxSize: 1,
          config: const JsRuntimePoolConfig(resetMode: JsResetMode.soft),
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
      },
    );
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

class _FailingSoftResetRuntime extends QuickJsRuntime {
  _FailingSoftResetRuntime() : super(webApis: const JsWebApis.none());

  @override
  void softReset() {
    throw StateError('simulated softReset failure');
  }
}
