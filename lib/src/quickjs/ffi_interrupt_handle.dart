part of 'ffi.dart';

/// Why a runtime interrupted JS execution.
enum JsInterruptReason {
  none,
  cancelled,
  wallDeadline,
  executionBudget,
  timeout,
  memoryLimit,
  stack,
}

const int _nativeReasonCancelled = 1;
const int _nativeReasonWallDeadline = 2;
const int _nativeReasonExecutionBudget = 3;
const int _nativeReasonTimeout = 4;

JsInterruptReason jsInterruptReasonFromNative(int value) {
  switch (value) {
    case _nativeReasonCancelled:
      return JsInterruptReason.cancelled;
    case _nativeReasonWallDeadline:
      return JsInterruptReason.wallDeadline;
    case _nativeReasonExecutionBudget:
      return JsInterruptReason.executionBudget;
    case _nativeReasonTimeout:
      return JsInterruptReason.timeout;
    default:
      return JsInterruptReason.none;
  }
}

final Pointer<JSInterruptHandleOpaque> Function() _jsNewInterruptHandle =
    _qjsLib
        .lookup<NativeFunction<Pointer<JSInterruptHandleOpaque> Function()>>(
          'jsNewInterruptHandle',
        )
        .asFunction(isLeaf: true);
final void Function(Pointer<JSInterruptHandleOpaque>)
_jsFreeInterruptHandle = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<JSInterruptHandleOpaque>)>>(
      'jsFreeInterruptHandle',
    )
    .asFunction(isLeaf: true);
final void Function(Pointer<JSRuntime>, Pointer<JSInterruptHandleOpaque>)
_jsSetInterruptHandle = _qjsLib
    .lookup<
      NativeFunction<
        Void Function(Pointer<JSRuntime>, Pointer<JSInterruptHandleOpaque>)
      >
    >('jsSetInterruptHandle')
    .asFunction(isLeaf: true);
final void Function(Pointer<JSInterruptHandleOpaque>)
_jsInterruptHandleCancel = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<JSInterruptHandleOpaque>)>>(
      'jsInterruptHandleCancel',
    )
    .asFunction(isLeaf: true);
final void Function(Pointer<JSInterruptHandleOpaque>)
_jsInterruptHandleExpireDeadline = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<JSInterruptHandleOpaque>)>>(
      'jsInterruptHandleExpireDeadline',
    )
    .asFunction(isLeaf: true);
final void Function(Pointer<JSInterruptHandleOpaque>, int)
_jsInterruptHandleSetDeadlineIn = _qjsLib
    .lookup<
      NativeFunction<Void Function(Pointer<JSInterruptHandleOpaque>, Int64)>
    >('jsInterruptHandleSetDeadlineIn')
    .asFunction(isLeaf: true);
final void Function(Pointer<JSInterruptHandleOpaque>, int)
_jsInterruptHandleResetBudget = _qjsLib
    .lookup<
      NativeFunction<Void Function(Pointer<JSInterruptHandleOpaque>, Int64)>
    >('jsInterruptHandleResetBudget')
    .asFunction(isLeaf: true);
final int Function(Pointer<JSInterruptHandleOpaque>)
_jsInterruptHandleReason = _qjsLib
    .lookup<NativeFunction<Int32 Function(Pointer<JSInterruptHandleOpaque>)>>(
      'jsInterruptHandleReason',
    )
    .asFunction(isLeaf: true);
final int Function(Pointer<JSRuntime>) _jsRuntimeTakeInterruptReason = _qjsLib
    .lookup<NativeFunction<Int32 Function(Pointer<JSRuntime>)>>(
      'jsRuntimeTakeInterruptReason',
    )
    .asFunction(isLeaf: true);

final Pointer<JSModuleSlotOpaque> Function() jsNewModuleSlot = _qjsLib
    .lookup<NativeFunction<Pointer<JSModuleSlotOpaque> Function()>>(
      'jsNewModuleSlot',
    )
    .asFunction(isLeaf: true);
