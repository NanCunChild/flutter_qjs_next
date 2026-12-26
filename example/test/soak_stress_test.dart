@Tags(<String>['soak'])
library;

import 'dart:io';

import 'package:flutter_qjs_example/soak_stress_runner.dart';
import 'package:flutter_test/flutter_test.dart';

/// Long-haul soak / stress entry (loads plugin native library via Flutter).
///
/// Default is a **short smoke** (~30s) writing diagnostics to a temporary
/// directory cleaned up on teardown so running this test never dirties the git
/// working tree. Pass `--dart-define=SOAK_DUMP_DIR=<path>` to persist JSONL
/// metrics and crash dumps.
///
/// For real burn-in (≥1h):
///
/// ```bash
/// cd example
/// flutter test test/soak_stress_test.dart \
///   --dart-define=SOAK_DURATION_SEC=3600 \
///   --dart-define=SOAK_POOL_SIZE=8 \
///   --dart-define=SOAK_WORKERS=32 \
///   --dart-define=SOAK_DUMP_DIR=/tmp/qjs_soak
/// ```
///
/// Profiles:
/// - Core / legacy: `all`, `tiny`, `no_typed_array`, `dart_to_js`,
///   `js_to_dart`, `typed_array`
/// - Web APIs: `web_core`, `web_url`, `web_encoding`, `web_blob`,
///   `web_streams`, `web_crypto`, `web_fetch`, `web_all`, `mixed_all`
/// - v2.2.1+ hot paths: `host_callbacks`, `wire_nested`, `eval_cache_churn`,
///   `vm_hot`, `isolate_churn`, `v2_all`, or `op:<opName>`
///
/// Override the Web API level with
/// `--dart-define=SOAK_WEB=none|core|standard|fetch` and pool reset mode with
/// `--dart-define=SOAK_RESET_MODE=none|soft|hard`.
void main() {
  test('flutter_qjs_next soak / stress', () async {
    const explicitDumpDir = String.fromEnvironment('SOAK_DUMP_DIR');
    Directory? tempDumpDir;
    if (explicitDumpDir.isEmpty) {
      final dir = Directory.systemTemp.createTempSync(
        'flutter_qjs_next_soak_',
      );
      tempDumpDir = dir;
      addTearDown(() {
        try {
          if (dir.existsSync()) {
            dir.deleteSync(recursive: true);
          }
        } catch (_) {}
      });
    }
    final cfg = SoakStressConfig.fromEnvironment(
      defaultDumpDir: tempDumpDir?.path,
    );
    // ignore: avoid_print
    final result = await runSoakStress(config: cfg, log: print);
    // ignore: avoid_print
    print(result);
    expect(result.ok, isTrue);
    expect(result.totalOps, greaterThan(0));
  }, timeout: Timeout.none);
}
