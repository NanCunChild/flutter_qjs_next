// Web APIs L1 (doc/design/2026-09-13-web-apis.md).
// Expected values were cross-checked against Node.js 24.
import 'package:flutter_qjs_next/flutter_qjs_next.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late QuickJsRuntime js;
  final logs = <(JsLogLevel, String)>[];

  setUp(() {
    logs.clear();
    JsLogger.level = JsLogLevel.debug;
    JsLogger.handler = (level, message, error) {
      logs.add((level, message));
    };
    js = QuickJsRuntime(
      callTimeout: const Duration(seconds: 5),
      webApis: const JsWebApis.standard(),
    );
  });

  tearDown(() {
    js.dispose();
    JsLogger.handler = null;
    JsLogger.level = JsLogLevel.info;
  });

  dynamic eval(String code) => js.eval(code);

  Future<void> wait(int ms) => Future.delayed(Duration(milliseconds: ms));

  group('events', () {
    test('Event fields and propagation flags', () {
      expect(
        eval(r'''
          const plain = new Event('x');
          const full = new Event('y', { bubbles: true, cancelable: true, composed: true });
          full.preventDefault();
          plain.preventDefault();
          const custom = new CustomEvent('c', { detail: { a: 1 } });
          [plain.type, plain.bubbles, plain.cancelable, plain.defaultPrevented, plain.isTrusted,
           plain.eventPhase, plain.target, typeof plain.timeStamp,
           full.defaultPrevented, full.composed, custom.detail.a, custom instanceof Event,
           Object.prototype.toString.call(plain)]
        '''),
        [
          'x',
          false,
          false,
          false,
          false,
          0,
          null,
          'number',
          true,
          true,
          1,
          true,
          '[object Event]'
        ],
      );
    });

    test('dispatch order, once, capture and removal', () {
      expect(
        eval(r'''
          const target = new EventTarget();
          const seen = [];
          const a = (e) => seen.push('a:' + e.type + ':' + (e.target === target) + ':' + e.eventPhase);
          target.addEventListener('t', a);
          target.addEventListener('t', a); // duplicate ignored
          target.addEventListener('t', { handleEvent: () => seen.push('obj') });
          target.addEventListener('t', () => seen.push('once'), { once: true });
          target.dispatchEvent(new Event('t'));
          target.dispatchEvent(new Event('t'));
          target.removeEventListener('t', a);
          target.dispatchEvent(new Event('t'));
          seen
        '''),
        [
          'a:t:true:2',
          'obj',
          'once',
          'a:t:true:2',
          'obj',
          'obj',
        ],
      );
    });

    test('stopImmediatePropagation, preventDefault result and listener errors',
        () {
      expect(
        eval(r'''
          const target = new EventTarget();
          const seen = [];
          target.addEventListener('a', (e) => { seen.push(1); e.stopImmediatePropagation(); });
          target.addEventListener('a', () => seen.push(2));
          target.dispatchEvent(new Event('a'));
          target.addEventListener('b', (e) => e.preventDefault());
          const notCancelable = target.dispatchEvent(new Event('b'));
          const cancelable = target.dispatchEvent(new Event('b', { cancelable: true }));
          target.addEventListener('c', () => { throw new Error('listener boom'); });
          target.addEventListener('c', () => seen.push(3));
          target.dispatchEvent(new Event('c'));
          [seen, notCancelable, cancelable]
        '''),
        [
          [1, 3],
          true,
          false,
        ],
      );
      expect(
        logs.map((l) => l.$2),
        contains(startsWith('Uncaught Error: listener boom')),
      );
    });

    test('AbortController and AbortSignal', () async {
      expect(
        eval(r'''
          const controller = new AbortController();
          const seen = [];
          controller.signal.addEventListener('abort', (e) => seen.push('listener:' + e.isTrusted));
          controller.signal.onabort = () => seen.push('onabort');
          controller.abort();
          controller.abort('ignored');
          const reason = controller.signal.reason;
          let thrown;
          try { controller.signal.throwIfAborted(); } catch (e) { thrown = e === reason; }
          const custom = new AbortController();
          custom.abort('why');
          const already = AbortSignal.abort();
          const target = new EventTarget();
          const removal = new AbortController();
          target.addEventListener('t', () => seen.push('should not fire'), { signal: removal.signal });
          removal.abort();
          target.dispatchEvent(new Event('t'));
          [seen, reason.name, reason instanceof DOMException, thrown, custom.signal.reason,
           already.aborted, controller.signal.aborted]
        '''),
        [
          ['listener:true', 'onabort'],
          'AbortError',
          true,
          true,
          'why',
          true,
          true,
        ],
      );
    });

    test('AbortSignal.timeout and AbortSignal.any', () async {
      eval(r'''
        globalThis.out = [];
        const timeout = AbortSignal.timeout(20);
        timeout.addEventListener('abort', () => out.push('timeout:' + timeout.reason.name));
        const controller = new AbortController();
        const any = AbortSignal.any([controller.signal, timeout]);
        any.addEventListener('abort', () => out.push('any:' + any.reason.name));
      ''');
      await wait(80);
      expect(eval('out'), ['timeout:TimeoutError', 'any:TimeoutError']);
    });

    test(
        'AbortSignal.timeout validates delay and captures intrinsic setTimeout',
        () async {
      expect(
        eval(r'''
          const invalid = [
            () => AbortSignal.timeout(),
            () => AbortSignal.timeout(-1),
            () => AbortSignal.timeout(NaN),
            () => AbortSignal.timeout(Infinity),
          ].map((fn) => {
            try { fn(); return 'ok'; } catch (e) { return e.constructor.name; }
          });
          const saved = globalThis.setTimeout;
          globalThis.setTimeout = () => { throw new Error('hijacked'); };
          let sig;
          try {
            sig = AbortSignal.timeout(10);
          } finally {
            globalThis.setTimeout = saved;
          }
          globalThis.timeoutSig = sig;
          invalid
        '''),
        List.filled(4, 'TypeError'),
      );
      await wait(40);
      expect(
          eval('timeoutSig.aborted && timeoutSig.reason.name'), 'TimeoutError');
    });

    test(
        'AbortSignal.any unsubscribes remaining signals and EventTarget cleans signal listeners',
        () {
      expect(
        eval(r'''
          let abortDispatches = 0;
          const longLived = new AbortController();
          for (let i = 0; i < 20; i++) {
            const short = new AbortController();
            const combined = AbortSignal.any([longLived.signal, short.signal]);
            combined.addEventListener('abort', () => { abortDispatches++; });
            short.abort('short');
          }
          longLived.abort('long');

          // Removing or once-firing a { signal } listener detaches its abort cleanup.
          const target = new EventTarget();
          const sigCtrl = new AbortController();
          let count = 0;
          const fn = () => { count++; };
          target.addEventListener('ping', fn, { signal: sigCtrl.signal });
          target.removeEventListener('ping', fn);
          target.addEventListener('ping', fn);
          sigCtrl.abort();
          target.dispatchEvent(new Event('ping'));
          [abortDispatches, count]
        '''),
        [20, 1],
      );
    });

    test('events are not structured-cloneable', () {
      expect(
        eval(r'''
          [new Event('x'), new EventTarget(), new AbortController().signal].map((v) => {
            try { structuredClone(v); return 'cloned'; } catch (e) { return e.name; }
          })
        '''),
        List.filled(3, 'DataCloneError'),
      );
    });
  });

  group('encoding', () {
    test('TextEncoder encode and encodeInto', () {
      expect(
        eval(r'''
          const te = new TextEncoder();
          const exact = new Uint8Array(4);
          const exactResult = te.encodeInto('a€', exact);
          const partial = new Uint8Array(2);
          const partialResult = te.encodeInto('€x', partial);
          const pair = new Uint8Array(4);
          const pairResult = te.encodeInto('𝄞', pair);
          [te.encoding, [...te.encode('abc')], [...te.encode('a€𝄞')],
           [...te.encode('a\ud800b')], [...te.encode()],
           [exactResult.read, exactResult.written, [...exact]],
           [partialResult.read, partialResult.written, [...partial]],
           [pairResult.read, pairResult.written]]
        '''),
        [
          'utf-8',
          [97, 98, 99],
          [97, 226, 130, 172, 240, 157, 132, 158],
          [97, 239, 191, 189, 98],
          <int>[],
          [
            2,
            4,
            [97, 226, 130, 172],
          ],
          [
            0,
            0,
            [0, 0],
          ],
          [2, 4],
        ],
      );
    });

    test('TextDecoder BOM, replacement and fatal mode', () {
      expect(
        eval(r'''
          const decode = (bytes, opts, decOpts) =>
            new TextDecoder('utf-8', opts).decode(new Uint8Array(bytes), decOpts);
          let fatal;
          try {
            decode([0x61, 0xff], { fatal: true });
            fatal = 'no throw';
          } catch (e) { fatal = e.constructor.name; }
          [decode([0xef, 0xbb, 0xbf, 0x61]), decode([0xef, 0xbb, 0xbf, 0x61], { ignoreBOM: true }),
           decode([0x61, 0xff, 0x62, 0xe0, 0x80, 0x63]), decode([0x61, 0xe2, 0x82]),
           decode([0xc0, 0xaf]), decode([0xed, 0xa0, 0x80]), fatal, decode([]),
           new TextDecoder().decode(), new TextDecoder('UTF8').encoding]
        '''),
        [
          'a',
          '﻿a',
          'a�b��c',
          'a�',
          '��',
          '���',
          'TypeError',
          '',
          '',
          'utf-8',
        ],
      );
    });

    test('TextDecoder streaming splits multi-byte sequences', () {
      expect(
        eval(r'''
          const decoder = new TextDecoder();
          const parts = [decoder.decode(new Uint8Array([0x61, 0xe2]), { stream: true }),
            decoder.decode(new Uint8Array([0x82, 0xac]), { stream: true }),
            decoder.decode()];
          const bomSplit = new TextDecoder();
          const bomParts = [bomSplit.decode(new Uint8Array([0xef]), { stream: true }),
            bomSplit.decode(new Uint8Array([0xbb, 0xbf, 0x7a]), { stream: true })];
          [parts, bomParts]
        '''),
        [
          ['a', '€', ''],
          ['', 'z'],
        ],
      );
    });

    test(
        'TextDecoder streaming preserves BOM across empty chunk and rejects invalid lead bytes promptly',
        () {
      expect(
        eval(r'''
          const bomDec = new TextDecoder();
          const bomAfterEmpty = [
            bomDec.decode(new Uint8Array(0), { stream: true }),
            bomDec.decode(new Uint8Array([0xef, 0xbb, 0xbf, 0x61]), { stream: true }),
            bomDec.decode(),
          ];
          const badLeads = [
            [0xc0], [0xc1], [0xf5], [0xf8], [0xff],
            [0xe0, 0x80], [0xed, 0xa0], [0xf0, 0x80], [0xf4, 0x90],
          ].map((seq) => {
            const d = new TextDecoder();
            const first = d.decode(new Uint8Array(seq), { stream: true });
            const rest = d.decode();
            let fatalErr = 'no-throw';
            try {
              new TextDecoder('utf-8', { fatal: true }).decode(new Uint8Array(seq), { stream: true });
            } catch (e) {
              fatalErr = e.constructor.name;
            }
            return [first.length > 0, rest === '', fatalErr];
          });
          [bomAfterEmpty, badLeads.every((r) => r[0] && r[1] && r[2] === 'TypeError')]
        '''),
        [
          ['', 'a', ''],
          true,
        ],
      );
    });

    test('the JS to Dart bridge keeps a leading BOM', () {
      expect(eval(r"'\ufeffabc'"), '\ufeffabc');
      expect(
          eval(
              r"new TextDecoder('utf-8', { ignoreBOM: true }).decode(new Uint8Array([0xef, 0xbb, 0xbf]))"),
          '\ufeff');
    });

    test('only UTF-8 labels are accepted', () {
      expect(
        eval(r'''
          ['utf-16le', 'latin1', 'bogus'].map((label) => {
            try { new TextDecoder(label); return 'ok'; } catch (e) { return e.constructor.name; }
          })
        '''),
        List.filled(3, 'RangeError'),
      );
    });

    test(
        'M6: Event resets propagation flags on redispatch, AbortSignal.any preserves spec order, and fatal TextDecoder resets state',
        () {
      expect(
        eval(r'''
          // 1. Event propagation flags reset after dispatchEvent completes.
          const target = new EventTarget();
          let secondListenerRuns = 0;
          target.addEventListener('ping', (e) => {
            if (e.detail === 'stop') e.stopImmediatePropagation();
          });
          target.addEventListener('ping', () => { secondListenerRuns++; });
          const ev = new CustomEvent('ping', { detail: 'stop' });
          target.dispatchEvent(ev);
          const afterFirst = [ev.cancelBubble, secondListenerRuns];
          const target2 = new EventTarget();
          let t2Calls = 0;
          target2.addEventListener('ping', () => { t2Calls++; });
          target2.addEventListener('ping', () => { t2Calls++; });
          target2.dispatchEvent(ev);

          // 2. AbortSignal.any: parent listener fires BEFORE composite listener and sees combined.aborted === true.
          const order = [];
          const parent = new AbortController();
          const combined = AbortSignal.any([parent.signal]);
          parent.signal.addEventListener('abort', () => order.push('parent:' + combined.aborted + ':' + combined.reason));
          combined.addEventListener('abort', () => order.push('combined:' + combined.reason));
          parent.abort('why');

          // 3. Fatal TextDecoder resets #bomSeen / #pending on error (both non-stream and stream).
          const dec1 = new TextDecoder('utf-8', { fatal: true });
          let threw1 = false;
          try { dec1.decode(new Uint8Array([0xff])); } catch (_) { threw1 = true; }
          const afterFatalNonStream = dec1.decode(new Uint8Array([0xef, 0xbb, 0xbf, 0x41]));

          const dec2 = new TextDecoder('utf-8', { fatal: true });
          let threw2 = false;
          try { dec2.decode(new Uint8Array([0xff, 0xc2]), { stream: true }); } catch (_) { threw2 = true; }
          const afterFatalStream = dec2.decode(new Uint8Array([0xef, 0xbb, 0xbf, 0x42]));

          [afterFirst, t2Calls, order, threw1, afterFatalNonStream, threw2, afterFatalStream]
        '''),
        [
          [false, 0],
          2,
          ['parent:true:why', 'combined:why'],
          true,
          'A',
          true,
          'B',
        ],
      );
    });

    test(
        'M6: unreferenced AbortSignal.any and AbortSignal.timeout can be GCd without leaking timers',
        () async {
      eval(r'''
        globalThis._longParent = new AbortController();
        globalThis._weakAny = (() => {
          const a = AbortSignal.any([globalThis._longParent.signal]);
          return new WeakRef(a);
        })();
        globalThis._weakTimeout = (() => {
          const t = AbortSignal.timeout(60000);
          return new WeakRef(t);
        })();
      ''');
      js.runGC();
      await wait(10);
      js.runGC();
      expect(
        eval(
            '[globalThis._weakAny.deref() === undefined, globalThis._weakTimeout.deref() === undefined]'),
        [true, true],
      );
    });
  });

  test('L1 is off unless requested', () {
    final core = QuickJsRuntime();
    addTearDown(core.dispose);
    expect(
      core.eval('[typeof Event, typeof TextEncoder, typeof structuredClone]'),
      ['undefined', 'undefined', 'function'],
    );
  });
}
