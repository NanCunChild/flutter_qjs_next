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

    test(
        'property lookup, prototype chains, descriptor transitions, and invalidation',
        () {
      final rt = QuickJsRuntime();
      try {
        // 1. Monomorphic own GET + PUT + bimorphic (2-shape) + megamorphic (4-shape)
        expect(rt.eval('''
          (() => {
            function sumAndBump(arr) {
              let s = 0;
              for (let r = 0; r < 20; r++) {
                for (let i = 0; i < arr.length; i++) {
                  const o = arr[i];
                  s += o.x + o.y;
                  o.x = o.x + 1;
                }
              }
              return s;
            }
            const mono = [{x:1, y:2}, {x:3, y:4}, {x:5, y:6}];
            const sMono = sumAndBump(mono);
            const bi = [{x:1, y:2, a:0}, {b:0, x:3, y:4}, {x:5, y:6, a:1}];
            const sBi = sumAndBump(bi);
            const mega = [
              {a:1, x:1, y:2}, {b:1, c:2, x:3, y:4},
              {x:5, d:1, y:6}, {e:1, f:2, g:3, x:7, y:8}
            ];
            const sMega = sumAndBump(mega);
            return [sMono, mono[0].x, sBi, bi[1].x, sMega, mega[3].x];
          })()
        '''), [990, 21, 990, 23, 1480, 27]);

        // 2. Prototype depth-1 & depth-2 dispatch + live prototype value mutation
        //    + own-property shadowing + intermediate prototype shadowing
        expect(rt.eval('''
          (() => {
            class Base {
              compute(k) { return this.x * 10 + k; }
            }
            class Derived extends Base {
              constructor(x) { super(); this.x = x; }
            }
            const a = new Derived(2);
            const b = new Derived(3);
            function callCompute(obj) {
              let s = 0;
              for (let i = 0; i < 10; i++) s += obj.compute(1);
              return s;
            }
            const r1 = callCompute(a); // 10 * 21 = 210

            // Live method replacement on Base.prototype (same shape, value mutated)
            Base.prototype.compute = function(k) { return this.x * 100 + k; };
            const r2 = callCompute(a); // 10 * 201 = 2010

            // Intermediate prototype shadowing (Derived.prototype shadows Base.prototype)
            Derived.prototype.compute = function(k) { return this.x * 1000 + k; };
            const r3 = callCompute(a); // 10 * 2001 = 20010

            // Own-property shadowing on `a` only (sibling `b` still uses Derived.prototype)
            a.compute = function(k) { return 77 + k; };
            const r4a = callCompute(a); // 10 * 78 = 780
            const r4b = callCompute(b); // 10 * 3001 = 30010

            // Delete shadowing properties (unwinds back to Base.prototype)
            delete a.compute;
            delete Derived.prototype.compute;
            const r5 = callCompute(a); // 10 * 201 = 2010

            return [r1, r2, r3, r4a, r4b, r5];
          })()
        '''), [210, 2010, 20010, 780, 30010, 2010]);

        // 3. Delete + compact_properties (re-indexes property slots!)
        expect(rt.eval('''
          (() => {
            const obj = {
              p0:0, p1:1, p2:2, p3:3, p4:4, p5:5, p6:6, p7:7,
              p8:8, p9:9, p10:10, p11:11, p12:12, p13:13, p14:14, p15:15
            };
            function read15(o) { return o.p15; }
            function write15(o, v) { o.p15 = v; }
            let before = 0;
            for (let i = 0; i < 10; i++) {
              before = read15(obj);
              write15(obj, 15 + i);
            }
            // Delete 10 of 16 properties to trigger compact_properties()
            for (let i = 0; i < 10; i++) delete obj['p' + i];
            const afterDelete = read15(obj); // 24
            write15(obj, 999);
            const afterWrite = read15(obj); // 999
            delete obj.p15;
            const afterDelete15 = read15(obj); // undefined
            return [before, afterDelete, afterWrite, afterDelete15 === undefined];
          })()
        '''), [23, 24, 999, true]);

        // 4. Descriptor transitions: writable->false, freeze, data<->getter/setter
        expect(rt.eval('''
          (() => {
            'use strict';
            const obj = { x: 10, y: 20 };
            function getX(o) { return o.x; }
            function setX(o, v) { o.x = v; }
            for (let i = 0; i < 10; i++) { setX(obj, i); getX(obj); }
            // Make non-writable -> strict PUT must throw TypeError
            Object.defineProperty(obj, 'x', { writable: false });
            let threwReadOnly = false;
            try { setX(obj, 123); } catch (e) { threwReadOnly = e instanceof TypeError; }
            const afterRo = getX(obj); // 9

            // Convert own data prop to getter/setter
            let backing = 50;
            let getCalls = 0, setCalls = 0;
            Object.defineProperty(obj, 'x', {
              configurable: true,
              get() { getCalls++; return backing; },
              set(v) { setCalls++; backing = v * 2; }
            });
            const g1 = getX(obj);
            setX(obj, 30);
            const g2 = getX(obj);

            // Convert back to writable data prop
            Object.defineProperty(obj, 'x', { value: 7, writable: true, configurable: true });
            setX(obj, 8);
            const g3 = getX(obj);

            // Freeze -> strict PUT must throw TypeError
            const f = { x: 1 };
            for (let i = 0; i < 10; i++) setX(f, i + 1);
            Object.freeze(f);
            let threwFrozen = false;
            try { setX(f, 99); } catch (e) { threwFrozen = e instanceof TypeError; }

            return [threwReadOnly, afterRo, g1, g2, getCalls, setCalls, g3, threwFrozen, f.x];
          })()
        '''), [true, 9, 50, 60, 2, 1, 8, true, 10]);

        // 5. Sloppy-mode non-writable PUT must silently fail, not write
        expect(rt.eval('''
          (function() {
            var o = { x: 1 };
            function setX(obj, v) { obj.x = v; }
            for (var i = 0; i < 10; i++) setX(o, i);
            Object.defineProperty(o, 'x', { writable: false });
            setX(o, 999);
            return o.x;
          })()
        '''), 9);

        // 6. Prototype descriptor data -> getter, Object.setPrototypeOf, and Proxy proto
        expect(rt.eval('''
          (() => {
            const p1 = { m: 10 };
            const p2 = { m: 20 };
            const mid = Object.create(p1);
            const obj = Object.create(mid);
            obj.tag = 3;
            function readM(o) { return o.m; }
            let sum = 0;
            for (let i = 0; i < 10; i++) sum += readM(obj); // 100

            // Mutate p1.m from data to getter
            Object.defineProperty(p1, 'm', {
              configurable: true,
              get() { return this.tag * 100; }
            });
            const fromGetter = readM(obj); // 300

            // Change intermediate prototype's prototype (depth-2 invalidation)
            Object.setPrototypeOf(mid, p2);
            const fromP2 = readM(obj); // 20

            // Change receiver prototype to a Proxy
            const proxyProto = new Proxy({}, {
              get(_, prop) { return prop === 'm' ? 4242 : undefined; }
            });
            Object.setPrototypeOf(obj, proxyProto);
            const fromProxy = readM(obj); // 4242

            return [sum, fromGetter, fromP2, fromProxy];
          })()
        '''), [100, 300, 20, 4242]);

        // 7. Shared empty-shape exotic vs non-exotic safety (TypedArray, Proxy, Array)
        expect(rt.eval('''
          (() => {
            function getLen(x) { return x.length; }
            const ta = new Uint8Array(12);
            const fakeTa = Object.create(Uint8Array.prototype);
            let s = 0;
            for (let i = 0; i < 10; i++) s += getLen(ta); // 120
            let fakeThrew = false;
            try { getLen(fakeTa); } catch (e) { fakeThrew = e instanceof TypeError; }

            // Polymorphic .length across Array, TypedArray, String, plain object
            const poly = [[1, 2], new Uint8Array(5), 'hello!', { length: 9 }];
            const lens = [];
            for (let r = 0; r < 5; r++) {
              lens.length = 0;
              for (const item of poly) lens.push(getLen(item));
            }

            // Array.length write MUST truncate (must never hit PUT_OWN)
            function setLen(a, n) { a.length = n; }
            const arr = [1, 2, 3, 4, 5];
            for (let i = 5; i >= 2; i--) setLen(arr, i);

            // Object.create(null) vs Proxy sharing null-proto empty shape
            function readFoo(o) { return o.foo; }
            const bare = Object.create(null);
            const px = new Proxy({}, { get(_, k) { return 'px:' + String(k); } });
            for (let i = 0; i < 10; i++) readFoo(bare);
            const pxVal = readFoo(px);

            return [s, fakeThrew, lens.join(','), arr.length, arr[2] === undefined, pxVal];
          })()
        '''), [120, true, '2,5,6,9', 2, true, 'px:foo']);

        // 8. Global function redeclaration mutating global_obj flags directly
        expect(rt.eval('''
          globalThis.__icGlobalTarget = 10;
          function readG() { return globalThis.__icGlobalTarget; }
          let before = 0;
          for (let i = 0; i < 10; i++) before += readG();
          eval('function __icGlobalTarget() { return 77; }');
          [before, typeof readG(), readG()()];
        '''), [100, 'function', 77]);

        // 9. Compiled bytecode (stripped and unstripped) + GC cycle + softReset
        final bc = rt.compile(
          '''
          (() => {
            class Box { constructor(v) { this.v = v; } get() { return this.v; } }
            const b = new Box(41);
            let out = 0;
            for (let i = 0; i < 20; i++) {
              b.v = i + 1;
              out += b.get();
            }
            return out;
          })()
        ''',
          '<compiled>',
        );
        expect(rt.evalBytecode(bc), 210);
        rt.runGC();
        expect(rt.evalBytecode(bc), 210);
        rt.softReset();
        expect(rt.evalBytecode(bc), 210);
      } finally {
        rt.dispose();
      }

      // 10. Mutating TypedArray.prototype.length getter in isolated runtime
      final iso = QuickJsRuntime();
      try {
        expect(iso.eval('''
          (() => {
            function getLen(x) { return x.length; }
            const ta = new Uint8Array(16);
            let before = 0;
            for (let i = 0; i < 10; i++) before = getLen(ta);
            const taProto = Object.getPrototypeOf(Uint8Array.prototype);
            Object.defineProperty(taProto, 'length', {
              configurable: true,
              get() { return 7777; }
            });
            const after = getLen(ta);
            return [before, after];
          })()
        '''), [16, 7777]);
      } finally {
        iso.dispose();
      }

      // 11. Tight memoryLimit: IC allocation OOM must degrade silently, never throw
      final tight = QuickJsRuntime(memoryLimit: 512 * 1024);
      try {
        expect(tight.eval('''
          (() => {
            const o = { a: 1, b: 2 };
            let s = 0;
            for (let i = 0; i < 200; i++) {
              s += o.a + o.b;
              o.a = (i & 7);
            }
            return s;
          })()
        '''), isA<int>());
      } finally {
        tight.dispose();
      }
    });

    test(
        'Tier 2 VM fast paths: C-func calls, string proto/index, and dict[atom]',
        () {
      final rt = QuickJsRuntime();
      try {
        // 1. Dynamic dictionary dict[key], dict[key] = v, dict[key]++, dict[key]()
        expect(rt.eval('''
          (() => {
            'use strict';
            const d = { alpha: 10, beta: 20, gamma: 30, fn() { return this.alpha + 1; } };
            const ks = Object.keys(d);
            let sum = 0;
            for (let i = 0; i < 30; i++) sum += d[ks[i % 3]];
            for (let i = 0; i < 15; i++) d[ks[i % 3]]++;
            d[ks[0]] = 100;
            const callRes = d[ks[3]]();

            // Dynamically concatenated non-atom key still resolves
            const dynKey = 'al' + 'pha';
            const dynRead = d[dynKey];
            d[dynKey] = 105;

            // Array['length'] read and write (truncation must work, not bypass JS_PROP_LENGTH)
            const arr = [1, 2, 3, 4];
            const lenKey = 'length';
            const arrLenBefore = arr[lenKey];
            arr[lenKey] = 2;

            // Read-only / frozen write via dict[key] must throw TypeError in strict mode
            const ro = Object.freeze({ alpha: 7 });
            let threwFrozen = false;
            try { ro[ks[0]] = 8; } catch (e) { threwFrozen = e instanceof TypeError; }

            // Getter / setter via dict[key]
            let gCount = 0, sVal = 0;
            const acc = {};
            Object.defineProperty(acc, 'alpha', {
              get() { gCount++; return 55; },
              set(v) { sVal = v * 2; }
            });
            const accGet = acc[ks[0]];
            acc[ks[0]] = 9;

            // Proxy get/set traps via dict[key]
            let pxSet = '';
            const px = new Proxy({}, {
              get(_, k) { return 'px:' + String(k); },
              set(_, k, v) { pxSet = String(k) + '=' + v; return true; }
            });
            const pxGet = px[ks[1]];
            px[ks[1]] = 42;

            // Prototype-inherited property via dict[key]
            const child = Object.create({ alpha: 88 });
            const inh = child[ks[0]];

            // null / undefined dynamic access still throws TypeError
            let threwNull = false;
            try { const n = null; n[ks[0]]; } catch (e) { threwNull = e instanceof TypeError; }

            return [
              sum, d.alpha, d.beta, d.gamma, callRes, dynRead,
              arrLenBefore, arr.length, arr[2] === undefined,
              threwFrozen, accGet, gCount, sVal,
              pxGet, pxSet, inh, threwNull
            ];
          })()
        '''), [
          600,
          105,
          25,
          35,
          101,
          100,
          4,
          2,
          true,
          true,
          55,
          1,
          18,
          'px:beta',
          'beta=42',
          88,
          true,
        ]);

        // 2. String indexing str[i], charCodeAt, rope methods, and .length edge cases
        expect(rt.eval('''
          (() => {
            const ascii = 'abcdef';
            const wide = 'A\u4e2d\u6587Z';
            const rope = ('hello_' + 'world_').repeat(4);

            // str[i] ASCII, UTF-16, negative, OOB
            const c0 = ascii[0], c5 = ascii[5];
            const cNeg = ascii[-1] === undefined;
            const cOob = ascii[99] === undefined;
            const w1 = wide[1];
            const r0 = rope[0], r6 = rope[6];

            // charCodeAt fast path + edge cases (negative, OOB, float, no-arg, rope, null this)
            const cc0 = ascii.charCodeAt(0);
            const ccW = wide.charCodeAt(1);
            const ccNeg = Number.isNaN(ascii.charCodeAt(-1));
            const ccOob = Number.isNaN(ascii.charCodeAt(99));
            const ccFloat = ascii.charCodeAt(1.9); // truncates to 1 -> 'b' (98)
            const ccNoArg = ascii.charCodeAt();    // index 0 -> 'a' (97)
            const ccRope = rope.charCodeAt(6);     // 'w' (119)
            let ccNullThrew = false;
            try { String.prototype.charCodeAt.call(null, 0); } catch (e) { ccNullThrew = e instanceof TypeError; }

            // "hello".length() must throw TypeError (not resolve String.prototype.length == 0)
            let lenCallThrew = false;
            try { ascii.length(); } catch (e) { lenCallThrew = e instanceof TypeError; }

            // Rope prototype method lookup (indexOf / slice) + inherited Object.prototype method
            const idx = rope.indexOf('world');
            const sl = rope.slice(0, 5);
            const hasOwn = ascii.hasOwnProperty('0');

            return [
              c0, c5, cNeg, cOob, w1, r0, r6,
              cc0, ccW, ccNeg, ccOob, ccFloat, ccNoArg, ccRope, ccNullThrew,
              lenCallThrew, idx, sl, hasOwn
            ];
          })()
        '''), [
          'a',
          'f',
          true,
          true,
          '\u4e2d',
          'h',
          'w',
          97,
          0x4e2d,
          true,
          true,
          98,
          97,
          119,
          true,
          true,
          6,
          'hello',
          true,
        ]);

        // 3. Array.push & Array.pop fast paths + non-extensible / frozen / setter edge cases
        expect(rt.eval('''
          (() => {
            const a = [];
            for (let i = 0; i < 64; i++) a.push(i);
            const pushedLen = a.length;
            let poppedSum = 0;
            for (let i = 0; i < 64; i++) poppedSum += a.pop();
            const emptyPop = a.pop() === undefined;

            // Multi-arg push & 0-arg push
            a.push(10, 20, 30);
            const lenAfter0 = a.push();

            // Non-extensible (but configurable) array: push throws, pop succeeds
            const ne = Object.preventExtensions([1, 2]);
            let pushNeThrew = false;
            try { ne.push(3); } catch (e) { pushNeThrew = e instanceof TypeError; }
            const nePopped = ne.pop();

            // Frozen array: both push and pop throw TypeError
            const fr = Object.freeze([5, 6]);
            let pushFrThrew = false, popFrThrew = false;
            try { fr.push(7); } catch (e) { pushFrThrew = e instanceof TypeError; }
            try { fr.pop(); } catch (e) { popFrThrew = e instanceof TypeError; }

            // Non-writable length array: pop throws TypeError
            const rw = [7, 8];
            Object.defineProperty(rw, 'length', { writable: false });
            let popRoLenThrew = false;
            try { rw.pop(); } catch (e) { popRoLenThrew = e instanceof TypeError; }

            return [
              pushedLen, poppedSum, emptyPop, lenAfter0,
              pushNeThrew, nePopped, ne.length,
              pushFrThrew, popFrThrew, popRoLenThrew
            ];
          })()
        '''), [64, 2016, true, 3, true, 2, 1, true, true, true]);

        // 4. Math f_f, f_f_f, min/max, imul (both OP_call_method & plain OP_call) + edge cases
        expect(rt.eval('''
          (() => {
            const abs = Math.abs;
            const imul = Math.imul;
            const pow = Math.pow;
            const min = Math.min;
            const max = Math.max;

            return [
              Math.abs(-42),
              abs(-7),
              Math.sqrt(16),
              Math.abs('-9'),
              Math.abs({ valueOf() { return -11; } }),
              Number.isNaN(Math.abs()),
              Object.is(Math.abs(-0), 0),
              Math.pow(2, 10),
              pow(3, 3),
              Math.pow('2', '5'),
              Number.isNaN(Math.pow(2)),
              Math.min(10, 3),
              Math.max(10, 3),
              min(4, 9),
              max(4, 9),
              Math.min(5, 2, 8),
              Math.min() === Infinity,
              Math.max() === -Infinity,
              Object.is(Math.min(-0, +0), -0),
              Object.is(Math.max(-0, +0), +0),
              Number.isNaN(Math.min(1, NaN)),
              Math.imul(0x7fffffff, 2),
              imul(-3, 7),
              Math.imul('6', '7'),
              Math.imul(5),
            ];
          })()
        '''), [
          42,
          7,
          4,
          9,
          11,
          true,
          true,
          1024,
          27,
          32,
          true,
          3,
          10,
          4,
          9,
          2,
          true,
          true,
          true,
          true,
          true,
          -2,
          -21,
          42,
          0,
        ]);

        // 5. Map.get, Map.has, Set.has, WeakMap, WeakSet + edge cases (NaN, -0, wrong this)
        expect(rt.eval('''
          (() => {
            const m = new Map();
            const kObj = {};
            m.set(1, 'one');
            m.set(NaN, 'nan');
            m.set(-0, 'zero');
            m.set(undefined, 'undef');
            m.set(kObj, 'obj');

            const s = new Set([1, NaN, -0, kObj]);
            const wm = new WeakMap();
            wm.set(kObj, 99);
            const ws = new WeakSet([kObj]);

            let mapWrongThis = false, setWrongThis = false;
            try { Map.prototype.get.call({}, 1); } catch (e) { mapWrongThis = e instanceof TypeError; }
            try { Set.prototype.has.call(m, 1); } catch (e) { setWrongThis = e instanceof TypeError; }

            return [
              m.get(1), m.get(NaN), m.get(+0), m.get(), m.get(kObj), m.get(999) === undefined,
              m.has(NaN), m.has(999),
              s.has(1), s.has(NaN), s.has(+0), s.has(kObj), s.has(2),
              wm.get(kObj), wm.has(kObj), wm.get(1) === undefined,
              ws.has(kObj), ws.has(1),
              mapWrongThis, setWrongThis,
            ];
          })()
        '''), [
          'one',
          'nan',
          'zero',
          'undef',
          'obj',
          true,
          true,
          false,
          true,
          true,
          true,
          true,
          false,
          99,
          true,
          true,
          true,
          false,
          true,
          true,
        ]);

        // 6. C-function exception stack trace preserves caller PC (sf->cur_pc)
        JsError? traceErr;
        try {
          rt.eval(
            'function boom() { return Map.prototype.get.call({}, 1); }\nboom();',
            sourceUrl: 'cfunc_trace.js',
          );
        } on JsError catch (e) {
          traceErr = e;
        }
        expect(traceErr, isNotNull);
        expect(traceErr!.stack, contains('cfunc_trace.js'));
      } finally {
        rt.dispose();
      }

      // 7. Isolated runtime: Array.prototype[0] setter disables fast push (is_std_array_prototype == 0)
      final isoArr = QuickJsRuntime();
      try {
        expect(isoArr.eval('''
          (() => {
            let setterHit = 0;
            Object.defineProperty(Array.prototype, 0, {
              configurable: true,
              set(v) { setterHit = v; }
            });
            const a = [];
            a.push(77);
            return [setterHit, a.length];
          })()
        '''), [77, 1]);
      } finally {
        isoArr.dispose();
      }
    });
  });
}
