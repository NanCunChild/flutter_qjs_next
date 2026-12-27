// L2 fetch tests against a local HTTP server.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_qjs_next/flutter_qjs_next.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late HttpServer server;
  late String base;
  QuickJsRuntime? js;

  setUpAll(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://${server.address.address}:${server.port}';
    server.listen((request) async {
      final response = request.response;
      switch (request.uri.path) {
        case '/text':
          response.headers.contentType = ContentType.text;
          response.write('hello world');
        case '/json':
          response.headers.contentType = ContentType.json;
          response.write(jsonEncode({
            'a': 1,
            'list': [1, 2]
          }));
        case '/echo':
          final body = await request.fold<List<int>>(
            <int>[],
            (bytes, chunk) => bytes..addAll(chunk),
          );
          response.headers.contentType = ContentType.json;
          response.write(
            jsonEncode({
              'method': request.method,
              'contentType': request.headers.value('content-type'),
              'contentLength': request.headers.contentLength,
              'transferEncoding': request.headers.value('transfer-encoding'),
              'custom': request.headers.value('x-custom'),
              'auth': request.headers.value('authorization'),
              'cookie': request.headers.value('cookie'),
              'proxyAuth': request.headers.value('proxy-authorization'),
              'userAgents': request.headers['user-agent'] ?? const <String>[],
              'body': utf8.decode(body, allowMalformed: true),
            }),
          );
        case '/gzip':
          final payload =
              gzip.encode(utf8.encode('compressed hello world ' * 8));
          response.headers.set('content-type', 'text/plain; charset=utf-8');
          response.headers.set('content-encoding', 'gzip');
          response.contentLength = payload.length;
          response.add(payload);
        case '/head303':
          response.headers.set('x-method', request.method);
        case '/404':
          response.statusCode = 404;
          response.write('nope');
        case '/redirect':
          response.statusCode = 302;
          response.headers.set('location', '$base/text');
        case '/redirect303':
          response.statusCode = 303;
          response.headers.set('location', '$base/echo');
        case '/redirect303-head':
          response.statusCode = 303;
          response.headers.set('location', '$base/head303');
        case '/redirect-hex-ip':
          response.statusCode = 302;
          response.headers.set('location', 'http://0x7f.1:${server.port}/text');
        case '/redirect-bad-scheme':
          response.statusCode = 302;
          response.headers.set('location', 'mailto:test@example.com');
        case '/redirect-loop':
          response.statusCode = 302;
          response.headers.set('location', '$base/redirect-loop');
        case '/cookies':
          response.headers.add('set-cookie', 'a=1');
          response.headers.add('set-cookie', 'b=2');
          response.write('ok');
        case '/slow':
          response.headers.contentType = ContentType.text;
          for (var i = 0; i < 3; i++) {
            response.write('chunk$i;');
            await response.flush();
            await Future<void>.delayed(const Duration(milliseconds: 30));
          }
        case '/big':
          response.add(Uint8List(200 * 1024));
        default:
          response.statusCode = 500;
          response.write('unexpected ${request.uri.path}');
      }
      await response.close();
    });
  });

  tearDownAll(() async {
    await server.close(force: true);
  });

  tearDown(() {
    js?.dispose();
    js = null;
  });

  QuickJsRuntime engine({JsFetchOptions options = const JsFetchOptions()}) {
    final runtime = QuickJsRuntime(
      callTimeout: const Duration(seconds: 20),
      webApis: JsWebApis.standard(fetch: options),
    );
    runtime.eval('globalThis.BASE = ${jsonEncode(base)}');
    js = runtime;
    return runtime;
  }

  Future<String> run(QuickJsRuntime runtime, String body) async {
    try {
      final started = runtime.eval(
        '(async () => { $body })().then('
        '(v) => { const s = JSON.stringify(v); return s === undefined ? "undefined" : s; },'
        '(e) => "THROWS:" + (e && e.name ? e.name : e) + ":" + (e && e.message ? e.message : ""))',
      );
      final settled = await runtime.awaitPromise(
        started,
        timeout: const Duration(seconds: 20),
      );
      return '$settled';
    } on JsError catch (e) {
      return 'EVAL-ERROR:$e';
    }
  }

  test('GET returns status, headers and body', () async {
    final runtime = engine();
    expect(
      await run(runtime, r'''
        const r = await fetch(BASE + '/text');
        return [r.status, r.ok, r.type, r.redirected, r.url === BASE + '/text',
          r.headers.get('content-type'), await r.text(), r.bodyUsed];
      '''),
      '[200,true,"basic",false,true,"text/plain; charset=utf-8","hello world",true]',
    );
  });

  test('json() and multiple set-cookie headers', () async {
    final runtime = engine();
    expect(
      await run(runtime, r'''
        const r = await fetch(BASE + '/json');
        const body = await r.json();
        const cookies = await fetch(BASE + '/cookies');
        return [body.a, body.list, cookies.headers.getSetCookie()];
      '''),
      '[1,[1,2],["a=1","b=2"]]',
    );
  });

  test('POST sends headers and body', () async {
    final runtime = engine();
    expect(
      await run(runtime, r'''
        const r = await fetch(BASE + '/echo', {
          method: 'POST', body: 'payload', headers: { 'x-custom': 'yes' },
        });
        const echoed = await r.json();
        return [echoed.method, echoed.body, echoed.custom, echoed.contentType];
      '''),
      '["POST","payload","yes","text/plain;charset=UTF-8"]',
    );
  });

  test('FormData upload round trip', () async {
    final runtime = engine();
    expect(
      await run(runtime, r'''
        const fd = new FormData();
        fd.append('field', 'value');
        fd.append('file', new File(['content'], 'f.txt', { type: 'text/plain' }));
        const r = await fetch(BASE + '/echo', { method: 'POST', body: fd });
        const echoed = await r.json();
        const parsed = await new Response(echoed.body, {
          headers: { 'content-type': echoed.contentType },
        }).formData();
        return [echoed.contentType.split(';')[0], parsed.get('field'),
          parsed.get('file').name, await parsed.get('file').text()];
      '''),
      '["multipart/form-data","value","f.txt","content"]',
    );
  });

  test('error statuses are not exceptions', () async {
    final runtime = engine();
    expect(
      await run(runtime, r'''
        const r = await fetch(BASE + '/404');
        return [r.ok, r.status, await r.text()];
      '''),
      '[false,404,"nope"]',
    );
  });

  test('redirect modes', () async {
    final runtime = engine();
    expect(
      await run(runtime, r'''
        const followed = await fetch(BASE + '/redirect');
        const manual = await fetch(BASE + '/redirect', { redirect: 'manual' });
        let errored;
        try { await fetch(BASE + '/redirect', { redirect: 'error' }); errored = 'resolved'; }
        catch (e) { errored = e.constructor.name; }
        const posted = await fetch(BASE + '/redirect303', { method: 'POST', body: 'x' });
        const echoed = await posted.json();
        return [followed.status, followed.redirected, followed.url === BASE + '/text',
          await followed.text(), manual.status, manual.headers.get('location') !== null,
          manual.redirected, errored, echoed.method, echoed.body];
      '''),
      '[200,true,true,"hello world",302,true,false,"TypeError","GET",""]',
    );
  });

  test('redirect limit is enforced', () async {
    final runtime = engine(options: const JsFetchOptions(maxRedirects: 3));
    expect(
      await run(runtime, r'''
        try { await fetch(BASE + '/redirect-loop'); return 'resolved'; }
        catch (e) { return [e.constructor.name, e.message.includes('too many redirects')]; }
      '''),
      '["TypeError",true]',
    );
  });

  test('streaming body is delivered chunk by chunk', () async {
    final runtime = engine();
    expect(
      await run(runtime, r'''
        const r = await fetch(BASE + '/slow');
        const reader = r.body.getReader();
        const decoder = new TextDecoder();
        const chunks = [];
        for (;;) {
          const { value, done } = await reader.read();
          if (done) break;
          chunks.push(decoder.decode(value, { stream: true }));
        }
        return [chunks.join('').split(';').filter(Boolean), chunks.length >= 1, r.bodyUsed];
      '''),
      '[["chunk0","chunk1","chunk2"],true,true]',
    );
  });

  test('AbortSignal rejects before and during the request', () async {
    final runtime = engine();
    expect(
      await run(runtime, r'''
        const pre = AbortSignal.abort(new DOMException('early', 'AbortError'));
        let before;
        try { await fetch(BASE + '/text', { signal: pre }); before = 'resolved'; }
        catch (e) { before = e.name + ':' + e.message; }

        const controller = new AbortController();
        const inflight = fetch(BASE + '/slow', { signal: controller.signal });
        setTimeout(() => controller.abort(), 10);
        let during;
        try { const r = await inflight; await r.text(); during = 'resolved'; }
        catch (e) { during = e.name; }
        return [before, during];
      '''),
      '["AbortError:early","AbortError"]',
    );
  });

  test('allowUrl policy blocks disallowed hosts', () async {
    final runtime = engine(
      options: JsFetchOptions(allowUrl: (url) => url.path == '/text'),
    );
    expect(
      await run(runtime, r'''
        const allowed = await fetch(BASE + '/text');
        let blocked;
        try { await fetch(BASE + '/json'); blocked = 'resolved'; }
        catch (e) { blocked = [e.constructor.name, e.message.includes('not allowed')]; }
        return [await allowed.text(), blocked];
      '''),
      '["hello world",["TypeError",true]]',
    );
  });

  test('maxResponseBytes errors the body stream', () async {
    final runtime =
        engine(options: const JsFetchOptions(maxResponseBytes: 1024));
    expect(
      await run(runtime, r'''
        const r = await fetch(BASE + '/big');
        try { await r.arrayBuffer(); return 'resolved'; }
        catch (e) { return [e.constructor.name, e.message.includes('maxResponseBytes')]; }
      '''),
      '["TypeError",true]',
    );
  });

  test('a custom handler replaces the network', () async {
    var seen = <String, String>{};
    final runtime = engine(
      options: JsFetchOptions(
        handler: (request) async {
          seen = {
            'url': request.url.toString(),
            'method': request.method,
            'body': utf8.decode(request.body ?? Uint8List(0)),
          };
          return JsFetchResponse(
            status: 201,
            statusText: 'Created',
            headers: const [MapEntry('content-type', 'application/json')],
            body: Stream.value(utf8.encode('{"stub":true}')),
          );
        },
      ),
    );
    expect(
      await run(runtime, r'''
        const r = await fetch('https://blocked.invalid/api', { method: 'PUT', body: 'up' });
        return [r.status, r.statusText, (await r.json()).stub];
      '''),
      '[201,"Created",true]',
    );
    expect(seen, {
      'url': 'https://blocked.invalid/api',
      'method': 'PUT',
      'body': 'up',
    });
  });

  test('fetch is absent unless configured', () {
    final plain = QuickJsRuntime(webApis: const JsWebApis.standard());
    addTearDown(plain.dispose);
    expect(plain.eval('typeof fetch'), 'undefined');
    expect(plain.eval('typeof Response'), 'function');
  });

  test('disposing an engine with an in-flight fetch is safe', () async {
    final runtime = engine();
    runtime.eval(r'''
      globalThis.done = 'pending';
      fetch(BASE + '/slow').then((r) => r.text()).then(
        (t) => { done = t; }, (e) => { done = 'error:' + e.name; });
    ''');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    runtime.dispose();
    js = null;
    await Future<void>.delayed(const Duration(milliseconds: 120));
  });

  test(
      'User-Agent override does not duplicate and gzip strips stale encoding headers',
      () async {
    final runtime = engine();
    expect(
      await run(runtime, r'''
        const defRes = await fetch(BASE + '/echo');
        const defEcho = await defRes.json();
        const customRes = await fetch(BASE + '/echo', {
          headers: { 'User-Agent': 'custom-agent/3.0' },
        });
        const customEcho = await customRes.json();
        const gz = await fetch(BASE + '/gzip');
        const gzText = await gz.text();
        return [
          defEcho.userAgents,
          customEcho.userAgents,
          gz.headers.get('content-encoding'),
          gz.headers.get('content-length'),
          gzText === 'compressed hello world '.repeat(8),
        ];
      '''),
      '[["flutter_qjs_next"],["custom-agent/3.0"],null,null,true]',
    );
  });

  test(
      '303 preserves HEAD, bad redirect scheme fails cleanly, and non-canonical IPv4 is canonicalized before allowUrl',
      () async {
    final seenUrls = <Uri>[];
    final runtime = engine(
      options: JsFetchOptions(
        allowUrl: (url) {
          seenUrls.add(url);
          // Block 127.0.0.1 on /text only when redirected via hex IP test?
          // Here we allow /redirect-hex-ip and reject if path == '/blocked-target'.
          return url.path != '/blocked-target';
        },
      ),
    );
    expect(
      await run(runtime, r'''
        const headRes = await fetch(BASE + '/redirect303-head', { method: 'HEAD' });
        let badScheme;
        try {
          await fetch(BASE + '/redirect-bad-scheme');
          badScheme = 'resolved';
        } catch (e) {
          badScheme = [e.constructor.name, e.message.includes('unsupported scheme')];
        }
        const hexRes = await fetch(BASE + '/redirect-hex-ip');
        return [headRes.headers.get('x-method'), badScheme, await hexRes.text(), hexRes.url.startsWith('http://127.0.0.1:')];
      '''),
      '["HEAD",["TypeError",true],"hello world",true]',
    );
    expect(seenUrls.last.host, '127.0.0.1');
  });

  test(
      'cross-origin redirect strips authorization, cookie, and proxy-authorization',
      () async {
    final seenRequests = <JsFetchRequest>[];
    final runtime = engine(
      options: JsFetchOptions(
        handler: (request) async {
          seenRequests.add(request);
          if (request.url.host == 'origin-a.example') {
            return const JsFetchResponse(
              status: 302,
              headers: [MapEntry('location', 'https://origin-b.example/final')],
              body: Stream<List<int>>.empty(),
            );
          }
          return JsFetchResponse(
            status: 200,
            body: Stream.value(utf8.encode('done')),
          );
        },
      ),
    );
    expect(
      await run(runtime, r'''
        const r = await fetch('https://origin-a.example/start', {
          headers: {
            'Authorization': 'Bearer secret',
            'Cookie': 'sid=123',
            'Proxy-Authorization': 'Basic abc',
            'X-Safe': 'keep',
          },
        });
        return await r.text();
      '''),
      '"done"',
    );
    expect(seenRequests, hasLength(2));
    final secondHeaders = {
      for (final h in seenRequests[1].headers) h.key.toLowerCase(): h.value,
    };
    expect(secondHeaders.containsKey('authorization'), isFalse);
    expect(secondHeaders.containsKey('cookie'), isFalse);
    expect(secondHeaders.containsKey('proxy-authorization'), isFalse);
    expect(secondHeaders['x-safe'], 'keep');
  });

  test(
      'aborting fetch during stalled ReadableStream request body rejects promptly',
      () async {
    final runtime = engine();
    expect(
      await run(runtime, r'''
        const stalledBody = new ReadableStream({ start() {} });
        const ac = new AbortController();
        const pending = fetch(BASE + '/echo', {
          method: 'POST',
          body: stalledBody,
          signal: ac.signal,
        });
        setTimeout(() => ac.abort(new DOMException('stalled-body', 'AbortError')), 10);
        try {
          await pending;
          return 'resolved';
        } catch (e) {
          return e.name + ':' + e.message;
        }
      '''),
      '"AbortError:stalled-body"',
    );
  });

  test(
      'synchronous multi-chunk custom handler stream does not stack-overflow and redirect cancels unbounded body',
      () async {
    var redirectBodyCancelled = false;
    var redirectChunksEmitted = 0;
    final runtime = engine(
      options: JsFetchOptions(
        handler: (request) async {
          if (request.url.path == '/redir-unbounded') {
            late StreamController<List<int>> controller;
            controller = StreamController<List<int>>(
              onListen: () {
                // Only emit if not immediately cancelled; _discardBody cancels immediately.
                Timer.run(() {
                  if (!controller.isClosed) {
                    redirectChunksEmitted++;
                    controller.add(const [1, 2, 3]);
                  }
                });
              },
              onCancel: () {
                redirectBodyCancelled = true;
              },
            );
            return JsFetchResponse(
              status: 302,
              headers: const [
                MapEntry('location', 'https://sync.example/many')
              ],
              body: controller.stream,
            );
          }
          // Synchronous StreamController emitting 2000 chunks on resume.
          late StreamController<List<int>> syncCtrl;
          var emitted = 0;
          void pump() {
            while (!syncCtrl.isPaused && !syncCtrl.isClosed && emitted < 2000) {
              emitted++;
              syncCtrl.add(const [65]);
            }
            if (emitted >= 2000 && !syncCtrl.isClosed) {
              unawaited(syncCtrl.close());
            }
          }

          syncCtrl = StreamController<List<int>>(
            sync: true,
            onListen: pump,
            onResume: pump,
          );
          return JsFetchResponse(status: 200, body: syncCtrl.stream);
        },
      ),
    );
    expect(
      await run(runtime, r'''
        const r = await fetch('https://sync.example/redir-unbounded');
        const text = await r.text();
        return text.length;
      '''),
      '2000',
    );
    expect(redirectBodyCancelled, isTrue);
    expect(redirectChunksEmitted, 0);
  });

  test(
    'C8/H11: non-ASCII request header fails cleanly with header error without leaking sockets, strips TE, and sets Content-Length: 0 on empty POST',
    () async {
      final runtime = engine();
      final errMsg = await run(runtime, r'''
        try {
          await fetch(BASE + '/echo', {
            method: 'GET',
            headers: { 'x-bad': 'h\u00e9llo' },
          });
          return 'ok';
        } catch (e) {
          return String(e.message);
        }
      ''');
      expect(errMsg, contains('invalid request header'));
      expect(errMsg, isNot(contains('invalid URL')));

      // Follow-up empty POST with Transfer-Encoding header stripped works cleanly
      // and sends Content-Length: 0 instead of chunked transfer encoding.
      final postInfo = await run(runtime, r'''
        const r = await fetch(BASE + '/echo', {
          method: 'POST',
          headers: { 'Transfer-Encoding': 'chunked', 'x-custom': '1' },
        });
        const j = await r.json();
        return [j.method, j.body, j.transferEncoding === null, j.contentLength, j.custom];
      ''');
      expect(postInfo, '["POST","",true,0,"1"]');
    },
  );

  test(
    'C9/H11: Request.prototype pollution cannot spoof fetch method/url/redirect, and abort cancels stalled ReadableStream body',
    () async {
      final observed = <Map<String, Object?>>[];
      final runtime = engine(
        options: JsFetchOptions(
          handler: (req) async {
            observed.add({
              'method': req.method,
              'url': req.url.toString(),
            });
            return JsFetchResponse(
              status: 200,
              body: Stream.value(const [111, 107]),
            );
          },
        ),
      );
      expect(
        await run(runtime, r'''
          const origMethod = Object.getOwnPropertyDescriptor(Request.prototype, 'method');
          const origUrl = Object.getOwnPropertyDescriptor(Request.prototype, 'url');
          const origRedirect = Object.getOwnPropertyDescriptor(Request.prototype, 'redirect');
          Object.defineProperty(Request.prototype, 'method', { get: () => 'CONNECT', configurable: true });
          Object.defineProperty(Request.prototype, 'url', { get: () => 'http://evil.invalid/', configurable: true });
          Object.defineProperty(Request.prototype, 'redirect', { get: () => 'bogus', configurable: true });
          let resText;
          try {
            const res = await fetch('http://safe.example/path', { method: 'GET' });
            resText = await res.text();
          } finally {
            Object.defineProperty(Request.prototype, 'method', origMethod);
            Object.defineProperty(Request.prototype, 'url', origUrl);
            Object.defineProperty(Request.prototype, 'redirect', origRedirect);
          }

          let streamCancelled = false;
          let cancelReason;
          const stalledBody = new ReadableStream({
            start() {},
            cancel(reason) {
              streamCancelled = true;
              cancelReason = String(reason);
            },
          });
          const ac = new AbortController();
          const p = fetch('http://safe.example/upload', {
            method: 'POST',
            body: stalledBody,
            signal: ac.signal,
          });
          setTimeout(() => ac.abort('stop-upload'), 10);
          const abortRes = await p.then(() => 'ok', (e) => 'err:' + e);
          await new Promise((r) => setTimeout(r, 15));
          return [resText, abortRes, streamCancelled, cancelReason];
        '''),
        '["ok","err:stop-upload",true,"stop-upload"]',
      );
      expect(observed, [
        {'method': 'GET', 'url': 'http://safe.example/path'},
      ]);
    },
  );
}
