import 'dart:developer' as developer;

/// Severity level for [JsLogger].
enum JsLogLevel { debug, info, warning, error }

/// Custom log sink for [JsLogger.handler].
typedef JsLogHandler =
    void Function(JsLogLevel level, String message, Object? error);

/// Global logger used by `flutter_qjs_next` for runtime diagnostics and JS
/// `console.*` forwarding.
abstract final class JsLogger {
  JsLogger._();

  static bool enabled = true;

  static JsLogLevel level = JsLogLevel.info;

  static JsLogHandler? handler;
  static bool _inHandler = false;

  static void debug(String message, [Object? error]) {
    log(JsLogLevel.debug, message, error);
  }

  static void info(String message, [Object? error]) {
    log(JsLogLevel.info, message, error);
  }

  static void warning(String message, [Object? error]) {
    log(JsLogLevel.warning, message, error);
  }

  static void error(String message, [Object? error]) {
    log(JsLogLevel.error, message, error);
  }

  static void log(JsLogLevel logLevel, String message, [Object? error]) {
    if (!enabled || logLevel.index < level.index) return;
    final activeHandler = handler;
    if (activeHandler != null) {
      if (_inHandler) return;
      _inHandler = true;
      try {
        activeHandler(logLevel, message, error);
      } catch (_) {
        // Isolate user-supplied log handler errors so logging can never
        // interrupt runtime teardown or JS `console.*` execution.
      } finally {
        _inHandler = false;
      }
      return;
    }
    try {
      developer.log(
        message,
        name: 'flutter_qjs_next',
        level: _developerLevel(logLevel),
        error: error,
      );
    } catch (_) {}
  }

  static int _developerLevel(JsLogLevel level) {
    switch (level) {
      case JsLogLevel.debug:
        return 500;
      case JsLogLevel.info:
        return 800;
      case JsLogLevel.warning:
        return 900;
      case JsLogLevel.error:
        return 1000;
    }
  }
}
