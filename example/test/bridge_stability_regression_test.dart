import 'dart:async';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:flutter_qjs_next/diagnostics.dart';
import 'package:flutter_qjs_next/flutter_qjs_next.dart';
import 'package:flutter_qjs_next/src/quickjs/ffi.dart'
    show
        QjsWireTag,
        debugFastBridgeFrame0ArgCap,
        debugFastBridgeFrameCount,
        releaseIsolateNativeScratch;
import 'package:flutter_qjs_next/src/quickjs/quickjs_runtime.dart'
    show debugDecodeWireStreamForTest;
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Phase A2: Dart FFI bridge & QuickJS runtime stability', () {
    test(
        'CRT allocator handles module loads, large wireAlloc, and deferred handles',
        () async {
      final js = QuickJsRuntime(
        webApis: const JsWebApis.none(),
        moduleHandler: (name) {
          if (name == 'utf8.js') return 'export const greeting = "你好🚀";';
          if (name == 'empty.js') return '';
          throw JsError('Module Not found: $name');
        },
      );
      addTearDown(js.dispose);

      // Module loaded through JSChannelType.MODULE (allocated via jsLibcAlloc).
      await js.awaitPromise(
        js.eval(
          "import { greeting } from './utf8.js'; import './empty.js'; globalThis.g = greeting;",
          sourceUrl: 'entry.js',
          evalMode: JsEvalMode.module,
        ),
      );
      expect(js.eval('globalThis.g'), '你好🚀');

      // Large wire payload (> 64 KiB) hits FastResKind.wireAlloc + jsLibcFree(wirePtr).
      final large = js.eval('''
        (() => {
          const out = [];
          for (let i = 0; i < 4000; i++) {
            out.push({ id: i, text: 'payload-string-' + i });
          }
          return out;
        })()
      ''') as List;
      expect(large.length, 4000);
      expect((large.last as Map)['id'], 3999);

      // Large wire payload with deferred handles hits handlesAddr + jsLibcFree(handlesAddr).
      final withFns = js.eval('''
        (() => {
          const out = [];
          for (let i = 0; i < 2500; i++) {
            out.push({ id: i, label: 'long-label-value-' + i });
          }
          out.push(() => 123);
          return out;
        })()
      ''') as List;
      final fn = withFns.last as JsInvokable;
      expect(fn.invoke(const []), 123);
      fn.dispose();
    });

    test(
        're-entrant dispose/close/softReset/hardReset inside JS callback throws StateError',
        () {
      final js = QuickJsRuntime(webApis: const JsWebApis.none());
      addTearDown(js.dispose);

      js.onMessage('reenter', (action) {
        switch (action) {
          case 'dispose':
            js.dispose();
          case 'close':
            js.close();
          case 'softReset':
            js.softReset();
          case 'hardReset':
            js.hardReset();
        }
        return 'unreachable';
      });

      for (final action in ['dispose', 'close', 'softReset', 'hardReset']) {
        final msg = js.eval('''
          (() => {
            try {
              sendMessage('reenter', '$action');
              return 'no-throw';
            } catch (e) {
              return String(e.message || e);
            }
          })()
        ''') as String;
        expect(msg, contains('while a JS call is active'), reason: action);
      }
      // Runtime must remain completely healthy and usable afterwards.
      expect(js.isDisposed, isFalse);
      expect(js.eval('20 + 22'), 42);
    });

    test(
        'SIMD TypedData lists do not cause infinite recursion on fast arg path',
        () {
      final js = QuickJsRuntime(webApis: const JsWebApis.none());
      addTearDown(js.dispose);

      final fn = js.eval(
              '(a, b, c, nested) => [a.length, b.length, c.length, nested.arr.length]')
          as JsInvokable;
      addTearDown(fn.dispose);

      final i32x4 = Int32x4List(3);
      final f32x4 = Float32x4List(2);
      final f64x2 = Float64x2List(4);

      // Deeply nested to also exercise _encodeFastGraphIterative (> 64 depth).
      dynamic deep = f32x4;
      for (var i = 0; i < 80; i++) {
        deep = [deep];
      }

      final result = fn.invoke([
        i32x4,
        f32x4,
        f64x2,
        {'arr': i32x4, 'deep': deep},
      ]);
      expect(result, [3, 2, 4, 3]);
    });

    test(
        'wire decoder enforces bounds checks and releases unread external tokens on partial failure',
        () {
      // Truncated top-level homogeneous arrays.
      expect(
        () => debugDecodeWireStreamForTest(
          Uint8List.fromList([QjsWireTag.int32Array, 1, 0]),
        ),
        throwsA(isA<JsError>()),
      );
      expect(
        () => debugDecodeWireStreamForTest(
          Uint8List.fromList([QjsWireTag.float64Array, 1, 0, 0, 0, 0, 0]),
        ),
        throwsA(isA<JsError>()),
      );

      // Truncated scalar / string / container tags.
      for (final bad in <List<int>>[
        [QjsWireTag.int32, 1, 2],
        [QjsWireTag.float64, 1, 2, 3],
        [QjsWireTag.str8Tiny, 5, 65, 66],
        [QjsWireTag.str8, 10, 0, 0, 0, 65],
        [QjsWireTag.str16, 4, 0, 0, 0, 65, 0],
        [QjsWireTag.array, 100, 0, 0, 0],
        [QjsWireTag.object, 100, 0, 0, 0],
        [QjsWireTag.backref, 0, 0, 0, 0], // out of bounds backref (objs empty)
        [QjsWireTag.typedArrayInline, 2, 0, 0, 0, 10, 0, 0, 0, 1, 2],
        [QjsWireTag.typedArrayExternal, 2, 0, 0, 0],
        [QjsWireTag.arrayBufferExternal, 1, 0, 0, 0],
      ]) {
        expect(
          () => debugDecodeWireStreamForTest(Uint8List.fromList(bad)),
          throwsA(isA<JsError>()),
          reason: 'tag=${bad.first}',
        );
      }

      // Partial failure cleanup: array(2) = [invalid backref(99), typedArrayExternal(kind=1)].
      // The unread external token after the failing backref must be released!
      resetBridgeStats();
      final bufPtr = jsAllocBuffer(16);
      final wire = Uint8List(1 + 4 + (1 + 4) + (1 + 29));
      final bd = ByteData.sublistView(wire);
      var off = 0;
      wire[off++] = QjsWireTag.array;
      bd.setUint32(off, 2, Endian.host);
      off += 4;
      // Element 0: invalid backref -> throws JsError.
      wire[off++] = QjsWireTag.backref;
      bd.setUint32(off, 99, Endian.host);
      off += 4;
      // Element 1: unread typedArrayExternal with finalizerKind = 1 (jsFreeBuffer).
      wire[off++] = QjsWireTag.typedArrayExternal;
      bd.setInt32(off, 2, Endian.host); // uint8
      bd.setUint64(off + 4, 16, Endian.host);
      bd.setUint64(off + 12, bufPtr.address, Endian.host);
      bd.setUint64(off + 20, bufPtr.address, Endian.host);
      wire[off + 28] = 1; // jsFreeBuffer

      final freesBefore = readBridgeStatsReport().freeCalls;
      expect(
        () => debugDecodeWireStreamForTest(wire),
        throwsA(isA<JsError>()),
      );
      expect(readBridgeStatsReport().freeCalls, freesBefore + 1);

      // Truncated str8 whose raw payload bytes mimic typedArrayExternal with a
      // bogus pointer (0xdeadbeef) must NOT be scanned as external tokens!
      final truncatedStr = Uint8List(1 + 4 + 1 + 29);
      final tbd = ByteData.sublistView(truncatedStr);
      var toff = 0;
      truncatedStr[toff++] = QjsWireTag.str8;
      tbd.setUint32(
          toff, 1000, Endian.host); // declared > actual remaining bytes
      toff += 4;
      truncatedStr[toff++] = QjsWireTag.typedArrayExternal;
      tbd.setInt32(toff, 2, Endian.host);
      tbd.setUint64(toff + 4, 16, Endian.host);
      tbd.setUint64(toff + 12, 0xdeadbeef, Endian.host);
      tbd.setUint64(toff + 20, 0xdeadbeef, Endian.host);
      truncatedStr[toff + 28] = 1; // jsFreeBuffer (would crash on 0xdeadbeef!)

      final freesBeforeTrunc = readBridgeStatsReport().freeCalls;
      expect(
        () => debugDecodeWireStreamForTest(truncatedStr),
        throwsA(isA<JsError>()),
      );
      expect(readBridgeStatsReport().freeCalls, freesBeforeTrunc);

      // Unknown tag followed by bytes mimicking arrayBufferExternal(0xdeadbeef)
      // must also skip unaligned forward scan.
      final unknownTagBuf = Uint8List(1 + 1 + 25);
      final ubd = ByteData.sublistView(unknownTagBuf);
      unknownTagBuf[0] = 0xFE; // unknown wire tag
      unknownTagBuf[1] = QjsWireTag.arrayBufferExternal;
      ubd.setUint64(2, 16, Endian.host);
      ubd.setUint64(10, 0xdeadbeef, Endian.host);
      ubd.setUint64(18, 0xdeadbeef, Endian.host);
      unknownTagBuf[26] = 1;
      expect(
        () => debugDecodeWireStreamForTest(unknownTagBuf),
        throwsA(isA<JsError>()),
      );
      expect(readBridgeStatsReport().freeCalls, freesBeforeTrunc);
    });

    test(
        'FastBridgeFrame shrinks oversized argPtr, trims deep frames, and releases scratch',
        () {
      final js = QuickJsRuntime(webApis: const JsWebApis.none());
      addTearDown(js.dispose);

      // One-off > 300 KiB script must grow argPtr and shrink back on release.
      final hugeComment = '// ${'a' * (300 * 1024)}\n42';
      expect(js.eval(hugeComment), 42);
      expect(debugFastBridgeFrame0ArgCap, lessThanOrEqualTo(256 * 1024));

      // Deeply re-entrant JS -> Dart -> JS calls (depth 8) must trim back to <= 4 frames.
      late JsInvokable recurse;
      js.onMessage('down', (n) {
        final v = n as int;
        if (v <= 0) return 0;
        return (recurse.invoke([v - 1]) as int) + 1;
      });
      recurse =
          js.eval('(n) => n <= 0 ? 0 : sendMessage("down", n)') as JsInvokable;
      expect(recurse.invoke([8]), 8);
      recurse.dispose();
      expect(debugFastBridgeFrameCount, lessThanOrEqualTo(4));

      // Explicit scratch release drops all frames and lazily re-allocates on next eval.
      releaseIsolateNativeScratch();
      expect(debugFastBridgeFrameCount, 0);
      expect(js.eval('6 * 7'), 42);
      expect(debugFastBridgeFrameCount, 1);
    });

    test('re-entrant executePendingJobs does not corrupt _pendingJobsErrorOut',
        () {
      final js = QuickJsRuntime(
        autoExecutePendingJobs: false,
        webApis: const JsWebApis.none(),
      );
      addTearDown(js.dispose);

      var innerRan = 0;
      js.onMessage('drainInner', (_) {
        innerRan = js.executePendingJobs();
        return innerRan;
      });

      js.eval('''
        globalThis.trace = [];
        Promise.resolve().then(() => {
          globalThis.trace.push('outer1');
          Promise.resolve().then(() => { globalThis.trace.push('inner1'); });
          Promise.resolve().then(() => { throw new Error('inner boom'); });
          sendMessage('drainInner', null);
          globalThis.trace.push('outer1-done');
        });
        Promise.resolve().then(() => {
          globalThis.trace.push('outer2');
        });
      ''');

      final ran = js.executePendingJobs();
      expect(ran, greaterThanOrEqualTo(1));
      expect(innerRan, greaterThanOrEqualTo(1));
      expect(
        js.eval('globalThis.trace'),
        containsAllInOrder(['outer1', 'outer1-done']),
      );
    });

    test(
        'released JsRef, cross-runtime JsRef, and identity callback (cb) => cb are safe',
        () {
      final rt1 = QuickJsRuntime(webApis: const JsWebApis.none());
      final rt2 = QuickJsRuntime(webApis: const JsWebApis.none());
      addTearDown(rt1.dispose);
      addTearDown(rt2.dispose);

      // 1. Released JsRef passed as arg or thisVal throws JsError (not TypeError).
      final caller = rt1.eval('(x) => typeof x') as JsInvokable;
      addTearDown(caller.dispose);
      final disposedFn = rt1.eval('() => 1') as JsInvokable;
      disposedFn.dispose();
      expect(() => caller.invoke([disposedFn]), throwsA(isA<JsError>()));
      expect(
        () => caller.invoke(const [], disposedFn),
        throwsA(isA<JsError>()),
      );

      // 2. Cross-runtime JsRef passed as arg, thisVal, or host return throws JsError.
      final fnFromRt2 = rt2.eval('() => 2') as JsInvokable;
      addTearDown(fnFromRt2.dispose);
      expect(
        () => caller.invoke([fnFromRt2]),
        throwsA(
          isA<JsError>().having(
            (e) => e.message,
            'message',
            contains('different QuickJsRuntime'),
          ),
        ),
      );
      expect(
        () => caller.invoke(const [], fnFromRt2),
        throwsA(
          isA<JsError>().having(
            (e) => e.message,
            'message',
            contains('different QuickJsRuntime'),
          ),
        ),
      );
      rt1.onMessage('leakForeign', (_) => fnFromRt2);
      expect(
        () => rt1.eval('sendMessage("leakForeign", null)'),
        throwsA(
          isA<JsError>().having(
            (e) => e.message,
            'message',
            contains('different QuickJsRuntime'),
          ),
        ),
      );

      // 3. Identity host function returning a passed-in JS callback arg works without leak.
      final beforeRefs = rt1.debugReferenceCount;
      final setter =
          rt1.eval('(k, v) => { globalThis[k] = v; }') as JsInvokable;
      setter.invoke(['idFn', (dynamic cb) => cb]);
      setter.dispose();
      expect(rt1.eval('idFn(() => 77)()'), 77);
      // Only the 1 global DartObject for `idFn` should remain.
      expect(rt1.debugReferenceCount, beforeRefs + 1);
    });

    test(
        'Promise.reject()/null rejects cleanly and Dart Future conversion errors reject JS Promise',
        () async {
      final js = QuickJsRuntime(
        memoryLimit: 1024 * 1024,
        webApis: const JsWebApis.none(),
      );
      addTearDown(js.dispose);

      // Promise.reject() and Promise.reject(null) must not hang awaitPromise.
      await expectLater(
        js.awaitPromise(
          js.eval('Promise.reject()'),
          timeout: const Duration(seconds: 2),
        ),
        throwsA(isA<JsError>()),
      );
      await expectLater(
        js.awaitPromise(
          js.eval('Promise.reject(null)'),
          timeout: const Duration(seconds: 2),
        ),
        throwsA(isA<JsError>()),
      );

      // Dart Future resolving to an unconvertible oversized buffer must reject the JS Promise.
      js.onMessage('badFuture', (_) async {
        await Future<void>.delayed(const Duration(milliseconds: 5));
        return Uint8List(2 * 1024 * 1024);
      });
      final outcome = await js.awaitPromise(
        js.eval('''
          (async () => {
            try {
              await sendMessage('badFuture', null);
              return 'resolved';
            } catch (e) {
              return 'rejected:' + String(e.message || e);
            }
          })()
        '''),
        timeout: const Duration(seconds: 2),
      );
      expect(outcome, startsWith('rejected:'));
    });

    test('throwing hostPromiseRejectionHandler does not break subsequent evals',
        () {
      final js = QuickJsRuntime(
        webApis: const JsWebApis.none(),
        hostPromiseRejectionHandler: (_) {
          throw StateError('handler exploded');
        },
      );
      addTearDown(js.dispose);

      // Trigger unhandled rejection; handler throws internally, must be caught cleanly.
      js.eval('Promise.reject(new Error("unhandled")); undefined');
      expect(js.eval('10 + 32'), 42);
    });

    test(
        'JsInterruptHandle rejects concurrent aliasing and detaches safely on early dispose',
        () {
      final handle = JsInterruptHandle.create();
      final rt1 = QuickJsRuntime(
        interruptHandle: handle,
        webApis: const JsWebApis.none(),
      );

      // Attaching to a second active runtime simultaneously throws StateError.
      expect(
        () => QuickJsRuntime(
          interruptHandle: handle,
          webApis: const JsWebApis.none(),
        ),
        throwsStateError,
      );

      // Early handle.dispose() while rt1 is alive detaches cleanly (no UAF).
      handle.dispose();
      expect(handle.isDisposed, isTrue);
      expect(rt1.eval('3 * 14'), 42);
      rt1.dispose();

      // Sequential reuse across runtimes works once the first is disposed.
      final handle2 = JsInterruptHandle.create();
      addTearDown(handle2.dispose);
      final a = QuickJsRuntime(
        interruptHandle: handle2,
        webApis: const JsWebApis.none(),
      );
      expect(a.eval('1 + 1'), 2);
      a.dispose();

      final b = QuickJsRuntime(
        interruptHandle: handle2,
        webApis: const JsWebApis.none(),
      );
      addTearDown(b.dispose);
      expect(b.eval('2 + 3'), 5);
    });

    test(
        'JsTypedArrayTransfer validation, lone surrogates in errors, and structured error reasons',
        () {
      // Null / misaligned / unaligned-length checks.
      expect(
        () => JsTypedArrayTransfer(nullptr, 4, JsTypedArrayKind.uint8),
        throwsArgumentError,
      );
      final buf = jsAllocBuffer(16);
      try {
        expect(
          () => JsTypedArrayTransfer(buf, 3, JsTypedArrayKind.int32),
          throwsArgumentError,
        );
        expect(
          () => JsTypedArrayTransfer(
            Pointer<Uint8>.fromAddress(buf.address + 1),
            4,
            JsTypedArrayKind.int32,
          ),
          throwsArgumentError,
        );
      } finally {
        jsFreeBuffer(buf);
      }
      final t = JsTypedArrayTransfer.of(JsTypedArrayKind.uint8, 4);
      t.dispose();
      expect(() => t.bytes, throwsStateError);

      // Lone surrogate in Error message must throw JsError (not FormatException).
      final js = QuickJsRuntime(
        stackSize: 128 * 1024,
        memoryLimit: 2 * 1024 * 1024,
        webApis: const JsWebApis.none(),
      );
      addTearDown(js.dispose);
      expect(
        () => js.eval(r'throw new Error("lone:\ud800:end")'),
        throwsA(isA<JsError>()),
      );

      // QuickJsRuntime._parseJSException populates stack, memoryLimit, moduleNotFound.
      expect(
        () => js.eval('function f() { return f(); } f()'),
        throwsA(
          isA<JsError>().having(
            (e) => e.interruptReason,
            'interruptReason',
            JsInterruptReason.stack,
          ),
        ),
      );
      expect(
        () => js.eval('new Uint8Array(8 * 1024 * 1024)'),
        throwsA(
          isA<JsError>().having(
            (e) => e.interruptReason,
            'interruptReason',
            JsInterruptReason.memoryLimit,
          ),
        ),
      );
      expect(
        () => js.eval(
          "import './missing.js';",
          sourceUrl: 'm.js',
          evalMode: JsEvalMode.module,
        ),
        throwsA(
          isA<JsError>().having(
            (e) => e.code,
            'code',
            JsErrorCode.moduleNotFound,
          ),
        ),
      );

      // _checkBridgeBufferLimit enforces cumulative externalOwnedBytes against memoryLimit.
      final hold = js.eval('''
        globalThis.held = [];
        (u) => { globalThis.held.push(u); return globalThis.held.length; }
      ''') as JsInvokable;
      addTearDown(hold.dispose);
      final chunk = Uint8List(512 * 1024);
      var threwLimit = false;
      for (var i = 0; i < 10; i++) {
        try {
          hold.invoke([chunk]);
        } on JsError catch (e) {
          expect(e.interruptReason, JsInterruptReason.memoryLimit);
          threwLimit = true;
          break;
        }
      }
      expect(threwLimit, isTrue);

      // Discarded buffers trigger GC and do not hit false-positive OOM.
      js.eval('globalThis.held = [];');
      final discard = js.eval('(u) => u.length') as JsInvokable;
      addTearDown(discard.dispose);
      for (var i = 0; i < 10; i++) {
        expect(discard.invoke([chunk]), chunk.length);
      }
    });
  });

  group(
      'Phase A3: awaitPromise, JsRuntimePool, JsModuleBundle, JsIsolateRuntime',
      () {
    test(
        'awaitPromise stops pump timer and rejects promptly on dispose() and softReset()',
        () async {
      // 1. dispose() during awaitPromise
      var jobCalls1 = 0;
      final rt1 = _CountingQuickJsRuntime(() => jobCalls1++);
      final p1 = rt1.eval('new Promise(() => {})');
      final future1 = rt1.awaitPromise(p1);
      final expectation1 = expectLater(future1, throwsStateError);
      await Future<void>.delayed(const Duration(milliseconds: 12));
      rt1.dispose();
      await expectation1;
      final afterDispose = jobCalls1;
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(jobCalls1, afterDispose);

      // 2. softReset() during awaitPromise
      var jobCalls2 = 0;
      final rt2 = _CountingQuickJsRuntime(() => jobCalls2++);
      addTearDown(rt2.dispose);
      final p2 = rt2.eval('new Promise(() => {})');
      final future2 = rt2.awaitPromise(p2);
      final expectation2 = expectLater(future2, throwsStateError);
      await Future<void>.delayed(const Duration(milliseconds: 12));
      rt2.softReset();
      await expectation2;
      final afterReset = jobCalls2;
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(jobCalls2, afterReset);
    });

    test(
        'JsRuntimePool validates maxSize, discards disposed engines, and guards re-entrant dispose',
        () async {
      expect(() => JsRuntimePool(maxSize: 0), throwsRangeError);
      expect(() => JsRuntimePool(maxSize: -3), throwsRangeError);

      // Releasing an externally disposed engine in JsResetMode.none discards it.
      final pool = JsRuntimePool(
        maxSize: 1,
        config: const JsRuntimePoolConfig(
          resetMode: JsResetMode.none,
          webApis: JsWebApis.none(),
        ),
      );
      addTearDown(pool.dispose);
      final eng = await pool.acquire();
      eng.dispose();
      pool.release(eng);
      expect(pool.idleCount, 0);
      expect(pool.size, 0);
      final fresh = await pool.acquire();
      expect(fresh.eval('1 + 1'), 2);
      pool.release(fresh);

      // Re-entrant pool.dispose() inside factory during acquire() does not leak.
      late JsRuntimePool reentrantPool;
      var createdDisposed = false;
      reentrantPool = JsRuntimePool(
        maxSize: 1,
        factory: () {
          reentrantPool.dispose();
          return _SpyDisposeRuntime(() => createdDisposed = true);
        },
      );
      await expectLater(reentrantPool.acquire(), throwsStateError);
      expect(createdDisposed, isTrue);
    });

    test(
        'JsModuleBundle rejects trailing garbage, missing entry, and avoids duplicate entry registration',
        () {
      final bundle = JsModuleBundle.compileSources(
        entry: 'main.js',
        sources: {
          'main.js': "import { x } from './dep.js'; globalThis.v = x;",
          'dep.js': 'export const x = 42;',
        },
      );

      // modules map is unmodifiable.
      expect(() => bundle.modules['hack.js'] = Uint8List(0),
          throwsUnsupportedError);

      // Trailing garbage rejected.
      final raw = bundle.toBytes();
      final withGarbage = Uint8List(raw.length + 4)
        ..setRange(0, raw.length, raw);
      expect(
          () => JsModuleBundle.fromBytes(withGarbage), throwsFormatException);

      // Missing entry in serialized blob rejected.
      final bad = JsModuleBundle(
        entry: 'missing.js',
        modules: {'dep.js': bundle.modules['dep.js']!},
      );
      expect(
        () => JsModuleBundle.fromBytes(bad.toBytes()),
        throwsFormatException,
      );

      // bundle.eval() registers ONLY non-entry dependencies (1 call, not 2).
      final spy = _ModuleRecordingRuntime();
      addTearDown(spy.dispose);
      bundle.eval(spy);
      expect(spy.registeredBytecodeCount, 1);
      expect(spy.evalBytecodeCount, 1);
    });

    test(
        'JsIsolateRuntime executionBudget inside setTimeout wakes awaiting Promise promptly',
        () async {
      final iso = JsIsolateRuntime(
        executionBudget: const Duration(milliseconds: 60),
        webApis: const JsWebApis.standard(),
      );
      addTearDown(iso.dispose);

      final sw = Stopwatch()..start();
      Object? err;
      try {
        await iso.eval('''
          new Promise((resolve) => {
            setTimeout(() => {
              while (true) {}
              resolve('never');
            }, 10);
          })
        ''').timeout(const Duration(seconds: 3));
      } catch (e) {
        err = e;
      }
      expect(err, isA<JsError>());
      expect(
        (err as JsError).interruptReason,
        JsInterruptReason.executionBudget,
      );
      expect(sw.elapsedMilliseconds, lessThan(2000));
    });

    test(
        'JsIsolateRuntime concurrent close() + terminate() completes cleanly without rethrowing',
        () async {
      final iso = JsIsolateRuntime();
      final never = Completer<int>();
      iso.setHostFunctions({'hang': () => never.future});
      final evalFuture = iso.eval('(async () => await hang())()');
      final evalExpect = expectLater(evalFuture, throwsA(isA<JsError>()));
      await Future<void>.delayed(const Duration(milliseconds: 25));

      final closeFuture = iso.close();
      final termFuture =
          iso.terminate(grace: const Duration(milliseconds: 300));
      await Future.wait([closeFuture, termFuture]).timeout(
        const Duration(seconds: 3),
      );
      await evalExpect;
    });

    test(
        'JsIsolateRuntime duplicate JS function refs [f, f], deep structures, Error stack, and closed invoke',
        () async {
      final iso = JsIsolateRuntime(
        hostFunctions: {
          'throwError': () => throw StateError('host state boom'),
          'echoDeep': (dynamic v) => v,
        },
      );

      // 1. Duplicate JS function refs [f, f]: disposing first leaves second callable.
      final pair = await iso.eval('const f = (x) => x + 1; [f, f]') as List;
      final f1 = pair[0] as JsInvokable;
      final f2 = pair[1] as JsInvokable;
      expect(await f1.invoke([10]), 11);
      f1.dispose();
      expect(await f2.invoke([41]), 42);
      f2.dispose();

      // 2. Host Dart Error preserves stack trace across isolate boundary.
      final errInfo = await iso.eval('''
        (async () => {
          try {
            await throwError();
            return null;
          } catch (e) {
            return { msg: e.message, stack: e.stack };
          }
        })()
      ''') as Map;
      expect(errInfo['msg'], contains('host state boom'));
      expect((errInfo['stack'] as String).isNotEmpty, isTrue);

      // 3. Deeply nested structure (300 levels + JsError leaf) does not stack-overflow.
      dynamic deep = JsError('leaf');
      for (var i = 0; i < 300; i++) {
        deep = [deep];
      }
      final echoed =
          await iso.eval('(async () => await echoDeep({ ok: true }))()');
      expect(echoed, {'ok': true});
      final passDeep = await iso.eval('(x) => Array.isArray(x)') as JsInvokable;
      expect(await passDeep.invoke([deep]), isTrue);

      // 4. Invoking a returned JS function after close() fails cleanly instead of hanging.
      await iso.close();
      await expectLater(
        (passDeep.invoke([1]) as Future).timeout(const Duration(seconds: 2)),
        throwsA(isA<JsError>()),
      );
      await iso.dispose();
    });

    test(
        'JsIsolateRuntime worker init failure reports real error and cleans up',
        () async {
      final iso = JsIsolateRuntime(
        memoryLimit: 1024, // impossibly tight: QuickJS init fails inside worker
        webApis: const JsWebApis.standard(),
      );
      addTearDown(iso.dispose);

      Object? err;
      try {
        await iso.eval('1 + 1').timeout(const Duration(seconds: 3));
      } catch (e) {
        err = e;
      }
      expect(err, isA<JsError>());
      expect((err as JsError).code, isNot(JsErrorCode.isolateExited));
      // close() after init error must succeed cleanly.
      await iso.close();
    });
  });

  group(
      'Phase B2/B3/B4: T1-T7, S3-2, channels, JsLogger hardening & isolate log bridge',
      () {
    test(
        'T1 & T2: Symbol/null decode cleanly and _DartFunction._passThis matches exact outer thisVal only',
        () {
      final js = QuickJsRuntime(webApis: const JsWebApis.none());
      addTearDown(js.dispose);

      // T1: Symbol, null, undefined decode cleanly without triggering assert.
      expect(js.eval('Symbol("tok")'), isNull);
      expect(js.eval('null'), isNull);
      expect(js.eval('undefined'), isNull);

      // T2: Exact outer `thisVal` named param matching.
      final setter = js.eval('(k, v) => { globalThis[k] = v; }') as JsInvokable;
      addTearDown(setter.dispose);

      setter.invoke([
        'withThisVal',
        (int a, {dynamic thisVal}) => '$a:${(thisVal as Map)['tag']}',
      ]);
      // Must NOT false-match `thisValue`!
      setter.invoke([
        'withThisValue',
        (int a, {dynamic thisValue}) => 'v:$a:${thisValue ?? "none"}',
      ]);
      // Must NOT false-match a nested callback parameter mentioning `thisVal`!
      setter.invoke([
        'withNestedCb',
        (int a, {void Function({dynamic thisVal})? cb}) =>
            'cb:$a:${cb == null}',
      ]);

      expect(js.eval('withThisVal.call({ tag: "ok" }, 7)'), '7:ok');
      expect(js.eval('withThisValue.call({ tag: "x" }, 7)'), 'v:7:none');
      expect(js.eval('withNestedCb.call({ tag: "x" }, 7)'), 'cb:7:true');
    });

    test(
        'T3: >63-bit Dart BigInt uses captured intrinsic even if globalThis.BigInt is tampered or deleted',
        () {
      final js = QuickJsRuntime(webApis: const JsWebApis.none());
      addTearDown(js.dispose);

      final huge = BigInt.parse('1234567890123456789012345678901234567890');
      final negHuge = -huge;

      // Tamper with globalThis.BigInt before returning/passing >63-bit BigInt.
      js.eval('globalThis.BigInt = () => "hacked";');
      js.onMessage('getHuge', (_) => huge);
      js.onMessage('getNegHuge', (_) => negHuge);

      expect(js.eval('typeof sendMessage("getHuge", null)'), 'bigint');
      expect(
        js.eval('sendMessage("getHuge", null).toString()'),
        huge.toString(),
      );
      expect(
        js.eval('sendMessage("getNegHuge", null).toString()'),
        negHuge.toString(),
      );

      // Also works after delete globalThis.BigInt.
      js.eval('delete globalThis.BigInt;');
      expect(
        js.eval('sendMessage("getHuge", null) === ${huge.toString()}n'),
        isTrue,
      );

      // Works cleanly after softReset() and hardReset() as well.
      js.softReset();
      js.eval('globalThis.BigInt = () => { throw new Error("tampered"); };');
      js.onMessage('getHuge', (_) => huge);
      expect(
        js.eval('sendMessage("getHuge", null).toString()'),
        huge.toString(),
      );

      js.hardReset();
      js.eval('globalThis.BigInt = null;');
      js.onMessage('getHuge', (_) => huge);
      expect(
        js.eval('sendMessage("getHuge", null).toString()'),
        huge.toString(),
      );
    });

    test(
        'T5 & T7 & S3-2: deep _dartToJs depth limit, iterative JsRef.freeRecursive, and clean dispose',
        () {
      final js = QuickJsRuntime(webApis: const JsWebApis.none());
      addTearDown(js.dispose);

      // S3-2 (1): Deeply nested Dart graph (> 512 levels) through _dartToJs
      // fails cleanly with JsError instead of StackOverflowError.
      dynamic deepThis = 'leaf';
      for (var i = 0; i < 600; i++) {
        deepThis = [deepThis];
      }
      final fn = js.eval('(function() { return typeof this; })') as JsInvokable;
      addTearDown(fn.dispose);
      expect(
        () => fn.invoke(const [], deepThis),
        throwsA(
          isA<JsError>().having(
            (e) => e.message,
            'message',
            contains('Maximum object conversion depth exceeded'),
          ),
        ),
      );

      // S3-2 (2): JsRef.dupRecursive / freeRecursive on a 3000-deep nested
      // List/Map does not stack-overflow Dart and properly manages ref counts.
      final beforeRefs = js.debugReferenceCount;
      final leafFn = js.eval('() => 99') as JsInvokable;
      expect(js.debugReferenceCount, beforeRefs + 1);
      dynamic veryDeep = {'fn': leafFn};
      for (var i = 0; i < 3000; i++) {
        veryDeep = [veryDeep];
      }
      JsRef.dupRecursive(veryDeep);
      JsRef.freeRecursive(veryDeep);
      // After dup+free, leafFn is still alive (1 ref remaining).
      expect(leafFn.invoke(const []), 99);
      JsRef.freeRecursive(veryDeep);
      // Second freeRecursive releases leafFn cleanly.
      expect(js.debugReferenceCount, beforeRefs);

      // T5: Disposing a runtime with un-freed JS function refs cleans up without
      // throwing a bare String.
      final disposable = QuickJsRuntime(webApis: const JsWebApis.none());
      final unfreed = disposable.eval('() => 1') as JsInvokable;
      expect(unfreed, isA<JsInvokable>());
      expect(disposable.dispose, returnsNormally);
    });

    test(
        'B4: per-instance channels are isolated and throwing JsLogger.handler never breaks runtime',
        () {
      final a = QuickJsRuntime(webApis: const JsWebApis.standard());
      final b = QuickJsRuntime(webApis: const JsWebApis.standard());
      addTearDown(a.dispose);
      addTearDown(b.dispose);

      // Per-instance channel isolation.
      expect(a.onMessage('shared', (_) => 'fromA'), isTrue);
      expect(b.onMessage('shared', (_) => 'fromB'), isTrue);
      expect(a.eval('sendMessage("shared", null)'), 'fromA');
      expect(b.eval('sendMessage("shared", null)'), 'fromB');
      a.softReset();
      expect(a.hasChannel('shared'), isFalse);
      expect(b.hasChannel('shared'), isTrue);
      expect(b.eval('sendMessage("shared", null)'), 'fromB');

      // Throwing JsLogger.handler is isolated during console.log and dispose().
      final prevEnabled = JsLogger.enabled;
      final prevLevel = JsLogger.level;
      final prevHandler = JsLogger.handler;
      JsLogger.enabled = true;
      JsLogger.level = JsLogLevel.debug;
      JsLogger.handler = (_, __, ___) => throw StateError('log sink exploded');
      try {
        expect(a.eval('console.log("hello"); console.error("oops"); 42'), 42);
        final temp = QuickJsRuntime(webApis: const JsWebApis.standard());
        temp.eval('console.warn("before dispose");');
        expect(temp.dispose, returnsNormally);
      } finally {
        JsLogger.enabled = prevEnabled;
        JsLogger.level = prevLevel;
        JsLogger.handler = prevHandler;
      }
    });

    test(
        'B4: JsIsolateRuntime bridges worker console/JsLogger to host and enforces state transitions',
        () async {
      final captured = <(JsLogLevel, String)>[];
      final prevEnabled = JsLogger.enabled;
      final prevLevel = JsLogger.level;
      final prevHandler = JsLogger.handler;
      JsLogger.enabled = true;
      JsLogger.level = JsLogLevel.debug;
      JsLogger.handler = (lvl, msg, _) => captured.add((lvl, msg));

      final iso = JsIsolateRuntime(webApis: const JsWebApis.standard());
      try {
        // 1. console.* in worker arrives on host JsLogger.handler.
        await iso.eval('''
          console.debug('dbg-msg');
          console.log('info-msg');
          console.warn('warn-msg');
          console.error('err-msg');
          1
        ''');
        // Yield briefly for async #log messages on host ReceivePort.
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(
          captured,
          containsAllInOrder([
            (JsLogLevel.debug, 'dbg-msg'),
            (JsLogLevel.info, 'info-msg'),
            (JsLogLevel.warning, 'warn-msg'),
            (JsLogLevel.error, 'err-msg'),
          ]),
        );

        // 2. Disabling JsLogger dynamically suppresses worker forwarding.
        captured.clear();
        JsLogger.enabled = false;
        await iso.eval('console.error("silenced"); 2');
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(captured, isEmpty);

        // 3. Re-enabling at warning level forwards warning/error but skips info.
        JsLogger.enabled = true;
        JsLogger.level = JsLogLevel.warning;
        await iso
            .eval('console.log("skip-info"); console.warn("keep-warn"); 3');
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(captured.where((e) => e.$2 == 'skip-info'), isEmpty);
        expect(captured, contains((JsLogLevel.warning, 'keep-warn')));

        // 4. Explicit state machine transitions: running -> closing -> idle -> running -> terminated.
        await iso.close();
        await iso.close(); // idempotent in idle
        expect(await iso.eval('21 * 2'), 42); // reopened cleanly
        await iso.terminate();
        await iso.terminate(); // idempotent in terminated
        await iso.close(); // no-op in terminated
        expect(await iso.getMemoryUsage(), isNull);
        await iso.runGC(); // no-op in terminated
        expect(() => iso.setHostFunctions({'x': () => 1}), throwsStateError);
        await expectLater(iso.eval('1'), throwsStateError);
        await expectLater(iso.evalJson('1'), throwsStateError);
      } finally {
        JsLogger.enabled = prevEnabled;
        JsLogger.level = prevLevel;
        JsLogger.handler = prevHandler;
        await iso.dispose();
      }
    });

    test(
      'fast-call invoke unpacks returned non-TypedArray Dart objects before draining freed temps without leaking refs',
      () {
        final js = QuickJsRuntime(webApis: const JsWebApis.none());
        addTearDown(js.dispose);

        final identity = js.eval('(x) => x') as JsInvokable;
        final wrapInGraph = js.eval('(x) => ({ nested: [x] })') as JsInvokable;
        final returnThis =
            js.eval('(function() { return this; })') as JsInvokable;
        final throwAfterArg =
            js.eval('(x) => { throw new Error("boom"); }') as JsInvokable;
        addTearDown(() {
          identity.dispose();
          wrapInGraph.dispose();
          returnThis.dispose();
          throwAfterArg.dispose();
        });

        final baselineRefs = js.debugReferenceCount;

        for (var i = 0; i < 200; i++) {
          final box = _SampleOpaqueBox('item-$i');
          final bd = ByteData(16)..setInt64(0, 0x123456789abcdef + i);

          final directBox = identity.invoke([box]);
          expect(identical(directBox, box), isTrue);

          final directBd = identity.invoke([bd]);
          expect(identical(directBd, bd), isTrue);

          final nested = wrapInGraph.invoke([box]) as Map;
          expect(identical((nested['nested'] as List)[0], box), isTrue);

          final fromThis = returnThis.invoke(const [], box);
          expect(identical(fromThis, box), isTrue);

          expect(
            () => throwAfterArg.invoke([box], bd),
            throwsA(
              isA<JsError>()
                  .having((e) => e.message, 'message', contains('boom')),
            ),
          );
        }

        // Every temporary _DartObject wrapper must have been drained after unpacking.
        expect(js.debugReferenceCount, baselineRefs);
      },
    );

    test(
      'C4: host callback throwing unconvertible error does not abort Dart VM',
      () {
        final rt1 = QuickJsRuntime(
          memoryLimit: 1024 * 1024,
          webApis: const JsWebApis.none(),
        );
        final rt2 = QuickJsRuntime(webApis: const JsWebApis.none());
        addTearDown(rt1.dispose);
        addTearDown(rt2.dispose);

        final disposedFn = rt1.eval('() => 1') as JsInvokable;
        disposedFn.dispose();
        final foreignFn = rt2.eval('() => 2') as JsInvokable;
        addTearDown(foreignFn.dispose);

        rt1.onMessage('throwDisposed', (_) => throw disposedFn);
        rt1.onMessage('throwForeign', (_) => throw foreignFn);
        rt1.onMessage('throwHuge', (_) => throw Uint8List(2 * 1024 * 1024));
        rt1.onMessage('throwBadToString', (_) => throw _ThrowingError());

        for (final name in [
          'throwDisposed',
          'throwForeign',
          'throwHuge',
          'throwBadToString',
        ]) {
          final caught = rt1.eval('''
            (() => {
              try {
                sendMessage("$name", null);
                return "no-throw";
              } catch (e) {
                return "caught:" + (typeof e === "string" ? e : String(e.message || e));
              }
            })()
          ''');
          expect(caught, startsWith('caught:'), reason: 'case $name');
        }
        expect(rt1.eval('1 + 2'), 3);
      },
    );

    test(
      'C5: jsCallFast pins _JSObject args and detects mid-encode handle disposal',
      () {
        final rt = QuickJsRuntime(webApis: const JsWebApis.none());
        addTearDown(rt.dispose);

        late JsInvokable argFn;
        late JsInvokable targetFn;
        rt.onMessage('killArg', (_) {
          argFn.dispose();
          return null;
        });
        rt.onMessage('killTarget', (_) {
          targetFn.dispose();
          return null;
        });

        argFn = rt.eval('() => 99') as JsInvokable;
        targetFn = rt.eval('(m, cb) => m.k + ":" + cb()') as JsInvokable;
        final evilKey = rt.eval(
          '(() => { const f = () => 1; f.toString = () => { sendMessage("killArg", null); return "k"; }; return f; })()',
        ) as JsInvokable;
        addTearDown(evilKey.dispose);

        // Arg 0's Map key toString() disposes `argFn` before arg 1 is decoded.
        // Because _encodeFastArg duped argFn into tempHandles, jsCallFast stays safe.
        expect(
            targetFn.invoke([
              {evilKey: 7},
              argFn
            ]),
            '7:99');
        targetFn.dispose();

        // Also verify `thisVal` conversion disposing `targetFn` before jsCallFast.
        targetFn = rt.eval('(function() { return this.k; })') as JsInvokable;
        final evilThisKey = rt.eval(
          '(() => { const f = () => 1; f.toString = () => { sendMessage("killTarget", null); return "k"; }; return f; })()',
        ) as JsInvokable;
        addTearDown(evilThisKey.dispose);

        expect(
          () => targetFn.invoke(const [], {evilThisKey: 123}),
          throwsA(isA<JsError>()),
        );
      },
    );

    test(
      'C6: _JSObject.toString() enforces activeCallDepth against reentrant dispose',
      () {
        final rt = QuickJsRuntime(webApis: const JsWebApis.none());
        addTearDown(rt.dispose);

        Object? disposeErr;
        rt.onMessage('tryDispose', (_) {
          try {
            rt.dispose();
          } catch (e) {
            disposeErr = e;
          }
          return null;
        });

        final fn = rt.eval(
          '(() => { const f = () => 1; f.toString = () => { sendMessage("tryDispose", null); return "safe"; }; return f; })()',
        ) as JsInvokable;
        addTearDown(fn.dispose);

        expect(fn.toString(), 'safe');
        expect(disposeErr, isA<StateError>());
        expect(rt.isDisposed, isFalse);
        expect(rt.eval('40 + 2'), 42);
      },
    );

    test(
      'H6: _DartObject-wrapped JsRef is not destroyed by repeated host callbacks',
      () {
        final rt = QuickJsRuntime(webApis: const JsWebApis.none());
        addTearDown(rt.dispose);

        final customRef = _CountingJsRef();
        final setter =
            rt.eval('(v) => { globalThis._ref = v; }') as JsInvokable;
        setter.invoke([customRef]);
        setter.dispose();

        // JS now owns 1 ref via _DartObject; passing it repeatedly to a Dart
        // host callback (which calls JsRef.freeRecursive(pargs)) must NOT destroy it.
        var observedCalls = 0;
        rt.onMessage('inspectRef', (arg) {
          expect(identical(arg, customRef), isTrue);
          observedCalls++;
          return observedCalls;
        });
        for (var i = 0; i < 5; i++) {
          expect(rt.eval('sendMessage("inspectRef", globalThis._ref)'), i + 1);
          expect(customRef.destroyed, isFalse);
        }

        // Also test via wire object graph and FastResKind.dartObject return.
        final ret1 = rt.eval('globalThis._ref') as _CountingJsRef;
        expect(identical(ret1, customRef), isTrue);
        ret1.free();
        expect(customRef.destroyed, isFalse);

        final ret2 =
            (rt.eval('({ r: globalThis._ref })') as Map)['r'] as _CountingJsRef;
        expect(identical(ret2, customRef), isTrue);
        ret2.free();
        expect(customRef.destroyed, isFalse);

        // Once JS drops the global and runs GC, only the Dart caller's original ref remains.
        rt.eval('delete globalThis._ref; undefined');
        rt.runGC();
        expect(customRef.destroyed, isFalse);
        customRef.free();
        expect(customRef.destroyed, isTrue);
      },
    );

    test(
      'H7: _jsToDart and _resolveDeferredWireHandles free partial JsRefs and prevent cross-slot ABA',
      () {
        final rt = QuickJsRuntime(webApis: const JsWebApis.none());
        addTearDown(rt.dispose);

        final baseline = rt.debugReferenceCount;

        // 1. _jsToDart mid-walk exception must not leak earlier _JSFunction refs.
        expect(
          () => rt.eval('''
            ({
              fn1: () => 1,
              nested: [() => 2, { fn3: () => 3 }],
              get boom() { throw new Error('mid-walk'); }
            })
          '''),
          throwsA(isA<JsError>()),
        );
        rt.runGC();
        expect(rt.debugReferenceCount, baseline);

        // 2. _resolveDeferredWireHandles: slot 0 succeeds with shared container
        // holding a _JSFunction, slot 1 throws -> no double-free, no leak.
        expect(
          () => rt.eval('''
            (() => {
              const shared = { f: () => 10 };
              const holder = new Error('e');
              return {
                slot0: (() => {
                  const p = new Proxy({ s: shared }, {});
                  return p;
                })(),
                slot1: new Proxy({ a: 1 }, {
                  get() { throw new Error('slot1 boom'); }
                }),
                h: holder,
              };
            })()
          '''),
          throwsA(isA<JsError>()),
        );
        rt.runGC();
        expect(rt.debugReferenceCount, baseline);

        // 3. Cross-slot ABA: slot 0 creates a fresh object via Proxy/getter,
        // slot 1 triggers GC & returns another fresh object -> must remain distinct!
        rt.onMessage('gc', (_) {
          rt.runGC();
          return null;
        });
        final res = rt.eval('''
          (() => {
            const p0 = new Proxy({ a: 1 }, {
              get(t, k) {
                if (k === 'a') return { tag: 'first' };
                return t[k];
              }
            });
            const p1 = new Proxy({ b: 1 }, {
              get(t, k) {
                if (k === 'b') {
                  sendMessage('gc', null);
                  return { tag: 'second' };
                }
                return t[k];
              }
            });
            return { s0: p0, s1: p1 };
          })()
        ''') as Map;
        expect((res['s0'] as Map)['a'], {'tag': 'first'});
        expect((res['s1'] as Map)['b'], {'tag': 'second'});
        expect(identical((res['s0'] as Map)['a'], (res['s1'] as Map)['b']),
            isFalse);
      },
    );

    test(
      'jsCallFast accumulates binary bytes across multiple/nested TypedData args for memoryLimit',
      () {
        final js = QuickJsRuntime(
          memoryLimit: 1024 * 1024, // 1 MiB
          webApis: const JsWebApis.none(),
        );
        addTearDown(js.dispose);

        final fn = js.eval('(a, b) => a.length + b.length') as JsInvokable;
        addTearDown(fn.dispose);

        final chunkA = Uint8List(600 * 1024);
        final chunkB = Uint8List(600 * 1024);
        // Each chunk alone is < 1 MiB, but together 1.2 MiB > 1 MiB limit.
        expect(
          () => fn.invoke([chunkA, chunkB]),
          throwsA(
            isA<JsError>().having(
              (e) => e.interruptReason,
              'interruptReason',
              JsInterruptReason.memoryLimit,
            ),
          ),
        );
        // Nested inside a List must also accumulate and fail cleanly.
        expect(
          () => fn.invoke([
            [chunkA, chunkB],
            Uint8List(0),
          ]),
          throwsA(
            isA<JsError>().having(
              (e) => e.interruptReason,
              'interruptReason',
              JsInterruptReason.memoryLimit,
            ),
          ),
        );
        // After failure, encodedBinaryBytes is reset so a small call succeeds.
        expect(fn.invoke([Uint8List(16), Uint8List(32)]), 48);
      },
    );

    test(
      'Error with throwing stack/property getters leaves no stale pending exception',
      () {
        final js = QuickJsRuntime(webApis: const JsWebApis.none());
        addTearDown(js.dispose);

        expect(
          () => js.eval('''
            const e = new Error('outer boom');
            Object.defineProperty(e, 'stack', { get() { throw new Error('stack exploded'); } });
            Object.defineProperty(e, 'code', { get() { throw new Error('code exploded'); } });
            Object.defineProperty(e, 'category', { get() { throw new Error('cat exploded'); } });
            throw e;
          '''),
          throwsA(
            isA<JsError>()
                .having((e) => e.message, 'message', contains('outer boom'))
                .having(
                    (e) => e.stack, 'stack', isNot(contains('stack exploded')))
                .having((e) => e.code, 'code', isNull),
          ),
        );
        // Context must remain clean with no stale exception pending.
        expect(js.eval('1 + 2'), 3);
      },
    );

    test(
      'Proxy array with non-numeric/throwing length fails cleanly without stale exception',
      () {
        final js = QuickJsRuntime(webApis: const JsWebApis.none());
        addTearDown(js.dispose);

        for (final expr in <String>[
          'new Proxy([], { get(t, k) { return k === "length" ? Symbol("x") : t[k]; } })',
          'new Proxy([], { get(t, k) { return k === "length" ? 10n : t[k]; } })',
          'new Proxy([], { get(t, k) { return k === "length" ? -3 : t[k]; } })',
          'new Proxy([], { get(t, k) { return k === "length" ? { valueOf() { throw new Error("len boom"); } } : t[k]; } })',
        ]) {
          expect(() => js.eval(expr), throwsA(isA<JsError>()));
          expect(js.eval('40 + 2'), 42);
        }
      },
    );

    test(
      'evalBytecode wakes active dispatch() event loop when autoExecutePendingJobs is false',
      () async {
        final js = QuickJsRuntime(
          autoExecutePendingJobs: false,
          webApis: const JsWebApis.none(),
        );
        addTearDown(js.dispose);

        final done = Completer<int>();
        js.onMessage('bcDone', (arg) {
          if (!done.isCompleted) done.complete(arg as int);
          return null;
        });

        final bytecode = js.compile(
          'Promise.resolve(99).then((v) => sendMessage("bcDone", v));',
          'wake.js',
        );
        final dispatchFuture = js.dispatch();
        await Future<void>.delayed(const Duration(milliseconds: 5));

        js.evalBytecode(bytecode);
        expect(await done.future.timeout(const Duration(seconds: 2)), 99);

        js.close();
        await dispatchFuture.timeout(const Duration(seconds: 2));
      },
    );
  });
}

