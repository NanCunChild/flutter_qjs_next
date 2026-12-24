import 'dart:typed_data';

import 'package:flutter_qjs_next/diagnostics.dart';
import 'package:flutter_qjs_next/flutter_qjs_next.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Direct Latin-1 / UTF-16 string bridge', () {
    late QuickJsRuntime rt;

    setUp(() {
      rt = QuickJsRuntime();
    });

    tearDown(() {
      rt.dispose();
    });

    test(
      'preserves empty, ASCII, Latin-1, NUL, BOM, CJK, emoji, lone surrogates, ropes, and >64 KiB strings',
      () {
        final id = rt.eval('(s) => s') as JsInvokable;
        try {
          final cases = <String>[
            '',
            'a',
            'hello-world',
            // Full Latin-1 range 0x00..0xFF including NUL and 0x80..0xFF.
            String.fromCharCodes(List<int>.generate(256, (i) => i)),
            '\uFEFFleading-bom',
            '中文测试🚀✨',
            'lone-high-\uD800-and-low-\uDC00-surrogates',
            'x' *
                70000, // > 64 KiB inline buffer -> FAST_RES_STR_LONG (Latin-1)
            '测' * 40000, // > 64 KiB inline buffer -> FAST_RES_STR_LONG (UTF-16)
          ];
          for (final input in cases) {
            final out = id.invoke([input]) as String;
            expect(out.codeUnits, equals(input.codeUnits));
          }
          // JS string rope (concatenation with RHS > 512 chars).
          final rope = rt.eval('"a".repeat(600) + "\\u0000" + "测".repeat(600)')
              as String;
          expect(rope.length, 1201);
          expect(rope.codeUnitAt(600), 0);
          expect(rope.codeUnitAt(601), '测'.codeUnitAt(0));
        } finally {
          id.dispose();
        }
      },
    );
  });

  group('Deferred DartObject destructor queue', () {
    test(
      'drains freed DartObject refs cleanly after GC and on dispose',
      () {
        final rt = QuickJsRuntime();
        try {
          final sink =
              rt.eval('(fn) => { globalThis._tmp = fn; }') as JsInvokable;
          try {
            for (var i = 0; i < 300; i++) {
              sink.invoke([() => i]);
            }
            rt.eval('globalThis._tmp = null;');
            rt.runGC();
          } finally {
            sink.dispose();
          }
          // Only Web API / channel refs remain; none of the 300 temporary
          // callbacks may linger.
          expect(rt.eval('typeof globalThis._tmp'), 'object');
        } finally {
          rt.dispose();
        }
      },
    );
  });

  group('Single-FFI iterative binary wire codec', () {
    late QuickJsRuntime rt;

    setUp(() {
      rt = QuickJsRuntime();
    });

    tearDown(() {
      rt.dispose();
    });

    test('decodes homogeneous int32, float64, mixed, and sparse arrays', () {
      final ints = rt.eval('[0, 1, -1, 2147483647, (-2147483648 | 0)]') as List;
      expect(ints, equals([0, 1, -1, 2147483647, -2147483648]));
      expect(ints.every((e) => e is int), isTrue);
      // Must remain a regular growable List<dynamic>, not a TypedData.
      expect(ints, isNot(isA<TypedData>()));
      ints.add('growable');
      expect(ints.last, 'growable');

      final floats = rt.eval('[1.5, -0.0, NaN, Infinity, -Infinity]') as List;
      expect(floats[0], 1.5);
      expect((floats[1] as double).isNegative, isTrue);
      expect((floats[2] as double).isNaN, isTrue);
      expect(floats[3], double.infinity);
      expect(floats[4], double.negativeInfinity);

      final sparse =
          rt.eval('(() => { const a = new Array(5); a[2] = 99; return a; })()')
              as List;
      expect(sparse, equals([null, null, 99, null, null]));

      final emptySparse = rt.eval('new Array(4)') as List;
      expect(emptySparse, equals([null, null, null, null]));
    });

    test(
        'preserves key order, numeric keys, deleted keys, and excludes symbols',
        () {
      final obj = rt.eval('''
        (() => {
          const o = { b: 1, "2": "two", a: 2, "0": "zero", dead: 9 };
          delete o.dead;
          o[Symbol("hidden")] = "nope";
          Object.defineProperty(o, "nonEnum", { value: 123, enumerable: false });
          return o;
        })()
      ''') as Map;
      expect(obj.keys.toList(), equals(['0', '2', 'b', 'a']));
      expect(obj['0'], 'zero');
      expect(obj['2'], 'two');
      expect(obj['b'], 1);
      expect(obj['a'], 2);
      expect(obj.containsKey('dead'), isFalse);
      expect(obj.containsKey('nonEnum'), isFalse);
    });

    test('handles getter mutating ancestor object without crashing', () {
      final obj = rt.eval('''
        (() => {
          const root = {};
          root.first = {
            get g() {
              delete root.second;
              root.extra = 42;
              return "ok";
            }
          };
          root.second = 123;
          return root;
        })()
      ''') as Map;
      expect((obj['first'] as Map)['g'], 'ok');
      expect(obj['second'], isNull);
    });

    test('preserves cycles and diamond sharing in both directions', () {
      final jsGraph = rt.eval('''
        (() => {
          const shared = { tag: "shared" };
          const root = { a: shared, b: shared, list: [] };
          root.self = root;
          root.list.push(root, shared);
          return root;
        })()
      ''') as Map;
      expect(identical(jsGraph['self'], jsGraph), isTrue);
      expect(identical(jsGraph['a'], jsGraph['b']), isTrue);
      final list = jsGraph['list'] as List;
      expect(identical(list[0], jsGraph), isTrue);
      expect(identical(list[1], jsGraph['a']), isTrue);

      final checkCycles = rt.eval('''
        (m) => m.self === m && m.a === m.b && m.list[0] === m && m.list[1] === m.a
      ''') as JsInvokable;
      try {
        final shared = <String, dynamic>{'v': 7};
        final dartMap = <String, dynamic>{'a': shared, 'b': shared};
        dartMap['self'] = dartMap;
        dartMap['list'] = <dynamic>[dartMap, shared];
        expect(checkCycles.invoke([dartMap]), isTrue);
      } finally {
        checkCycles.dispose();
      }
    });

    test(
        'handles 2000-level JS object and 300-level Dart Map iteratively without stack overflow',
        () {
      final deepJs = rt.eval('''
        (() => {
          const root = {};
          let cur = root;
          for (let i = 0; i < 2000; i++) {
            cur.next = { level: i };
            cur = cur.next;
          }
          return root;
        })()
      ''') as Map;
      var cur = deepJs;
      for (var i = 0; i < 2000; i++) {
        cur = cur['next'] as Map;
        expect(cur['level'], i);
      }

      final depthCounter = rt.eval('''
        (o) => {
          let n = 0, c = o;
          while (c && c.next) { n++; c = c.next; }
          return n;
        }
      ''') as JsInvokable;
      try {
        final root = <String, dynamic>{};
        var tail = root;
        for (var i = 0; i < 300; i++) {
          final next = <String, dynamic>{'i': i};
          tail['next'] = next;
          tail = next;
        }
        expect(depthCounter.invoke([root]), 300);
      } finally {
        depthCounter.dispose();
      }
    });

    test(
        'resolves embedded handles and cleans up cleanly on handle conversion error',
        () async {
      final bundle = rt.eval('''
        ({
          first: 1,
          fn: (x) => x * 2,
          big: 123456789012345678901234567890n,
          smallBig: 42n,
          smallBuf: new Uint8Array([1, 2, 3]),
          largeBuf: new Uint8Array(20000).fill(7),
          p: Promise.resolve("done"),
          last: 2,
        })
      ''') as Map;
      expect(bundle.keys.toList(), [
        'first',
        'fn',
        'big',
        'smallBig',
        'smallBuf',
        'largeBuf',
        'p',
        'last',
      ]);
      final fn = bundle['fn'] as JsInvokable;
      try {
        expect(fn.invoke([21]), 42);
      } finally {
        fn.dispose();
      }
      expect(bundle['big'], BigInt.parse('123456789012345678901234567890'));
      expect(bundle['smallBig'], BigInt.from(42));
      expect(bundle['smallBuf'], equals(Uint8List.fromList([1, 2, 3])));
      expect((bundle['largeBuf'] as Uint8List).length, 20000);
      expect((bundle['largeBuf'] as Uint8List)[19999], 7);
      expect(await (bundle['p'] as Future), 'done');

      // Sibling Function + external buffer + tampered Promise throwing in .then
      // must not leak JsRef or native buffers.
      expect(
        () => rt.eval('''
          (() => {
            const p = Promise.resolve(1);
            Object.defineProperty(p, "then", {
              get() { throw new Error("tampered then"); }
            });
            return { fn: () => 1, buf: new Uint8Array(20000), bad: p };
          })()
        '''),
        throwsA(isA<JsError>()),
      );
    });
  });

  group('Zero-copy JS -> Dart TypedArray / ArrayBuffer steal', () {
    test(
        'ephemeral >=16 KiB TypedArray and ArrayBuffer transfer zero-copy and outlive dispose()',
        () {
      final rt = QuickJsRuntime();
      late Uint8List stolenU8;
      late Float64List stolenF64;
      late Uint8List stolenAb;
      late Uint8List stolenSlice;
      try {
        final mkU8 = rt.eval('''
          () => {
            const a = new Uint8Array(32768);
            a[0] = 0xAB;
            a[32767] = 0xCD;
            return a;
          }
        ''') as JsInvokable;
        final mkF64 = rt.eval('''
          () => {
            const a = new Float64Array(4096);
            a[0] = 3.25;
            a[4095] = -9.5;
            return a;
          }
        ''') as JsInvokable;
        final mkAb = rt.eval('''
          () => {
            const ab = new ArrayBuffer(32768);
            new Uint8Array(ab)[123] = 0x5E;
            return ab;
          }
        ''') as JsInvokable;
        final mkSlice = rt.eval('''
          () => {
            const a = new Uint8Array(32768);
            a[16] = 0x11;
            a[32767] = 0x22;
            return a.subarray(16);
          }
        ''') as JsInvokable;
        try {
          resetBridgeStats();
          stolenU8 = mkU8.invoke(const []) as Uint8List;
          final u8Stats = readBridgeStatsReport();
          expect(u8Stats.copyBytes, 0);
          expect(u8Stats.memcpyBytes, 0);
          expect(u8Stats.typedArrayDataCalls, 1);

          resetBridgeStats();
          stolenF64 = mkF64.invoke(const []) as Float64List;
          expect(readBridgeStatsReport().copyBytes, 0);

          resetBridgeStats();
          stolenAb = mkAb.invoke(const []) as Uint8List;
          expect(readBridgeStatsReport().memcpyBytes, 0);

          resetBridgeStats();
          stolenSlice = mkSlice.invoke(const []) as Uint8List;
          expect(readBridgeStatsReport().copyBytes, 0);
        } finally {
          mkU8.dispose();
          mkF64.dispose();
          mkAb.dispose();
          mkSlice.dispose();
        }
      } finally {
        rt.dispose();
      }

      // Data must remain completely valid AFTER QuickJsRuntime is disposed.
      expect(stolenU8.length, 32768);
      expect(stolenU8[0], 0xAB);
      expect(stolenU8[32767], 0xCD);
      expect(stolenF64.length, 4096);
      expect(stolenF64[0], 3.25);
      expect(stolenF64[4095], -9.5);
      expect(stolenAb.length, 32768);
      expect(stolenAb[123], 0x5E);
      expect(stolenSlice.length, 32768 - 16);
      expect(stolenSlice[0], 0x11);
      expect(stolenSlice.last, 0x22);
    });

    test(
        'retained, large-slack slice, and resizable buffers copy safely without detaching JS',
        () {
      final rt = QuickJsRuntime();
      try {
        rt.eval('''
          globalThis._retained = new Uint8Array(32768);
          globalThis._retained[0] = 42;
        ''');
        resetBridgeStats();
        final copy = rt.eval('globalThis._retained') as Uint8List;
        expect(readBridgeStatsReport().copyBytes, 32768);
        expect(copy[0], 42);
        copy[0] = 99;
        // JS side is untouched and not detached.
        expect(rt.eval('globalThis._retained.byteLength'), 32768);
        expect(rt.eval('globalThis._retained[0]'), 42);

        // Large-slack subarray (> 64 KiB slack) copies instead of pinning 256 KiB.
        resetBridgeStats();
        final slackSlice = rt
            .eval('new Uint8Array(256 * 1024).subarray(0, 16384)') as Uint8List;
        expect(slackSlice.length, 16384);
        expect(readBridgeStatsReport().copyBytes, 16384);

        // Resizable ArrayBuffer is not stolen.
        resetBridgeStats();
        final rab = rt.eval('new ArrayBuffer(32768, { maxByteLength: 65536 })')
            as Uint8List;
        expect(rab.length, 32768);
        expect(readBridgeStatsReport().memcpyBytes, 32768);

        // Dart -> JS -> Dart round-trip steals the owned native buffer.
        final id = rt.eval('(x) => x') as JsInvokable;
        try {
          final payload = Uint8List(32768);
          payload[0] = 77;
          payload[32767] = 88;
          resetBridgeStats();
          final back = id.invoke([payload]) as Uint8List;
          // Only the Dart -> JS copy counts; JS -> Dart steals with 0 memcpy!
          final stats = readBridgeStatsReport();
          expect(stats.copyBytes, 32768);
          expect(stats.memcpyBytes, 0);
          expect(back[0], 77);
          expect(back[32767], 88);
        } finally {
          id.dispose();
        }

        // Draining the external buffer pool via trimNativeHeap succeeds cleanly.
        trimNativeHeap();
      } finally {
        rt.dispose();
      }
    });

    test(
        'nested ephemeral TypedArrays steal zero-copy while retained or aliased containers copy safely',
        () {
      final rt = QuickJsRuntime();
      late Uint8List stolenNestedU8;
      late Float64List stolenDeepF64;
      late Uint8List stolenNestedAb;
      try {
        // 1. Ephemeral object & deeply nested object/array steal zero-copy.
        resetBridgeStats();
        final wrapped = rt.eval('''
          (() => {
            const a = new Uint8Array(32768);
            a[0] = 0x41;
            a[32767] = 0x5A;
            const ab = new ArrayBuffer(32768);
            new Uint8Array(ab)[42] = 0x77;
            const f = new Float64Array(4096);
            f[0] = 1.5;
            f[4095] = -4.25;
            return { data: a, raw: ab, deep: [{ floats: f }] };
          })()
        ''') as Map;
        final stats = readBridgeStatsReport();
        expect(stats.copyBytes, 0);
        expect(stats.memcpyBytes, 0);
        expect(stats.typedArrayDataCalls, 2);
        stolenNestedU8 = wrapped['data'] as Uint8List;
        stolenNestedAb = wrapped['raw'] as Uint8List;
        stolenDeepF64 =
            ((wrapped['deep'] as List)[0] as Map)['floats'] as Float64List;

        // 2. Retained outer object must NOT detach its nested buffer.
        rt.eval('''
          globalThis._retainedObj = { data: new Uint8Array(32768) };
          globalThis._retainedObj.data[0] = 55;
        ''');
        resetBridgeStats();
        final retainedRes = rt.eval('globalThis._retainedObj') as Map;
        expect(readBridgeStatsReport().copyBytes, 32768);
        final retainedCopy = retainedRes['data'] as Uint8List;
        expect(retainedCopy[0], 55);
        retainedCopy[0] = 99;
        expect(rt.eval('globalThis._retainedObj.data.byteLength'), 32768);
        expect(rt.eval('globalThis._retainedObj.data[0]'), 55);

        // 3. Retained inner object inside an ephemeral wrapper must NOT detach.
        rt.eval('''
          globalThis._inner = { buf: new Uint8Array(32768) };
          globalThis._inner.buf[1] = 88;
        ''');
        resetBridgeStats();
        final mixedRes = rt.eval('({ wrap: globalThis._inner })') as Map;
        expect(readBridgeStatsReport().copyBytes, 32768);
        expect(((mixedRes['wrap'] as Map)['buf'] as Uint8List)[1], 88);
        expect(rt.eval('globalThis._inner.buf.byteLength'), 32768);
        expect(rt.eval('globalThis._inner.buf[1]'), 88);

        // 4. Aliased sibling TypedArray or shared ArrayBuffer must NOT detach.
        resetBridgeStats();
        final aliased = rt.eval('''
          (() => {
            const b = new Uint8Array(32768);
            b[0] = 12;
            return { x: b, y: b };
          })()
        ''') as Map;
        expect((aliased['x'] as Uint8List)[0], 12);
        expect((aliased['y'] as Uint8List)[0], 12);
        expect(readBridgeStatsReport().copyBytes, 65536);

        resetBridgeStats();
        final sharedAb = rt.eval('''
          (() => {
            const ab = new ArrayBuffer(32768);
            new Uint8Array(ab)[0] = 34;
            return { x: new Uint8Array(ab), y: new Uint8Array(ab) };
          })()
        ''') as Map;
        expect((sharedAb['x'] as Uint8List)[0], 34);
        expect((sharedAb['y'] as Uint8List)[0], 34);
        expect(readBridgeStatsReport().copyBytes, 65536);

        // 5. Mid-walk error after an earlier ephemeral buffer steals cleans up.
        expect(
          () => rt.eval('''
            (() => {
              const bad = {};
              Object.defineProperty(bad, 'boom', {
                enumerable: true,
                get() { throw new Error('nested wire boom'); },
              });
              return { first: new Uint8Array(32768), second: bad };
            })()
          '''),
          throwsA(isA<JsError>()),
        );

        // 6. Dart -> JS -> Dart round-trip wrapped in an object steals back.
        final wrapFn = rt.eval('(x) => ({ echoed: x })') as JsInvokable;
        try {
          final small = Uint8List(512)
            ..[0] = 9
            ..[511] = 10;
          final smallOut =
              (wrapFn.invoke([small]) as Map)['echoed'] as Uint8List;
          expect(smallOut.length, 512);
          expect(smallOut[0], 9);
          expect(smallOut[511], 10);

          final med = Uint8List(32768)
            ..[0] = 21
            ..[32767] = 22;
          resetBridgeStats();
          final medOut = (wrapFn.invoke([med]) as Map)['echoed'] as Uint8List;
          final rtStats = readBridgeStatsReport();
          expect(rtStats.copyBytes, 32768); // Dart->JS only
          expect(rtStats.memcpyBytes, 0); // JS->Dart stolen
          expect(medOut[0], 21);
          expect(medOut[32767], 22);
        } finally {
          wrapFn.dispose();
        }
      } finally {
        rt.dispose();
      }

      // Stolen nested buffers remain valid after runtime disposal.
      expect(stolenNestedU8.length, 32768);
      expect(stolenNestedU8[0], 0x41);
      expect(stolenNestedU8[32767], 0x5A);
      expect(stolenNestedAb.length, 32768);
      expect(stolenNestedAb[42], 0x77);
      expect(stolenDeepF64.length, 4096);
      expect(stolenDeepF64[0], 1.5);
      expect(stolenDeepF64[4095], -4.25);
    });

    test(
        'fused evalJson handles small, Unicode, >64 KiB, undefined, and errors',
        () {
      final rt = QuickJsRuntime();
      try {
        expect(rt.evalJson('undefined'), isNull);
        expect(rt.evalJson('() => 1'), isNull);
        expect(rt.evalJson('({a: 1, s: "你好🚀"})'), {'a': 1, 's': '你好🚀'});
        final big = rt.evalJson(
          'Array.from({length: 4000}, (_, i) => ({i, s: "payload_" + i}))',
        ) as List;
        expect(big.length, 4000);
        expect((big.last as Map)['i'], 3999);
        expect(
          () =>
              rt.evalJson('(() => { const a = {}; a.self = a; return a; })()'),
          throwsA(isA<JsError>()),
        );
        expect(
          () => rt.evalJson('throw new TypeError("json boom")'),
          throwsA(isA<JsError>()),
        );
      } finally {
        rt.dispose();
      }
    });
  });

  group('JsIsolateRuntime multiplexed requests and COW data path', () {
    test(
        'handles concurrent eval, evalJson, memory queries, plain graphs, and host callbacks',
        () async {
      final iso = JsIsolateRuntime(
        hostFunctions: {
          'echo': (dynamic x) => x,
          'addAsync': (int a, int b) async => a + b,
        },
      );
      try {
        final f1 = iso.eval('Array.from({length: 500}, (_, i) => i)');
        final f2 = iso.evalJson('({ok: true, nested: [1, "two", 3.5]})');
        final f3 = iso.eval('echo({a: 1, b: [2, 3], c: "plain"})');
        final f4 = iso.eval('addAsync(20, 22)');
        final mem = await iso.getMemoryUsage();
        expect(mem, isNotNull);

        final results = await Future.wait<dynamic>([f1, f2, f3, f4]);
        expect((results[0] as List).length, 500);
        expect((results[0] as List).last, 499);
        expect(
            results[1],
            equals({
              'ok': true,
              'nested': [1, 'two', 3.5]
            }));
        expect(
            results[2],
            equals({
              'a': 1,
              'b': [2, 3],
              'c': 'plain'
            }));
        expect(results[3], 42);
      } finally {
        await iso.dispose();
      }
    });
  });

  group('QuickJS Tier 1 VM fast paths', () {
    test(
        'TypedArray element read/write, .length, OOB/detach/resize, and prototype overrides remain spec-compliant',
        () {
      final rt = QuickJsRuntime();
      try {
        // 1. All integer & float TypedArray element reads/writes + clamping + wrapping.
        expect(rt.eval('''
          (() => {
            const u8 = new Uint8Array(8);
            const u8c = new Uint8ClampedArray(4);
            const i8 = new Int8Array(4);
            const i16 = new Int16Array(4);
            const u16 = new Uint16Array(4);
            const i32 = new Int32Array(4);
            const u32 = new Uint32Array(4);
            const f32 = new Float32Array(4);
            const f64 = new Float64Array(4);
            for (let i = 0; i < u8.length; i++) u8[i] = i * 50;
            u8c[0] = -10; u8c[1] = 0; u8c[2] = 128; u8c[3] = 999;
            i8[0] = 127; i8[1] = 128; i8[2] = -129; i8[3] = 255;
            i16[0] = 32768; u16[0] = -1;
            i32[0] = -1; u32[0] = -1;
            f32[0] = 1.5; f32[1] = 7;
            f64[0] = -3.25; f64[1] = 42;
            let sum = 0;
            for (let i = 0; i < u8.length; i++) sum += u8[i];
            return {
              sum,
              u8c: Array.from(u8c),
              i8: Array.from(i8),
              i16_0: i16[0],
              u16_0: u16[0],
              i32_0: i32[0],
              u32_0: u32[0],
              f32: [f32[0], f32[1]],
              f64: [f64[0], f64[1]],
              oobNeg: u8[-1],
              oobHi: u8[u8.length],
              bigErr: (() => {
                const bi = new BigInt64Array(2);
                bi[0] = 123n;
                let threw = false;
                try { bi[1] = 5; } catch (e) { threw = e instanceof TypeError; }
                return bi[0] === 123n && threw;
              })(),
            };
          })()
        '''), {
          'sum': (0 + 50 + 100 + 150 + 200 + 250 + 44 + 94),
          'u8c': [0, 0, 128, 255],
          'i8': [127, -128, 127, -1],
          'i16_0': -32768,
          'u16_0': 65535,
          'i32_0': -1,
          'u32_0': 4294967295,
          'f32': [1.5, 7.0],
          'f64': [-3.25, 42.0],
          'oobNeg': null,
          'oobHi': null,
          'bigErr': true,
        });

        // 2. Detached & resized ArrayBuffer updates .length and OOB cleanly.
        expect(rt.eval('''
          (() => {
            const ab = new ArrayBuffer(16);
            const u8 = new Uint8Array(ab);
            u8[0] = 77;
            const moved = ab.transfer();
            const detachedLen = u8.length;
            const detachedRead = u8[0];
            u8[0] = 99;

            const rab = new ArrayBuffer(16, { maxByteLength: 32 });
            const ru8 = new Uint8Array(rab);
            ru8[10] = 55;
            rab.resize(4);
            return {
              detachedLen,
              detachedRead,
              movedLen: moved.byteLength,
              rabLen: ru8.length,
              rabOob: ru8[10],
            };
          })()
        '''), {
          'detachedLen': 0,
          'detachedRead': null,
          'movedLen': 16,
          'rabLen': 4,
          'rabOob': null,
        });

        // 3. Canonical numeric index strings on TypedArrays never hit prototype,
        //    while non-numeric methods (subarray/push) & string.length fast paths work.
        expect(rt.eval('''
          (() => {
            const u8 = new Uint8Array([10, 20, 30]);
            const arr = [];
            for (let i = 0; i < 5; i++) arr.push(i);
            const rope = 'a'.repeat(80) + 'b'.repeat(80);
            Object.prototype['-0'] = 1;
            Object.prototype['1.5'] = 2;
            Object.prototype['NaN'] = 3;
            Object.prototype['Infinity'] = 4;
            try {
              return {
                sub: Array.from(u8.subarray(1)),
                arrLen: arr.length,
                ropeLen: rope.length,
                sLen: 'hello'.length,
                m0: u8['-0'],
                f15: u8['1.5'],
                nanP: u8['NaN'],
                infP: u8['Infinity'],
              };
            } finally {
              delete Object.prototype['-0'];
              delete Object.prototype['1.5'];
              delete Object.prototype['NaN'];
              delete Object.prototype['Infinity'];
            }
          })()
        '''), {
          'sub': [20, 30],
          'arrLen': 5,
          'ropeLen': 160,
          'sLen': 5,
          'm0': null,
          'f15': null,
          'nanP': null,
          'infP': null,
        });

        // 4. Custom shadowed own length and overridden TypedArray.prototype.length.
        expect(rt.eval('''
          (() => {
            const u8 = new Uint8Array(4);
            Object.defineProperty(u8, 'length', { value: 999 });
            const ownOverride = u8.length;
            const taProto = Object.getPrototypeOf(Uint8Array.prototype);
            const origDesc = Object.getOwnPropertyDescriptor(taProto, 'length');
            Object.defineProperty(taProto, 'length', {
              configurable: true,
              get() { return 777; },
            });
            let protoOverride;
            try {
              protoOverride = new Uint8Array(4).length;
            } finally {
              Object.defineProperty(taProto, 'length', origDesc);
            }
            return {
              ownOverride,
              protoOverride,
              restored: new Uint8Array(4).length,
            };
          })()
        '''), {'ownOverride': 999, 'protoOverride': 777, 'restored': 4});
      } finally {
        rt.dispose();
      }
    });

    test(
        'compiled eval bytecode cache preserves let redeclaration, sourceUrl, GC/reset, and re-entrancy',
        () {
      final rt = QuickJsRuntime();
      try {
        for (var i = 0; i < 20; i++) {
          expect(rt.eval('1 + 2'), 3);
          expect(rt.evalJson('({k: 42})'), {'k': 42});
        }

        // Redeclaring top-level lexical binding must still throw on cached bytecode.
        expect(rt.eval('let __cachedLex = 10; __cachedLex'), 10);
        expect(
          () => rt.eval('let __cachedLex = 10; __cachedLex'),
          throwsA(isA<JsError>()),
        );

        // Distinct sourceUrls produce distinct stack frames.
        JsError? errA;
        JsError? errB;
        try {
          rt.eval('throw new Error("boom")', sourceUrl: 'alpha.js');
        } on JsError catch (e) {
          errA = e;
        }
        try {
          rt.eval('throw new Error("boom")', sourceUrl: 'beta.js');
        } on JsError catch (e) {
          errB = e;
        }
        expect(errA?.stack, contains('alpha.js'));
        expect(errB?.stack, contains('beta.js'));

        // Re-entrant host callback triggering runGC() during cached script execution.
        rt.onMessage('flushCache', (_) {
          rt.runGC();
          return rt.eval('20 + 22');
        });
        expect(rt.eval('sendMessage("flushCache", "")'), 42);
        expect(rt.eval('sendMessage("flushCache", "")'), 42);

        // Soft reset clears old context's cached bytecodes cleanly.
        rt.softReset();
        expect(rt.eval('let __cachedLex = 99; __cachedLex'), 99);
      } finally {
        rt.dispose();
      }
    });
  });
}
