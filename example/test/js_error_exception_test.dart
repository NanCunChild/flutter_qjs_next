import 'package:flutter_qjs_next/flutter_qjs.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('JsError Exception contract & B1/B2 regressions', () {
    test('JSError implements Exception and supports structured + copyWith', () {
      final base = JSError.structured(
        message: 'boom',
        stack: 'at line 1',
        code: JsErrorCode.cancelled,
        category: 'CancellationError',
        interruptReason: JsInterruptReason.cancelled,
      );
      expect(base, isA<Exception>());
      expect(base.message, 'boom');
      expect(base.stack, 'at line 1');
      expect(base.code, 'cancelled');
      expect(base.category, 'CancellationError');
      expect(base.interruptReason, JsInterruptReason.cancelled);

      final updated = base.copyWith(
        message: 'updated',
        code: JsErrorCode.moduleNotFound,
        category: 'ModuleError',
      );
      expect(updated.message, 'updated');
      expect(updated.stack, 'at line 1');
      expect(updated.code, 'module_not_found');
      expect(updated.category, 'ModuleError');
      expect(updated.interruptReason, JsInterruptReason.cancelled);
      // Original must remain unchanged.
      expect(base.message, 'boom');
      expect(base.code, 'cancelled');

      expect(JsErrorCode.isolateExited, 'isolate_exited');
      expect(JsErrorCode.isolateSpawnFailed, 'isolate_spawn_failed');
      expect(JsErrorCode.isolateInitFailed, 'isolate_init_failed');
      expect(JsErrorCode.isolateError, 'isolate_error');
    });

    test('passing and throwing JSError across _dartToJs does not overflow', () {
      final js = QuickJsRuntime2(webApis: const JsWebApis.none());
      addTearDown(js.dispose);

      final setter =
          js.evaluate('(k, v) => { globalThis[k] = v; }').rawResult
              as JSInvokable;
      addTearDown(setter.free);

      final structured = JSError.structured(
        message: 'host failure',
        stack: 'dart:frame',
        code: 'E_CUSTOM',
        category: 'HostError',
        interruptReason: JsInterruptReason.timeout,
      );
      setter.invoke(['throwErr', () => throw structured]);
      setter.invoke(['passErr', () => structured]);

      final thrownInfo = js.evaluate('''
        (() => {
          try {
            throwErr();
            return null;
          } catch (e) {
            return [e.name, e.message, e.code, e.category, e.interruptReason];
          }
        })()
      ''');
      expect(thrownInfo.isError, isFalse);
      expect(thrownInfo.rawResult, [
        'HostError',
        'host failure',
        'E_CUSTOM',
        'HostError',
        'timeout',
      ]);

      final passedInfo = js.evaluate('''
        (() => {
          const e = passErr();
          return [e instanceof Error, e.name, e.message, e.code, e.category];
        })()
      ''');
      expect(passedInfo.isError, isFalse);
      expect(passedInfo.rawResult, [
        true,
        'HostError',
        'host failure',
        'E_CUSTOM',
        'HostError',
      ]);
    });

    test(
      'sending and throwing JSError across IsolateQjs _encodeData does not overflow',
      () async {
        final qjs = IsolateQjs();
        qjs.setHostFunctions({
          'failStructured': () => throw JSError.structured(
            message: 'isolate host boom',
            stack: 'host:stack',
            code: 'E_ISO',
            category: 'HostError',
            interruptReason: JsInterruptReason.cancelled,
          ),
          'returnStructured': () => JSError.structured(
            message: 'returned err',
            stack: 'host:ret',
            code: 'E_RET',
            category: 'RetError',
          ),
        });
        try {
          final caught = await qjs.evaluate('''
            (async () => {
              try {
                await failStructured();
                return null;
              } catch (e) {
                return [e.name, e.message, e.code, e.category, e.interruptReason];
              }
            })()
          ''');
          expect(caught, [
            'HostError',
            'isolate host boom',
            'E_ISO',
            'HostError',
            'cancelled',
          ]);

          final returned = await qjs.evaluate('''
            (async () => {
              const e = await returnStructured();
              return [e instanceof Error, e.name, e.message, e.code, e.category];
            })()
          ''');
          expect(returned, [
            true,
            'RetError',
            'returned err',
            'E_RET',
            'RetError',
          ]);

          // JS throwing back to Dart must be catchable as Exception & JSError.
          Exception? caughtException;
          try {
            await qjs.evaluate('throw new TypeError("js boom")');
          } on Exception catch (e) {
            caughtException = e;
          }
          expect(caughtException, isA<JSError>());
          expect((caughtException as JSError).message, contains('js boom'));
        } finally {
          await qjs.close();
        }
      },
    );
  });
}
