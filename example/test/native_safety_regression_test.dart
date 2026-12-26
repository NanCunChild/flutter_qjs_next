import 'dart:typed_data';

import 'package:flutter_qjs_next/flutter_qjs_next.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Wire encoder ABA safety (JSObject* and JSAtom pinning)', () {
    late QuickJsRuntime js;

    setUp(() {
      js = QuickJsRuntime(
        callTimeout: const Duration(seconds: 5),
        webApis: const JsWebApis.none(),
      );
    });

    tearDown(() {
      js.dispose();
    });

    test('getters returning fresh objects do not alias via LIFO pointer ABA', () {
      // Without pinning in QjsWireObjMap, getter `a` returns a fresh `{x:1}`
      // that is freed immediately after emitting `a`, so getter `b`'s `{y:2}`
      // reuses the exact same JSObject* address and emits BACKREF to `a`.
      final result = js.eval('''
        ({
          get a() { return { x: 1 }; },
          get b() { return { y: 2 }; },
          get c() { return { z: 3 }; },
        })
      ''') as Map;

      expect(result['a'], {'x': 1});
      expect(result['b'], {'y': 2});
      expect(result['c'], {'z': 3});
      expect(identical(result['a'], result['b']), isFalse);
      expect(identical(result['b'], result['c']), isFalse);
    });

    test('many sequential getters returning fresh objects stay distinct and leak-free', () {
      js.runGC();
      final baselineObjs = js.getMemoryUsage()!.objCount;

      for (var iter = 0; iter < 5; iter++) {
        final result = js.eval('''
          (() => {
            const o = {};
            for (let i = 0; i < 40; i++) {
              Object.defineProperty(o, 'k' + i, {
                enumerable: true,
                get() { return { idx: i, arr: [i, i + 1] }; },
              });
            }
            return o;
          })()
        ''') as Map;

        expect(result.length, 40);
        for (var i = 0; i < 40; i++) {
          final entry = result['k$i'] as Map;
          expect(entry['idx'], i);
          expect(entry['arr'], [i, i + 1]);
        }
      }

      js.runGC();
      final afterObjs = js.getMemoryUsage()!.objCount;
      expect(afterObjs, lessThanOrEqualTo(baselineObjs + 16));
    });

    test('host callback argument wire path also prevents getter ABA', () {
      Map? captured;
      final install =
          js.eval('(fn) => { globalThis.capture = fn; }') as JsInvokable;
      try {
        install.invoke([
          (dynamic obj) {
            captured = obj as Map;
            return 'ok';
          },
        ]);
      } finally {
        install.dispose();
      }

      final status = js.eval('''
        capture({
          get a() { return { x: 1 }; },
          get b() { return { y: 2 }; },
          get c() { return { z: 3 }; },
        })
      ''');
      expect(status, 'ok');
      expect(captured, isNotNull);
      expect(captured!['a'], {'x': 1});
      expect(captured!['b'], {'y': 2});
      expect(captured!['c'], {'z': 3});
    });

    test('Proxy with dynamic ephemeral keys does not alias via JSAtom ABA', () {
      // Each Proxy trap returns a fresh object whose keys are dynamically
      // constructed strings (creating fresh JSAtoms that would be freed and
      // their atom indices recycled mid-walk if QjsWireAtomMap did not dup).
      final result = js.eval('''
        (() => {
          function makeDynamicProxy(prefix, count) {
            const keys = [];
            for (let i = 0; i < count; i++) {
              keys.push(prefix + '_dyn_' + i + '_' + (i * 7919));
            }
            return new Proxy({}, {
              ownKeys() { return keys; },
              getOwnPropertyDescriptor(_, k) {
                return { enumerable: true, configurable: true, value: k };
              },
              get(_, k) {
                const subKey = 'sub_' + String(k);
                return { [subKey]: String(k) };
              },
            });
          }
          const arr = [];
          for (let g = 0; g < 16; g++) {
            arr.push(makeDynamicProxy('g' + g, 8));
          }
          return arr;
        })()
      ''') as List;

      expect(result.length, 16);
      for (var g = 0; g < 16; g++) {
        final group = result[g] as Map;
        expect(group.length, 8);
        for (var i = 0; i < 8; i++) {
          final k = 'g${g}_dyn_${i}_${i * 7919}';
          expect(group.containsKey(k), isTrue, reason: 'missing key $k');
          final sub = group[k] as Map;
          expect(sub['sub_$k'], k);
        }
      }
    });

    test('true shared references and cycles still preserve identity and do not leak', () {
      js.runGC();
      final baselineObjs = js.getMemoryUsage()!.objCount;

      final result = js.eval('''
        (() => {
          const shared = { tag: 'shared' };
          const cyclic = { name: 'root', s1: shared, s2: shared };
          cyclic.self = cyclic;
          return cyclic;
        })()
      ''') as Map;

      expect(result['name'], 'root');
      expect(identical(result['self'], result), isTrue);
      expect(identical(result['s1'], result['s2']), isTrue);
      expect(result['s1'], {'tag': 'shared'});

      js.runGC();
      final afterObjs = js.getMemoryUsage()!.objCount;
      expect(afterObjs, lessThanOrEqualTo(baselineObjs + 16));
    });

    test('ephemeral TypedArray steal inside object container still works cleanly', () {
      js.runGC();
      final baselineObjs = js.getMemoryUsage()!.objCount;

      final result = js.eval('''
        (() => {
          const buf = new Uint8Array(32768);
          for (let i = 0; i < buf.length; i++) buf[i] = i & 0xff;
          return { payload: buf, len: buf.length };
        })()
      ''') as Map;

      final payload = result['payload'] as Uint8List;
      expect(result['len'], 32768);
      expect(payload.length, 32768);
      expect(payload[0], 0);
      expect(payload[255], 255);
      expect(payload[32767], 255);

      js.runGC();
      final afterObjs = js.getMemoryUsage()!.objCount;
      expect(afterObjs, lessThanOrEqualTo(baselineObjs + 16));
    });
  });

  group('Eval cache, host callback, and VM cur_pc hardening', () {
    test('long filenames (> 1024 chars) bypass eval cache cleanly without leaking', () {
      final js = QuickJsRuntime(webApis: const JsWebApis.none());
      addTearDown(js.dispose);

      final longName = '${'x' * 1500}.js';
      for (var i = 0; i < 20; i++) {
        expect(js.eval('1 + $i', sourceUrl: longName), 1 + i);
      }
      js.runGC();
    });

    test('string indexing under tight memoryLimit catches exception cleanly', () {
      final js = QuickJsRuntime(
        memoryLimit: 256 * 1024,
        webApis: const JsWebApis.none(),
      );
      addTearDown(js.dispose);

      // Exercises QJS_OPT_GET_ARRAY_EL_EXTRA (str[idx]) and ensures cur_pc is
      // updated if an exception occurs inside try/catch.
      final res = js.eval('''
        (() => {
          const s = 'hello_world';
          let acc = '';
          try {
            const chunks = [];
            for (let i = 0; i < 100000; i++) {
              chunks.push(s[i % s.length] + 'x'.repeat(1024));
            }
            acc = chunks.length;
          } catch (e) {
            return 'caught';
          }
          return acc;
        })()
      ''');
      expect(res, 'caught');
    });

    test('host callback fast-return HostRet works for primitives and strings', () {
      final js = QuickJsRuntime(webApis: const JsWebApis.none());
      addTearDown(js.dispose);

      final install = js.eval('(fn) => { globalThis.echo = fn; }') as JsInvokable;
      try {
        install.invoke([(dynamic x) => x]);
      } finally {
        install.dispose();
      }

      expect(js.eval('echo(42)'), 42);
      expect(js.eval('echo(3.5)'), 3.5);
      expect(js.eval('echo(true)'), true);
      expect(js.eval('echo(null)'), isNull);
      expect(js.eval('echo("hello")'), 'hello');
      expect(js.eval('echo("你好世界")'), '你好世界');
    });
  });
}
