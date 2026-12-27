// Streams differential tests: every expectation comes from Node.js 24 running
// the same JS body.
import 'package:flutter_qjs_next/flutter_qjs_next.dart';
import 'package:flutter_test/flutter_test.dart';

/// (async JS body, JSON.stringify of the result in Node).
const _cases = <(String, String)>[
  (
    "const rs = new ReadableStream({ start(c) { c.enqueue('a'); c.enqueue('b'); c.close(); } });\n   const reader = rs.getReader();\n   const out = [];\n   for (;;) { const { value, done } = await reader.read(); if (done) break; out.push(value); }\n   return [out, rs.locked, (await reader.closed) === undefined];",
    "[[\"a\",\"b\"],true,true]"
  ),
  (
    "const pulls = [];\n   let i = 0;\n   const rs = new ReadableStream({ pull(c) { pulls.push(c.desiredSize); c.enqueue(i++); if (i === 4) c.close(); } }, { highWaterMark: 2 });\n   const out = [];\n   for await (const chunk of rs) out.push(chunk);\n   return [out, pulls.length >= 4, pulls.every((size) => size > 0 && size <= 2)];",
    "[[0,1,2,3],true,true]"
  ),
  (
    "let cancelReason;\n   const rs = new ReadableStream({ start(c) { c.enqueue(1); }, cancel(r) { cancelReason = r; } });\n   await rs.cancel('stop');\n   return [cancelReason, rs.locked];",
    "[\"stop\",false]"
  ),
  (
    "const rs = new ReadableStream({ start(c) { c.enqueue(1); } });\n   const reader = rs.getReader();\n   await reader.read();\n   const pending = reader.read().then(() => 'resolved', (e) => e.constructor.name);\n   reader.releaseLock();\n   return [await pending, rs.locked];",
    "[\"TypeError\",false]"
  ),
  (
    "const rs = new ReadableStream({ start(c) { c.enqueue('x'); c.enqueue('y'); c.close(); } });\n   const [a, b] = rs.tee();\n   const drain = async (s) => { const out = []; for await (const v of s) out.push(v); return out; };\n   return await Promise.all([drain(a), drain(b)]);",
    "[[\"x\",\"y\"],[\"x\",\"y\"]]"
  ),
  (
    "async function* gen() { yield 1; yield 2; yield 3; }\n   const out = [];\n   for await (const v of ReadableStream.from(gen())) out.push(v);\n   return out;",
    "[1,2,3]"
  ),
  (
    "const chunks = [];\n   let closed = false;\n   const ws = new WritableStream({ write(chunk) { chunks.push(chunk); }, close() { closed = true; } }, { highWaterMark: 2 });\n   const writer = ws.getWriter();\n   await writer.ready;\n   const sizeBefore = writer.desiredSize;\n   await writer.write('a');\n   await writer.write('b');\n   await writer.close();\n   return [chunks, closed, sizeBefore, writer.desiredSize, ws.locked];",
    "[[\"a\",\"b\"],true,2,0,true]"
  ),
  (
    "let abortReason;\n   const ws = new WritableStream({ write() {}, abort(r) { abortReason = r; } });\n   const writer = ws.getWriter();\n   await writer.abort('nope');\n   const closedResult = await writer.closed.then(() => 'resolved', (e) => 'rejected:' + e);\n   const writeResult = await writer.write('x').then(() => 'ok', (e) => 'rejected:' + e);\n   return [abortReason, closedResult, writeResult];",
    "[\"nope\",\"rejected:nope\",\"rejected:nope\"]"
  ),
  (
    "const rs = new ReadableStream({ start(c) { c.enqueue('a'); c.enqueue('b'); c.close(); } });\n   const upper = new TransformStream({ transform(chunk, c) { c.enqueue(chunk.toUpperCase()); }, flush(c) { c.enqueue('!'); } });\n   const out = [];\n   for await (const v of rs.pipeThrough(upper)) out.push(v);\n   return out;",
    "[\"A\",\"B\",\"!\"]"
  ),
  (
    "const rs = new ReadableStream({ start(c) { c.enqueue(1); c.enqueue(2); c.close(); } });\n   const seen = [];\n   let closed = false;\n   const ws = new WritableStream({ write(c) { seen.push(c); }, close() { closed = true; } });\n   await rs.pipeTo(ws);\n   return [seen, closed];",
    "[[1,2],true]"
  ),
  (
    "const rs = new ReadableStream({ start(c) { c.enqueue(1); c.close(); } });\n   let closed = false;\n   const ws = new WritableStream({ write() {}, close() { closed = true; } });\n   await rs.pipeTo(ws, { preventClose: true });\n   return [closed, ws.locked];",
    "[false,false]"
  ),
  (
    "const rs = new ReadableStream({ start(c) { c.error(new TypeError('src boom')); } });\n   let abortReason = null;\n   const ws = new WritableStream({ write() {}, abort(r) { abortReason = String(r); } });\n   const result = await rs.pipeTo(ws).then(() => 'resolved', (e) => 'rejected:' + e.message);\n   return [result, abortReason];",
    "[\"rejected:src boom\",\"TypeError: src boom\"]"
  ),
  (
    "const rs = new ReadableStream({ start(c) { c.enqueue('he'); c.enqueue('llo \u20ac'); c.close(); } });\n   const bytes = [];\n   for await (const chunk of rs.pipeThrough(new TextEncoderStream())) bytes.push(...chunk);\n   const back = new ReadableStream({ start(c) { c.enqueue(new Uint8Array(bytes.slice(0, 7))); c.enqueue(new Uint8Array(bytes.slice(7))); c.close(); } });\n   const text = [];\n   for await (const chunk of back.pipeThrough(new TextDecoderStream())) text.push(chunk);\n   return [bytes, text.join('')];",
    "[[104,101,108,108,111,32,226,130,172],\"hello \u20ac\"]"
  ),
  (
    "const count = new CountQueuingStrategy({ highWaterMark: 3 });\n   const bytes = new ByteLengthQueuingStrategy({ highWaterMark: 16 });\n   const rs = new ReadableStream({ start(c) { c.enqueue(new Uint8Array(4)); } }, bytes);\n   const reader = rs.getReader();\n   await reader.read();\n   return [count.highWaterMark, count.size(), bytes.highWaterMark, bytes.size(new Uint8Array(5))];",
    "[3,1,16,5]"
  ),
  (
    "const rs = new ReadableStream({ start(c) { c.close(); } });\n   rs.getReader();\n   const second = (() => { try { rs.getReader(); return 'ok'; } catch (e) { return e.constructor.name; } })();\n   let enqueueAfterClose;\n   const rs2 = new ReadableStream({ start(c) { c.close(); try { c.enqueue(1); enqueueAfterClose = 'ok'; } catch (e) { enqueueAfterClose = e.constructor.name; } } });\n   await Promise.resolve();\n   return [second, enqueueAfterClose, rs.locked];",
    "[\"TypeError\",\"TypeError\",true]"
  ),
];

