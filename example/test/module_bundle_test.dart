import 'dart:typed_data';

import 'package:flutter_qjs_next/flutter_qjs_next.dart';
import 'package:flutter_test/flutter_test.dart';

const _sources = <String, String>{
  'main.js': '''
    import { greet } from './lib/greet.js';
    import { VERSION } from './lib/meta.js';
    globalThis.result = greet('world') + '@' + VERSION;
  ''',
  'lib/greet.js': '''
    import { VERSION } from './meta.js';
    export const greet = (who) => 'hello ' + who + ' v' + VERSION;
  ''',
  'lib/meta.js': "export const VERSION = '1';",
};

void main() {
  test('bundle resolves the import graph without a module handler', () async {
    final bundle = JsModuleBundle.compileSources(
      entry: 'main.js',
      sources: _sources,
    );
    expect(bundle.modules.keys, containsAll(_sources.keys));

    final js = createJsRuntime();
    try {
      final started = bundle.eval(js);
      await js.awaitPromise(started, timeout: const Duration(seconds: 10));
      expect(js.eval('globalThis.result'), 'hello world v1@1');
    } finally {
      js.dispose();
    }
  });

  test('registered modules are importable from evaluated module source',
      () async {
    final bundle = JsModuleBundle.compileSources(
      entry: 'lib/meta.js',
      sources: {'lib/meta.js': _sources['lib/meta.js']!},
    );
    final js = createJsRuntime();
    try {
      bundle.install(js);
      final started = js.eval(
        "import { VERSION } from './lib/meta.js'; globalThis.v = VERSION;",
        sourceUrl: 'entry.js',
        evalMode: JsEvalMode.module,
      );
      await js.awaitPromise(started, timeout: const Duration(seconds: 10));
      expect(js.eval('globalThis.v'), '1');
    } finally {
      js.dispose();
    }
  });

  test('verify reports modules that are missing from the bundle', () {
    expect(
      () => JsModuleBundle.compileSources(
        entry: 'main.js',
        sources: {'main.js': _sources['main.js']!},
      ),
      throwsA(
        isA<JsError>().having(
          (e) => e.message,
          'message',
          allOf(contains('not in sources'), contains('lib/greet.js')),
        ),
      ),
    );
  });

  test('bundle survives a toBytes / fromBytes round trip', () async {
    final bundle = JsModuleBundle.compileSources(
      entry: 'main.js',
      sources: _sources,
    );
    final restored = JsModuleBundle.fromBytes(bundle.toBytes());
    expect(restored.entry, bundle.entry);
    expect(restored.modules.keys, bundle.modules.keys);
    for (final name in bundle.modules.keys) {
      expect(restored.modules[name], bundle.modules[name], reason: name);
    }

    final js = createJsRuntime();
    try {
      await js.awaitPromise(
        restored.eval(js),
        timeout: const Duration(seconds: 10),
      );
      expect(js.eval('globalThis.result'), 'hello world v1@1');
    } finally {
      js.dispose();
    }
  });

  test('fromBytes rejects a corrupt blob', () {
    expect(
      () => JsModuleBundle.fromBytes(Uint8List.fromList([1, 2, 3, 4, 5, 6])),
      throwsA(isA<FormatException>()),
    );
  });

  test('JsIsolateRuntime evaluates a bundle without any module round trip',
      () async {
    final bundle = JsModuleBundle.compileSources(
      entry: 'main.js',
      sources: _sources,
    );
    final qjs = JsIsolateRuntime(bundle: bundle);
    try {
      await qjs.evalBundleEntry();
      expect(await qjs.eval('globalThis.result'), 'hello world v1@1');
    } finally {
      await qjs.close();
    }
  });

  test('JsIsolateRuntime resolves moduleSources locally', () async {
    final qjs = JsIsolateRuntime(moduleSources: _sources);
    try {
      expect(
        await qjs.eval(
          "import { greet } from './lib/greet.js'; globalThis.r = greet('a');",
          sourceUrl: 'entry.js',
          evalMode: JsEvalMode.module,
        ),
        isNull,
      );
      expect(await qjs.eval('globalThis.r'), 'hello a v1');
    } finally {
      await qjs.close();
    }
  });

  test('JsIsolateRuntime without any module source reports the missing name',
      () async {
    final qjs = JsIsolateRuntime();
    try {
      await expectLater(
        qjs.eval(
          "import './nope.js';",
          sourceUrl: 'entry.js',
          evalMode: JsEvalMode.module,
        ),
        throwsA(isA<JsError>()),
      );
    } finally {
      await qjs.close();
    }
  });

  test('bundle bytecode views are immutable and fromBytes rejects duplicates',
      () {
    final bundle = JsModuleBundle.compileSources(
      entry: 'main.js',
      sources: _sources,
    );
    expect(() => bundle.modules['main.js']![0] = 0, throwsUnsupportedError);

    final restored = JsModuleBundle.fromBytes(bundle.toBytes());
    expect(() => restored.modules['main.js']![0] = 0, throwsUnsupportedError);

    // Craft a serialized blob with duplicate module name 'main.js'.
    final raw = bundle.toBytes();
    final mainBytes = bundle.modules['main.js']!;
    final nameBytes = 'main.js'.codeUnits;
    final crafted = BytesBuilder()
      ..add(raw.sublist(0, 12 + nameBytes.length))
      ..add((ByteData(4)
            ..setUint32(0, bundle.modules.length + 1, Endian.little))
          .buffer
          .asUint8List())
      ..add(raw.sublist(12 + nameBytes.length + 4))
      ..add((ByteData(4)..setUint32(0, nameBytes.length, Endian.little))
          .buffer
          .asUint8List())
      ..add(nameBytes)
      ..add((ByteData(4)..setUint32(0, mainBytes.length, Endian.little))
          .buffer
          .asUint8List())
      ..add(mainBytes);
    expect(
      () => JsModuleBundle.fromBytes(crafted.toBytes()),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('duplicate module'),
        ),
      ),
    );
  });

  test('verify checks non-entry modules in addition to entry', () {
    final scratch = QuickJsRuntime(
      webApis: const JsWebApis.none(),
      moduleHandler: (_) => 'export const x = 1;',
    );
    addTearDown(scratch.dispose);
    final mainBc =
        scratch.compile('export const ok = 1;', 'main.js', asModule: true);
    final lazyBc = scratch.compile(
      "import { x } from './missing.js'; export const y = x;",
      'lazy.js',
      asModule: true,
    );
    final bundle = JsModuleBundle(
      entry: 'main.js',
      modules: {'main.js': mainBc, 'lazy.js': lazyBc},
    );
    expect(
      bundle.verify,
      throwsA(
        isA<JsError>().having(
          (e) => e.message,
          'message',
          contains('missing.js'),
        ),
      ),
    );
  });

  test(
      'global dynamic import(entry) and repeated evalBundleEntry / bundle.eval avoid duplicate registration',
      () async {
    final bundle = JsModuleBundle.compileSources(
      entry: 'main.js',
      sources: {
        'lib/dep.js': 'export const value = 7;',
        'main.js':
            'import { value } from "./lib/dep.js"; globalThis.runs = (globalThis.runs || 0) + 1; export const out = value * 6;',
      },
    );

    // 1. Direct QuickJsRuntime: repeated bundle.eval() runs entry once per ES singleton.
    final rt = createJsRuntime(webApis: const JsWebApis.none());
    try {
      await rt.awaitPromise(bundle.eval(rt));
      expect(rt.eval('globalThis.runs'), 1);
      await rt.awaitPromise(bundle.eval(rt));
      expect(rt.eval('globalThis.runs'), 1);
    } finally {
      rt.dispose();
    }

    // 2. JsIsolateRuntime: dynamic import('./main.js') works in global mode.
    final iso1 = JsIsolateRuntime(
      bundle: bundle,
      webApis: const JsWebApis.none(),
    );
    try {
      expect(
        await iso1.eval('(async () => (await import("./main.js")).out)()'),
        42,
      );
      // Subsequent evalBundleEntry reuses the already-registered entry module.
      await iso1.evalBundleEntry();
      expect(await iso1.eval('globalThis.runs'), 1);
    } finally {
      await iso1.dispose();
    }

    // 3. JsIsolateRuntime: repeated evalBundleEntry() succeeds cleanly.
    final iso2 = JsIsolateRuntime(
      bundle: bundle,
      webApis: const JsWebApis.none(),
    );
    try {
      await iso2.evalBundleEntry();
      await iso2.evalBundleEntry();
      expect(await iso2.eval('globalThis.runs'), 1);
    } finally {
      await iso2.dispose();
    }
  });
}
