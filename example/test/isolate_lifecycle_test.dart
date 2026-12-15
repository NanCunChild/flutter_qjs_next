import 'dart:async';

import 'package:flutter_qjs_next/flutter_qjs.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('IsolateQjs lifecycle and interruption', () {
    test('interrupt preempts a synchronous infinite loop', () async {
      final qjs = IsolateQjs();
      final future = qjs.evaluate('while (true) {}');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final sw = Stopwatch()..start();
      qjs.interrupt();
      Object? error;
      try {
        await future.timeout(const Duration(seconds: 2));
      } catch (e) {
        error = e;
      }
      expect(error, isA<JSError>());
      expect((error as JSError).interruptReason, JsInterruptReason.cancelled);
      expect(sw.elapsedMilliseconds, lessThan(1500));
      expect(qjs.lastInterruptReason, JsInterruptReason.cancelled);
      await qjs.terminate(grace: const Duration(milliseconds: 200));
    });

    test('execution budget accumulates across async host chunks', () async {
      final qjs = IsolateQjs(
        executionBudget: const Duration(milliseconds: 90),
      );
      qjs.setHostFunctions({
        'tick': () => Future<void>.delayed(const Duration(milliseconds: 15)),
      });
      Object? error;
      try {
        await qjs.evaluate('''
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
      expect(error, isA<JSError>());
      expect(
        (error as JSError).interruptReason,
        JsInterruptReason.executionBudget,
      );
      await qjs.terminate(grace: const Duration(milliseconds: 200));
    });

    test('wall deadline abandons an idle host Future', () async {
      final qjs = IsolateQjs(wallDeadline: const Duration(milliseconds: 80));
      final never = Completer<dynamic>();
      qjs.setHostFunctions({'wait': () => never.future});
      final sw = Stopwatch()..start();
      Object? error;
      try {
        await qjs
            .evaluate("(async () => { await wait(); return 'late'; })()")
            .timeout(const Duration(seconds: 2));
      } catch (e) {
        error = e;
      }
      expect(error, isA<JSError>());
      expect(
        (error as JSError).interruptReason,
        JsInterruptReason.wallDeadline,
      );
      expect(sw.elapsedMilliseconds, lessThan(1500));
      expect(qjs.pendingHostCallCount, 0);
      await qjs.terminate(grace: const Duration(milliseconds: 200));
    });

    test(
      'terminate during a blocked host call fails pending work promptly',
      () async {
        final qjs = IsolateQjs();
        final never = Completer<dynamic>();
        qjs.setHostFunctions({'wait': () => never.future});
        final eval = qjs.evaluate(
          '(async () => { await wait(); return 1; })()',
        );
        final evalExpectation = expectLater(eval, throwsA(isA<JSError>()));
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(qjs.pendingHostCallCount, greaterThan(0));
        final sw = Stopwatch()..start();
        await qjs.terminate(grace: const Duration(milliseconds: 300));
        expect(sw.elapsedMilliseconds, lessThan(1500));
        expect(qjs.pendingHostCallCount, 0);
        await evalExpectation;
        expect(await qjs.close(), isNull);
        await qjs.terminate();
        await expectLater(qjs.evaluate('1'), throwsA(isA<StateError>()));
      },
    );

    test('close is idempotent and waits for a pending evaluate', () async {
      final qjs = IsolateQjs();
      qjs.setHostFunctions({
        'slow': () => Future<int>.delayed(
              const Duration(milliseconds: 80),
              () => 7,
            ),
      });
      final eval = qjs.evaluate('(async () => await slow())()');
      final close1 = qjs.close();
      final close2 = qjs.close();
      expect(identical(close1, close2), isTrue);
      expect(await eval.timeout(const Duration(seconds: 2)), 7);
      expect(await close1, isNotNull);
      expect(qjs.close(), isNull);
    });

    test('memory usage and per-evaluate module sources', () async {
      final qjs = IsolateQjs();
      try {
        expect(await qjs.evaluate('1 + 1'), 2);
        final usage = await qjs.memoryUsage();
        expect(usage, isNotNull);
        expect(usage!.memoryUsedSize, greaterThan(0));
        expect(
          await qjs.evaluate(
            "import { value } from './mod.js'; globalThis.m = value;",
            name: 'entry.js',
            evalFlags: JSEvalFlag.MODULE,
            moduleSources: {'mod.js': 'export const value = 42;'},
          ),
          isNull,
        );
        expect(await qjs.evaluate('globalThis.m'), 42);
        Object? error;
        try {
          await qjs.evaluate(
            "import './missing.js';",
            name: 'entry2.js',
            evalFlags: JSEvalFlag.MODULE,
          );
        } catch (e) {
          error = e;
        }
        expect(error, isA<JSError>());
        expect((error as JSError).code, 'module_not_found');
      } finally {
        await qjs.close();
      }
      expect(await qjs.memoryUsage(), isNull);
    });

    test('close allows a later evaluate to recreate the worker', () async {
      final qjs = IsolateQjs();
      expect(await qjs.evaluate('1 + 1'), 2);
      expect(await qjs.close(), isTrue);
      expect(await qjs.evaluate('2 + 2'), 4);
      await qjs.close();
    });

    test('terminate unblocks a pending moduleHandler resolution', () async {
      final qjs = IsolateQjs();
      final pending = Completer<String>();
      final qjsWithHandler =
          IsolateQjs(moduleHandler: (name) => pending.future);
      final eval = qjsWithHandler.evaluate(
        "import { x } from './mod.js'; globalThis.x = x;",
        name: 'entry.js',
        evalFlags: JSEvalFlag.MODULE,
      );
      final expectation = expectLater(eval, throwsA(isA<JSError>()));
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
      final qjs = IsolateQjs();
      qjs.setHostFunctions({
        'fail': () => throw JSError(
              'boom',
              null,
              'E_BOOM',
              'HostError',
              JsInterruptReason.cancelled,
            ),
      });
      try {
        final result = await qjs.evaluate('''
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
    test('timeout interrupts JSON.parse of a large payload', () {
      final js = QuickJsRuntime2(timeout: 30, memoryLimit: 0);
      addTearDown(js.dispose);
      final payload = '[${List.filled(150000, '{"a":1}').join(',')}]';
      final setter = js.evaluate('(v) => { globalThis.big = v; }').rawResult
          as JSInvokable;
      setter.invoke([payload]);
      setter.free();
      final sw = Stopwatch()..start();
      final r = js.evaluate('JSON.parse(globalThis.big)');
      expect(r.isError, isTrue);
      expect(r.rawResult, isA<JSError>());
      expect(
        (r.rawResult as JSError).interruptReason,
        JsInterruptReason.timeout,
      );
      expect(sw.elapsedMilliseconds, lessThan(2000));
    });

    test('timeout interrupts JSON.stringify of a large object', () {
      final js = QuickJsRuntime2(timeout: 30, memoryLimit: 0);
      addTearDown(js.dispose);
      js.evaluate('''
        globalThis.big = [];
        for (let i = 0; i < 120000; i++) big.push({a: i, b: 'text'});
        undefined;
      ''');
      final sw = Stopwatch()..start();
      final r = js.evaluate('JSON.stringify(globalThis.big)');
      expect(r.isError, isTrue);
      expect(r.rawResult, isA<JSError>());
      expect(
        (r.rawResult as JSError).interruptReason,
        JsInterruptReason.timeout,
      );
      expect(sw.elapsedMilliseconds, lessThan(2000));
    });
  });
}
