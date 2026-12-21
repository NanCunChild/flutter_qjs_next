// JS → Dart object conversion keeps the enumerable string keys only.
import 'package:flutter_qjs_next/flutter_qjs_next.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late QuickJsRuntime js;

  setUp(() => js = QuickJsRuntime(callTimeout: const Duration(seconds: 2)));
  tearDown(() => js.dispose());

  test('symbol keys are skipped instead of collapsing onto null', () {
    final r = js.eval("({[Symbol('a')]: 1, [Symbol('b')]: 2, x: 3})");
    expect(r, {'x': 3});
  });

  test('non-enumerable and private members stay hidden', () {
    final r = js.eval('''
      class A { #p = 1; q = 2 }
      const o = new A();
      Object.defineProperty(o, 'hidden', {value: 3, enumerable: false});
      o
    ''');
    expect(r, {'q': 2});
  });

  test('integer-like keys arrive as strings', () {
    expect(js.eval('({1: "a", b: 2})'), {'1': 'a', 'b': 2});
  });
}
