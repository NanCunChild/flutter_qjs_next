import 'dart:async';
import 'dart:io';

import 'package:flutter_qjs_next/flutter_qjs_next.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('JsIsolateRuntime webApis (B7)', () {
    test('JsWebApis.none installs pure ECMAScript without Web globals',
        () async {
      final runtime = JsIsolateRuntime(webApis: const JsWebApis.none());
      try {
        final types = await runtime.eval('''
          [
            typeof console,
            typeof setTimeout,
            typeof URL,
            typeof fetch,
            typeof navigator,
          ]
        ''');
        expect(types, [
          'undefined',
          'undefined',
          'undefined',
          'undefined',
          'undefined',
        ]);
      } finally {
        await runtime.dispose();
      }
    });

    test('JsWebApis.standard installs modules and forwards userAgent',
        () async {
      final runtime = JsIsolateRuntime(
        webApis: const JsWebApis.standard(userAgent: 'custom-isolate-ua/1.7'),
      );
      try {
        final result = await runtime.eval('''
          (async () => {
            const url = new URL('https://example.com/a?x=1');
            const encoded = new TextEncoder().encode('hi');
            const digest = await crypto.subtle.digest('SHA-256', encoded);
            return {
              host: url.host,
              param: url.searchParams.get('x'),
              ua: navigator.userAgent,
              digestLen: digest.byteLength,
              fetchType: typeof fetch,
            };
          })()
        ''');
        expect(result, {
          'host': 'example.com',
          'param': '1',
          'ua': 'custom-isolate-ua/1.7',
          'digestLen': 32,
          'fetchType': 'undefined',
        });
      } finally {
        await runtime.dispose();
      }
    });

    test('rejects custom JsFetchOptions.handler synchronously at construction',
        () {
      expect(
        () => JsIsolateRuntime(
          webApis: JsWebApis.standard(
            fetch: JsFetchOptions(
              handler: (_) async => const JsFetchResponse(
                status: 200,
                body: Stream<List<int>>.empty(),
              ),
            ),
          ),
        ),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message.toString(),
            'message',
            contains('JsFetchOptions.handler'),
          ),
        ),
      );
    });

    test('rejects JsWebModule.fetch without JsFetchOptions at construction',
        () {
      expect(
        () => JsIsolateRuntime(
          webApis: const JsWebApis(modules: {JsWebModule.fetch}),
        ),
        throwsArgumentError,
      );
    });

    test(
      'bridges fetch allowUrl to host isolate, checks redirects, and survives close/reopen',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((request) async {
          switch (request.uri.path) {
            case '/ok':
              request.response
                ..statusCode = 200
                ..write('hello:${request.headers.value('user-agent')}');
              await request.response.close();
            case '/redirect-ok':
              request.response
                ..statusCode = 302
                ..headers.set('location', '/ok');
              await request.response.close();
            case '/redirect-blocked':
              request.response
                ..statusCode = 302
                ..headers.set('location', '/secret');
              await request.response.close();
            case '/secret':
              request.response
                ..statusCode = 200
                ..write('top-secret');
              await request.response.close();
            case '/slow':
              await Future<void>.delayed(const Duration(seconds: 5));
              request.response.statusCode = 200;
              await request.response.close();
            default:
              request.response.statusCode = 404;
              await request.response.close();
          }
        });

        final base = 'http://${server.address.address}:${server.port}';
        final hostSeenPaths = <String>[];
        var allowOk = true;

        final runtime = JsIsolateRuntime(
          webApis: JsWebApis.standard(
            userAgent: 'iso-fetch/1.7',
            fetch: JsFetchOptions(
              allowUrl: (uri) {
                hostSeenPaths.add(uri.path);
                if (uri.path == '/secret') return false;
                if (uri.path == '/ok') return allowOk;
                return true;
              },
            ),
          ),
        );

        try {
          // 1) Normal GET runs allowUrl on host isolate (mutating hostSeenPaths).
          final body = await runtime.eval('''
            fetch('$base/ok').then(r => r.text())
          ''');
          expect(body, 'hello:iso-fetch/1.7');
          expect(hostSeenPaths, ['/ok']);

          // 2) Live host state change takes effect without restarting worker.
          allowOk = false;
          await expectLater(
            runtime.eval("fetch('$base/ok').then(r => r.text())"),
            throwsA(isA<JsError>()),
          );
          expect(hostSeenPaths, ['/ok', '/ok']);

          // 3) Redirect hop policy: allowed redirect succeeds, blocked target fails.
          allowOk = true;
          final redirected = await runtime.eval('''
            fetch('$base/redirect-ok').then(r => r.text())
          ''');
          expect(redirected, 'hello:iso-fetch/1.7');
          expect(hostSeenPaths.sublist(2), ['/redirect-ok', '/ok']);

          await expectLater(
            runtime.eval("fetch('$base/redirect-blocked').then(r => r.text())"),
            throwsA(isA<JsError>()),
          );
          expect(
            hostSeenPaths.sublist(4),
            ['/redirect-blocked', '/secret'],
          );

          // 4) Graceful close() + reopen recreates host allowUrl bridge cleanly.
          expect(await runtime.close(), isTrue);
          hostSeenPaths.clear();
          final afterReopen = await runtime.eval('''
            fetch('$base/ok').then(r => r.text())
          ''');
          expect(afterReopen, 'hello:iso-fetch/1.7');
          expect(hostSeenPaths, ['/ok']);

          // 5) interrupt() aborts in-flight worker fetch promptly.
          final slowFuture = runtime.eval(
            "fetch('$base/slow').then(r => r.text())",
          );
          Object? cancelErr;
          final slowDone = slowFuture.then<void>(
            (_) {},
            onError: (Object e) => cancelErr = e,
          );
          await Future<void>.delayed(const Duration(milliseconds: 50));
          runtime.interrupt('fetch_cancelled');
          await slowDone.timeout(const Duration(seconds: 2));
          expect(cancelErr, isA<JsError>());
          expect(
            (cancelErr as JsError).interruptReason,
            JsInterruptReason.cancelled,
          );
        } finally {
          await runtime.dispose(grace: const Duration(milliseconds: 300));
        }
      },
    );
  });
}
