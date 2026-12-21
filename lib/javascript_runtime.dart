@Deprecated(
  'Import package:flutter_qjs_next/flutter_qjs_next.dart instead. '
  'This file will be removed in 2.0.0.',
)
library;

export 'src/runtime_base.dart'
    show
        FlutterJsPlatformEmpty,
        JavascriptRuntime,
        JsMemoryUsage,
        JsResourceUsage,
        JsRuntime,
        kDefaultJsMemoryLimit,
        kDefaultJsStackSize,
        normalizeJsMemoryLimit;
