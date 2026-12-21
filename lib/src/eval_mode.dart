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
int? resolveCallTimeoutMs(Duration? callTimeout) {
  if (callTimeout == null) return null;
  final us = callTimeout.inMicroseconds;
  if (us <= 0) return 0;
  return (us + 999) ~/ 1000;
}