final void Function(Pointer<JSModuleSlotOpaque>, Pointer<Uint8>, int)
_jsModuleSlotResolve = _qjsLib
    .lookup<
      NativeFunction<
        Void Function(Pointer<JSModuleSlotOpaque>, Pointer<Uint8>, Size)
      >
    >('jsModuleSlotResolve')
    .asFunction(isLeaf: true);
final void Function(Pointer<JSModuleSlotOpaque>) jsModuleSlotReject = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<JSModuleSlotOpaque>)>>(
      'jsModuleSlotReject',
    )
    .asFunction(isLeaf: true);
final Pointer<Utf8> Function(
  Pointer<JSModuleSlotOpaque>,
  Pointer<JSInterruptHandleOpaque>,
  Pointer<Int32>,
)
_jsModuleSlotWait = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<Utf8> Function(
          Pointer<JSModuleSlotOpaque>,
          Pointer<JSInterruptHandleOpaque>,
          Pointer<Int32>,
        )
      >
    >('jsModuleSlotWait')
    .asFunction();
final void Function(Pointer<Utf8>) jsFreeModuleSource = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<Utf8>)>>('jsFreeModuleSource')
    .asFunction(isLeaf: true);

void jsModuleSlotResolveString(
  Pointer<JSModuleSlotOpaque> slot,
  String source,
) {
  final bytes = utf8.encode(source);
  final buf = malloc<Uint8>(bytes.isEmpty ? 1 : bytes.length);
  try {
    if (bytes.isNotEmpty) {
      buf.asTypedList(bytes.length).setAll(0, bytes);
    }
    _jsModuleSlotResolve(slot, buf, bytes.length);
  } finally {
    malloc.free(buf);
  }
}

/// Wait on a cross-isolate module slot. Returns `(status, source)` where
/// status is `0` (resolved), `1` (rejected), or `2` (interrupted).
(int, String?) jsModuleSlotWaitString(
  Pointer<JSModuleSlotOpaque> slot,
  JsInterruptHandle? handle,
) {
  final statusPtr = calloc<Int32>();
  try {
    final handlePtr = (handle == null || handle.isDisposed)
        ? nullptr.cast<JSInterruptHandleOpaque>()
        : handle._requirePtr;
    final ptr = _jsModuleSlotWait(slot, handlePtr, statusPtr);
    final status = statusPtr.value;
    if (status != 0 || ptr.address == 0) {
      if (ptr.address != 0) jsFreeModuleSource(ptr);
      return (status, null);
    }
    try {
      return (0, ptr.toDartString());
    } finally {
      jsFreeModuleSource(ptr);
    }
  } finally {
    calloc.free(statusPtr);
  }
}

/// Consume the last native interrupt reason recorded for [rt].
JsInterruptReason jsTakeRuntimeInterruptReason(Pointer<JSRuntime> rt) =>
    jsInterruptReasonFromNative(_jsRuntimeTakeInterruptReason(rt));

final Map<Pointer<JSRuntime>, JsInterruptHandle> _attachedInterruptHandles = {};

/// Shared interrupt & resource-metrics control block passed between the host
/// isolate and a QuickJS runtime.
///
/// Create with [JsInterruptHandle.create], pass to `QuickJsRuntime(...)` or
/// `createJsRuntime(...)`, and call [dispose] after the runtime is disposed.
final class JsInterruptHandle {
  Pointer<JSInterruptHandleOpaque>? _ptr;
  final bool _owned;
  Pointer<JSRuntime>? _attachedRt;

  JsInterruptHandle._(this._ptr, this._owned);

  factory JsInterruptHandle.create() {
    final ptr = _jsNewInterruptHandle();
    if (ptr.address == 0) {
      throw StateError('Failed to allocate JSInterruptHandle');
    }
    return JsInterruptHandle._(ptr, true);
  }

  bool get isDisposed => _ptr == null;

  Pointer<JSInterruptHandleOpaque> get _requirePtr {
    final ptr = _ptr;
    if (ptr == null) throw StateError('JsInterruptHandle was disposed');
    return ptr;
  }

