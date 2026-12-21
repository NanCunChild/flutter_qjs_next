import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_qjs_next/flutter_qjs_next.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Promise job queue', () {
    late JsRuntime runtime;

    setUp(() {
      runtime = createJsRuntime();
    });

    tearDown(() {
      runtime.dispose();
    });

    test('executePendingJobs drains microtasks', () {
      final qjs = runtime as QuickJsRuntime;
      qjs.autoExecutePendingJobs = false;
      runtime.eval('''
        globalThis.__n = 0;
        Promise.resolve().then(() => { globalThis.__n = 1; });
      ''');
      final n = runtime.executePendingJobs();
      expect(n, greaterThan(0));
      expect(runtime.eval('globalThis.__n'), 1);
    });

    test('hasPendingJobs on QuickJsRuntime', () {
      final qjs = runtime as QuickJsRuntime;
      qjs.autoExecutePendingJobs = false;
      runtime.eval('Promise.resolve().then(() => {})');
      expect(qjs.hasPendingJobs, isTrue);
      runtime.executePendingJobs();
      expect(qjs.hasPendingJobs, isFalse);
    });

    test('autoExecutePendingJobs drains after eval', () {
      final qjs = runtime as QuickJsRuntime;
      qjs.autoExecutePendingJobs = true;
      runtime.eval('''
        globalThis.__auto = 0;
        Promise.resolve().then(() => { globalThis.__auto = 7; });
      ''');
      expect(qjs.hasPendingJobs, isFalse);
      expect(runtime.eval('globalThis.__auto'), 7);
    });
  });

  group('JsRuntimePool', () {
    test('hard resetMode isolates tenants', () async {
      final pool = JsRuntimePool(
        maxSize: 1,
        config: const JsRuntimePoolConfig(resetMode: JsResetMode.hard),
      );
      addTearDown(pool.dispose);

      await pool.withEngine((js) async {
        js.eval('globalThis.secret = 99');
      });
      await pool.withEngine((js) async {
        expect(js.eval('typeof globalThis.secret'), 'undefined');
      });
    });

    test('default resetMode none keeps warm state', () async {
      final pool = JsRuntimePool(maxSize: 1);
      addTearDown(pool.dispose);

      await pool.withEngine((js) async {
        js.eval('globalThis.secret = 99');
      });
      await pool.withEngine((js) async {
        expect(js.eval('globalThis.secret'), 99);
      });
    });

    test('soft resetMode isolates tenants without hard reinit', () async {
      final pool = JsRuntimePool(
        maxSize: 1,
        config: const JsRuntimePoolConfig(resetMode: JsResetMode.soft),
      );
      addTearDown(pool.dispose);

      String? id1;
      await pool.withEngine((js) async {
        id1 = js.engineInstanceId;
        js.eval('globalThis.secret = 99');
        js.onMessage('tenantA', (_) {});
      });
      await pool.withEngine((js) async {
        expect(js.engineInstanceId, id1);
        expect(js.eval('typeof globalThis.secret'), 'undefined');
        // Prior tenant channel must not remain registered.
        expect(js.hasChannel('tenantA'), isFalse);
      });
      expect(pool.resetCount, 2);
    });

    test('softReset cancels old setTimeout callbacks', () async {
      final js = createJsRuntime();
      addTearDown(js.dispose);

      js.eval('setTimeout(() => { globalThis.old = true }, 20)');
      (js as QuickJsRuntime).softReset();
      js.eval('globalThis.count = 0');
      js.eval('setTimeout(() => { globalThis.count += 1 }, 60)');

      await Future.delayed(const Duration(milliseconds: 100));
      expect(js.eval('globalThis.old'), isNull);
      expect(js.eval('globalThis.count'), 1);
    });

    test('hardReset cancels old setTimeout callbacks', () async {
      final js = createJsRuntime();
      addTearDown(js.dispose);

      js.eval('setTimeout(() => { globalThis.old = true }, 20)');
      (js as QuickJsRuntime).hardReset();
      js.eval('globalThis.count = 0');
      js.eval('setTimeout(() => { globalThis.count += 1 }, 60)');

      await Future.delayed(const Duration(milliseconds: 100));
      expect(js.eval('globalThis.old'), isNull);
      expect(js.eval('globalThis.count'), 1);
    });

    test('acquire timeout and withEngine', () async {
      final pool = JsRuntimePool(maxSize: 1);
      addTearDown(pool.dispose);
      final a = await pool.acquire();
      await expectLater(
        pool.acquire(timeout: const Duration(milliseconds: 80)),
        throwsA(isA<TimeoutException>()),
      );
      pool.release(a);
      final v = await pool.withEngine((js) async {
        return js.eval('1+2');
      });
      expect(v, 3);
    });

    test('release rejects an engine more than once', () async {
      final pool = JsRuntimePool(maxSize: 1);
      addTearDown(pool.dispose);
      final engine = await pool.acquire();

      pool.release(engine);
      expect(() => pool.release(engine), throwsStateError);
      expect(pool.idleCount, 1);
      expect(pool.inUseCount, 0);
    });

    test('parallel multi-engine', () async {
      final pool = JsRuntimePool(maxSize: 4);
      addTearDown(pool.dispose);
      final results = await Future.wait(
        List.generate(8, (i) {
          return pool.withEngine((js) async {
            return js.eval('$i * 2');
          });
        }),
      );
      expect(results, [0, 2, 4, 6, 8, 10, 12, 14]);
      expect(pool.size, lessThanOrEqualTo(4));
    });

    test('unique engine ids across engines', () {
      final a = createJsRuntime();
      final b = createJsRuntime();
      addTearDown(a.dispose);
      addTearDown(b.dispose);
      expect(a.engineInstanceId, isNot(b.engineInstanceId));
      expect(a.engineInstanceId, contains('qjs-'));
    });
  });

  group('GC / memoryUsage', () {
    test('runGC and getMemoryUsage', () {
      final runtime = createJsRuntime();
      addTearDown(runtime.dispose);
      runtime.eval('globalThis.buf = new Uint8Array(1024 * 64)');
      runtime.runGC();
      final m = runtime.getMemoryUsage();
      expect(m, isNotNull);
      expect(m!.memoryUsedSize, greaterThan(0));
      expect(m.mallocSize, greaterThanOrEqualTo(0));
    });
  });

  group('create/dispose stress', () {
    test('close recreates the standard JavaScript environment', () {
      final js = createJsRuntime() as QuickJsRuntime;
      addTearDown(js.dispose);

      js.close();
      expect(js.eval('typeof console'), 'object');
      expect(js.eval('typeof setTimeout'), 'function');
      expect(js.eval('typeof sendMessage'), 'function');
    });

    test('many short-lived engines', () {
      for (var i = 0; i < 32; i++) {
        final js = createJsRuntime(callTimeout: const Duration(seconds: 2));
        expect(js.eval('1+1'), 2);
        js.dispose();
      }
    });

    test('repeated eval + large TypedArray', () {
      final js = createJsRuntime();
      addTearDown(js.dispose);
      for (var i = 0; i < 20; i++) {
        final data = Uint8List(64 * 1024);
        for (var j = 0; j < data.length; j++) {
          data[j] = j & 0xff;
        }
        // Avoid assignment result (function) becoming an unfreed JSRef.
        js.eval('globalThis.echo = (a) => a; undefined');
        final fn = js.eval('echo') as JsInvokable;
        final out = fn.invoke([data]);
        expect(out, isA<Uint8List>());
        expect((out as Uint8List).length, data.length);
        fn.dispose();
      }
      js.runGC();
    });

    // Regression: jsDefinePropertyValue / Uint32 must free the JSValue* heap box
    // after QuickJS takes ownership of the value (map/list dartToJs path).
    test('map and list dartToJs round-trips do not explode native RSS', () {
      final js = createJsRuntime();
      addTearDown(js.dispose);
      js.eval('globalThis.echo = (x) => x; undefined');
      final echo = js.eval('echo') as JsInvokable;
      addTearDown(echo.dispose);

      final rss0 = ProcessInfo.currentRss;
      for (var i = 0; i < 2000; i++) {
        final map = <String, Object?>{
          'i': i,
          's': 'k$i',
          'n': i.toDouble(),
          'nested': {'a': 1, 'b': 2},
        };
        final list = <Object?>[i, 'v$i', true, null, map];
        final outMap = echo.invoke([map]);
        final outList = echo.invoke([list]);
        expect(outMap, isA<Map>());
        expect(outList, isA<List>());
        expect((outMap as Map)['i'], i);
        expect((outList as List).length, 5);
      }
      js.runGC();
      final rss1 = ProcessInfo.currentRss;
      // Allow some growth (isolate heap / fragmentation) but not multi-MB box leak.
      expect(
        rss1 - rss0,
        lessThan(64 * 1024 * 1024),
        reason:
            'RSS grew by ${rss1 - rss0} bytes after 2000 map/list round-trips',
      );
    });
  });

  group('security defaults', () {
    test('memoryLimit default is finite', () {
      final js = createJsRuntime();
      addTearDown(js.dispose);
      // Default 64 MiB — engine should still evaluate normal code.
      expect(js.eval('2*21'), 42);
    });

    test('all runtime constructors normalize memory limits consistently', () {
      final factoryRuntime = createJsRuntime(memoryLimit: null);
      final directRuntime = QuickJsRuntime(memoryLimit: null);
      final negativeRuntime = QuickJsRuntime(memoryLimit: -1);
      final unlimitedRuntime = QuickJsRuntime(memoryLimit: 0);
      addTearDown(factoryRuntime.dispose);
      addTearDown(directRuntime.dispose);
      addTearDown(negativeRuntime.dispose);
      addTearDown(unlimitedRuntime.dispose);

      expect(
        (factoryRuntime as QuickJsRuntime).memoryLimit,
        kDefaultJsMemoryLimit,
      );
      expect(directRuntime.memoryLimit, kDefaultJsMemoryLimit);
      expect(negativeRuntime.memoryLimit, kDefaultJsMemoryLimit);
      expect(unlimitedRuntime.memoryLimit, 0);
    });

    test('bridge rejects a TypedData payload larger than its limit', () {
      final js = QuickJsRuntime(memoryLimit: 1024 * 1024);
      addTearDown(js.dispose);
      final identity = js.eval('(x) => x') as JsInvokable;

      expect(
        () => identity.invoke([Uint8List(2 * 1024 * 1024)]),
        throwsA(isA<JsError>()),
      );
      identity.dispose();
    });

    test('callTimeout interrupts busy loop', () {
      final js = createJsRuntime(
        callTimeout: const Duration(milliseconds: 50),
      );
      addTearDown(js.dispose);
      expect(() => js.eval('while(true){}'), throwsA(isA<JsError>()));
    }, timeout: const Timeout(Duration(seconds: 5)));
  });
}
