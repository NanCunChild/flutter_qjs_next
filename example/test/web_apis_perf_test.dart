import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_qjs_next/flutter_qjs_next.dart';
import 'package:flutter_qjs_next/src/web/web_apis.dart' show WebApiHost;
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUp(WebApiHost.debugResetBytecodeCache);

  test(
    'cold start compiles all enabled Web API modules in a single scratch runtime',
    () {
      expect(WebApiHost.debugScratchRuntimeCount, 0);

      final runtime = QuickJsRuntime(
        webApis: const JsWebApis.standard(fetch: JsFetchOptions()),
      );
      addTearDown(runtime.dispose);

      expect(WebApiHost.debugScratchRuntimeCount, 1);
      expect(
        runtime.eval(r'''
          [
            typeof console.log,
            typeof URL,
            typeof TextEncoder,
            typeof ReadableStream,
            typeof Blob,
            typeof Headers,
            typeof crypto.subtle,
            typeof navigator.userAgent,
            typeof fetch,
          ].every((t) => t !== 'undefined')
        '''),
        isTrue,
      );

      // Subsequent runtimes reuse the cached module bytecodes with zero scratch engines.
      final warm = QuickJsRuntime(
        webApis: const JsWebApis.standard(fetch: JsFetchOptions()),
      );
      addTearDown(warm.dispose);
      expect(WebApiHost.debugScratchRuntimeCount, 1);
    },
  );

  test(
    'incremental module expansion batches only remaining uncached modules in one scratch runtime',
    () {
      final first = QuickJsRuntime(
        webApis: const JsWebApis(modules: {JsWebModule.url}),
      );
      addTearDown(first.dispose);
      expect(WebApiHost.debugScratchRuntimeCount, 1);

      final second = QuickJsRuntime(
        webApis: const JsWebApis.standard(),
      );
      addTearDown(second.dispose);
      expect(WebApiHost.debugScratchRuntimeCount, 2);
    },
  );

  test(
    'precompileModules returns unmodifiable snapshot and seedBytecodeCache installs with zero scratch runtimes',
    () async {
      expect(
        WebApiHost.precompileModules(const JsWebApis.none()),
        isEmpty,
      );
      expect(WebApiHost.debugScratchRuntimeCount, 0);

      final config = const JsWebApis.standard(fetch: JsFetchOptions());
      final snapshot = WebApiHost.precompileModules(config);

      expect(WebApiHost.debugScratchRuntimeCount, 1);
      expect(
        snapshot.keys.toList(),
        config.resolvedModules.map((m) => m.name).toList(),
      );
      expect(snapshot.values.every((bytes) => bytes.isNotEmpty), isTrue);
      expect(
        () => snapshot['extra'] = Uint8List(4),
        throwsUnsupportedError,
      );

      // Simulate seeding a fresh cache (including ignoring unknown/empty entries
      // and defensive copying against caller buffer mutation).
      final copiedForMutationTest = <String, Uint8List>{
        for (final entry in snapshot.entries)
          entry.key: Uint8List.fromList(entry.value),
        'unknown_module': Uint8List.fromList([1, 2, 3]),
        'empty_module': Uint8List(0),
      };
      WebApiHost.debugResetBytecodeCache();
      WebApiHost.seedBytecodeCache(copiedForMutationTest);
      for (final buf in copiedForMutationTest.values) {
        if (buf.isNotEmpty) buf[0] ^= 0xff;
      }

      final seededRuntime = QuickJsRuntime(webApis: config);
      addTearDown(seededRuntime.dispose);
      expect(WebApiHost.debugScratchRuntimeCount, 0);
      expect(
        seededRuntime.eval("new URL('/ok', 'https://example.com').href"),
        'https://example.com/ok',
      );

      // Verify cross-isolate seeding produces 0 scratch runtimes in a spawned isolate.
      final workerResult = await Isolate.run(() {
        WebApiHost.debugResetBytecodeCache();
        WebApiHost.seedBytecodeCache(snapshot);
        final workerJs = QuickJsRuntime(
          webApis: const JsWebApis.standard(fetch: JsFetchOptions()),
        );
        try {
          final href = workerJs.eval(
            "new URL('/worker', 'https://example.com').href",
          );
          final encoded = workerJs.eval(
            '[...new TextEncoder().encode("hi")]',
          );
          return [WebApiHost.debugScratchRuntimeCount, href, encoded];
        } finally {
          workerJs.dispose();
        }
      });

      expect(workerResult, [
        0,
        'https://example.com/worker',
        [104, 105],
      ]);
    },
  );

  test(
      'invalid fetch module config throws ArgumentError before creating scratch runtime',
      () {
    expect(
      () => WebApiHost.precompileModules(
        const JsWebApis(modules: {JsWebModule.fetch}),
      ),
      throwsArgumentError,
    );
    expect(WebApiHost.debugScratchRuntimeCount, 0);
  });
}
