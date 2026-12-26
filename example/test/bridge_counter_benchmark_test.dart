@Tags(<String>['benchmark'])
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_qjs_next/diagnostics.dart';
import 'package:flutter_qjs_next/flutter_qjs_next.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late JsRuntime runtime;

  setUp(() {
    runtime = createJsRuntime();
  });

  tearDown(() {
    runtime.dispose();
  });

  test('bridge operation counter benchmark', () {
    final size = 1024 * 1024;
    final dartBytes = Uint8List(size);
    final length = runtime.eval('(x) => x.length') as JsInvokable;
    final factory = runtime.eval('() => new Uint8Array($size)') as JsInvokable;
    final retained = runtime.eval(
      '(() => { const b = new Uint8Array($size); return () => b; })()',
    ) as JsInvokable;
    final nestedFactory = runtime.eval(
      '() => ({ data: new Uint8Array($size) })',
    ) as JsInvokable;
    final nestedRetained = runtime.eval(
      '(() => { const o = { data: new Uint8Array($size) }; return () => o; })()',
    ) as JsInvokable;
    final cases = <String, Map<String, int>>{};

    try {
      resetBridgeStats();
      expect(length.invoke([dartBytes]), size);
      cases['dart_to_js_typed_array'] = readBridgeStatsReport().toMap();

      resetBridgeStats();
      expect(factory.invoke(const []), isA<Uint8List>());
      cases['js_to_dart_typed_array'] = readBridgeStatsReport().toMap();

      resetBridgeStats();
      expect(retained.invoke(const []), isA<Uint8List>());
      cases['js_to_dart_typed_array_retained'] =
          readBridgeStatsReport().toMap();

      resetBridgeStats();
      expect((nestedFactory.invoke(const []) as Map)['data'], isA<Uint8List>());
      cases['js_to_dart_nested_typed_array'] = readBridgeStatsReport().toMap();

      resetBridgeStats();
      expect(
        (nestedRetained.invoke(const []) as Map)['data'],
        isA<Uint8List>(),
      );
      cases['js_to_dart_nested_typed_array_retained'] =
          readBridgeStatsReport().toMap();

      resetBridgeStats();
      final jsonResult = runtime.evalJson(
        'Array.from({length: 10000}, (_, i) => i)',
      );
      expect(jsonResult, isA<List>());
      cases['evaluate_json_large_array'] = readBridgeStatsReport().toMap();

      resetBridgeStats();
      final source = jsAllocBuffer(size);
      final destination = jsAllocBuffer(size);
      try {
        jsMemcpy(destination, source, size);
        cases['native_memcpy'] = readBridgeStatsReport().toMap();
      } finally {
        jsFreeBuffer(source);
        jsFreeBuffer(destination);
      }

      for (final entry in cases.entries) {
        // ignore: avoid_print
        print('BRIDGE_COUNTER_BENCH ${entry.key} ${jsonEncode(entry.value)}');
      }
      // ignore: avoid_print
      print('BRIDGE_COUNTER_BENCH_SUMMARY ${jsonEncode(cases)}');
    } finally {
      length.dispose();
      factory.dispose();
      retained.dispose();
      nestedFactory.dispose();
      nestedRetained.dispose();
    }

    expect(cases, hasLength(7));
    expect(cases['dart_to_js_typed_array']!['copyBytes'], size);
    // Ephemeral unaliased JS TypedArray (>= 16 KiB) transfers zero-copy.
    expect(cases['js_to_dart_typed_array']!['copyBytes'], 0);
    expect(cases['js_to_dart_typed_array']!['memcpyBytes'], 0);
    expect(cases['js_to_dart_typed_array']!['typedArrayDataCalls'], 1);
    // Retained JS TypedArray (ref_count > 1) copies safely without detaching JS.
    expect(cases['js_to_dart_typed_array_retained']!['copyBytes'], size);
    expect(cases['js_to_dart_typed_array_retained']!['memcpyBytes'], size);
    // Nested ephemeral {data: Uint8Array} steals zero-copy; retained copies safely.
    expect(cases['js_to_dart_nested_typed_array']!['copyBytes'], 0);
    expect(cases['js_to_dart_nested_typed_array']!['memcpyBytes'], 0);
    expect(cases['js_to_dart_nested_typed_array']!['typedArrayDataCalls'], 1);
    expect(cases['js_to_dart_nested_typed_array_retained']!['copyBytes'], size);
    expect(
      cases['js_to_dart_nested_typed_array_retained']!['memcpyBytes'],
      size,
    );
    expect(cases['native_memcpy']!['memcpyBytes'], size);
  });
}