  /// Request cooperative interruption from any isolate.
  void cancel() => _jsInterruptHandleCancel(_requirePtr);

  /// Mark the wall deadline as expired immediately (sticky reason
  /// [JsInterruptReason.wallDeadline]).
  void expireDeadline() => _jsInterruptHandleExpireDeadline(_requirePtr);

  /// Set a wall deadline relative to now.
  ///
  /// `null` or non-positive disables the deadline. Positive sub-millisecond
  /// durations round up to 1 ms (matching `callTimeout`).
  void setDeadlineIn(Duration? delay) {
    _jsInterruptHandleSetDeadlineIn(
      _requirePtr,
      resolveCallTimeoutMs(delay) ?? 0,
    );
  }

  /// Reset cumulative JS-execution budget to [budget] (from zero).
  ///
  /// `null` or non-positive disables the budget. Positive sub-millisecond
  /// durations round up to 1 ms (matching `callTimeout`).
  void resetBudget(Duration? budget) {
    _jsInterruptHandleResetBudget(
      _requirePtr,
      resolveCallTimeoutMs(budget) ?? 0,
    );
  }

  JsInterruptReason get reason =>
      jsInterruptReasonFromNative(_jsInterruptHandleReason(_requirePtr));

  /// Read a live, non-blocking O(1) memory & CPU snapshot of the attached
  /// runtime from any isolate.
  JsResourceUsage getResourceUsage() {
    final ptr = _requirePtr;
    final out = calloc<Int64>(11);
    try {
      _jsInterruptHandleResourceUsage(ptr, out, 11);
      return JsResourceUsage._fromNativeBuffer(out);
    } finally {
      calloc.free(out);
    }
  }

  void dispose() {
    final ptr = _ptr;
    if (ptr == null) return;
    if (!_owned) {
      throw StateError('Cannot dispose a borrowed JsInterruptHandle');
    }
    final rt = _attachedRt;
    if (rt != null) {
      _attachedRt = null;
      if (identical(_attachedInterruptHandles[rt], this)) {
        _attachedInterruptHandles.remove(rt);
      }
      if (runtimeOpaques.containsKey(rt)) {
        _jsSetInterruptHandle(rt, nullptr);
      }
    }
    _ptr = null;
    _jsFreeInterruptHandle(ptr);
  }
}

/// Package-internal FFI helpers for [JsInterruptHandle].
int jsInterruptHandleAddress(JsInterruptHandle handle) =>
    handle._ptr?.address ?? 0;

JsInterruptHandle jsInterruptHandleFromAddress(int address) {
  if (address == 0) {
    throw ArgumentError.value(address, 'address', 'must not be zero');
  }
  return JsInterruptHandle._(
    Pointer<JSInterruptHandleOpaque>.fromAddress(address),
    false,
  );
}

void jsInterruptHandleAttach(JsInterruptHandle handle, Pointer<JSRuntime> rt) {
  final ptr = handle._requirePtr;
  final currentRt = handle._attachedRt;
  if (currentRt != null && currentRt != rt) {
    throw StateError(
      'JsInterruptHandle is already attached to another active QuickJsRuntime',
    );
  }
  final existingOnRt = _attachedInterruptHandles[rt];
  if (existingOnRt != null && !identical(existingOnRt, handle)) {
    if (existingOnRt._attachedRt == rt) {
      existingOnRt._attachedRt = null;
    }
  }
  _jsSetInterruptHandle(rt, ptr);
  handle._attachedRt = rt;
  _attachedInterruptHandles[rt] = handle;
}

void jsInterruptHandleDetach(Pointer<JSRuntime> rt) {
  final existing = _attachedInterruptHandles.remove(rt);
  if (existing != null && existing._attachedRt == rt) {
    existing._attachedRt = null;
  }
  if (runtimeOpaques.containsKey(rt)) {
    _jsSetInterruptHandle(rt, nullptr);
  }
}
