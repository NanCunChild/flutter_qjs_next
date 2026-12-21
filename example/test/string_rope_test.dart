// QuickJS returns a rope (JS_TAG_STRING_ROPE) when the right operand of a
// string concatenation is longer than 512 characters.
import 'package:flutter_qjs_next/flutter_qjs_next.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late QuickJsRuntime js;

  setUp(() => js = QuickJsRuntime(callTimeout: const Duration(seconds: 2)));
  tearDown(() => js.dispose());

  test('eval returns a rope string', () {
    final r = js.eval("'a' + 'b'.repeat(600)");
    expect(r, 'a${'b' * 600}');
  });

  test('rope strings nested in objects and arrays', () {
    final r = js.eval("const s = 'x' + 'y'.repeat(600); ({k: s, a: [s]})");
    final expected = 'x${'y' * 600}';
    expect(r, {
      'k': expected,
      'a': [expected],
    });
  });

  test('rope string passed to a host function', () {
    Object? received;
    final call =
        js.eval('(f) => f("a" + "\\u00e9".repeat(600))') as JsInvokable;
    addTearDown(call.dispose);
    call.invoke([(dynamic v) => received = v]);
    expect(received, 'a${'é' * 600}');
  });

  test('evalJson of a rope string', () {
    expect(js.evalJson("'a' + 'b'.repeat(600)"), 'a${'b' * 600}');
  });
}
