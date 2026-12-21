/// Legacy compatibility entrypoint for `flutter_qjs_next` 1.6.x callers.
///
/// Migrate imports to `package:flutter_qjs_next/flutter_qjs_next.dart` (and
/// `package:flutter_qjs_next/diagnostics.dart` if using diagnostics/low-level
/// APIs). This entrypoint and its deprecated aliases will be removed in 2.0.0.
@Deprecated(
  'Import package:flutter_qjs_next/flutter_qjs_next.dart (and '
  'package:flutter_qjs_next/diagnostics.dart if needed) instead. '
  'This legacy entrypoint will be removed in 2.0.0.',
)
library;

import 'src/quickjs/quickjs_runtime.dart' show QuickJsRuntime;
import 'src/runtime_base.dart' show JsRuntime, kDefaultJsMemoryLimit;
import 'src/web/web_apis.dart' show JsWebApis;

export 'diagnostics.dart';
export 'flutter_qjs_next.dart';
export 'src/eval_result.dart' show JsEvalResult;
export 'src/handle_promises.dart' show HandlePromises;
export 'src/logger.dart'
    show FlutterQjsLogHandler, FlutterQjsLogLevel, FlutterQjsLogger;
export 'src/quickjs/ffi.dart'
    show JSEvalFlag, JSRef, JSTypedArrayType, NativeHeapUsage;
export 'src/quickjs/quickjs_runtime.dart'
    show IsolateFunction, IsolateQjs, JSError, JSInvokable, QuickJsRuntime2;
export 'src/runtime_base.dart'
    show FlutterJsPlatformEmpty, JavascriptRuntime, normalizeJsMemoryLimit;
export 'src/runtime_pool.dart'
    show EngineResetMode, JsEnginePool, JsEnginePoolConfig;

/// Legacy factory function kept for 1.6.x compatibility.
///
/// Prefer [createJsRuntime] or [QuickJsRuntime] directly.
@Deprecated(
  'Use createJsRuntime() or QuickJsRuntime() instead. '
  'Will be removed in 2.0.0.',
)
JsRuntime getJavascriptRuntime({
  bool forceJavascriptCoreOnAndroid = false,
  bool xhr = true,
  Map<String, dynamic>? extraArgs = const {},
  int? stackSize,
  int? timeout,
  int? memoryLimit = kDefaultJsMemoryLimit,
  JsWebApis webApis = const JsWebApis(),
}) {
  final resolvedStack = (extraArgs?['stackSize'] as int?) ?? stackSize;
  final resolvedTimeout = (extraArgs?['timeout'] as int?) ?? timeout;
  final resolvedMemory = (extraArgs?['memoryLimit'] as int?) ?? memoryLimit;

  return QuickJsRuntime(
    stackSize: resolvedStack,
    callTimeout: resolvedTimeout == null
        ? null
        : (resolvedTimeout <= 0
              ? Duration.zero
              : Duration(milliseconds: resolvedTimeout)),
    memoryLimit: resolvedMemory,
    webApis: webApis,
  );
}
