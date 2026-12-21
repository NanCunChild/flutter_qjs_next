// Regression tests for doc/review/2026-09-13-code-review.md (R1–R7).
import 'package:flutter_qjs_next/diagnostics.dart';
import 'package:flutter_qjs_next/flutter_qjs_next.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('R1 compile() frees QuickJS-owned bytecode buffer', () {
    test('repeated compile + evalBytecode does not crash or drift', () {
      final js = QuickJsRuntime(callTimeout: const Duration(seconds: 2));
      addTearDown(js.dispose);

      final source = List.generate(
        300,
        (i) => 'function f$i(a) { return a + $i; }',
      ).join('\n');
      final bytecode = js.compile('$source\nf299(1);', 'r1.js');
      expect(js.evalBytecode(bytecode), 300);

      js.runGC();
      final before = js.getMemoryUsage()!.mallocSize;
      for (var i = 0; i < 500; i++) {
        js.compile(source, 'r1.js');
      }
      js.runGC();
      final after = js.getMemoryUsage()!.mallocSize;
      // Leaked accounting would grow by ~bytecode size per compile.
      expect(after - before, lessThan(bytecode.length * 10));
    });
  });

  group('R2 Dart→JS shared references', () {
    late QuickJsRuntime js;

    setUp(() {
      js = QuickJsRuntime(callTimeout: const Duration(seconds: 2));
    });

    tearDown(() {
      js.dispose();
    });

    test('same List / Map referenced several times keeps its value', () {
      final stringify = js.eval('(x) => JSON.stringify(x)') as JsInvokable;
      addTearDown(stringify.dispose);

      final a = [1, 2, 3];
      final m = {'v': a};
      final out = stringify.invoke([
        [
          a,
          {
            'k': [9, 8, a],
          },
          m,
          m,
          a,
        ],
      ]);
      expect(
        out,
        '[[1,2,3],{"k":[9,8,[1,2,3]]},{"v":[1,2,3]},{"v":[1,2,3]},[1,2,3]]',
      );
    });

    test('shared reference stays identical on the JS side', () {
      final same =
          js.eval('(x) => x[0] === x[1] && x[1] === x[2].k') as JsInvokable;
      addTearDown(same.dispose);

      final a = [1];
      expect(
        same.invoke([
          [
            a,
            a,
            {'k': a},
          ],
        ]),
        isTrue,
      );
    });

    test('cyclic List still converts to a cyclic JS array', () {
      final isCyclic =
          js.eval('(x) => x[1] === x && x[0] === 1') as JsInvokable;
      addTearDown(isCyclic.dispose);

      final a = <dynamic>[1];
      a.add(a);
      expect(isCyclic.invoke([a]), isTrue);
    });

    test('repeated shared conversions do not leak JS heap', () {
      final count = js.eval('(x) => x.length') as JsInvokable;
      addTearDown(count.dispose);

      final a = List.generate(20, (i) => {'i': i});
      final payload = [
        a,
        a,
        {'a': a},
      ];
      count.invoke([payload]);
      js.runGC();
      final before = js.getMemoryUsage()!.objCount;
      for (var i = 0; i < 500; i++) {
        count.invoke([payload]);
      }
      js.runGC();
      expect(js.getMemoryUsage()!.objCount, before);
    });
  });

  group('R3 softReset isolates tenants', () {
    late QuickJsRuntime js;

    setUp(() {
      js = QuickJsRuntime(callTimeout: const Duration(seconds: 2));
    });

    tearDown(() {
      js.dispose();
    });

    const globalNames = 'Object.getOwnPropertyNames(globalThis).sort().join()';

    test('global var / let / const / function / class are dropped', () {
      js.eval('''
        var secretVar = 1;
        let secretLet = 2;
        const secretConst = 3;
        function secretFn() {}
        class SecretClass {}
        globalThis.secretProp = 4;
        0
      ''');

      js.softReset();

      for (final name in [
        'secretVar',
        'secretLet',
        'secretConst',
        'secretFn',
        'SecretClass',
        'secretProp',
      ]) {
        expect(js.eval('typeof $name'), 'undefined', reason: name);
      }
      expect(js.eval('let secretLet = 5; secretLet'), 5);
    });

    test('builtins survive and prototype pollution is dropped', () {
      final fresh = js.eval(globalNames);
      js.eval('Array.prototype.evil = 1; JSON.stringify = null;');

      js.softReset();

      expect(js.eval(globalNames), fresh);
      expect(js.eval('[].evil'), isNull);
      expect(js.eval('JSON.stringify([1])'), '[1]');
    });

    test('keeps instance id; channels and console work after reset', () {
      final id = js.engineInstanceId;
      js.onMessage('tenantA', (_) {});

      js.softReset();

      expect(js.engineInstanceId, id);
      expect(js.hasChannel('tenantA'), isFalse);
      dynamic received;
      js.onMessage('tenantB', (args) => received = args);
      js.eval('console.log("x"); sendMessage("tenantB", "{\\"a\\":1}")');
      expect(received, {'a': 1});
    });

    test('Dart functions from the old tenant are released', () {
      final set = js.eval('(k, v) => { globalThis[k] = v; }') as JsInvokable;
      set.invoke(['hostFn', (int a) => a + 1]);
      set.dispose();
      expect(js.eval('hostFn(1)'), 2);

      js.softReset();

      expect(js.eval('typeof hostFn'), 'undefined');
    });

    test('repeated softReset keeps JS heap flat', () {
      js.softReset();
      js.runGC();
      final first = js.getMemoryUsage()!.objCount;
      for (var i = 0; i < 200; i++) {
        js.eval('var t$i = { data: new Array(100).fill($i) }; let l = t$i;');
        js.softReset();
      }
      js.runGC();
      expect(js.getMemoryUsage()!.objCount, lessThanOrEqualTo(first + 10));
    });
  });

  group('R4 callTimeout covers JS run during result conversion', () {
    late QuickJsRuntime js;

    setUp(() {
      js = QuickJsRuntime(callTimeout: const Duration(milliseconds: 200));
    });

    tearDown(() {
      js.dispose();
    });

    // Bounded busy loop so a regression fails instead of hanging.
    const busy = 'var t = Date.now(); while (Date.now() - t < 1500) {}';

    void expectInterrupted(void Function() fn, Stopwatch sw) {
      expect(
        fn,
        throwsA(
          isA<JsError>().having(
            (e) => e.toString(),
            'toString',
            contains('interrupted'),
          ),
        ),
      );
      expect(sw.elapsedMilliseconds, lessThan(1000));
    }

    test('object getter', () {
      final sw = Stopwatch()..start();
      expectInterrupted(
        () => js.eval('({ a: 1, get x() { $busy return 1; } })'),
        sw,
      );
    });

    test('nested array element getter', () {
      final sw = Stopwatch()..start();
      expectInterrupted(
        () => js.eval('''
          ({ list: [1, Object.defineProperty({}, 'y', {
            enumerable: true,
            get() { $busy return 2; },
          })] })
        '''),
        sw,
      );
    });

    test('Proxy ownKeys trap', () {
      final sw = Stopwatch()..start();
      expectInterrupted(
        () => js.eval('new Proxy({}, { ownKeys() { $busy return []; } })'),
        sw,
      );
    });

    test('JsInvokable.invoke result conversion throws', () {
      final fn =
          js.eval('() => ({ get x() { $busy return 1; } })') as JsInvokable;
      addTearDown(fn.dispose);
      final sw = Stopwatch()..start();
      expect(() => fn.invoke([]), throwsA(isA<JsError>()));
      expect(sw.elapsedMilliseconds, lessThan(1000));
    });

    test('throwing getter is reported instead of becoming null', () {
      expect(
        () => js.eval(
          '({ a: { b: [{ get c() { throw new Error("getter boom"); } }] } })',
        ),
        throwsA(
          isA<JsError>().having(
            (e) => e.toString(),
            'toString',
            contains('getter boom'),
          ),
        ),
      );
    });

    test('engine stays usable and plain conversions are unaffected', () {
      try {
        js.eval('({ get x() { $busy return 1; } })');
      } on JsError {
        // Expected timeout during getter conversion.
      }
      final r = js.eval(
        '({ a: [1, 2, { b: "c" }], get d() { return 4; } })',
      );
      expect(r, {
        'a': [
          1,
          2,
          {'b': 'c'},
        ],
        'd': 4,
      });
    });
  });

  group('R5 strings with embedded NUL', () {
    late QuickJsRuntime js;

    setUp(() {
      js = QuickJsRuntime(callTimeout: const Duration(seconds: 2));
    });

    tearDown(() {
      js.dispose();
    });

    test('JS → Dart keeps every code unit', () {
      final r = js.eval(
        'var z = String.fromCharCode(0); "a" + z + "b" + z',
      );
      expect(r, 'a\u0000b\u0000');
      expect((r as String).length, 4);
    });

    test('Dart → JS keeps every code unit', () {
      final len = js.eval('(s) => s.length') as JsInvokable;
      addTearDown(len.dispose);
      expect(len.invoke(['a\u0000b']), 3);
      expect(len.invoke(['']), 0);
    });

    test('round trip of values, keys and unicode', () {
      final id = js.eval('(x) => x') as JsInvokable;
      addTearDown(id.dispose);
      const s = 'x\u0000y😀中\u0000';
      expect(id.invoke([s]), s);
      expect(
        id.invoke([
          {'k\u0000ey': s, 'plain': ''},
        ]),
        {'k\u0000ey': s, 'plain': ''},
      );
    });
  });

  group('R6 throwing host function releases JSRef arguments', () {
    late QuickJsRuntime js;

    setUp(() {
      js = QuickJsRuntime(callTimeout: const Duration(seconds: 2));
      final set = js.eval('(k, v) => { globalThis[k] = v; }') as JsInvokable;
      set.invoke(['bad', (dynamic arg) => throw StateError('host boom')]);
      set.invoke([
        'badThis',
        (dynamic arg, {dynamic thisVal}) => throw StateError('host boom'),
      ]);
      set.invoke(['good', (dynamic arg) => 'ok']);
      set.dispose();
    });

    tearDown(() {
      js.dispose();
    });

    test('function / object arguments do not accumulate refs', () {
      final before = js.debugReferenceCount;
      final r = js.eval('''
        var caught = 0;
        for (let i = 0; i < 1000; i++) {
          try { bad(function () { return i; }); } catch (e) { caught++; }
          try { badThis.call(function () {}, [function () {}]); }
          catch (e) { caught++; }
        }
        caught
      ''');
      expect(r, 2000);
      expect(js.debugReferenceCount, before);
    });

    test('host error still reaches JS and good calls are unaffected', () {
      final r = js.eval('''
        var msg;
        try { bad(function () {}); } catch (e) { msg = String(e.message); }
        [msg, good(function () {})]
      ''');
      expect(r, [contains('host boom'), 'ok']);
      final before = js.debugReferenceCount;
      js.eval('for (let i = 0; i < 100; i++) good(function () {});');
      expect(js.debugReferenceCount, before);
    });
  });

  group('R7 DartObject class id is allocated once per process', () {
    test('fresh engine size does not grow with engines created before', () {
      final js = QuickJsRuntime(callTimeout: const Duration(seconds: 2));
      addTearDown(js.dispose);

      js.runGC();
      final first = js.getMemoryUsage()!.mallocSize;
      for (var i = 0; i < 3000; i++) {
        js.hardReset();
      }
      js.runGC();
      final last = js.getMemoryUsage()!.mallocSize;
      // Per-engine class ids grew class_array by ~55 bytes per engine
      // (~165KB after 3000 engines).
      expect(last - first, lessThan(16 * 1024));

      final set = js.eval('(k, v) => { globalThis[k] = v; }') as JsInvokable;
      set.invoke(['inc', (int a) => a + 1]);
      set.dispose();
      expect(js.eval('inc(41)'), 42);
    });

    test('separate engines and soft resets share the class id', () {
      final engines = List.generate(
        50,
        (_) => QuickJsRuntime(callTimeout: const Duration(seconds: 2)),
      );
      final js = QuickJsRuntime(callTimeout: const Duration(seconds: 2));
      addTearDown(js.dispose);
      for (final e in engines) {
        e.dispose();
      }
      js.runGC();
      // Compare live bytes: mallocSize also counts free arenas the QuickJS
      // allocator keeps around, which fluctuates across context churn.
      final first = js.getMemoryUsage()!;
      for (var i = 0; i < 500; i++) {
        js.softReset();
      }
      js.runGC();
      final last = js.getMemoryUsage()!;
      expect(last.memoryUsedSize - first.memoryUsedSize, lessThan(1024));
      expect(last.objCount, first.objCount);
      expect(js.eval('typeof sendMessage === "function"'), isTrue);
    });
  });
}
