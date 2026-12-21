// ignore_for_file: deprecated_member_use, unnecessary_import

import 'package:flutter_qjs_next/extensions/handle_promises.dart';
import 'package:flutter_qjs_next/flutter_qjs.dart';
import 'package:flutter_qjs_next/flutter_qjs_logger.dart';
import 'package:flutter_qjs_next/javascript_runtime.dart';
import 'package:flutter_qjs_next/js_engine_pool.dart';
import 'package:flutter_qjs_next/js_eval_result.dart';
import 'package:flutter_qjs_next/js_module_bundle.dart';
import 'package:flutter_qjs_next/quickjs/ffi.dart';
import 'package:flutter_qjs_next/quickjs/quickjs_runtime2.dart';
import 'package:flutter_qjs_next/web/web_apis.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('1.6.x backward-compatibility contract in 1.7.x', () {
    test('deprecated typedef aliases resolve to identical Dart types', () {
      expect(JavascriptRuntime, JsRuntime);
      expect(QuickJsRuntime2, QuickJsRuntime);
      expect(IsolateQjs, JsIsolateRuntime);
      expect(JSError, JsError);
      expect(JSInvokable, JsInvokable);
      expect(JsEnginePool, JsRuntimePool);
      expect(JsEnginePoolConfig, JsRuntimePoolConfig);
      expect(EngineResetMode, JsResetMode);
      expect(FlutterQjsLogger, JsLogger);
      expect(FlutterQjsLogLevel, JsLogLevel);
      expect(NativeHeapUsage, JsNativeHeapUsage);
      expect(JSRef, JsRef);
    });

    test(
        'legacy getJavascriptRuntime, evaluate*, handlePromise, channels, reset',
        () async {
      final JavascriptRuntime rt = getJavascriptRuntime(
        forceJavascriptCoreOnAndroid: true,
        xhr: false,
        extraArgs: const {'timeout': 2000, 'memoryLimit': 32 * 1024 * 1024},
      );
      addTearDown(rt.dispose);

      expect(rt, isA<QuickJsRuntime2>());
      final qjs = rt as QuickJsRuntime2;
      expect(qjs.timeout, 2000);
      expect(qjs.memoryLimit, 32 * 1024 * 1024);
      expect(qjs.debugReferenceCount, greaterThanOrEqualTo(0));
      expect(qjs.port, isNotNull);

      rt.setInspectable(true);
      rt.enableHandlePromises();
      // 1.7.0 no longer pollutes localContext on enableHandlePromises().
      expect(rt.localContext.containsKey('handlePromisesEnabled'), isFalse);

      final JsEvalResult sum = rt.evaluate('20 + 22', sourceUrl: 'legacy.js');
      expect(sum.isError, isFalse);
      expect(sum.rawResult, 42);
      expect(sum.stringResult, '42');
      expect(rt.convertValue<int>(sum), 42);
      expect(rt.jsonStringify(sum), '42');

      final JsEvalResult errRes = rt.evaluate('throw new Error("legacy boom")');
      expect(errRes.isError, isTrue);
      expect(errRes.rawResult, isA<JSError>());
      // Returning an Error value still sets isError on legacy evaluate().
      final JsEvalResult errValRes = rt.evaluate('new Error("returned err")');
      expect(errValRes.isError, isTrue);

      // handlePromise preserves error JsEvalResult passthrough and Promise resolution.
      final passthrough = await rt.handlePromise(errRes);
      expect(identical(passthrough, errRes), isTrue);

      final asyncRes = await rt.evaluateAsync('Promise.resolve("ok")');
      final settled = await rt.handlePromise(asyncRes);
      expect(settled.isError, isFalse);
      expect(settled.stringResult, 'ok');

      final bc = rt.compile('6 * 7', 'mul.js');
      expect(rt.evaluateBytecode(bc).rawResult, 42);
      expect((await rt.evaluateAsyncBytecode(bc)).rawResult, 42);

      expect(rt.evaluateJson('({a: 1})'), {'a': 1});
      expect(rt.evaluateJsonBatch(['1 + 1', '"x"']), [2, 'x']);

      // Legacy bridge + channelFunctionsRegistered + getEngineInstanceId.
      final id = rt.getEngineInstanceId();
      expect(rt.setupBridge('legacyCh', (_) {}), isTrue);
      expect(rt.setupBridge('legacyCh', (_) {}), isFalse);
      expect(
        JavascriptRuntime.channelFunctionsRegistered[id]?.containsKey(
          'legacyCh',
        ),
        isTrue,
      );

      // Legacy reinitialize changes engineInstanceId and clears channels.
      rt.reinitialize();
      expect(rt.getEngineInstanceId(), isNot(id));
    });

    test('legacy JsEnginePool, const JsEnginePoolConfig, and resetOnRelease',
        () async {
      const cfg = JsEnginePoolConfig(
        timeout: 1500,
        resetOnRelease: true,
        memoryLimit: 16 * 1024 * 1024,
      );
      expect(cfg.timeout, 1500);
      expect(cfg.resetOnRelease, isTrue);
      expect(cfg.resetMode, EngineResetMode.hard);

      final pool = JsEnginePool(maxSize: 1, config: cfg);
      addTearDown(pool.dispose);
      await pool.withEngine((js) async {
        js.evaluate('globalThis.secret = 123');
      });
      await pool.withEngine((js) async {
        expect(js.evaluate('typeof globalThis.secret').rawResult, 'undefined');
      });
    });

    test('legacy IsolateQjs, JsModuleBundle.evaluate, and JsInterruptHandle',
        () async {
      final bundle = JsModuleBundle.compileSources(
        entry: 'main.js',
        sources: {
          'main.js': "import { n } from './dep.js'; globalThis.v = n;",
          'dep.js': 'export const n = 77;',
        },
      );

      final rt = QuickJsRuntime2(webApis: const JsWebApis.none());
      addTearDown(rt.dispose);
      final evalRes = bundle.evaluate(rt);
      expect(evalRes.isError, isFalse);
      await rt.handlePromise(evalRes);
      expect(rt.evaluate('globalThis.v').rawResult, 77);

      final iso = IsolateQjs(bundle: bundle, timeout: 2000);
      expect(iso.timeout, 2000);
      try {
        await iso.evaluateBundleEntry();
        expect(await iso.evaluate('globalThis.v'), 77);
        expect(
          await iso.evaluate(
            "import { n } from './dep.js'; globalThis.m = n + 1;",
            name: 'm.js',
            evalFlags: JSEvalFlag.MODULE,
          ),
          isNull,
        );
        expect(await iso.evaluate('globalThis.m'), 78);
        expect(iso.readResourceUsage(), isNotNull);
        expect(await iso.memoryUsage(), isNotNull);
      } finally {
        await iso.close();
      }

      final handle = JsInterruptHandle.create();
      addTearDown(handle.dispose);
      expect(handle.address, isNot(0));
      final borrowed = JsInterruptHandle.fromAddress(handle.address);
      expect(borrowed.readResourceUsage(), isA<JsResourceUsage>());
    });

    test(
        'legacy diagnostics, logger, TypedArrayTransfer, JSError setters, stubs',
        () {
      jsBridgeStatsReset();
      final transfer = JsTypedArrayTransfer.allocate(
        byteLength: 4,
        type: JSTypedArrayType.UINT8,
      );
      expect(transfer.type, JSTypedArrayType.UINT8);
      transfer.dispose();

      final Map<String, int> stats = readBridgeStats();
      expect(stats['allocCalls'], greaterThanOrEqualTo(1));
      expect(stats['freeCalls'], greaterThanOrEqualTo(1));

      final NativeHeapUsage heap = readNativeHeapUsage();
      expect(heap.arenaBytes, greaterThanOrEqualTo(0));
      trimNativeHeap();

      // Legacy JSError setters remain functional in 1.7.x.
      final err = JSError('initial', 'stack0');
      err.message = 'mutated';
      err.stack = 'stack1';
      err.code = 'E1';
      err.category = 'Cat';
      err.interruptReason = JsInterruptReason.timeout;
      expect(err.message, 'mutated');
      expect(err.stack, 'stack1');
      expect(err.code, 'E1');
      expect(err.category, 'Cat');
      expect(err.interruptReason, JsInterruptReason.timeout);

      // Legacy logger aliases & misc deprecated symbols.
      final logs = <String>[];
      final prevHandler = FlutterQjsLogger.handler;
      final prevLevel = FlutterQjsLogger.level;
      FlutterQjsLogger.level = FlutterQjsLogLevel.debug;
      FlutterQjsLogger.handler =
          (level, msg, _) => logs.add('${level.name}:$msg');
      try {
        FlutterQjsLogger.debug('legacy');
      } finally {
        FlutterQjsLogger.handler = prevHandler;
        FlutterQjsLogger.level = prevLevel;
      }
      expect(logs, ['debug:legacy']);

      expect(normalizeJsMemoryLimit(null), kDefaultJsMemoryLimit);
      expect(normalizeJsMemoryLimit(0), 0);

      final empty = FlutterJsPlatformEmpty();
      empty.dispose();
      expect(() => empty.evaluate('1'), throwsUnimplementedError);

      final isoFn = IsolateFunction((int x) => x + 1);
      isoFn.destroy();
    });
  });
}