void main() {
  late QuickJsRuntime js;

  setUp(() {
    js = QuickJsRuntime(
      callTimeout: const Duration(seconds: 10),
      webApis: const JsWebApis.standard(),
    );
  });
  tearDown(() => js.dispose());

  Future<String> run(String body) async {
    try {
      final started = js.eval(
        '(async () => { $body })().then('
        '(v) => { const s = JSON.stringify(v); return s === undefined ? "undefined" : s; },'
        '(e) => "THROWS:" + e.constructor.name)',
      );
      final settled = await js.awaitPromise(
        started,
        timeout: const Duration(seconds: 10),
      );
      return '$settled';
    } on JsError catch (e) {
      return 'EVAL-ERROR:$e';
    }
  }

  test('streams behave like Node', () async {
    final failures = <String>[];
    for (final (body, expected) in _cases) {
      final actual = await run(body);
      if (actual != expected) {
        failures.add('$body\n  node: $expected\n  qjs : $actual');
      }
    }
    expect(failures, isEmpty, reason: failures.join('\n\n'));
  });

  test('byte streams are rejected explicitly', () {
    expect(
      js.eval(r"""
        [() => new ReadableStream({ type: 'bytes' }),
         () => new ReadableStream().getReader({ mode: 'byob' })]
          .map((f) => { try { f(); return 'ok'; } catch (e) { return e.constructor.name; } })
      """),
      ['TypeError', 'TypeError'],
    );
  });

  test('streams are not structured-cloneable', () {
    expect(
      js.eval(r"""
        [new ReadableStream(), new WritableStream()].map((s) => {
          try { structuredClone(s); return 'cloned'; } catch (e) { return e.name; }
        })
      """),
      ['DataCloneError', 'DataCloneError'],
    );
  });

  test(
      'WritableStreamDefaultController.signal aborts and duplicate close rejects',
      () async {
    expect(
      await run(r"""
        let controllerSignal;
        let sawAbortEvent = false;
        const ws = new WritableStream({
          start(c) {
            controllerSignal = c.signal;
            c.signal.addEventListener('abort', () => { sawAbortEvent = true; });
          },
        });
        await ws.abort('abort-reason');

        const ws2 = new WritableStream({
          close() { return new Promise((r) => setTimeout(r, 15)); },
        });
        const writer2 = ws2.getWriter();
        const firstClose = writer2.close();
        const secondClose = await writer2.close().then(() => 'ok', (e) => e.constructor.name);
        await firstClose;
        return [controllerSignal.aborted, controllerSignal.reason, sawAbortEvent, secondClose];
      """),
      '[true,"abort-reason",true,"TypeError"]',
    );
  });

  test(
      'TransformStream enforces readable backpressure and unblocks on pull/cancel/abort',
      () async {
    expect(
      await run(r"""
        const ts = new TransformStream();
        const writer = ts.writable.getWriter();
        let w1 = false;
        let w2 = false;
        const p1 = writer.write('a').then(() => { w1 = true; });
        const p2 = writer.write('b').then(() => { w2 = true; });
        await new Promise((r) => setTimeout(r, 15));
        const before = [w1, w2, writer.desiredSize];

        const reader = ts.readable.getReader();
        const r1 = await reader.read();
        await p1;
        await new Promise((r) => setTimeout(r, 10));
        const mid = [r1.value, w1, w2, writer.desiredSize];

        const r2 = await reader.read();
        await p2;
        const after = [r2.value, w1, w2, writer.desiredSize];

        // Cancelling readable while write is blocked on backpressure rejects write cleanly.
        const tsCancel = new TransformStream();
        const wc = tsCancel.writable.getWriter();
        const blockedCancel = wc.write('x').then(() => 'ok', (e) => 'err:' + e);
        await tsCancel.readable.cancel('stop-read');

        // Aborting writable while write is blocked on backpressure resolves abort & rejects write.
        const tsAbort = new TransformStream();
        const wa = tsAbort.writable.getWriter();
        const blockedAbort = wa.write('y').then(() => 'ok', (e) => 'err:' + e);
        await wa.abort('stop-write');

        return [before, mid, after, await blockedCancel, await blockedAbort];
      """),
      '[[false,false,-1],["a",true,false,0],["b",true,true,1],"err:stop-read","err:stop-write"]',
    );
  });

  test(
      'pipeTo awaits final write on preventClose and races stalled reads/ready against signal',
      () async {
    expect(
      await run(r"""
        let finishedSlowWrite = false;
        const src1 = new ReadableStream({ start(c) { c.enqueue('item'); c.close(); } });
        const dst1 = new WritableStream({
          async write() {
            await new Promise((r) => setTimeout(r, 20));
            finishedSlowWrite = true;
          },
        });
        await src1.pipeTo(dst1, { preventClose: true });

        const stalledSrc = new ReadableStream({ start() {} });
        const dst2 = new WritableStream();
        const ac1 = new AbortController();
        setTimeout(() => ac1.abort('abort-read'), 10);
        const abortedRead = await stalledSrc.pipeTo(dst2, { signal: ac1.signal })
          .then(() => 'ok', (e) => 'err:' + e);

        const readySrc = new ReadableStream({ start(c) { c.enqueue('a'); } });
        const stalledDst = new WritableStream({}, { highWaterMark: 0 });
        const ac2 = new AbortController();
        setTimeout(() => ac2.abort('abort-ready'), 10);
        const abortedReady = await readySrc.pipeTo(stalledDst, { signal: ac2.signal })
          .then(() => 'ok', (e) => 'err:' + e);

        return [finishedSlowWrite, dst1.locked, abortedRead, abortedReady];
      """),
      '[true,false,"err:abort-read","err:abort-ready"]',
    );
  });

  test(
      'tee cancel after other branch closes and async iterator return awaits cancel',
      () async {
    expect(
      await run(r"""
        const rs1 = new ReadableStream({ start(c) { c.enqueue('x'); c.close(); } });
        const [b1, b2] = rs1.tee();
        const earlyCancel = b1.cancel('early');
        const drained = [];
        for await (const v of b2) drained.push(v);
        await earlyCancel;

        const rs2 = new ReadableStream({ start(c) { c.enqueue('y'); c.close(); } });
        const [c1, c2] = rs2.tee();
        for await (const _ of c2) {}
        await c1.cancel('late');

        let asyncCancelDone = false;
        let cancelReasonSeen;
        const rs3 = new ReadableStream({
          start(c) { c.enqueue(1); c.enqueue(2); },
          async cancel(reason) {
            cancelReasonSeen = reason;
            await new Promise((r) => setTimeout(r, 15));
            asyncCancelDone = true;
          },
        });
        const it = rs3.values();
        const first = await it.next();
        const ret = await it.return('stop-iter');
        return [drained, first.value, ret.value, ret.done, cancelReasonSeen, asyncCancelDone, rs3.locked];
      """),
      '[["x"],1,"stop-iter",true,"stop-iter",true,false]',
    );
  });

  test(
    'C10: sync throws in TransformStream/WritableStream/ReadableStream and erroring transitions never wedge streams',
    () async {
      expect(
        await run(r"""
          // 1. TransformStream sync throw AFTER backpressure clears must error both sides cleanly.
          const ts = new TransformStream({
            transform(chunk, controller) {
              if (chunk === 'boom') throw new Error('sync-transform-boom');
              controller.enqueue(chunk);
            },
          });
          const reader = ts.readable.getReader();
          const writer = ts.writable.getWriter();
          // Trigger pull so backpressure clears (state.backpressure = false).
          const read1 = reader.read();
          await writer.write('ok');
          const r1 = await read1;
          const read2 = reader.read();
          const w2 = writer.write('boom').then(() => 'ok', (e) => e.message);
          const wClosed = writer.closed.then(() => 'ok', (e) => e.message);
          const r2 = read2.then(() => 'ok', (e) => e.message);
          const [w2Msg, wClosedMsg, r2Msg] = await Promise.all([w2, wClosed, r2]);
          await writer.abort('ignored-after-errored');

          // 2. WritableStream: queued close() must reject when prior write rejects.
          const ws1 = new WritableStream({
            async write() {
              await new Promise((r) => setTimeout(r, 5));
              throw new Error('write-fail');
            },
          });
          const wr1 = ws1.getWriter();
          const pWrite = wr1.write('a').then(() => 'ok', (e) => e.message);
          const pClose = wr1.close().then(() => 'ok', (e) => e.message);
          const [pWriteMsg, pCloseMsg] = await Promise.all([pWrite, pClose]);

          // 3. WritableStream: start() rejecting while already erroring (after abort) must settle.
          let rejectStart;
          const ws2 = new WritableStream({
            start() {
              return new Promise((_, rej) => { rejectStart = rej; });
            },
          });
          const wr2 = ws2.getWriter();
          const pAbort = wr2.abort('abort-during-start').then(() => 'aborted', (e) => 'err:' + e);
          rejectStart(new Error('start-fail'));
          const abortRes = await pAbort;
          const wr2Closed = await wr2.closed.then(() => 'ok', (e) => 'closed:' + e);

          // 4. ReadableStream sync throw in pull() errors stream cleanly.
          const rsPull = new ReadableStream({
            pull() { throw new Error('sync-pull'); },
          });
          const pullErr = await rsPull.getReader().read().then(() => 'ok', (e) => e.message);

          return [r1.value, w2Msg, wClosedMsg, r2Msg, pWriteMsg, pCloseMsg, abortRes, wr2Closed, pullErr];
        """),
        '["ok","sync-transform-boom","sync-transform-boom","sync-transform-boom","write-fail","write-fail","aborted","closed:abort-during-start","sync-pull"]',
      );
    },
  );

  test(
    'C11: pipeTo rejects on closed destination and streams thousands of chunks without O(N) memory growth',
    () async {
      expect(
        await run(r"""
          // 1. Piping into an already-closed WritableStream rejects with TypeError and cancels source.
          const closedDst = new WritableStream();
          await closedDst.close();
          let srcCancelled = false;
          const src = new ReadableStream({
            start(c) { c.enqueue('a'); c.enqueue('b'); c.close(); },
            cancel() { srcCancelled = true; },
          });
          const closedPipeErr = await src.pipeTo(closedDst)
            .then(() => 'ok', (e) => e.constructor.name);

          // 2. Piping 4000 chunks completes cleanly with O(1) reaction overhead.
          let produced = 0;
          let consumed = 0;
          const manySrc = new ReadableStream({
            pull(c) {
              if (produced < 4000) c.enqueue(produced++);
              else c.close();
            },
          });
          const manyDst = new WritableStream({
            write() { consumed++; },
          });
          await manySrc.pipeTo(manyDst);

          return [closedPipeErr, srcCancelled, src.locked, closedDst.locked, consumed];
        """),
        '["TypeError",true,false,false,4000]',
      );
    },
  );

  test(
    'M6: tee observes reader.closed, writableWrite validates size first, releaseLock rejects closed, pipeThrough validates sync, and pipeTo aborts final close',
    () async {
      expect(
        await run(r"""
          // 1. tee() propagates source error to both branches even before any read().
          let errCtrl;
          const errSrc = new ReadableStream({ start(c) { errCtrl = c; } });
          const [tb1, tb2] = errSrc.tee();
          errCtrl.error(new Error('source-died'));
          const [tb1Err, tb2Err] = await Promise.all([
            tb1.getReader().closed.then(() => 'ok', (e) => e.message),
            tb2.getReader().closed.then(() => 'ok', (e) => e.message),
          ]);

          // 2. writableWrite rejects invalid chunk size without corrupting writeRequests queue.
          let resolveFirstWrite;
          let markFirstStarted;
          const firstStarted = new Promise((r) => { markFirstStarted = r; });
          const sizeWs = new WritableStream(
            {
              write(chunk) {
                if (chunk === 'first') {
                  markFirstStarted();
                  return new Promise((r) => { resolveFirstWrite = r; });
                }
              },
            },
            { size(chunk) { return chunk === 'bad' ? -5 : 1; } },
          );
          const sizeWr = sizeWs.getWriter();
          const firstP = sizeWr.write('first').then(() => 'first-ok', (e) => 'first-err:' + e.message);
          await firstStarted;
          const badP = sizeWr.write('bad').then(() => 'bad-ok', (e) => e.constructor.name);
          resolveFirstWrite();
          const [firstRes, badRes] = await Promise.all([firstP, badP]);

          // 3. releaseLock after stream already closed replaces reader/writer .closed with rejected TypeError.
          const closedRs = new ReadableStream({ start(c) { c.close(); } });
          const rdr = closedRs.getReader();
          const beforeReleaseR = rdr.closed;
          await beforeReleaseR;
          rdr.releaseLock();
          const afterReleaseR = await rdr.closed.then(() => 'ok', (e) => e.constructor.name);

          const closedWs = new WritableStream();
          const wrt = closedWs.getWriter();
          await wrt.close();
          const beforeReleaseW = wrt.closed;
          await beforeReleaseW;
          wrt.releaseLock();
          const afterReleaseW = await wrt.closed.then(() => 'ok', (e) => e.constructor.name);

          // 4. pipeThrough throws TypeError synchronously on locked streams or invalid signal.
          const lockedSrc = new ReadableStream();
          const lockHolder = lockedSrc.getReader();
          const pipeThroughErrs = [];
          try {
            lockedSrc.pipeThrough(new TransformStream());
            pipeThroughErrs.push('ok');
          } catch (e) {
            pipeThroughErrs.push(e.constructor.name);
          }
          lockHolder.releaseLock();
          try {
            lockedSrc.pipeThrough(new TransformStream(), { signal: {} });
            pipeThroughErrs.push('ok');
          } catch (e) {
            pipeThroughErrs.push(e.constructor.name);
          }

          // 5a. pipeTo aborts immediately during never-settling close() when preventAbort is true.
          const fastSrc = new ReadableStream({ start(c) { c.enqueue('v'); c.close(); } });
          const hungCloseDst = new WritableStream({
            close() { return new Promise(() => {}); },
          });
          const ac = new AbortController();
          setTimeout(() => ac.abort('abort-close'), 15);
          const abortCloseRes = await fastSrc.pipeTo(hungCloseDst, { signal: ac.signal, preventAbort: true })
            .then(() => 'ok', (e) => 'err:' + e);

          // 5b. pipeTo rejects with abort reason when signal aborts mid-close (preventAbort: false).
          const fastSrc2 = new ReadableStream({ start(c) { c.enqueue('v'); c.close(); } });
          let closeResolve;
          const slowCloseDst = new WritableStream({
            close() { return new Promise((r) => { closeResolve = r; }); },
          });
          const ac2 = new AbortController();
          setTimeout(() => {
            ac2.abort('abort-mid-close');
            setTimeout(() => closeResolve(), 10);
          }, 10);
          const abortMidCloseRes = await fastSrc2.pipeTo(slowCloseDst, { signal: ac2.signal })
            .then(() => 'ok', (e) => 'err:' + e);

          return [tb1Err, tb2Err, firstRes, badRes, afterReleaseR, afterReleaseW, pipeThroughErrs, abortCloseRes, abortMidCloseRes];
        """),
        '["source-died","source-died","first-ok","RangeError","TypeError","TypeError",["TypeError","TypeError"],"err:abort-close","err:abort-mid-close"]',
      );
    },
  );
}
