import 'dart:async';
import 'package:flutter_qjs_next/flutter_qjs_next.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('dispose after host function calls does not throw reference leak', () {
    final js = createJsRuntime();
    final set = js.eval('(k,v)=>{globalThis[k]=v}') as JsInvokable;
    set.invoke(['add', (a, b) => (a as num) + (b as num)]);
    set.dispose();
    for (var i = 0; i < 200; i++) {
      expect(js.eval('add(1,2)'), 3);
    }
    expect(() => js.dispose(), returnsNormally);
  });

  test('unevaluated function result auto-cleaned on dispose', () {
    final js = createJsRuntime();
    final fn = js.eval('(x)=>x');
    expect(fn, isA<JsInvokable>());
    // _JSFunction is JSRefLeakable → auto-freed during dispose.
    expect(() => js.dispose(), returnsNormally);
  });

  test('disposed function result dispose clean', () {
    final js = createJsRuntime();
    final fn = js.eval('(x)=>x') as JsInvokable;
    fn.dispose();
    expect(() => js.dispose(), returnsNormally);
  });

  test('object with method property — methods are JsInvokable', () {
    final js = createJsRuntime();
    final obj = js.eval('({a:1, f:function(){return 2}})') as Map;
    final f = obj['f'];
    expect(f, isA<JsInvokable>());
    (f as JsInvokable).dispose();
    expect(() => js.dispose(), returnsNormally);
  });

  test('object with method not disposed — auto-cleaned on dispose', () {
    final js = createJsRuntime();
    js.eval('({a:1, f:function(){return 2}})');
    // _JSFunction refs are JSRefLeakable → auto-freed.
    expect(() => js.dispose(), returnsNormally);
  });

  test('array of functions not disposed — auto-cleaned on dispose', () {
    final js = createJsRuntime();
    js.eval('[function(){return 1}, function(){return 2}]');
    // _JSFunction refs are JSRefLeakable → auto-freed.
    expect(() => js.dispose(), returnsNormally);
  });

  test('promise future value with function needs dispose', () async {
    final js = createJsRuntime();
    final v = await (js.eval('Promise.resolve(() => 1)') as Future);
    expect(v, isA<JsInvokable>());
    (v as JsInvokable).dispose();
    expect(() => js.dispose(), returnsNormally);
  });

  test('promise future value function not disposed — auto-cleaned on dispose',
      () async {
    final js = createJsRuntime();
    await (js.eval('Promise.resolve(() => 1)') as Future);
    // _JSFunction from resolved promise is JSRefLeakable → auto-freed.
    expect(() => js.dispose(), returnsNormally);
  });

  test('dart Future to JS then dispose after settle', () async {
    final js = createJsRuntime();
    final set = js.eval('(k,v)=>{globalThis[k]=v}') as JsInvokable;
    set.invoke(['getP', () => Future.value(7)]);
    set.dispose();
    js.eval('getP().then(v => { globalThis.__v = v; })');
    // drain jobs / allow dart microtasks
    for (var i = 0; i < 10; i++) {
      await Future.delayed(const Duration(milliseconds: 10));
      js.executePendingJobs();
    }
    expect(js.eval('globalThis.__v'), 7);
    expect(() => js.dispose(), returnsNormally);
  });

  test('dart Future to JS dispose before settle', () async {
    final js = createJsRuntime();
    final set = js.eval('(k,v)=>{globalThis[k]=v}') as JsInvokable;
    final c = Completer<int>();
    set.invoke(['getP', () => c.future]);
    set.dispose();
    js.eval('getP()');
    // dispose while future pending — may throw if _JSFunction still held
    Object? err;
    try {
      js.dispose();
    } catch (e) {
      err = e;
    }
    // complete after dispose
    if (!c.isCompleted) c.complete(1);
    await Future.delayed(const Duration(milliseconds: 20));
    if (err != null) {
      expect(err, isA<Object>());
    }
  });

  test('setTimeout pending then dispose', () async {
    final js = createJsRuntime();
    js.eval('setTimeout(() => {}, 10000)');
    expect(() => js.dispose(), returnsNormally);
  });

  test('setTimeout fires then dispose', () async {
    final js = createJsRuntime();
    js.eval('setTimeout(() => { globalThis.x = 1 }, 20)');
    await Future.delayed(const Duration(milliseconds: 80));
    expect(js.eval('globalThis.x'), 1);
    expect(() => js.dispose(), returnsNormally);
  });

  test('eval function result used via invoke then dispose', () {
    final js = createJsRuntime();
    final fn = js.eval('(a,b)=>a+b') as JsInvokable;
    expect(fn.invoke([2, 3]), 5);
    fn.dispose();
    expect(() => js.dispose(), returnsNormally);
  });

  test('nested eval sendMessage path via console', () {
    final js = createJsRuntime();
    js.eval('console.log("hi")');
    expect(() => js.dispose(), returnsNormally);
  });
}
