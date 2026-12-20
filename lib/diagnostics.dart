/// Diagnostics, profiling, and low-level native-bridge helpers for
/// `flutter_qjs_next`.
///
/// Import alongside `package:flutter_qjs_next/flutter_qjs_next.dart` when you
/// need C-heap accounting, bridge transfer counters, zero-copy TypedArray
/// buffers, manual [JsRef] lifecycle control, or runtime test probes.
library;

export 'src/quickjs/ffi.dart'
    show
        JsNativeHeapUsage,
        JsRef,
        JsTypedArrayTransfer,
        jsAllocBuffer,
        jsFreeBuffer,
        jsMemcpy,
        readBridgeStats,
        readNativeHeapUsage,
        trimNativeHeap;
export 'src/quickjs/quickjs_runtime.dart' show QuickJsRuntimeDiagnostics;
