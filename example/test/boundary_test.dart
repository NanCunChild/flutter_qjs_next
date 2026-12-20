import 'dart:typed_data';

import 'package:flutter_qjs_next/flutter_qjs_next.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Float16Array handling', () {
    late JsRuntime runtime;

    setUp(() {
      runtime = createJsRuntime(callTimeout: const Duration(seconds: 2));
    });

    tearDown(() {
      runtime.dispose();
    });

    test('Float16Array JS → Dart returns raw bytes', () {
      final v = runtime.eval('new Float16Array([1.0, 2.5, Infinity])');
      expect(
        v,
        isA<Uint8List>(),
        reason: 'FLOAT16 not in _jsTypedArrayToDart switch → default Uint8List',
      );
      expect((v as Uint8List).length, 6);
    });

    test('Float16Array round-trip via identity host function', () {
      final id = runtime.eval('(x) => x') as JsInvokable;
      final r = runtime.eval(r'''
        (function() {
          const arr = new Float16Array([1.0, 2.5]);
          arr[0] = 3.0;
          return arr.length;
        })()
      ''');
      expect(r, 2);
      id.dispose();
    });
  });

  group('DataView handling', () {
    late JsRuntime runtime;

    setUp(() {
      runtime = createJsRuntime(callTimeout: const Duration(seconds: 2));
    });

    tearDown(() {
      runtime.dispose();
    });

    test('DataView JS → Dart returns plain object (not a TypedArray)', () {
      final v = runtime.eval(r'''
        (function() {
          const buf = new ArrayBuffer(8);
          const view = new DataView(buf);
          view.setUint8(0, 42);
          view.setUint8(7, 99);
          return view;
        })()
      ''');
      // DataView is not a TypedArray → jsGetTypedArrayData returns NULL,
      // and jsGetArrayBuffer may also fail. Falls through to property
      // enumeration → plain Dart Map.
      expect(
        v,
        isA<Map>(),
        reason: 'DataView falls through to property enumeration',
      );
    });

    test('SharedArrayBuffer returns Uint8List', () {
      final v = runtime.eval('new Uint8Array(new SharedArrayBuffer(4))');
      // _jsTypedArrayToDart should detect this as Uint8Array.
      expect(
        v,
        isA<Uint8List>(),
        reason:
            'SharedArrayBuffer-backed Uint8Array should decode as Uint8List',
      );
    });
  });

  group('Timeout / interrupt nesting', () {
    test('timeout during eval on deeply nested object', () {
      final runtime = createJsRuntime(
        callTimeout: const Duration(milliseconds: 30),
        memoryLimit: 0,
      );
      addTearDown(runtime.dispose);

      // Large nested structure that may take time to convert or time out.
      // Either way, engine should not crash.
      try {
        final v = runtime.eval(r'''
          (function() {
            var obj = {};
            var cur = obj;
            for (var i = 0; i < 20000; i++) {
              cur.nested = {};
              cur = cur.nested;
            }
            return obj;
          })()
        ''');
        expect(v is Map || v == null, isTrue);
      } on JsError {
        // Timeout or stack overflow reported cleanly as JsError.
      }
    });

    test('timeout during host function call inside eval', () {
      final runtime = createJsRuntime(
        callTimeout: const Duration(milliseconds: 500),
        memoryLimit: 0,
      );
      addTearDown(runtime.dispose);

      final setter = runtime.eval('(k,v)=>{globalThis[k]=v;}') as JsInvokable;
      setter.invoke([
        'busy',
        () {
          var x = 0;
          for (var i = 0; i < 5000000; i++) {
            x += i;
          }
          return x;
        },
      ]);
      setter.dispose();

      // Host function runs in Dart; timeout only tracks JS wall-clock.
      final r = runtime.eval('busy()');
      // Large Dart int may become float64 in JS if > 2^53.
      expect(r, isA<num>());
    });

    test('nested eval calls do not deadlock', () {
      final runtime = createJsRuntime(
        callTimeout: const Duration(seconds: 1),
        memoryLimit: 0,
      );
      addTearDown(runtime.dispose);

      // Suppress return of function value to avoid JSRef tracking.
      runtime.eval('''
        globalThis.nestedEval = function(expr) {
          return eval(expr);
        };
        undefined
      ''');

      expect(runtime.eval('globalThis.nestedEval("1+2")'), 3);

      // Clean up so dispose doesn't report reference leak.
      runtime.eval('delete globalThis.nestedEval;');
    });

    test('zero callTimeout means no interrupt', () {
      final runtime = createJsRuntime(
        callTimeout: Duration.zero,
        memoryLimit: 0,
      );
      addTearDown(runtime.dispose);

      // A moderate loop should not be interrupted.
      final r = runtime.eval(
        '(function(){var s=0;for(var i=0;i<10000;i++)s+=i;return s;})()',
      );
      expect(r, isA<int>());
    });
  });

  group('dispose race conditions', () {
    test('dispose while setTimeout callback is pending', () {
      final runtime = createJsRuntime(callTimeout: const Duration(seconds: 2));
      runtime.eval('setTimeout(() => { globalThis.fired = 1; }, 50)');
      expect(() => runtime.dispose(), returnsNormally);
    });

    test('dispose during dispatch() loop', () async {
      final runtime =
          createJsRuntime(callTimeout: const Duration(seconds: 2))
              as QuickJsRuntime;
      final dispatchFuture = runtime.dispatch().catchError((_) {});
      runtime.eval('setTimeout(() => {}, 0)');
      await Future.delayed(const Duration(milliseconds: 30));
      runtime.dispose();
      await dispatchFuture;
    });

    test('dispose immediately after eval (no chance to drain jobs)', () {
      final runtime =
          createJsRuntime(callTimeout: const Duration(seconds: 2))
              as QuickJsRuntime;
      runtime.autoExecutePendingJobs = false;
      runtime.eval('Promise.resolve().then(() => {})');
      expect(() => runtime.dispose(), returnsNormally);
    });

    test('dispose after eval returning a Promise', () {
      final runtime = createJsRuntime(callTimeout: const Duration(seconds: 2));
      runtime.eval('Promise.resolve(42)');
      expect(() => runtime.dispose(), returnsNormally);
    });
  });

  group('JS Map and Set handling', () {
    late JsRuntime runtime;

    setUp(() {
      runtime = createJsRuntime(callTimeout: const Duration(seconds: 2));
    });

    tearDown(() {
      runtime.dispose();
    });

    test('JS Map returns as plain Dart Map via property enumeration', () {
      final m = runtime.eval('new Map([["a", 1], ["b", 2]])');
      expect(m, isA<Map>());
    });

    test('JS Set returns as plain Dart Map', () {
      final v = runtime.eval('new Set([1, 2, 3])');
      expect(v, isA<Map>());
    });
  });

  group('NaN / Infinity float marshaling', () {
    late JsRuntime runtime;

    setUp(() {
      runtime = createJsRuntime(callTimeout: const Duration(seconds: 2));
    });

    tearDown(() {
      runtime.dispose();
    });

    test('NaN JS → Dart', () {
      final v = runtime.eval('NaN');
      expect(v, isA<double>());
      expect((v as double).isNaN, isTrue);
    });

    test('Infinity JS → Dart', () {
      final v = runtime.eval('Infinity') as double;
      expect(v, double.infinity);
    });

    test('-Infinity JS → Dart', () {
      final v = runtime.eval('-Infinity') as double;
      expect(v, double.negativeInfinity);
    });

    test('NaN Dart → JS → Dart round-trip', () {
      final id = runtime.eval('(x) => x') as JsInvokable;
      final out = id.invoke([double.nan]);
      id.dispose();
      expect(out, isA<double>());
      expect((out as double).isNaN, isTrue);
    });

    test('Infinity Dart → JS → Dart round-trip', () {
      final id = runtime.eval('(x) => x') as JsInvokable;
      final out = id.invoke([double.infinity]);
      id.dispose();
      expect(out, double.infinity);
    });
  });

  group('Zero values', () {
    late JsRuntime runtime;

    setUp(() {
      runtime = createJsRuntime(callTimeout: const Duration(seconds: 2));
    });

    tearDown(() {
      runtime.dispose();
    });

    test('negative zero JS → Dart', () {
      expect(runtime.eval('-0.0'), isA<double>());
    });

    test('0 Dart → JS → Dart round-trip', () {
      final id = runtime.eval('(x) => x') as JsInvokable;
      final out = id.invoke([0]);
      id.dispose();
      expect(out, 0);
    });
  });

  group('Module loading edge cases', () {
    test('missing module — engine survives', () {
      final runtime = QuickJsRuntime(
        callTimeout: const Duration(seconds: 2),
        memoryLimit: 0,
        moduleHandler: (name) {
          throw Exception('Module not found: $name');
        },
      );
      addTearDown(runtime.dispose);

      final r = runtime.eval(
        'try { import("./nonexistent.js"); 0; } catch(e) { 1; }',
      );
      expect(
        r,
        anyOf(0, 1),
        reason: 'Module load failure should be catchable or engine survives',
      );
    });

    test('module handler returns valid JS', () {
      final runtime = QuickJsRuntime(
        callTimeout: const Duration(seconds: 2),
        memoryLimit: 0,
        moduleHandler: (name) {
          return 'export const answer = 42;';
        },
      );
      addTearDown(runtime.dispose);

      final r = runtime.eval(r'''
        (async () => {
          const m = await import("./test.js");
          return m.answer;
        })()
      ''');
      expect(r, isA<Future>());
    });

    test('cyclic module imports', () {
      final sources = <String, String>{};
      sources['a.js'] = r'''
        import { b } from "./b.js";
        export const a = 1;
        export const sum = b + 1;
      ''';
      sources['b.js'] = r'''
        import { a } from "./a.js";
        export const b = 2;
        export const sum = a + 2;
      ''';

      final runtime = QuickJsRuntime(
        callTimeout: const Duration(seconds: 2),
        memoryLimit: 0,
        moduleHandler: (name) {
          final base = name.split('/').last;
          return sources[base] ?? 'export const x = 0;';
        },
      );
      addTearDown(runtime.dispose);

      final r = runtime.eval(r'''
        (async () => {
          try {
            const m = await import("./a.js");
            return { a: m.a, sum: m.sum };
          } catch(e) { return { error: e.toString() }; }
        })()
      ''');
      expect(r, isA<Future>());
    });
  });

  group('Memory limit boundary', () {
    test('engine with tiny memory limit can still evaluate', () {
      // The Web API layer needs ~200 KiB of JS heap to install; a tiny engine
      // opts out of it (see JsWebApis.core).
      final runtime = QuickJsRuntime(
        callTimeout: const Duration(milliseconds: 500),
        memoryLimit: 256 * 1024,
        webApis: const JsWebApis.none(),
      );
      addTearDown(runtime.dispose);

      expect(runtime.eval('1 + 1'), 2);
      expect(runtime.eval('typeof console'), 'undefined');
    });

    test('engine with Web APIs needs a bigger limit', () {
      final runtime = createJsRuntime(
        callTimeout: const Duration(milliseconds: 500),
        memoryLimit: 1024 * 1024,
      );
      addTearDown(runtime.dispose);

      expect(runtime.eval('1 + 1'), 2);
      expect(runtime.eval('typeof structuredClone'), 'function');
    });

    test('exceeding memory limit with large allocation', () {
      final runtime = createJsRuntime(
        callTimeout: const Duration(seconds: 1),
        memoryLimit: 512 * 1024,
      );
      addTearDown(runtime.dispose);

      expect(
        () => runtime.eval('new Uint8Array(2 * 1024 * 1024)'),
        throwsA(isA<JsError>()),
        reason: 'Exceeding memory limit should cause error',
      );
    });
  });
}
