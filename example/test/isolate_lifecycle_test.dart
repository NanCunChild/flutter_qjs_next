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
