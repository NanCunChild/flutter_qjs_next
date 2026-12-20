import 'dart:typed_data';

import 'package:flutter_qjs_next/flutter_qjs_next.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('BigInt JS → Dart', () {
    late JsRuntime runtime;

    setUp(() {
      runtime = createJsRuntime(callTimeout: const Duration(seconds: 1));
    });

    tearDown(() {
      runtime.dispose();
    });

    test('small BigInt literal evaluates to Dart BigInt', () {
      expect(runtime.eval('1n'), BigInt.from(1));
    });

    test('negative BigInt', () {
      expect(runtime.eval('-42n'), BigInt.from(-42));
    });

    test('large BigInt outside safe integer range', () {
      expect(
        runtime.eval('9007199254740993n'),
        BigInt.parse('9007199254740993'),
      );
    });

    test('BigInt result from arithmetic', () {
      expect(runtime.eval('2n ** 64n'), BigInt.from(2).pow(64));
    });

    test('BigInt in object property is preserved', () {
      final r = runtime.eval('({x: 42n, y: "hello"})');
      final m = Map<String, dynamic>.from(r as Map);
      expect(m['y'], 'hello');
      expect(m['x'], BigInt.from(42));
    });

    test('BigInt in array is preserved', () {
      final arr = runtime.eval('[1n, 2n, 3]') as List;
      expect(arr[0], BigInt.from(1));
      expect(arr[1], BigInt.from(2));
      expect(arr[2], 3);
    });

    test('nested BigInt in complex object', () {
      final r = runtime.eval('({a: [1n, {b: -5n}], c: 7n})');
      final m = Map<String, dynamic>.from(r as Map);
      expect(m['c'], BigInt.from(7));
      final arr = m['a'] as List;
      expect(arr[0], BigInt.from(1));
      final inner = Map<String, dynamic>.from(arr[1] as Map);
      expect(inner['b'], BigInt.from(-5));
    });
  });

  group('BigInt Dart → JS (via host function)', () {
    late JsRuntime runtime;

    setUp(() {
      runtime = createJsRuntime(callTimeout: const Duration(seconds: 1));
    });

    tearDown(() {
      runtime.dispose();
    });

    test('Dart BigInt round-trips correctly through JS', () {
      final id =
          runtime.eval('(x) => typeof x === "bigint" ? x : null')
              as JsInvokable;
      final out = id.invoke([BigInt.from(42)]);
      id.dispose();
      expect(out, BigInt.from(42));
    });

    test('Dart BigInt in array round-trips', () {
      final id = runtime.eval('(x) => x') as JsInvokable;
      final out = id.invoke([
        [BigInt.from(1), BigInt.from(2), 3],
      ]);
      id.dispose();
      expect(out, isA<List>());
      final list = out as List;
      expect(list[0], BigInt.from(1));
      expect(list[1], BigInt.from(2));
      expect(list[2], 3);
    });

    test('Dart BigInt set on globalThis then read back', () {
      final setglobal = runtime.eval('(k,v)=>{globalThis[k]=v;}') as JsInvokable;
      setglobal.invoke(['bdart', BigInt.from(99)]);
      setglobal.dispose();

      expect(runtime.eval('globalThis.bdart'), BigInt.from(99));

      runtime.eval('delete globalThis.bdart;');
    });

    test('large Dart BigInt (> 2^63) round-trips', () {
      final large = BigInt.parse('123456789012345678901234567890');
      final id = runtime.eval('(x) => x') as JsInvokable;
      final out = id.invoke([large]);
      id.dispose();
      expect(out, large);
    });
  });

  group('Symbol JS → Dart', () {
    late JsRuntime runtime;

    setUp(() {
      runtime = createJsRuntime(callTimeout: const Duration(seconds: 1));
    });

    tearDown(() {
      runtime.dispose();
    });

    test('Symbol literal evaluates to null', () {
      expect(
        runtime.eval('Symbol("test")'),
        isNull,
        reason: 'JSTag.SYMBOL is not handled in _jsToDart',
      );
    });

    test('well-known symbol', () {
      expect(runtime.eval('Symbol.iterator'), isNull);
    });
  });

  group('BigInt64Array JS → Dart', () {
    late JsRuntime runtime;

    setUp(() {
      runtime = createJsRuntime(callTimeout: const Duration(seconds: 1));
    });

    tearDown(() {
      runtime.dispose();
    });

    test('BigInt64Array returns Int64List', () {
      final v = runtime.eval('new BigInt64Array([1n, 2n, -1n])');
      expect(v, isA<Int64List>());
      final list = v as Int64List;
      expect(list[0], 1);
      expect(list[1], 2);
      expect(list[2], -1);
    });

    test('BigUint64Array returns Uint64List', () {
      final v = runtime.eval('new BigUint64Array([1n, 0xFFFFFFFFFFFFFFFFn])');
      expect(v, isA<Uint64List>());
    });
  });
}
