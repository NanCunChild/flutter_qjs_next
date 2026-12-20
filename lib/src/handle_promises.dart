import 'dart:async';

import 'eval_result.dart';
import 'logger.dart';
import 'runtime_base.dart';

// ignore: deprecated_member_use_from_same_package
typedef _LegacyEvalResult = JsEvalResult;

/// Legacy Promise helper extension.
///
/// Prefer calling `JsRuntime.awaitPromise(...)` directly on the runtime.
@Deprecated('Use JsRuntime.awaitPromise() instead. Will be removed in 2.0.0.')
extension HandlePromises on JsRuntime {
  /// Optional no-op setup kept for 1.6.x callers; no longer writes to
  /// `localContext`.
  @Deprecated('No longer needed; remove this call. Will be removed in 2.0.0.')
  void enableHandlePromises() {
    // Intentionally a no-op: Promise marshaling works without setup.
  }

  @Deprecated('Use JsRuntime.awaitPromise() instead. Will be removed in 2.0.0.')
  Future<_LegacyEvalResult> handlePromise(
    _LegacyEvalResult value, {
    Duration? timeout,
  }) async {
    final raw = value.rawResult;

    // Primary path: Promise already marshaled to Dart Future.
    if (raw is Future) {
      var completed = false;
      Timer? pumpTimer;
      void stopPumping() {
        completed = true;
        pumpTimer?.cancel();
        pumpTimer = null;
      }

      void pumpJobs() {
        if (completed) return;
        executePendingJobs();
        if (!completed) {
          pumpTimer = Timer(const Duration(milliseconds: 4), pumpJobs);
        }
      }

      pumpJobs();
      try {
        final Future<dynamic> awaited = timeout != null
            ? raw.timeout(timeout)
            : raw;
        final res = await awaited;
        if (res is _LegacyEvalResult) return res;
        return _LegacyEvalResult(res?.toString() ?? 'null', res);
      } finally {
        stopPumping();
      }
    }

    // Already resolved / not a promise.
    if (value.isPromise || value.stringResult == '[object Promise]') {
      executePendingJobs();
      if (JsRuntime.debugEnabled) {
        JsLogger.debug(
          'handlePromise: rawResult is not a Future for Promise-like result',
        );
      }
    }

    return value;
  }
}
