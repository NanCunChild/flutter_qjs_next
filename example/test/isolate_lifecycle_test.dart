import 'dart:async';

import 'package:flutter_qjs_next/flutter_qjs_next.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('JsIsolateRuntime lifecycle and interruption', () {
    test('interrupt preempts a synchronous infinite loop', () async {
      final qjs = JsIsolateRuntime();
      final future = qjs.eval('while (true) {}');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final sw = Stopwatch()..start();
      qjs.interrupt();
      Object? error;
      try {
        await future.timeout(const Duration(seconds: 2));
      } catch (e) {
        error = e;
      }
      expect(error, isA<JsError>());
      expect((error as JsError).interruptReason, JsInterruptReason.cancelled);
      expect(sw.elapsedMilliseconds, lessThan(1500));
      expect(qjs.lastInterruptReason, JsInterruptReason.cancelled);
      await qjs.terminate(grace: const Duration(milliseconds: 200));
    });

    test('execution budget accumulates across async host chunks', () async {
      final qjs = JsIsolateRuntime(
        executionBudget: const Duration(milliseconds: 90),
      );
      qjs.setHostFunctions({
        'tick': () => Future<void>.delayed(const Duration(milliseconds: 15)),
      });
      Object? error;
      try {
        await qjs.eval('''
              (async () => {
                for (let i = 0; i < 12; i++) {
                  const end = Date.now() + 20;
                  while (Date.now() < end) {}
                  await tick();
                }
                return 'finished';
              })()
            ''').timeout(const Duration(seconds: 3));
      } catch (e) {
        error = e;
      }
      expect(error, isA<JsError>());
      expect(
        (error as JsError).interruptReason,
        JsInterruptReason.executionBudget,
      );
      await qjs.terminate(grace: const Duration(milliseconds: 200));
    });

    test('wall deadline abandons an idle host Future', () async {
      final qjs = JsIsolateRuntime(
        wallDeadline: const Duration(milliseconds: 80),
      );
      final never = Completer<dynamic>();
      qjs.setHostFunctions({'wait': () => never.future});
      final sw = Stopwatch()..start();
      Object? error;
      try {
        await qjs
            .eval("(async () => { await wait(); return 'late'; })()")
            .timeout(const Duration(seconds: 2));
      } catch (e) {
        error = e;
      }
      expect(error, isA<JsError>());
      expect(
        (error as JsError).interruptReason,
        JsInterruptReason.wallDeadline,
      );
      expect(sw.elapsedMilliseconds, lessThan(1500));
      expect(qjs.pendingHostCallCount, 0);
      await qjs.terminate(grace: const Duration(milliseconds: 200));
    });

    test(
      'terminate during a blocked host call fails pending work promptly',
      () async {
        final qjs = JsIsolateRuntime();
        final never = Completer<dynamic>();
        qjs.setHostFunctions({'wait': () => never.future});
        final eval = qjs.eval('(async () => { await wait(); return 1; })()');
        final evalExpectation = expectLater(eval, throwsA(isA<JsError>()));
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(qjs.pendingHostCallCount, greaterThan(0));
        final sw = Stopwatch()..start();
        await qjs.terminate(grace: const Duration(milliseconds: 300));
        expect(sw.elapsedMilliseconds, lessThan(1500));
        expect(qjs.pendingHostCallCount, 0);
        await evalExpectation;
        await qjs.close();
        await qjs.terminate();
        await expectLater(qjs.eval('1'), throwsA(isA<StateError>()));
      },
    );

    test('close is idempotent and waits for a pending eval', () async {
      final qjs = JsIsolateRuntime();
      qjs.setHostFunctions({
        'slow': () => Future<int>.delayed(
              const Duration(milliseconds: 80),
              () => 7,
            ),
      });
      final eval = qjs.eval('(async () => await slow())()');
      final close1 = qjs.close();
      final close2 = qjs.close();
      expect(identical(close1, close2), isTrue);
      expect(await eval.timeout(const Duration(seconds: 2)), 7);
      await close1;
      await qjs.close();
    });

    test('memory usage and per-eval module sources', () async {
      final qjs = JsIsolateRuntime();
      try {
        expect(await qjs.eval('1 + 1'), 2);
        final usage = await qjs.getMemoryUsage();
        expect(usage, isNotNull);
        expect(usage!.memoryUsedSize, greaterThan(0));
        expect(
          await qjs.eval(
            "import { value } from './mod.js'; globalThis.m = value;",
            sourceUrl: 'entry.js',
            evalMode: JsEvalMode.module,
            moduleSources: {'mod.js': 'export const value = 42;'},
          ),
          isNull,
        );
        expect(await qjs.eval('globalThis.m'), 42);
        Object? error;
        try {
          await qjs.eval(
            "import './missing.js';",
            sourceUrl: 'entry2.js',
            evalMode: JsEvalMode.module,
          );
        } catch (e) {
          error = e;
        }
        expect(error, isA<JsError>());
        expect((error as JsError).code, JsErrorCode.moduleNotFound);
      } finally {
        await qjs.close();
      }
      expect(await qjs.getMemoryUsage(), isNull);
    });

    test('close allows a later eval to recreate the worker', () async {
      final qjs = JsIsolateRuntime();
      expect(await qjs.eval('1 + 1'), 2);
      await qjs.close();
      expect(await qjs.eval('2 + 2'), 4);
      await qjs.close();
    });

    test(
      'constructor hostFunctions survive close() + reopen cleanly',
      () async {
        final qjs = JsIsolateRuntime(
          hostFunctions: {'mul': (int a, int b) => a * b},
        );
        try {
          expect(await qjs.eval('mul(6, 7)'), 42);
          await qjs.close();
          // Reopened worker must rebind constructor-supplied hostFunctions.
          expect(await qjs.eval('mul(3, 14)'), 42);
          // Additional per-session hostFunctions can also be registered after close.
          await qjs.close();
          qjs.setHostFunctions({'add': (int a, int b) => a + b});
          expect(
            await qjs.eval(
                '(async () => (await mul(2, 10)) + (await add(1, 21)))()'),
            42,
          );
        } finally {
          await qjs.dispose();
        }
      },
    );

    test(
      'returning JS JsInvokable from JsIsolateRuntime exits worker promptly on close()',
      () async {
        final qjs = JsIsolateRuntime();
        final fn = await qjs.eval('(x) => x + 1') as JsInvokable;
        expect(await fn.invoke([41]), 42);
        fn.dispose();

        // Worker must close its static invoke handler port and exit promptly
        // without hitting the 2-second _waitForExit timeout.
        final sw = Stopwatch()..start();
        await qjs.close();
        sw.stop();
        expect(sw.elapsedMilliseconds, lessThan(1200));

        // Even if close() happens before fn.dispose(), worker cleans up refs
        // cleanly without throwing reference leak, and late fn.dispose() is safe.
        final fn2 = await qjs.eval('(x) => x * 2') as JsInvokable;
        expect(await fn2.invoke([21]), 42);
        final sw2 = Stopwatch()..start();
        await qjs.close();
        sw2.stop();
        expect(sw2.elapsedMilliseconds, lessThan(1200));
        fn2.dispose();

        await qjs.dispose();
      },
    );

    test('terminate unblocks a pending moduleHandler resolution', () async {
      final qjs = JsIsolateRuntime();
      final pending = Completer<String>();
      final qjsWithHandler = JsIsolateRuntime(
        moduleHandler: (name) => pending.future,
      );
      final eval = qjsWithHandler.eval(
        "import { x } from './mod.js'; globalThis.x = x;",
        sourceUrl: 'entry.js',
        evalMode: JsEvalMode.module,
      );
      final expectation = expectLater(eval, throwsA(isA<JsError>()));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await qjsWithHandler
          .terminate(grace: const Duration(milliseconds: 300))
          .timeout(const Duration(seconds: 2));
      await expectation;
      // A late host resolution after termination must be ignored safely.
      pending.complete('export const x = 1;');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await qjs.close();
    });

    test('host errors preserve code/category across the bridge', () async {
      final qjs = JsIsolateRuntime();
      qjs.setHostFunctions({
        'fail': () => throw JsError.structured(
              message: 'boom',
              code: 'E_BOOM',
              category: 'HostError',
              interruptReason: JsInterruptReason.cancelled,
            ),
      });
      try {
        final result = await qjs.eval('''
          (async () => {
            try {
              await fail();
              return ['no error'];
            } catch (e) {
              return [e.name, e.code, e.category, e.message];
            }
          })()
        ''');
        expect(result, ['HostError', 'E_BOOM', 'HostError', 'boom']);
      } finally {
        await qjs.close();
      }
    });

    test(
      'C1/H9: unhandled Promise rejection carrying a JS function during close exits promptly and reopens cleanly',
      () async {
        final qjs = JsIsolateRuntime(
          hostPromiseRejectionHandler: (_) {},
        );
        addTearDown(qjs.dispose);

        await qjs.eval('''
          Promise.reject(() => 123);
          undefined;
        ''');

        final sw = Stopwatch()..start();
        await qjs.close();
        sw.stop();
        // Worker must close _invokeHandler AFTER qjs.close() drains pending jobs
        // rather than stalling for the 2-second exit timeout.
        expect(sw.elapsedMilliseconds, lessThan(1200));

        // Reopening after close must succeed cleanly and dispose without UAF.
        expect(await qjs.eval('20 + 22'), 42);
        await qjs.dispose();
      },
    );

    test(
      'C1/H9: close after wallDeadline allows clean reopen and tight wallDeadline is not extended',
      () async {
        final qjs = JsIsolateRuntime(
          wallDeadline: const Duration(milliseconds: 50),
        );
        addTearDown(qjs.dispose);

        final sw = Stopwatch()..start();
        await expectLater(
          qjs.eval('while (true) {}'),
          throwsA(
            isA<JsError>().having(
              (e) => e.interruptReason,
              'interruptReason',
              JsInterruptReason.wallDeadline,
            ),
          ),
        );
        sw.stop();
        expect(sw.elapsedMilliseconds, lessThan(1000));

        await qjs.close();
        // Reopened worker gets a fresh interrupt handle (no stale wallDeadline reason).
        expect(await qjs.eval('6 * 7'), 42);
        await qjs.dispose();
      },
    );

    test(
      'H10: JsRuntimePool.release does not strand waiters on factory failure',
      () async {
        var created = 0;
        final pool = JsRuntimePool(
          maxSize: 1,
          config: const JsRuntimePoolConfig(resetMode: JsResetMode.soft),
          factory: () {
            created++;
            if (created == 1) return _ThrowOnSoftResetRuntime();
            throw StateError('factory down');
          },
        );
        addTearDown(pool.dispose);

        final first = await pool.acquire();
        final w1 = pool.acquire(timeout: const Duration(seconds: 2));
        final w2 = pool.acquire(timeout: const Duration(seconds: 2));

        // Releasing triggers softReset failure -> replacement factory throws.
        // Because nothing remains leased or idle, BOTH w1 and w2 must fail promptly.
        pool.release(first);
        await expectLater(w1, throwsA(isA<StateError>()));
        await expectLater(w2, throwsA(isA<StateError>()));
        expect(pool.size, 0);
        expect(pool.inUseCount, 0);
        expect(pool.idleCount, 0);
      },
    );

    test(
      'H10: JsRuntimePool.release hands replacement to w2 if w1 timed out before refill',
      () async {
        var created = 0;
        final pool = JsRuntimePool(
          maxSize: 1,
          config: const JsRuntimePoolConfig(resetMode: JsResetMode.soft),
          factory: () {
            created++;
            if (created == 1) return _ThrowOnSoftResetRuntime();
            return QuickJsRuntime(webApis: const JsWebApis.none());
          },
        );
        addTearDown(pool.dispose);

        final first = await pool.acquire();
        final w1 = pool.acquire(timeout: const Duration(milliseconds: 10));
        final w2 = pool.acquire(timeout: const Duration(seconds: 2));
        await expectLater(w1, throwsA(isA<TimeoutException>()));

        pool.release(first);
        final acquiredByW2 = await w2;
        expect(acquiredByW2.eval('21 * 2'), 42);
        pool.release(acquiredByW2);
        expect(pool.idleCount, 1);
      },
    );

    test(
      'M5: JsLogger.log re-entrancy guard prevents stack overflow',
      () {
        final prevEnabled = JsLogger.enabled;
        final prevLevel = JsLogger.level;
        final prevHandler = JsLogger.handler;
        addTearDown(() {
          JsLogger.enabled = prevEnabled;
          JsLogger.level = prevLevel;
          JsLogger.handler = prevHandler;
        });

        var calls = 0;
        JsLogger.enabled = true;
        JsLogger.level = JsLogLevel.debug;
        JsLogger.handler = (level, message, error) {
          calls++;
          JsLogger.info('recursive log $calls');
        };
        JsLogger.info('trigger');
        expect(calls, 1);
      },
    );

    test(
      'M5: JsIsolateRuntime runGC concurrent with close/reopen never throws',
      () async {
        final qjs = JsIsolateRuntime(webApis: const JsWebApis.none());
        addTearDown(qjs.dispose);

        expect(await qjs.eval('1 + 1'), 2);
        final gcFuture = qjs.runGC();
        final closeFuture = qjs.close();
        await Future.wait<void>([gcFuture, closeFuture]);
        expect(await qjs.eval('2 + 2'), 4);
      },
    );

    test(
      'M5: JsIsolateRuntime worker log burst is rate-limited',
      () async {
        final prevEnabled = JsLogger.enabled;
        final prevLevel = JsLogger.level;
        final prevHandler = JsLogger.handler;
        addTearDown(() {
          JsLogger.enabled = prevEnabled;
          JsLogger.level = prevLevel;
          JsLogger.handler = prevHandler;
        });

        final received = <String>[];
        JsLogger.enabled = true;
        JsLogger.level = JsLogLevel.info;
        JsLogger.handler = (level, message, error) {
          received.add(message);
        };

        final qjs = JsIsolateRuntime(webApis: const JsWebApis.standard());
        addTearDown(qjs.dispose);
        await qjs.eval('for (let i = 0; i < 1200; i++) console.log("m" + i);');
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(received.length, lessThan(600));
        expect(
          received.any((m) => m.contains('log rate limit exceeded')),
          isTrue,
        );
      },
    );

    test(
      'M5: JsRuntimePool post-dispose release rejects foreign runtime and disposes pending mid-call engine',
      () async {
        // 1. Foreign runtime passed after dispose() must throw ArgumentError and stay alive.
        final pool1 = JsRuntimePool(
          maxSize: 1,
          config: const JsRuntimePoolConfig(webApis: JsWebApis.none()),
        );
        final owned = await pool1.acquire();
        final foreign = QuickJsRuntime(webApis: const JsWebApis.none());
        addTearDown(foreign.dispose);
        pool1.dispose();
        expect(owned.isDisposed, isTrue);
        // Releasing the already-disposed owned engine is an idempotent no-op.
        pool1.release(owned);
        expect(pool1.disposeCount, 1);
        // Releasing an unrelated foreign engine must NOT dispose it.
        expect(() => pool1.release(foreign), throwsArgumentError);
        expect(foreign.isDisposed, isFalse);
        expect(foreign.eval('3 + 4'), 7);

        // 2. Mid-call pool.dispose() retains engine in _pendingDispose until release().
        final pool2 = JsRuntimePool(
          maxSize: 1,
          config: const JsRuntimePoolConfig(webApis: JsWebApis.none()),
        );
        late JsRuntime leased;
        await pool2.withRuntime((rt) {
          leased = rt;
          rt.onMessage('disposePool', (_) {
            pool2.dispose();
            // Still mid-call, so native runtime could not be disposed yet.
            expect(rt.isDisposed, isFalse);
            return null;
          });
          rt.eval('sendMessage("disposePool", null)');
        });
        // Once withRuntime's finally called release(), teardown completed.
        expect(leased.isDisposed, isTrue);
        expect(pool2.disposeCount, 1);
      },
    );
  });

  group('QuickJS JSON interruption', () {
    test('callTimeout interrupts JSON.parse of a large payload', () {
      final js = QuickJsRuntime(
        callTimeout: const Duration(milliseconds: 30),
        memoryLimit: 0,
      );
      addTearDown(js.dispose);
      final payload = '[${List.filled(150000, '{"a":1}').join(',')}]';
      final setter = js.eval('(v) => { globalThis.big = v; }') as JsInvokable;
      setter.invoke([payload]);
      setter.dispose();
      final sw = Stopwatch()..start();
      expect(
        () => js.eval('JSON.parse(globalThis.big)'),
        throwsA(
          isA<JsError>().having(
            (e) => e.interruptReason,
            'interruptReason',
            JsInterruptReason.timeout,
          ),
        ),
      );
      expect(sw.elapsedMilliseconds, lessThan(2000));
    });

    test('callTimeout interrupts JSON.stringify of a large object', () {
      final js = QuickJsRuntime(
        callTimeout: const Duration(milliseconds: 30),
        memoryLimit: 0,
      );
      addTearDown(js.dispose);
      js.eval('globalThis.big = [];');
      for (var chunk = 0; chunk < 12; chunk++) {
        js.eval('''
          for (let i = 0; i < 10000; i++) big.push({a: i, b: 'text'});
          undefined;
        ''');
      }
      final sw = Stopwatch()..start();
      expect(
        () => js.eval('JSON.stringify(globalThis.big)'),
        throwsA(
          isA<JsError>().having(
            (e) => e.interruptReason,
            'interruptReason',
            JsInterruptReason.timeout,
          ),
        ),
      );
      expect(sw.elapsedMilliseconds, lessThan(2000));
    });
  });
}

class _ThrowOnSoftResetRuntime extends QuickJsRuntime {
  _ThrowOnSoftResetRuntime() : super(webApis: const JsWebApis.none());

  @override
  void softReset() {
    throw StateError('softReset boom');
  }
}
