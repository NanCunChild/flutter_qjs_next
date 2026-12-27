// Headers / Request / Response differential tests against Node.js 24.
import 'package:flutter_qjs_next/flutter_qjs_next.dart';
import 'package:flutter_test/flutter_test.dart';

/// (async JS body, JSON.stringify of the result in Node).
const _cases = <(String, String)>[
  (
    "const h = new Headers({ 'X-A': '1', 'content-type': 'text/plain' });\n   h.append('x-a', '2');\n   h.append('Set-Cookie', 'a=1');\n   h.append('set-cookie', 'b=2');\n   return [h.get('x-a'), h.get('X-A'), h.has('content-type'), h.get('missing'),\n     [...h.keys()], h.getSetCookie(), [...h].map((e) => e.join('=')), h.get('set-cookie')];",
    "[\"1, 2\",\"1, 2\",true,null,[\"content-type\",\"set-cookie\",\"set-cookie\",\"x-a\"],[\"a=1\",\"b=2\"],[\"content-type=text/plain\",\"set-cookie=a=1\",\"set-cookie=b=2\",\"x-a=1, 2\"],\"a=1, b=2\"]"
  ),
  (
    "const h = new Headers([['a', ' spaced  '], ['b', '2']]);\n   h.set('a', '9');\n   h.delete('b');\n   const errors = [() => h.append('bad name', 'v'), () => h.append('ok', 'bad\\u0000value'), () => new Headers('nope')]\n     .map((f) => { try { f(); return 'ok'; } catch (e) { return e.constructor.name; } });\n   return [h.get('a'), h.has('b'), [...h.entries()], errors];",
    "[\"9\",false,[[\"a\",\"9\"]],[\"TypeError\",\"TypeError\",\"TypeError\"]]"
  ),
  (
    "const r = new Request('http://example.com/x', { method: 'post', body: 'hello' });\n   return [r.url, r.method, r.headers.get('content-type'), await r.text(), r.bodyUsed, r.redirect, r.credentials];",
    "[\"http://example.com/x\",\"POST\",\"text/plain;charset=UTF-8\",\"hello\",true,\"follow\",\"same-origin\"]"
  ),
  (
    "const errors = [() => new Request('relative/path'), () => new Request('http://x.test', { method: 'CONNECT' }),\n     () => new Request('http://x.test', { method: 'GET', body: 'x' }), () => new Request('http://x.test', { redirect: 'bogus' })]\n     .map((f) => { try { f(); return 'ok'; } catch (e) { return e.constructor.name; } });\n   return errors;",
    "[\"TypeError\",\"TypeError\",\"TypeError\",\"TypeError\"]"
  ),
  (
    "const base = new Request('http://example.com/a', { method: 'PUT', body: 'payload', headers: { 'x-t': '1' } });\n   const copy = base.clone();\n   const derived = new Request(base, { method: 'DELETE' });\n   return [await copy.text(), base.bodyUsed, copy.headers.get('x-t'), derived.method, derived.url, await base.text()];",
    "THROWS:TypeError"
  ),
  (
    "const r = new Response('body', { status: 201, statusText: 'Created', headers: { 'x-h': 'v' } });\n   return [r.status, r.ok, r.statusText, r.headers.get('x-h'), r.headers.get('content-type'),\n     r.type, r.url, r.redirected, await r.text(), r.bodyUsed];",
    "[201,true,\"Created\",\"v\",\"text/plain;charset=UTF-8\",\"default\",\"\",false,\"body\",true]"
  ),
  (
    "const errors = [() => new Response('x', { status: 99 }), () => new Response('x', { status: 204 }),\n     () => Response.redirect('http://x.test', 200), () => Response.json({ a: 1 }, { status: 700 })]\n     .map((f) => { try { f(); return 'ok'; } catch (e) { return e.constructor.name; } });\n   return errors;",
    "[\"RangeError\",\"TypeError\",\"RangeError\",\"RangeError\"]"
  ),
  (
    "const json = Response.json({ a: [1, 2] }, { status: 202 });\n   const redirect = Response.redirect('http://x.test/y', 301);\n   const err = Response.error();\n   let immutable;\n   try { err.headers.set('a', 'b'); immutable = 'mutable'; } catch (e) { immutable = e.constructor.name; }\n   return [json.status, json.headers.get('content-type'), JSON.stringify(await json.json()),\n     redirect.status, redirect.headers.get('location'), err.type, err.status, immutable];",
    "[202,\"application/json\",\"{\\\"a\\\":[1,2]}\",301,\"http://x.test/y\",\"error\",0,\"TypeError\"]"
  ),
  (
    "const r = new Response(new Blob(['blobby'], { type: 'text/plain' }));\n   const blob = await r.blob();\n   return [r.headers.get('content-type'), blob.size, await blob.text()];",
    "[\"text/plain\",6,\"blobby\"]"
  ),
  (
    "const params = new URLSearchParams({ a: '1', b: 'two words' });\n   const r = new Response(params);\n   return [r.headers.get('content-type'), await r.text()];",
    "[\"application/x-www-form-urlencoded;charset=UTF-8\",\"a=1&b=two+words\"]"
  ),
  (
    "const fd = new FormData();\n   fd.append('field', 'value');\n   fd.append('file', new File(['content'], 'f.txt', { type: 'text/plain' }));\n   const r = new Response(fd);\n   const type = r.headers.get('content-type').split(';')[0];\n   const back = await r.formData();\n   const file = back.get('file');\n   return [type, back.get('field'), file.name, file.type, await file.text()];",
    "[\"multipart/form-data\",\"value\",\"f.txt\",\"text/plain\",\"content\"]"
  ),
  (
    "const r = new Response(new Uint8Array([1, 2, 3]));\n   const buf = await r.arrayBuffer();\n   return [r.headers.get('content-type'), [...new Uint8Array(buf)]];",
    "[null,[1,2,3]]"
  ),
  (
    "const r = new Response('streamed');\n   const chunks = [];\n   for await (const chunk of r.body) chunks.push(...chunk);\n   let reuse;\n   try { await r.text(); reuse = 'ok'; } catch (e) { reuse = e.constructor.name; }\n   return [chunks, r.bodyUsed, reuse];",
    "[[115,116,114,101,97,109,101,100],true,\"TypeError\"]"
  ),
  (
    "const source = new Response('tee me');\n   const copy = source.clone();\n   return [await source.text(), await copy.text()];",
    "[\"tee me\",\"tee me\"]"
  ),
  (
    "const r = new Response(new ReadableStream({ start(c) { c.enqueue(new Uint8Array([104, 105])); c.close(); } }));\n   return [await r.text(), r.headers.get('content-type')];",
    "[\"hi\",null]"
  ),
  (
    "const r = new Response('x=1&y=2', { headers: { 'content-type': 'application/x-www-form-urlencoded' } });\n   const fd = await r.formData();\n   return [fd.get('x'), fd.get('y')];",
    "[\"1\",\"2\"]"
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

  test('HTTP types behave like Node', () async {
    final failures = <String>[];
    for (final (body, expected) in _cases) {
      final actual = await run(body);
      if (actual != expected) {
        failures.add('$body\n  node: $expected\n  qjs : $actual');
      }
    }
    expect(failures, isEmpty, reason: failures.join('\n\n'));
  });

  test('HTTP objects are not structured-cloneable', () {
    expect(
      js.eval(r"""
        [new Headers(), new Request('http://x.test'), new Response()].map((v) => {
          try { structuredClone(v); return 'cloned'; } catch (e) { return e.name; }
        })
      """),
      ['DataCloneError', 'DataCloneError', 'DataCloneError'],
    );
  });

  test(
      'multipart parsing, Response.json content-type, Request GET/HEAD body, and locked consumeBody',
      () async {
    expect(
      await run(r"""
        // 1. Multipart escaping round-trip + filename-before-name + case-insensitive BOUNDARY with trailing spaces
        const fd = new FormData();
        fd.append('k"1\n2\r3', 'val');
        fd.append('up', new File(['abc'], 'f"n\n.txt', { type: 'text/plain' }));
        const parsedRoundTrip = await new Response(fd).formData();
        const manualMulti = await new Response(
          '--BND\r\nContent-Disposition: form-data; filename="before.txt"; name="actual"\r\nContent-Type: text/plain\r\n\r\nhello\r\n--BND--\r\n',
          { headers: { 'Content-Type': 'multipart/form-data; BOUNDARY=BND   ' } },
        ).formData();

        // 2. Response.json preserves caller Content-Type
        const defaultJson = Response.json({ ok: true });
        const customJson = Response.json({ ok: true }, {
          headers: { 'Content-Type': 'application/problem+json; charset=utf-8' },
        });

        // 3. Request(postWithBody, { method: 'GET' / 'HEAD' }) throws TypeError without consuming source
        const postReq = new Request('http://example.com/p', { method: 'POST', body: 'payload' });
        let getErr = 'ok';
        try { new Request(postReq, { method: 'GET' }); } catch (e) { getErr = e.constructor.name; }
        let headErr = 'ok';
        try { new Request(postReq, { method: 'HEAD' }); } catch (e) { headErr = e.constructor.name; }
        const postStillReadable = [!postReq.bodyUsed, await postReq.text()];

        // 4. consumeBody checks stream lock before setting bodyUsed = true
        const res = new Response('locked-check');
        const reader = res.body.getReader();
        const lockedErr = await res.text().then(() => 'ok', (e) => e.constructor.name);
        const usedWhileLocked = res.bodyUsed;
        reader.releaseLock();
        const textAfterRelease = await res.text();

        return [
          parsedRoundTrip.get('k"1\n2\r3'),
          parsedRoundTrip.get('up').name,
          [...manualMulti.keys()],
          manualMulti.get('actual').name,
          defaultJson.headers.get('content-type'),
          customJson.headers.get('content-type'),
          getErr,
          headErr,
          postStillReadable,
          lockedErr,
          usedWhileLocked,
          textAfterRelease,
        ];
      """),
      '["val","f\\"n\\n.txt",["actual"],"before.txt","application/json","application/problem+json; charset=utf-8","TypeError","TypeError",[true,"payload"],"TypeError",false,"locked-check"]',
    );
  });

  test('H11: Request(postReq, { body: null }) clears body and allows GET',
      () async {
    expect(
      await run(r"""
        const postReq = new Request('http://example.com/p', { method: 'POST', body: 'payload' });
        const cleared = new Request(postReq, { body: null });
        const asGet = new Request(postReq, { method: 'GET', body: null });
        const directGet = new Request('http://example.com/g', { method: 'GET', body: null });
        return [
          cleared.method,
          cleared.body === null,
          postReq.bodyUsed,
          asGet.method,
          asGet.body === null,
          directGet.method,
          directGet.body === null,
          await postReq.text(),
        ];
      """),
      '["POST",true,false,"GET",true,"GET",true,"payload"]',
    );
  });

  test('M6: Response.clone preserves immutable headers guard', () async {
    expect(
      await run(r"""
        const redir = Response.redirect('https://example.com/next', 302);
        const cloned = redir.clone();
        let errName = 'ok';
        try {
          cloned.headers.set('x-mutate', '1');
        } catch (e) {
          errName = e.constructor.name;
        }
        return [cloned.status, cloned.headers.get('location'), errName];
      """),
      '[302,"https://example.com/next","TypeError"]',
    );
  });
}
