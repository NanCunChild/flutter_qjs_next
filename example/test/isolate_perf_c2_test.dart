import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_qjs_next/flutter_qjs_next.dart';
import 'package:flutter_qjs_next/src/web/web_apis.dart' show WebApiHost;
import 'package:flutter_test/flutter_test.dart';

class _CountingModuleMap extends MapBase<String, Uint8List> {
  _CountingModuleMap(this._inner);

  final Map<String, Uint8List> _inner;
  int keysAccessCount = 0;

  @override
  Uint8List? operator [](Object? key) => _inner[key];

  @override
  void operator []=(String key, Uint8List value) =>
      throw UnsupportedError('unmodifiable');

  @override
  void clear() => throw UnsupportedError('unmodifiable');

  @override
  int get length => _inner.length;

  @override
  Iterable<Uint8List> get values => _inner.values;

  @override
  Iterable<String> get keys {
    keysAccessCount++;
    return _inner.keys;
  }

  @override
  Uint8List? remove(Object? key) => throw UnsupportedError('unmodifiable');
}

void main() {
  group(
      'Phase C2: JsIsolateRuntime bundle cache, TypedData transfer, ReceivePort multiplexing & lazy thisVal',
      () {
    test('bundle.toBytes() is cached once and reused across close() and reopen',
        () async {
      final compiled = JsModuleBundle.compileSources(
        entry: 'main.js',
        sources: {
          'math.js': 'export const scale = (x) => x * 6;',
          'dep.js':
              'import { scale } from "./math.js"; export const answer = () => scale(7);',
          'main.js':
              'import { answer } from "./dep.js"; export const run = () => answer(); globalThis.__entryVal = answer();',
        },
      );
      final countingMap = _CountingModuleMap(compiled.modules);
      final trackedBundle = JsModuleBundle(
        entry: compiled.entry,
        modules: countingMap,
      );

      final iso = JsIsolateRuntime(
        bundle: trackedBundle,
        webApis: const JsWebApis.none(),
      );
      addTearDown(iso.dispose);

      // Lazy: constructing JsIsolateRuntime does not serialize upfront.
      expect(countingMap.keysAccessCount, 0);

      // First worker spawn serializes bundle once and transfers via TransferableTypedData.
      await iso.evalBundleEntry();
      expect(await iso.eval('globalThis.__entryVal'), 42);
      expect(countingMap.keysAccessCount, 1);

      // Reopening after close() must reuse cached bytes in a fresh TransferableTypedData
      // without re-running bundle.toBytes() or failing on already-materialized data.
      await iso.close();
      await iso.evalBundleEntry();
      expect(await iso.eval('globalThis.__entryVal'), 42);
      expect(countingMap.keysAccessCount, 1);

      // Third generation via module-mode import of entry also reuses the same cache.
      await iso.close();
      await iso.eval(
        'import { run } from "./main.js"; globalThis.__third = run() + 8;',
        evalMode: JsEvalMode.module,
      );
      expect(await iso.eval('globalThis.__third'), 50);
      expect(countingMap.keysAccessCount, 1);
    });

    test(
        'large TypedData subclasses, non-zero offset subviews, read-only views, nested containers, and DAG refs round-trip intact',
        () async {
      // Backing buffer large enough to carve non-zero-offset >= 4 KiB subviews.
      final backing = Uint8List(12288);
      for (var i = 0; i < backing.length; i++) {
        backing[i] = (i * 37 + 13) & 0xff;
      }

      // 11 standard TypedArray-backed views (>= 4096 bytes each, with non-zero offsets).
      final u8Sub = Uint8List.sublistView(backing, 7, 7 + 4096);
      final u8Ro =
          Uint8List.sublistView(backing, 19, 19 + 4096).asUnmodifiableView();
      final i8Sub = Int8List.sublistView(backing, 5, 5 + 4096);
      final u8cSub = Uint8ClampedList.sublistView(backing, 11, 11 + 4096);
      final i16Sub = Int16List.sublistView(backing, 16, 16 + 4096);
      final u16Sub = Uint16List.sublistView(backing, 32, 32 + 4096);
      final i32Sub = Int32List.sublistView(backing, 64, 64 + 4096);
      final u32Sub = Uint32List.sublistView(backing, 128, 128 + 4096);
      final i64Sub = Int64List.sublistView(backing, 256, 256 + 4096);
      final u64Sub = Uint64List.sublistView(backing, 512, 512 + 4096);
      final f32 = Float32List(1024); // 4096 bytes
      for (var i = 0; i < f32.length; i++) {
        f32[i] = (i - 512) * 0.25;
      }
      final f32Sub = Float32List.sublistView(
        (Uint8List(8192)..setRange(64, 64 + 4096, f32.buffer.asUint8List())),
        64,
        64 + 4096,
      );
      final f64 = Float64List(600); // 4800 bytes
      for (var i = 0; i < f64.length; i++) {
        f64[i] = i * 1.125 - 100.0;
      }

      // Non-JS-TypedArray Dart TypedData types (>= 4096 bytes): ByteData & SIMD lists.
      final bdSub =
          ByteData.sublistView(backing, 3, 3 + 5000).asUnmodifiableView();
      final i32x4 = Int32x4List(300); // 4800 bytes
      i32x4[0] = Int32x4(1, -2, 3, -4);
      i32x4[299] = Int32x4(9, 8, 7, 6);
      final f32x4 = Float32x4List(300); // 4800 bytes
      f32x4[0] = Float32x4(1.5, -2.5, 3.5, -4.5);
      final f64x2 = Float64x2List(300); // 4800 bytes
      f64x2[299] = Float64x2(42.25, -99.75);

      // Small buffer (< 4096 bytes) must continue working inline alongside large ones.
      final smallU8 = Uint8List.fromList([9, 8, 7, 6, 5]);
      final mutableCallerBuf = Uint8List.fromList(
        List<int>.generate(4096, (i) => i & 0xff),
      );

      final iso = JsIsolateRuntime(
        webApis: const JsWebApis.none(),
        hostFunctions: {
          'pullBundle': () => {
                'u8': u8Sub,
                'u8Ro': u8Ro,
                'i8': i8Sub,
                'u8c': u8cSub,
                'i16': i16Sub,
                'u16': u16Sub,
                'i32': i32Sub,
                'u32': u32Sub,
                'i64': i64Sub,
                'u64': u64Sub,
                'f32': f32Sub,
                'f64': f64,
                'small': smallU8,
                'shared': [mutableCallerBuf, mutableCallerBuf],
              },
          'pullSpecialTypedData': () => [
                bdSub,
                [bdSub, bdSub],
                i32x4,
                f32x4,
                f64x2,
              ],
        },
      );
      addTearDown(iso.dispose);

      final echoed = await iso.eval('''
        (async () => {
          const b = await pullBundle();
          if (!(b.u8 instanceof Uint8Array) || b.u8.byteLength !== 4096) throw new Error('u8');
          if (!(b.u8Ro instanceof Uint8Array) || b.u8Ro.byteLength !== 4096) throw new Error('u8Ro');
          if (!(b.i8 instanceof Int8Array) || b.i8.byteLength !== 4096) throw new Error('i8');
          if (!(b.u8c instanceof Uint8ClampedArray) || b.u8c.byteLength !== 4096) throw new Error('u8c');
          if (!(b.i16 instanceof Int16Array) || b.i16.length !== 2048) throw new Error('i16');
          if (!(b.u16 instanceof Uint16Array) || b.u16.length !== 2048) throw new Error('u16');
          if (!(b.i32 instanceof Int32Array) || b.i32.length !== 1024) throw new Error('i32');
          if (!(b.u32 instanceof Uint32Array) || b.u32.length !== 1024) throw new Error('u32');
          if (!(b.i64 instanceof BigInt64Array) || b.i64.length !== 512) throw new Error('i64');
          if (!(b.u64 instanceof BigUint64Array) || b.u64.length !== 512) throw new Error('u64');
          if (!(b.f32 instanceof Float32Array) || b.f32.length !== 1024) throw new Error('f32');
          if (!(b.f64 instanceof Float64Array) || b.f64.length !== 600) throw new Error('f64');
          // Mutate worker's copy of shared[0] to verify caller's Dart buffer stays untouched.
          b.shared[0][0] = 250;
          return b;
        })()
      ''') as Map;

      // Caller's original mutable Uint8List on host isolate is completely unaffected.
      expect(mutableCallerBuf[0], 0);
      expect(mutableCallerBuf[255], 255);

      expect(echoed['u8'], isA<Uint8List>());
      expect(echoed['u8'] as Uint8List, equals(u8Sub));
      expect(echoed['u8Ro'], isA<Uint8List>());
      expect(echoed['u8Ro'] as Uint8List, equals(u8Ro));
      expect(echoed['i8'], isA<Int8List>());
      expect(echoed['i8'] as Int8List, equals(i8Sub));
      expect(echoed['u8c'], isA<Uint8ClampedList>());
      expect(echoed['u8c'] as Uint8ClampedList, equals(u8cSub));
      expect(echoed['i16'], isA<Int16List>());
      expect(echoed['i16'] as Int16List, equals(i16Sub));
      expect(echoed['u16'], isA<Uint16List>());
      expect(echoed['u16'] as Uint16List, equals(u16Sub));
      expect(echoed['i32'], isA<Int32List>());
      expect(echoed['i32'] as Int32List, equals(i32Sub));
      expect(echoed['u32'], isA<Uint32List>());
      expect(echoed['u32'] as Uint32List, equals(u32Sub));
      expect(echoed['i64'], isA<Int64List>());
      expect(echoed['i64'] as Int64List, equals(i64Sub));
      expect(echoed['u64'], isA<Uint64List>());
      expect(echoed['u64'] as Uint64List, equals(u64Sub));
      expect(echoed['f32'], isA<Float32List>());
      expect(echoed['f32'] as Float32List, equals(f32Sub));
      expect(echoed['f64'], isA<Float64List>());
      expect(echoed['f64'] as Float64List, equals(f64));
      expect(echoed['small'], isA<Uint8List>());
      expect(echoed['small'] as Uint8List, equals(smallU8));

      // Round-trip ByteData + DAG [bdSub, bdSub] + SIMD TypedData across both
      // Host -> Worker and Worker -> Host isolate codecs.
      final specialOut = await iso.eval('pullSpecialTypedData()') as List;
      final bdOut = specialOut[0];
      expect(bdOut, isA<ByteData>());
      final bdTyped = bdOut as ByteData;
      expect(bdTyped.lengthInBytes, 5000);
      for (var i = 0; i < 5000; i += 97) {
        expect(bdTyped.getUint8(i), bdSub.getUint8(i));
      }

      // Verify ByteData inside a shared DAG list [bdSub, bdSub] never double-materializes
      // and preserves shared object identity.
      final dagOut = specialOut[1] as List;
      expect(dagOut[0], isA<ByteData>());
      expect(identical(dagOut[0], dagOut[1]), isTrue);

      // In QuickJS, SIMD TypedData lists fall back to JS Array of DartObject
      // elements while crossing Host -> Worker via TransferableTypedData.
      final i32x4Out = (specialOut[2] as List).cast<Int32x4>();
      expect(i32x4Out.length, 300);
      expect(i32x4Out[0].x, 1);
      expect(i32x4Out[0].y, -2);
      expect(i32x4Out[299].x, 9);
      expect(i32x4Out[299].w, 6);

      final f32x4Out = (specialOut[3] as List).cast<Float32x4>();
      expect(f32x4Out.length, 300);
      expect(f32x4Out[0].x, 1.5);
      expect(f32x4Out[0].w, -4.5);

      final f64x2Out = (specialOut[4] as List).cast<Float64x2>();
      expect(f64x2Out.length, 300);
      expect(f64x2Out[299].x, 42.25);
      expect(f64x2Out[299].y, -99.75);

      // Deeply nested (>= 64 levels, exercising _encodeDataIterative /
      // _decodeDataIterative) large Uint8List must stay a Uint8List (not
      // decay into a List<dynamic> of ints).
      dynamic deepPayload = u8Sub;
      for (var i = 0; i < 72; i++) {
        deepPayload = [deepPayload];
      }
      final passthrough = await iso.eval('(x) => x') as JsInvokable;
      addTearDown(passthrough.dispose);
      dynamic deepEcho = await passthrough.invoke([deepPayload]);
      for (var i = 0; i < 72; i++) {
        deepEcho = (deepEcho as List)[0];
      }
      expect(deepEcho, isA<Uint8List>());
      expect(deepEcho as Uint8List, equals(u8Sub));
    });

    test(
        'multiplexed ReceivePort handles high-concurrency out-of-order hostFunctions and fails pending calls cleanly on teardown',
        () async {
      final iso = JsIsolateRuntime(
        webApis: const JsWebApis.none(),
        hostFunctions: {
          'asyncCompute': (int idx) async {
            // Deliberately complete out of order across concurrent calls.
            await Future<void>.delayed(Duration(milliseconds: (120 - idx) % 6));
            return idx * 3 + 1;
          },
          'syncBump': (int x) => x + 1000,
        },
      );

      final results = await iso.eval('''
        Promise.all(
          Array.from({ length: 120 }, (_, i) =>
            asyncCompute(i).then((v) => syncBump(v))
          )
        )
      ''') as List;

      expect(results.length, 120);
      for (var i = 0; i < 120; i++) {
        expect(results[i], i * 3 + 1001);
      }
      expect(iso.pendingHostCallCount, 0);

      // Host -> Worker multiplexed calls pending when session closes must all fail promptly.
      final neverResolves =
          await iso.eval('() => new Promise(() => {})') as JsInvokable;
      final pendingFromHost = List<Future<dynamic>>.generate(
        24,
        (_) => Future<dynamic>.sync(() => neverResolves.invoke(const [])),
      );
      final expectations = pendingFromHost
          .map(
            (f) => expectLater(
              f,
              throwsA(
                isA<JsError>().having(
                  (e) => e.code,
                  'code',
                  JsErrorCode.cancelled,
                ),
              ),
            ),
          )
          .toList();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await iso.close();
      await Future.wait(expectations);

      // Reopen and verify Worker -> Host multiplexed pending calls also fail cleanly on terminate().
      final gate = Completer<int>();
      final iso2 = JsIsolateRuntime(
        webApis: const JsWebApis.none(),
        hostFunctions: {
          'parkOnHost': (int i) => gate.future,
        },
      );
      final parkedEval = iso2.eval(
        'Promise.all(Array.from({ length: 16 }, (_, i) => parkOnHost(i)))',
      );
      final parkedExpectation = expectLater(
        parkedEval,
        throwsA(
          isA<JsError>().having((e) => e.code, 'code', JsErrorCode.cancelled),
        ),
      );
      while (iso2.pendingHostCallCount < 16) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await iso2.terminate();
      await parkedExpectation;
      expect(iso2.pendingHostCallCount, 0);
    });

    test(
        'hostFunctions skip marshaling globalThis/thisVal unless outer {thisVal} is declared',
        () async {
      final iso = JsIsolateRuntime(
        webApis: const JsWebApis.none(),
        hostFunctions: {
          'plainAdd': (int a, int b) => a + b,
          'nearMissName': (int a, {String? thisValue}) =>
              '$a:${thisValue ?? "none"}',
          'inspectThis': (int a, {dynamic thisVal}) {
            final map = thisVal is Map ? thisVal : const {};
            return '$a:${map["tag"]}:${map["lazyProp"]}';
          },
        },
      );
      addTearDown(iso.dispose);

      final report = await iso.eval('''
        (() => {
          globalThis.__globalThisReads = 0;
          Object.defineProperty(globalThis, '__expensiveGlobalTrap', {
            enumerable: true,
            configurable: true,
            get() {
              globalThis.__globalThisReads++;
              return 'trapped';
            }
          });

          let receiverReads = 0;
          const receiver = {
            tag: 'box-9',
            plainAdd: globalThis.plainAdd,
            nearMissName: globalThis.nearMissName,
            inspectThis: globalThis.inspectThis,
          };
          Object.defineProperty(receiver, 'lazyProp', {
            enumerable: true,
            get() {
              receiverReads++;
              return 'computed-ok';
            }
          });

          return (async () => {
            const r1 = await plainAdd(10, 32);
            const r2 = await receiver.plainAdd(4, 5);
            const r3 = await nearMissName(7);
            const r4 = await receiver.nearMissName(8);
            const globalReadsBeforeInspect = globalThis.__globalThisReads;
            const receiverReadsBeforeInspect = receiverReads;

            const r5 = await receiver.inspectThis(99);
            return {
              r1,
              r2,
              r3,
              r4,
              r5,
              globalReadsBeforeInspect,
              receiverReadsBeforeInspect,
              receiverReadsAfterInspect: receiverReads,
            };
          })();
        })()
      ''') as Map;

      expect(report['r1'], 42);
      expect(report['r2'], 9);
      expect(report['r3'], '7:none');
      expect(report['r4'], '8:none');
      // Neither globalThis nor receiver was marshaled when thisVal was not declared!
      expect(report['globalReadsBeforeInspect'], 0);
      expect(report['receiverReadsBeforeInspect'], 0);
      // When outer {dynamic thisVal} IS declared, receiver is marshaled once.
      expect(report['r5'], '99:box-9:computed-ok');
      expect(report['receiverReadsAfterInspect'], 1);
    });

    test(
      'precompiles Web API bytecode once on host and transfers to worker across close() and reopen',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((req) async {
          req.response
            ..statusCode = 200
            ..write('pong:${req.uri.path}');
          await req.response.close();
        });
        final base = 'http://${server.address.address}:${server.port}';
        final allowedPaths = <String>[];

        WebApiHost.debugResetBytecodeCache();
        expect(WebApiHost.debugScratchRuntimeCount, 0);

        final iso = JsIsolateRuntime(
          webApis: JsWebApis.standard(
            userAgent: 'precompiled-iso/2.0',
            fetch: JsFetchOptions(
              allowUrl: (uri) {
                allowedPaths.add(uri.path);
                return uri.path == '/ping';
              },
            ),
          ),
        );
        addTearDown(iso.dispose);

        // Lazy: constructing JsIsolateRuntime does not compile upfront.
        expect(WebApiHost.debugScratchRuntimeCount, 0);

        const checkScript = '''
          (async (baseUrl) => {
            const u = new URL(baseUrl + '/ping?k=v');
            const bytes = new TextEncoder().encode(u.searchParams.get('k'));
            const hash = await crypto.subtle.digest('SHA-256', bytes);
            const blobText = await new Blob(['ok']).text();
            const fetched = await fetch(u.origin + u.pathname).then((r) => r.text());
            return {
              ua: navigator.userAgent,
              hashBytes: hash.byteLength,
              blobText,
              fetched,
              hasStreams: typeof ReadableStream === 'function',
              hasHeaders: typeof Headers === 'function',
              hasAbort: typeof AbortController === 'function',
            };
          })
        ''';

        final fn1 = await iso.eval(checkScript) as JsInvokable;
        final res1 = await fn1.invoke([base]) as Map;
        fn1.dispose();

        // Host precompiled all 10 Web API modules in a single scratch runtime;
        // worker isolate debug assert guarantees 0 scratch runtimes on worker.
        expect(WebApiHost.debugScratchRuntimeCount, 1);
        expect(allowedPaths, ['/ping']);
        expect(res1, {
          'ua': 'precompiled-iso/2.0',
          'hashBytes': 32,
          'blobText': 'ok',
          'fetched': 'pong:/ping',
          'hasStreams': true,
          'hasHeaders': true,
          'hasAbort': true,
        });

        // Close worker AND wipe host static cache: JsIsolateRuntime's instance
        // cache (_cachedWebApiBytecode) must supply fresh TransferableTypedData
        // chunks on reopen with 0 new scratch runtimes on both host and worker.
        await iso.close();
        WebApiHost.debugResetBytecodeCache();
        allowedPaths.clear();

        final fn2 = await iso.eval(checkScript) as JsInvokable;
        final res2 = await fn2.invoke([base]) as Map;
        fn2.dispose();

        expect(WebApiHost.debugScratchRuntimeCount, 0);
        expect(allowedPaths, ['/ping']);
        expect(res2['fetched'], 'pong:/ping');
        expect(res2['ua'], 'precompiled-iso/2.0');
      },
    );
  });
}
