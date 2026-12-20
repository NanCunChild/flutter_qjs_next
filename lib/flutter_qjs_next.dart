import 'src/quickjs/ffi.dart' show JsInterruptHandle;
import 'src/quickjs/quickjs_runtime.dart' show QuickJsRuntime;
import 'src/runtime_base.dart' show JsRuntime, kDefaultJsMemoryLimit;
import 'src/web/web_apis.dart' show JsWebApis;

export 'src/eval_result.dart' show JsEvalMode;
export 'src/logger.dart' show JsLogHandler, JsLogLevel, JsLogger;
export 'src/module_bundle.dart' show JsModuleBundle;
export 'src/quickjs/ffi.dart'
    show JsInterruptHandle, JsInterruptReason, JsMemoryUsage, JsResourceUsage;
export 'src/quickjs/quickjs_runtime.dart'
    show JsError, JsErrorCode, JsInvokable, JsIsolateRuntime, QuickJsRuntime;
export 'src/runtime_base.dart'
    show JsRuntime, kDefaultJsMemoryLimit, kDefaultJsStackSize;
export 'src/runtime_pool.dart'
    show JsResetMode, JsRuntimePool, JsRuntimePoolConfig;
export 'src/web/web_apis.dart'
    show
        JsFetchHandler,
        JsFetchOptions,
        JsFetchRequest,
        JsFetchResponse,
        JsWebApis,
        JsWebModule;

/// Creates a same-thread [JsRuntime] backed by [QuickJsRuntime].
///
/// Each runtime owns an isolated QuickJS heap, channel registry, and Web API
/// host. For high-churn workloads prefer [JsRuntimePool], or construct
/// [QuickJsRuntime] directly when you need runtime-specific controls such as
/// `dispatch()` or `close()`.
JsRuntime createJsRuntime({
  String Function(String name)? moduleHandler,
  int? stackSize,
  Duration? callTimeout,
  JsInterruptHandle? interruptHandle,
  int? memoryLimit = kDefaultJsMemoryLimit,
  void Function(dynamic reason)? hostPromiseRejectionHandler,
  bool autoExecutePendingJobs = true,
  JsWebApis webApis = const JsWebApis(),
}) {
  return QuickJsRuntime(
    moduleHandler: moduleHandler,
    stackSize: stackSize,
    callTimeout: callTimeout,
    interruptHandle: interruptHandle,
    memoryLimit: memoryLimit,
    hostPromiseRejectionHandler: hostPromiseRejectionHandler,
    autoExecutePendingJobs: autoExecutePendingJobs,
    webApis: webApis,
  );
}
