// Regression coverage for the bridge optimizations in this release:
// pre-classified / wire-encoded JS→Dart host-callback arguments, fast
// primitive host return values, batched Promise job execution, coalesced
// dispatch() wake-ups, and JsRuntimePool waiter handling.
import 'dart:typed_data';

import 'package:flutter_qjs_next/diagnostics.dart';
import 'package:flutter_qjs_next/flutter_qjs_next.dart';
import 'package:flutter_test/flutter_test.dart';

QuickJsRuntime _rt({
  bool autoJobs = true,
  Duration? callTimeout,
  JsWebApis webApis = const JsWebApis.none(),
}) {
  final js = QuickJsRuntime(
    webApis: webApis,
    autoExecutePendingJobs: autoJobs,
    callTimeout: callTimeout,
  );
  addTearDown(js.dispose);
  return js;
}

void _install(QuickJsRuntime js, String name, Function fn) {
  final install =
      js.eval('(name, f) => { globalThis[name] = f; }') as JsInvokable;
  try {
    install.invoke([name, fn]);
  } finally {
    install.dispose();
  }
}

void main() {
  group('host callback arguments', () {
    test('primitives and strings keep their Dart types', () {
      final js = _rt();
      final seen = <dynamic>[];
      _install(js, 'capture', (dynamic v) {
        seen.add(v);
        return null;
      });
      js.eval(r'''
        capture(0); capture(-7); capture(2147483647); capture(-2147483648);
        capture(1.5); capture(-0.25); capture(1e300); capture(NaN);
        capture(true); capture(false); capture(null); capture(undefined);
        capture(Symbol('s'));
        capture(''); capture('latin1 é'); capture('中文 😀');
        capture('a'.repeat(3000));
        capture('x' + 'y'.repeat(700)); // rope → generic path
        0
      ''');
      expect(seen.sublist(0, 4), [0, -7, 2147483647, -2147483648]);
      expect(seen[4], 1.5);
      expect(seen[5], -0.25);
      expect(seen[6], 1e300);
      expect((seen[7] as double).isNaN, isTrue);
      expect(seen.sublist(8, 13), [true, false, null, null, null]);
      expect(seen[13], '');
      expect(seen[14], 'latin1 é');
      expect(seen[15], '中文 😀');
      expect(seen[16], 'a' * 3000);
      expect(seen[17], 'x${'y' * 700}');
      // Integral doubles stay doubles, ints stay ints.
      js.eval('capture(2**40); capture(3.0); 0');
      expect(seen[18], 1099511627776);
      expect(seen[19], 3);
    });

    test('objects, arrays, cycles and binary data via wire path', () {
      final js = _rt();
      final seen = <dynamic>[];
      _install(js, 'capture', (dynamic v) {
        seen.add(v);
        return null;
      });
      js.eval(r'''
        capture({a: 1, b: 'two', c: [1, 2.5, 'x'], d: {e: null, f: true}});
        capture([]); capture({});
        var cyc = {name: 'c'}; cyc.self = cyc; capture(cyc);
        capture({bytes: new Uint8Array([1, 2, 3]), i16: new Int16Array([-1, 2])});
        capture({big: new Uint8Array(100000)});
        capture([1, 2, 3, 4]);
        capture({'中文': 1, 2: 'num'});
        0
      ''');
      expect(seen[0], {
        'a': 1,
        'b': 'two',
        'c': [1, 2.5, 'x'],
        'd': {'e': null, 'f': true},
      });
      expect(seen[1], isEmpty);
      expect(seen[2], isEmpty);
      final cyc = seen[3] as Map;
      expect(cyc['name'], 'c');
      expect(identical(cyc['self'], cyc), isTrue);
      final bin = seen[4] as Map;
      expect(bin['bytes'], isA<Uint8List>());
      expect(bin['bytes'], [1, 2, 3]);
      expect(bin['i16'], isA<Int16List>());
      expect(bin['i16'], [-1, 2]);
      expect((seen[5] as Map)['big'], hasLength(100000));
      expect(seen[6], [1, 2, 3, 4]);
      expect(seen[7], {'2': 'num', '中文': 1});
    });

    test('caller-owned typed arrays are never detached (no steal)', () {
      final js = _rt();
      _install(js, 'sink', (dynamic v) => null);
      final r = js.eval(r'''
        var u = new Uint8Array(70000); u[5] = 9;
        var holder = {u: u};
        sink(holder); sink([u]);
        u.length + ':' + u[5]
      ''');
      expect(r, '70000:9');
    });

    test('functions inside objects fall back to the generic path', () {
      final js = _rt();
      dynamic n;
      dynamic r;
      _install(js, 'capture', (dynamic v) {
        final m = v as Map;
        n = m['n'];
        // Argument handles are released when the callback returns.
        r = (m['f'] as JsInvokable).invoke([21]);
        return null;
      });
      js.eval('capture({n: 1, f: (x) => x * 2}); 0');
      expect(n, 1);
      expect(r, 42);
    });

    test('Dart objects round-trip by identity', () {
      final js = _rt();
      final token = Object();
      dynamic got;
      _install(js, 'capture', (dynamic v) {
        got = v;
        return null;
      });
      final pass = js.eval('(o) => capture(o)') as JsInvokable;
      pass.invoke([token]);
      expect(identical(got, token), isTrue);
      pass.invoke([
        {'tok': token},
      ]);
      expect(identical((got as Map)['tok'], token), isTrue);
      pass.dispose();
    });

    test('throwing getter propagates its exception to JS', () {
      final js = _rt();
      var calls = 0;
      _install(js, 'sink', (dynamic v) {
        calls++;
        return null;
      });
      final r = js.eval(r'''
        var o = {}; var n = 0;
        Object.defineProperty(o, 'g', {enumerable: true,
          get() { n++; throw new RangeError('boom'); }});
        var msg;
        try { sink(o); } catch (e) { msg = e.name + ':' + e.message; }
        msg + ':' + n
      ''');
      expect(r, 'RangeError:boom:1');
      expect(calls, 0);
    });

    test('arity variants and thisVal still work', () {
      final js = _rt();
      _install(js, 'f0', () => 'zero');
      _install(js, 'f3', (a, b, c) => '$a$b$c');
      _install(js, 'f6', (a, b, c, d, e, f) => a + b + c + d + e + f);
      _install(js, 'opt', (a, [b = 10]) => a + b);
      _install(js, 'self', (a, {thisVal}) => '${thisVal['k']}$a');
      expect(js.eval('f0()'), 'zero');
      expect(js.eval('f3(1, "b", true)'), '1btrue');
      expect(js.eval('f6(1,2,3,4,5,6)'), 21);
      expect(js.eval('opt(1) + opt(1, 2)'), 14);
      expect(js.eval('self.call({k: "K"}, 7)'), 'K7');
      expect(
        () => js.eval('f3(1)'),
        throwsA(isA<JsError>()),
      );
    });

    test('TypedArray and ArrayBuffer host args (small, >=16KiB pooled, views)',
        () {
      final js = _rt();
      final seen = <dynamic>[];
      _install(js, 'capture', (dynamic v) {
        seen.add(v);
        return null;
      });
      js.eval(r'''
        capture(new Uint8Array(0));
        capture(new ArrayBuffer(0));
        var u8 = new Uint8Array([1, 2, 3, 250]);
        capture(u8);
        var ab = new ArrayBuffer(16);
        new Uint8Array(ab).set([9, 8, 7, 6]);
        capture(ab);
        var f64 = new Float64Array([1.5, -2.25, 3.75]);
        capture(f64);
        var i16 = new Int16Array([-32000, 123, 32000]);
        capture(i16);
        var big = new Uint8Array(32768);
        big[0] = 42; big[32767] = 99;
        capture(big);
        var bigF64 = new Float64Array(4096);
        bigF64[0] = 123.5; bigF64[4095] = -456.25;
        capture(bigF64);
        var bigAb = new ArrayBuffer(32768);
        new Uint8Array(bigAb)[100] = 77;
        capture(bigAb);
        0
      ''');
      expect(seen[0], isA<Uint8List>());
      expect((seen[0] as Uint8List).length, 0);
      expect(seen[1], isA<Uint8List>());
      expect((seen[1] as Uint8List).length, 0);
      expect(seen[2], [1, 2, 3, 250]);
      expect((seen[3] as Uint8List).sublist(0, 4), [9, 8, 7, 6]);
      expect(seen[4], isA<Float64List>());
      expect(seen[4], [1.5, -2.25, 3.75]);
      expect(seen[5], isA<Int16List>());
      expect(seen[5], [-32000, 123, 32000]);
      final big = seen[6] as Uint8List;
      expect(big.length, 32768);
      expect(big[0], 42);
      expect(big[32767], 99);
      final bigF64 = seen[7] as Float64List;
      expect(bigF64.length, 4096);
      expect(bigF64[0], 123.5);
      expect(bigF64[4095], -456.25);
      final bigAb = seen[8] as Uint8List;
      expect(bigAb.length, 32768);
      expect(bigAb[100], 77);
      // Caller-owned buffers were copied, never detached.
      expect(js.eval('big.length + ":" + big[0] + ":" + bigF64[4095]'),
          '32768:42:-456.25');
    });

    test('host arg getter detaching a sibling TypedArray stays safe', () {
      final js = _rt();
      dynamic gotA;
      dynamic gotB;
      _install(js, 'pair', (dynamic a, dynamic b) {
        gotA = a;
        gotB = b;
        return null;
      });
      // Order 1: pair(buf, detacher). With early getter bailout on pass 2,
      // pass 3 safely snapshots arg 0 (buf) before Dart evaluates arg 1's
      // getter in left-to-right order (no UAF on detached buffer).
      js.eval(r'''
        var buf = new Uint8Array(64);
        buf[0] = 7;
        var detacher = {
          get x() { buf.buffer.transfer(); return 1; }
        };
        pair(buf, detacher);
        0
      ''');
      expect(gotB, {'x': 1});
      expect(gotA, isA<Uint8List>());
      expect((gotA as Uint8List).length, 64);
      expect((gotA as Uint8List)[0], 7);

      // Order 2: pair(detacher2, buf2). Because arg 0 is HOST_ARG_SLOW, pass 3
      // skips arg 1 (has_slow_before); arg 0's getter detaches buf2 first and
      // arg 1 is then safely read as detached (plain `{}`).
      js.eval(r'''
        var buf2 = new Uint8Array(64);
        buf2[0] = 9;
        var detacher2 = {
          get x() { buf2.buffer.transfer(); return 2; }
        };
        pair(detacher2, buf2);
        0
      ''');
      expect(gotA, {'x': 2});
      expect(gotB, isA<Map>());
      expect(gotB, isEmpty);
    });
  });

  group('host callback return values', () {
    test('fast primitive returns', () {
      final js = _rt();
      final values = <dynamic>[
        null,
        true,
        false,
        0,
        -5,
        1 << 40,
        2.5,
        double.infinity,
        '',
        'abc',
        'é中😀',
        'z' * 5000,
        BigInt.from(-123456789012345),
      ];
      var i = 0;
      _install(js, 'next', () => values[i++]);
      final types = js.eval(r'''
        var out = [];
        for (var k = 0; k < 13; k++) { var v = next(); out.push(typeof v + ':' + String(v).length); }
        out.join(',')
      ''');
      expect(
        types,
        'undefined:9,boolean:4,boolean:5,number:1,number:2,number:13,'
        'number:3,number:8,string:0,string:3,string:4,string:5000,'
        'bigint:16',
      );
      i = 0;
      final echoed = js.eval(r'''
        var res = [];
        for (var k = 0; k < 13; k++) res.push(next());
        res
      ''') as List;
      expect(echoed[0], isNull);
      expect(echoed.sublist(1, 11), values.sublist(1, 11));
      expect(echoed[11], 'z' * 5000);
      expect(echoed[12], BigInt.from(-123456789012345));
    });

    test('complex returns still use the generic path', () {
      final js = _rt();
      _install(
          js,
          'mk',
          () => {
                'list': [1, 2],
                'bytes': Uint8List.fromList([7, 8]),
              });
      _install(js, 'fut', () => Future<int>.value(5));
      expect(js.eval('var m = mk(); m.list[1] + m.bytes[1]'), 10);
      expect(js.eval('fut() instanceof Promise'), isTrue);
    });

    test('nested host calls inside a fast-bridge call', () {
      final js = _rt();
      _install(js, 'inner', (int x) => 'v$x');
      final outer = js.eval(
        '(n) => { var s = ""; for (var i = 0; i < n; i++) s += inner(i); return s; }',
      ) as JsInvokable;
      expect(outer.invoke([3]), 'v0v1v2');
      outer.dispose();
    });
  });

  group('pending jobs', () {
    test('executePendingJobs counts jobs and honors maxJobs', () {
      final js = _rt(autoJobs: false);
      js.eval(r'''
        globalThis.done = 0;
        for (var i = 0; i < 50; i++) Promise.resolve().then(() => done++);
        0
      ''');
      expect(js.executePendingJobs(maxJobs: 20), 20);
      expect(js.eval('done'), 20);
      expect(js.executePendingJobs(), 30);
      expect(js.eval('done'), 50);
      expect(js.executePendingJobs(), 0);
    });

    test('a failing job stops the batch but later jobs remain runnable', () {
      final js = _rt(autoJobs: false);
      // A Promise subclass whose reject function throws causes QuickJS's
      // promise_reaction_job itself to return JS_EXCEPTION (JS_ExecutePendingJob
      // returns -1), exercising the native error-stop path in jsExecutePendingJobs.
      js.eval(r'''
        globalThis.log = [];
        class ThrowingRejectPromise extends Promise {
          constructor(exec) {
            super((res, rej) => exec(res, (e) => { throw e; }));
          }
        }
        Promise.resolve().then(() => log.push(1));
        ThrowingRejectPromise.resolve().then(() => { throw new Error('job failed'); });
        Promise.resolve().then(() => log.push(3));
        0
      ''');
      expect(js.executePendingJobs(), 1);
      expect(js.executePendingJobs(), 1);
      expect(js.eval('log.join()'), '1,3');
    });

    test('per-call timeout applies per job, not per batch', () {
      final js = _rt(callTimeout: const Duration(milliseconds: 40));
      final r = js.eval(r'''
        globalThis.n = 0;
        function spin(ms) { var t = Date.now(); while (Date.now() - t < ms) {} }
        for (var i = 0; i < 8; i++) Promise.resolve().then(() => { spin(15); n++; });
        0
      ''');
      expect(r, 0);
      // 8 x 15 ms = 120 ms total, but each job is well under 40 ms.
      expect(js.eval('n'), 8);
    });
  });

  group('dispatch()', () {
    test('wake-ups are coalesced and jobs still drain', () async {
      final js = _rt(autoJobs: false);
      final loop = js.dispatch();
      for (var i = 0; i < 2000; i++) {
        js.eval('1 + 1');
      }
      js.eval(r'''
        globalThis.hits = 0;
        Promise.resolve().then(() => hits++).then(() => hits++);
        0
      ''');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(js.eval('hits'), 2);
      js.stopDispatch();
      await loop;
    });

    test('a failing job does not strand jobs queued behind it', () async {
      final js = _rt(autoJobs: false);
      final loop = js.dispatch();
      js.eval(r'''
        globalThis.after = 0;
        class ThrowingRejectPromise extends Promise {
          constructor(exec) {
            super((res, rej) => exec(res, (e) => { throw e; }));
          }
        }
        ThrowingRejectPromise.resolve().then(() => { throw new Error('x'); });
        Promise.resolve().then(() => { after = 1; });
        0
      ''');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(js.eval('after'), 1);
      js.stopDispatch();
      await loop;
    });

    test('work queued before dispatch() starts is picked up', () async {
      final js = _rt(autoJobs: false);
      js.eval(
          'globalThis.early = 0; Promise.resolve().then(() => early = 1); 0');
      final loop = js.dispatch();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(js.eval('early'), 1);
      js.stopDispatch();
      await loop;
    });

    test('no backlog accumulates while dispatch is active and idle', () async {
      final js = _rt();
      final loop = js.dispatch();
      for (var i = 0; i < 5000; i++) {
        js.eval('1');
      }
      final sw = Stopwatch()..start();
      await Future<void>.delayed(Duration.zero);
      sw.stop();
      // Previously 5000 queued wake-ups were processed here (~10+ ms).
      expect(sw.elapsedMilliseconds, lessThan(50));
      js.stopDispatch();
      await loop;
    });
  });

  group('JsRuntimePool', () {
    test('waiter fails instead of hanging when replacement creation throws',
        () async {
      var created = 0;
      final pool = JsRuntimePool(
        maxSize: 1,
        config: const JsRuntimePoolConfig(resetMode: JsResetMode.soft),
        factory: () {
          created++;
          if (created == 1) return _FailingResetRuntime();
          throw StateError('factory down');
        },
      );
      addTearDown(pool.dispose);
      final first = await pool.acquire();
      final waiter = pool.acquire(timeout: const Duration(seconds: 2));
      pool.release(first); // softReset throws → engine destroyed → refill
      await expectLater(waiter, throwsA(isA<StateError>()));
      expect(pool.size, 0);
    });
  });

  group('raw buffer pool & direct external TypedData', () {
    test('stolen typed arrays of all element types survive runtime dispose',
        () {
      final js = QuickJsRuntime(webApis: const JsWebApis.none());
      final u8 =
          js.eval('var a = new Uint8Array(65536); a[1] = 11; a') as Uint8List;
      final i16 = js.eval('var a = new Int16Array(32768); a[1] = -1234; a')
          as Int16List;
      final i32 = js.eval('var a = new Int32Array(16384); a[1] = 987654; a')
          as Int32List;
      final f32 = js.eval('var a = new Float32Array(16384); a[1] = 3.5; a')
          as Float32List;
      final f64 = js.eval('var a = new Float64Array(8192); a[1] = -9.25; a')
          as Float64List;
      final clamped =
          js.eval('var a = new Uint8ClampedArray(65536); a[1] = 200; a')
              as Uint8ClampedList;
      final nested = js.eval(
        '({ f: (() => { var a = new Float64Array(8192); a[2] = 42.5; return a; })() })',
      ) as Map;
      js.dispose();
      // Every stolen buffer must remain intact after runtime teardown.
      expect(u8[1], 11);
      expect(i16[1], -1234);
      expect(i32[1], 987654);
      expect(f32[1], 3.5);
      expect(f64[1], -9.25);
      expect(clamped[1], 200);
      expect((nested['f'] as Float64List)[2], 42.5);
      trimNativeHeap();
    });

    test('raw buffer pool respects tight memoryLimit', () {
      final js = QuickJsRuntime(
        webApis: const JsWebApis.none(),
        memoryLimit: 2 * 1024 * 1024,
      );
      addTearDown(js.dispose);
      // Warm up the raw buffer pool with a 1 MiB alloc+free cycle.
      js.eval('new Uint8Array(1048576).length');
      js.runGC();
      // Exceeding memoryLimit must still throw out-of-memory cleanly.
      expect(
        () => js.eval('new Uint8Array(4 * 1024 * 1024)'),
        throwsA(isA<JsError>()),
      );
      // Allocations within the limit keep working.
      expect(js.eval('new Uint8Array(512 * 1024).length'), 512 * 1024);
    });
  });

  group('TextEncoder / TextDecoder fast paths', () {
    test('ASCII, Latin-1, multi-byte UTF-8, surrogates, invalid bytes', () {
      final js = _rt(webApis: const JsWebApis.standard());
      final ok = js.eval(r'''
        const te = new TextEncoder();
        const td = new TextDecoder();
        const tdFatal = new TextDecoder('utf-8', { fatal: true });

        // Pure ASCII (short & multi-KiB SWAR path)
        const ascii = 'Hello, World! 0123456789'.repeat(200);
        const encAscii = te.encode(ascii);
        if (encAscii.length !== ascii.length) throw new Error('ascii len');
        if (td.decode(encAscii) !== ascii) throw new Error('ascii roundtrip');

        // Short Latin-1 with non-ASCII (stack fast path, <= 2048 chars)
        const latin1Short = 'café naïve résumé \u00ff';
        const encL1 = te.encode(latin1Short);
        if (td.decode(encL1) !== latin1Short) throw new Error('latin1 short');

        // Long Latin-1 (> 2048 chars, fallback path)
        const latin1Long = 'é'.repeat(2500);
        const encL1Long = te.encode(latin1Long);
        if (encL1Long.length !== 5000) throw new Error('latin1 long len');
        if (td.decode(encL1Long) !== latin1Long) throw new Error('latin1 long');

        // Wide UTF-16 + emoji + lone surrogate -> U+FFFD
        const wide = '中文😀' + '\ud800' + 'end';
        const encWide = te.encode(wide);
        if (td.decode(encWide) !== '中文😀\ufffdend') throw new Error('wide/surr');

        // Empty string / empty buffer
        if (te.encode('').length !== 0) throw new Error('empty enc');
        if (td.decode(new Uint8Array(0)) !== '') throw new Error('empty dec');

        // Invalid UTF-8: replacement vs fatal
        const bad = new Uint8Array([0x41, 0xFF, 0x42]);
        if (td.decode(bad) !== 'A\ufffdB') throw new Error('bad non-fatal');
        let threw = false;
        try { tdFatal.decode(bad); } catch (_) { threw = true; }
        if (!threw) throw new Error('bad fatal did not throw');
        true
      ''');
      expect(ok, isTrue);
    });
  });
}

class _FailingResetRuntime implements JsRuntime {
  @override
  bool get isDisposed => false;

  @override
  void softReset() => throw StateError('reset failed');

  @override
  void dispose() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
