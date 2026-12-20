import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_qjs_next/diagnostics.dart';
import 'package:flutter_qjs_next/flutter_qjs_next.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late JsRuntime runtime;

  setUp(() {
    runtime = createJsRuntime();
    resetBridgeStats();
  });

  tearDown(() {
    runtime.dispose();
    debugPrint(
      'BRIDGE_STATS after_dispose ${jsonEncode(readBridgeStatsReport().toJson())}',
    );
  });

  test('Dart TypedData bridge logs allocation and copy operations', () {
    final length = runtime.eval('(x) => x.length') as JsInvokable;
    try {
      final input =
          Uint8List.fromList(List<int>.generate(4096, (i) => i & 255));
      expect(length.invoke([input]), input.length);

      final stats = readBridgeStatsReport();
      debugPrint('BRIDGE_STATS dart_to_js ${jsonEncode(stats.toJson())}');
      expect(stats.allocCalls, greaterThanOrEqualTo(1));
      expect(stats.allocBytes, greaterThanOrEqualTo(input.length));
      expect(stats.copyCalls, greaterThanOrEqualTo(1));
      expect(stats.copyBytes, greaterThanOrEqualTo(input.length));
      expect(stats.ownedTypedArrayCalls, greaterThanOrEqualTo(1));
    } finally {
      length.dispose();
    }
  });

  test('JS TypedArray bridge logs native data access', () {
    final factory =
        runtime.eval('() => new Uint8Array(4096)') as JsInvokable;
    try {
      final output = factory.invoke(const []);
      expect(output, isA<Uint8List>());

      final stats = readBridgeStatsReport();
      debugPrint('BRIDGE_STATS js_to_dart ${jsonEncode(stats.toJson())}');
      expect(stats.typedArrayDataCalls, greaterThanOrEqualTo(1));
      // The current safe path copies JS-owned memory into a Dart-owned list.
      expect(stats.copyCalls, greaterThanOrEqualTo(1));
      expect(stats.memcpyCalls, 0);
    } finally {
      factory.dispose();
    }
  });
}
