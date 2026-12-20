/// Evaluation mode for [JsRuntime.eval] and [JsIsolateRuntime.eval].
enum JsEvalMode {
  /// Classic script evaluation (`JS_EVAL_TYPE_GLOBAL`).
  global,

  /// ECMAScript module evaluation (`JS_EVAL_TYPE_MODULE`).
  module,
}

/// Package-internal conversion from [JsEvalMode] to native QuickJS flags.
int jsEvalModeToNativeFlag(JsEvalMode mode) => switch (mode) {
  JsEvalMode.global => 0,
  JsEvalMode.module => 1,
};

/// Package-internal timeout resolution shared by `QuickJsRuntime`,
/// `JsIsolateRuntime`, and `JsRuntimePoolConfig`.
///
/// Sub-millisecond positive durations round up to `1` ms; non-positive
/// durations disable the timeout (`0`).
int? resolveCallTimeoutMs(Duration? callTimeout, int? legacyTimeout) {
  if (callTimeout != null && legacyTimeout != null) {
    throw ArgumentError('Specify either callTimeout or timeout, not both.');
  }
  if (callTimeout != null) {
    final us = callTimeout.inMicroseconds;
    if (us <= 0) return 0;
    return (us + 999) ~/ 1000;
  }
  return legacyTimeout;
}

/// Package-internal conversion from legacy millisecond timeout to [Duration].
Duration? durationFromTimeoutMs(int? timeoutMs) {
  if (timeoutMs == null || timeoutMs <= 0) return null;
  return Duration(milliseconds: timeoutMs);
}

/// Legacy evaluation wrapper kept for 1.7.x backward compatibility.
///
/// Prefer `eval()`, `evalBytecode()`, `evalJson()`, and `JsModuleBundle.eval()`,
/// which return the converted Dart value directly and throw `JsError` on
/// failure without allocating a wrapper or stringifying every result.
@Deprecated(
  'Use eval(), evalBytecode(), evalJson(), or JsModuleBundle.eval() instead. '
  'JsEvalResult will be removed in 2.0.0.',
)
class JsEvalResult {
  final String stringResult;
  final dynamic rawResult;
  final bool isPromise;
  final bool isError;

  JsEvalResult(
    this.stringResult,
    this.rawResult, {
    this.isError = false,
    this.isPromise = false,
  });

  @override
  String toString() => stringResult;
}