class _ThrowingError extends Error {
  @override
  String toString() => throw StateError('toString exploded');
}

class _CountingJsRef extends JsRef {
  bool destroyed = false;

  @override
  void destroy() {
    destroyed = true;
  }
}

class _SampleOpaqueBox {
  final String label;
  const _SampleOpaqueBox(this.label);
}

class _CountingQuickJsRuntime extends QuickJsRuntime {
  final void Function() _onJobs;
  _CountingQuickJsRuntime(this._onJobs)
      : super(webApis: const JsWebApis.none());

  @override
  int executePendingJobs({int maxJobs = 10000}) {
    _onJobs();
    return super.executePendingJobs(maxJobs: maxJobs);
  }
}

class _SpyDisposeRuntime extends QuickJsRuntime {
  final void Function() _onDispose;
  _SpyDisposeRuntime(this._onDispose) : super(webApis: const JsWebApis.none());

  @override
  void dispose() {
    _onDispose();
    super.dispose();
  }
}

class _ModuleRecordingRuntime extends QuickJsRuntime {
  int registeredBytecodeCount = 0;
  int evalBytecodeCount = 0;

  _ModuleRecordingRuntime() : super(webApis: const JsWebApis.none());

  @override
  void registerModuleBytecode(Uint8List bytecode, {bool resolve = false}) {
    registeredBytecodeCount++;
    super.registerModuleBytecode(bytecode, resolve: resolve);
  }

  @override
  dynamic evalBytecode(Uint8List bytecode) {
    evalBytecodeCount++;
    return super.evalBytecode(bytecode);
  }
}
