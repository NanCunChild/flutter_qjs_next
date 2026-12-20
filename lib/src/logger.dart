import 'dart:developer' as developer;

/// Severity level for [JsLogger].
enum JsLogLevel { debug, info, warning, error }

/// Custom log sink for [JsLogger.handler].
typedef JsLogHandler =
    void Function(JsLogLevel level, String message, Object? error);

@Deprecated('Use JsLogLevel instead. Will be removed in 2.0.0.')
typedef FlutterQjsLogLevel = JsLogLevel;

@Deprecated('Use JsLogHandler instead. Will be removed in 2.0.0.')
typedef FlutterQjsLogHandler = JsLogHandler;

@Deprecated('Use JsLogger instead. Will be removed in 2.0.0.')
typedef FlutterQjsLogger = JsLogger;

/// Global logger used by `flutter_qjs_next` for runtime diagnostics and JS
/// `console.*` forwarding.
class JsLogger {
  JsLogger._();

  static bool enabled = true;

  static JsLogLevel level = JsLogLevel.info;

  static JsLogHandler? handler;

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
      activeHandler(logLevel, message, error);
      return;
    }
    developer.log(
      message,
      name: 'flutter_qjs_next',
      level: _developerLevel(logLevel),
      error: error,
    );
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
