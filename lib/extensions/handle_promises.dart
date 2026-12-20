import 'dart:async';
import 'package:flutter_qjs_next/flutter_qjs_logger.dart';
import 'package:flutter_qjs_next/javascript_runtime.dart';
import 'package:flutter_qjs_next/js_eval_result.dart';

/// Promise handling without Timer.periodic polling of JS query helpers.
///
/// QuickJS converts JS Promises to Dart [Future] in `_jsToDart`. Awaiting that
/// Future and pumping [JavascriptRuntime.executePendingJob] is enough.
extension HandlePromises on JavascriptRuntime {
  /// Optional no-op friendly setup for callers that still invoke this.
  void enableHandlePromises() {
    // Intentionally minimal: no querable-promise registry / 20ms poll.
    localContext['handlePromisesEnabled'] = true;
  }

  Future<JsEvalResult> handlePromise(
    JsEvalResult value, {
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
        if (res is JsEvalResult) return res;
        return JsEvalResult(res?.toString() ?? 'null', res);
      } finally {
        stopPumping();
      }
    }

    // Already resolved / not a promise.
    if (value.isPromise || value.stringResult == '[object Promise]') {
      // Fallback: raw was not converted (should be rare). Pump once and return.
      executePendingJobs();
      if (JavascriptRuntime.debugEnabled) {
        FlutterQjsLogger.debug(
          'handlePromise: rawResult is not a Future for Promise-like result',
        );
      }
    }

    return value;
  }
}
