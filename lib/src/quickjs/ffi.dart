/*
 * @Description: ffi
 * @Author: ekibun
 * @Date: 2020-09-19 10:29:04
 * @LastEditors: ekibun
 * @LastEditTime: 2020-12-02 11:14:35
 */
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show protected;

import '../eval_mode.dart' show resolveCallTimeoutMs;

extension ListFirstWhere<T> on Iterable<T> {
  T? firstWhereOrNull(bool Function(T) test) {
    try {
      return firstWhere(test);
    } on StateError {
      return null;
    }
  }
}

/// Reference-counted base class for Dart handles backed by native QuickJS
/// values (such as [JsInvokable]).
///
/// Use [dup] and [free] to retain or release references manually, or
/// [dupRecursive] / [freeRecursive] to walk nested `List` and `Map` values.
abstract class JsRef {
  int _refCount = 0;
  int? _runtimeRefId;

  void dup() {
    _refCount++;
  }

  void free() {
    _refCount--;
    if (_refCount < 0) destroy();
  }

  /// Releases the underlying native resource once the reference count drops
  /// below zero. Subclass hook — external callers should use `dispose()` or
  /// [free] instead of calling this directly.
  @protected
  void destroy();

  static void freeRecursive(dynamic obj) {
    // Static tear-offs are canonical constants (no closure per call).
    _callRecursive(obj, _freeRef);
  }

  static void dupRecursive(dynamic obj) {
    _callRecursive(obj, _dupRef);
  }

  static void _freeRef(JsRef ref) => ref.free();
  static void _dupRef(JsRef ref) => ref.dup();

  static void _callRecursive(
    dynamic obj,
    void Function(JsRef) cb, [
    Set<Object>? cache,
  ]) {
    if (obj == null ||
        obj is num ||
        obj is bool ||
        obj is String ||
        obj is TypedData) {
      return;
    }
    if (obj is JsRef) {
      if (cache != null && !cache.add(obj)) return;
      cb(obj);
      return;
    }
    if (obj is List) {
      if (cache == null && _flatListFastPath(obj, cb)) return;
      cache ??= Set<Object>.identity();
      if (!cache.add(obj)) return;
      final len = obj.length;
      for (var i = 0; i < len; i++) {
        _callRecursive(obj[i], cb, cache);
      }
      return;
    }
    if (obj is Map) {
      cache ??= Set<Object>.identity();
      if (!cache.add(obj)) return;
      for (final value in obj.values) {
        _callRecursive(value, cb, cache);
      }
    }
  }
}

/// Fast path for the overwhelmingly common top-level case of [JsRef]
/// recursion (host-callback argument lists of primitives): when [list] holds
/// no nested List/Map and at most one [JsRef], no element can be visited twice,
/// so the identity `Set` used for cycle/duplicate suppression is unnecessary.
/// Returns false (having touched nothing) when the general path is needed.
bool _flatListFastPath(List list, void Function(JsRef) cb) {
  final len = list.length;
  JsRef? single;
  for (var i = 0; i < len; i++) {
    final e = list[i];
    if (e == null || e is num || e is bool || e is String || e is TypedData) {
      continue;
    }
    if (e is JsRef) {
      if (single != null) return false;
      single = e;
      continue;
    }
    if (e is List || e is Map) return false;
  }
  if (single != null) cb(single);
  return true;
}

/// Package-internal accessor for [JsRef]'s runtime table id.
int? jsRefRuntimeId(JsRef ref) => ref._runtimeRefId;

abstract class JSRefLeakable {}

/// Package-internal eval flag constants.
const int kJsEvalFlagGlobal = 0 << 0;
const int kJsEvalFlagModule = 1 << 0;

class JSChannelType {
  static const METHON = 0;
  static const MODULE = 1;
  static const PROMISE_TRACK = 2;
  static const FREE_OBJECT = 3;
}

class JSProp {
  static const CONFIGURABLE = (1 << 0);
  static const WRITABLE = (1 << 1);
  static const ENUMERABLE = (1 << 2);
  static const C_W_E = (CONFIGURABLE | WRITABLE | ENUMERABLE);
}

/// Flags for [jsGetOwnPropertyNames] (`JS_GPN_*`).
class JSGPN {
  static const STRING_MASK = (1 << 0);
  static const SYMBOL_MASK = (1 << 1);
  static const PRIVATE_MASK = (1 << 2);
  static const ENUM_ONLY = (1 << 4);
}

class JSTag {
  static const FIRST = -9; /* first negative tag */
  static const BIG_INT = -9;
  static const SYMBOL = -8;
  static const STRING = -7;
  static const STRING_ROPE = -6; /* string concatenation result */
  static const MODULE = -3; /* used internally */
  static const FUNCTION_BYTECODE = -2; /* used internally */
  static const OBJECT = -1;

  static const INT = 0;
  static const BOOL = 1;
  static const NULL = 2;
  static const UNDEFINED = 3;
  static const UNINITIALIZED = 4;
  static const CATCH_OFFSET = 5;
  static const EXCEPTION = 6;
  static const SHORT_BIG_INT = 7;
  static const FLOAT64 = 8;
}

abstract base class JSValue extends Opaque {}

abstract base class JSContext extends Opaque {}

abstract base class JSRuntime extends Opaque {}

abstract base class JSPropertyEnum extends Opaque {}

abstract base class JSInterruptHandleOpaque extends Opaque {}

abstract base class JSModuleSlotOpaque extends Opaque {}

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
final void Function(Pointer<JSInterruptHandleOpaque>, Pointer<Int64>, int)
_jsInterruptHandleResourceUsage = _qjsLib
    .lookup<
      NativeFunction<
        Void Function(Pointer<JSInterruptHandleOpaque>, Pointer<Int64>, Int32)
      >
    >('jsInterruptHandleResourceUsage')
    .asFunction(isLeaf: true);
final void Function(Pointer<JSRuntime>, Pointer<Int64>, int)
_jsRuntimeResourceUsage = _qjsLib
    .lookup<
      NativeFunction<Void Function(Pointer<JSRuntime>, Pointer<Int64>, Int32)>
    >('jsRuntimeResourceUsage')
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

/// Live, per-container memory and CPU resource snapshot for one QuickJS runtime.
///
/// Unlike [JsMemoryUsage] (which walks the full QuickJS heap on the engine
/// thread), this snapshot reads O(1) counters updated directly by the runtime's
/// allocator and execution windows. For `JsIsolateRuntime`, calling
/// `getResourceUsage()` does not queue behind running JS or pending awaits.
final class JsResourceUsage {
  /// Current bytes held by QuickJS's runtime allocator (checked against
  /// [mallocLimit]).
  final int mallocBytes;

  /// Configured QuickJS heap limit in bytes (`0` means unlimited).
  final int mallocLimit;

  /// High-water mark of [mallocBytes] observed for this runtime.
  final int peakMallocBytes;

  /// Current number of live allocations in QuickJS's runtime allocator.
  final int mallocCount;

  /// Live bytes held by externally owned `ArrayBuffer` / `TypedArray` buffers
  /// transferred into this runtime (`jsNewArrayBufferOwned` /
  /// `jsNewTypedArrayOwned`).
  final int externalOwnedBytes;

  /// High-water mark of [externalOwnedBytes] observed for this runtime.
  final int peakExternalOwnedBytes;

  /// Cumulative OS thread CPU time consumed during active JS calls on this
  /// runtime (`CLOCK_THREAD_CPUTIME_ID` on POSIX, `GetThreadTimes` on Windows).
  ///
  /// Sleeping or waiting on host Futures does not accumulate CPU time. During
  /// tight loops, QuickJS interrupt polls flush incremental CPU time so the
  /// host can observe live CPU growth even before the call returns.
  final Duration cpuTime;

  /// Cumulative monotonic wall-clock time spent inside active JS calls
  /// (including the currently executing call if [isExecuting] is true).
  final Duration activeWallTime;

  /// Whether the runtime is currently inside an active JS execution window.
  final bool isExecuting;

  /// Total number of outermost JS execution windows entered.
  final int evalCount;

  /// Total number of QuickJS interrupt polls executed on this runtime.
  final int interruptPollCount;

  const JsResourceUsage({
    required this.mallocBytes,
    required this.mallocLimit,
    required this.peakMallocBytes,
    required this.mallocCount,
    required this.externalOwnedBytes,
    required this.peakExternalOwnedBytes,
    required this.cpuTime,
    required this.activeWallTime,
    required this.isExecuting,
    required this.evalCount,
    required this.interruptPollCount,
  });

  /// Combined live native bytes tracked for this container
  /// ([mallocBytes] + [externalOwnedBytes]).
  int get totalTrackedBytes => mallocBytes + externalOwnedBytes;

  Map<String, Object> toMap() => {
    'mallocBytes': mallocBytes,
    'mallocLimit': mallocLimit,
    'peakMallocBytes': peakMallocBytes,
    'mallocCount': mallocCount,
    'externalOwnedBytes': externalOwnedBytes,
    'peakExternalOwnedBytes': peakExternalOwnedBytes,
    'totalTrackedBytes': totalTrackedBytes,
    'cpuTimeMicros': cpuTime.inMicroseconds,
    'activeWallTimeMicros': activeWallTime.inMicroseconds,
    'isExecuting': isExecuting,
    'evalCount': evalCount,
    'interruptPollCount': interruptPollCount,
  };

  factory JsResourceUsage.fromMap(Map<dynamic, dynamic> map) {
    int readInt(String key) => (map[key] as num?)?.toInt() ?? 0;
    return JsResourceUsage(
      mallocBytes: readInt('mallocBytes'),
      mallocLimit: readInt('mallocLimit'),
      peakMallocBytes: readInt('peakMallocBytes'),
      mallocCount: readInt('mallocCount'),
      externalOwnedBytes: readInt('externalOwnedBytes'),
      peakExternalOwnedBytes: readInt('peakExternalOwnedBytes'),
      cpuTime: Duration(microseconds: readInt('cpuTimeMicros')),
      activeWallTime: Duration(microseconds: readInt('activeWallTimeMicros')),
      isExecuting: map['isExecuting'] == true,
      evalCount: readInt('evalCount'),
      interruptPollCount: readInt('interruptPollCount'),
    );
  }

  static JsResourceUsage _fromNativeBuffer(Pointer<Int64> out) =>
      JsResourceUsage(
        mallocBytes: out[0],
        mallocLimit: out[1],
        peakMallocBytes: out[2],
        mallocCount: out[3],
        externalOwnedBytes: out[4],
        peakExternalOwnedBytes: out[5],
        cpuTime: Duration(microseconds: out[6]),
        activeWallTime: Duration(microseconds: out[7]),
        isExecuting: out[8] != 0,
        evalCount: out[9],
        interruptPollCount: out[10],
      );

  @override
  String toString() =>
      'JsResourceUsage(malloc=$mallocBytes, peak=$peakMallocBytes, '
      'external=$externalOwnedBytes, cpu=${cpuTime.inMicroseconds}us, '
      'wall=${activeWallTime.inMicroseconds}us, executing=$isExecuting)';
}

JsResourceUsage jsRuntimeResourceUsage(Pointer<JSRuntime> rt) {
  final out = calloc<Int64>(11);
  try {
    _jsRuntimeResourceUsage(rt, out, 11);
    return JsResourceUsage._fromNativeBuffer(out);
  } finally {
    calloc.free(out);
  }
}

/// Fast, allocation-free read of `mallocBytes + externalOwnedBytes` for [rt].
/// Leaf-only and non-reentrant.
int jsRuntimeTrackedBytes(Pointer<JSRuntime> rt) {
  final out = _scratch.resourceUsageOut;
  _jsRuntimeResourceUsage(rt, out, 11);
  return out[0] + out[4];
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

final DynamicLibrary _qjsLib = _openQuickJsLibrary();

/// Exports that only exist in native builds matching this Dart code. Flutter
/// tests load a prebuilt plugin and never rebuild it, so a stale library would
/// otherwise only surface as a masked `JsError` deep inside value conversion.
const List<String> _requiredNativeSymbols = [
  'jsBeginCall',
  'jsEndCall',
  'jsNewWebNatives',
  'jsSetStripInfo',
  'jsGetStripInfo',
  'jsCompile',
  'jsCompileLen',
  'jsReadModuleBytecode',
  'jsTrimNativeHeap',
  'jsNativeHeapUsage',
  'jsNewRuntimeEx',
  'jsSecureZero',
  'jsHasCustomCodec',
  'jsRegisterCustomModule',
  'jsNewInterruptHandle',
  'jsFreeInterruptHandle',
  'jsSetInterruptHandle',
  'jsInterruptHandleCancel',
  'jsInterruptHandleExpireDeadline',
  'jsInterruptHandleSetDeadlineIn',
  'jsInterruptHandleResetBudget',
  'jsInterruptHandleReason',
  'jsRuntimeTakeInterruptReason',
  'jsInterruptHandleResourceUsage',
  'jsRuntimeResourceUsage',
  'jsNewModuleSlot',
  'jsModuleSlotResolve',
  'jsModuleSlotReject',
  'jsModuleSlotWait',
  'jsFreeModuleSource',
  'jsLibcAlloc',
  'jsLibcFree',
  'jsFreeBuffer',
  'jsAllocPooledBuffer',
  'jsFreePooledBuffer',
  'jsReleaseExternalBuffer',
  'jsReleaseRawBuffer',
  'jsEvalJson',
  'jsEvalJsonFast',
  'jsSetGlobalProperty',
  'jsInspectObject',
  'jsRuntimeFreedCountPtr',
  'jsDrainFreedDartObjects',
  'jsNewStringLatin1',
  'jsNewStringUtf16',
  'jsGetStringRaw',
  'jsEvalFast',
  'jsCallFast',
  'jsExecutePendingJobs',
];

DynamicLibrary _checkNativeAbi(DynamicLibrary library, String origin) {
  for (final symbol in _requiredNativeSymbols) {
    try {
      library.lookup<NativeFunction<Void Function()>>(symbol);
    } on ArgumentError {
      throw StateError(
        'flutter_qjs_next native library is stale ($origin): missing '
        '$symbol. Rebuild it (from example/: flutter build linux --debug) or '
        'point FLUTTER_QJS_NEXT_LIBRARY at a matching build.',
      );
    }
  }
  return library;
}

DynamicLibrary _openQuickJsLibrary() {
  // Prefer FLUTTER_QJS_NEXT_LIBRARY; legacy FLUTTER_QJS_ES2023_LIBRARY still accepted.
  final explicitPath =
      Platform.environment['FLUTTER_QJS_NEXT_LIBRARY'] ??
      Platform.environment['FLUTTER_QJS_ES2023_LIBRARY'];
  if (explicitPath != null && explicitPath.isNotEmpty) {
    return _checkNativeAbi(DynamicLibrary.open(explicitPath), explicitPath);
  }
  if (Platform.isWindows) {
    return _checkNativeAbi(
      DynamicLibrary.open('flutter_qjs_next_plugin.dll'),
      'flutter_qjs_next_plugin.dll',
    );
  }
  if (Platform.isAndroid) {
    return _checkNativeAbi(
      DynamicLibrary.open('libflutter_qjs_next.so'),
      'libflutter_qjs_next.so',
    );
  }
  const isFlutterTest = bool.fromEnvironment('FLUTTER_TEST');
  if (Platform.isLinux &&
      (isFlutterTest || Platform.environment['FLUTTER_TEST'] == 'true')) {
    final candidates = [
      'libflutter_qjs_next_plugin.so',
      'build/linux/x64/debug/bundle/lib/libflutter_qjs_next_plugin.so',
      'build/linux/x64/release/bundle/lib/libflutter_qjs_next_plugin.so',
      '../example/build/linux/x64/debug/bundle/lib/libflutter_qjs_next_plugin.so',
      '../example/build/linux/x64/release/bundle/lib/libflutter_qjs_next_plugin.so',
      'example/build/linux/x64/debug/bundle/lib/libflutter_qjs_next_plugin.so',
      'example/build/linux/x64/release/bundle/lib/libflutter_qjs_next_plugin.so',
      'example/build/linux/x64/debug/plugins/flutter_qjs_next/libflutter_qjs_next_plugin.so',
      'example/build/linux/x64/release/plugins/flutter_qjs_next/libflutter_qjs_next_plugin.so',
      '../example/build/linux/x64/debug/plugins/flutter_qjs_next/libflutter_qjs_next_plugin.so',
      '../example/build/linux/x64/release/plugins/flutter_qjs_next/libflutter_qjs_next_plugin.so',
    ];
    StateError? staleError;
    for (final path in candidates) {
      if (!path.startsWith('lib') && !File(path).existsSync()) continue;
      final DynamicLibrary library;
      try {
        library = DynamicLibrary.open(path);
      } catch (_) {
        continue;
      }
      try {
        return _checkNativeAbi(library, path);
      } on StateError catch (error) {
        staleError ??= error;
      }
    }
    if (staleError != null) throw staleError;
    throw StateError(
      'Unable to load flutter_qjs_next native library for Flutter tests. '
      'Build the Linux example first or set FLUTTER_QJS_NEXT_LIBRARY to the '
      'absolute path of libflutter_qjs_next_plugin.so.',
    );
  }
  return DynamicLibrary.process();
}

/// DLLEXPORT JSValue *jsThrow(JSContext *ctx, JSValue *obj)
final Pointer<JSValue> Function(Pointer<JSContext> ctx, Pointer<JSValue> obj)
jsThrow = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(Pointer<JSContext>, Pointer<JSValue>)
      >
    >('jsThrow')
    .asFunction(isLeaf: true);

/// JSValue *jsEXCEPTION()
final Pointer<JSValue> Function() jsEXCEPTION = _qjsLib
    .lookup<NativeFunction<Pointer<JSValue> Function()>>('jsEXCEPTION')
    .asFunction(isLeaf: true);

/// JSValue *jsUNDEFINED()
final Pointer<JSValue> Function() jsUNDEFINED = _qjsLib
    .lookup<NativeFunction<Pointer<JSValue> Function()>>('jsUNDEFINED')
    .asFunction(isLeaf: true);

/// int32_t *jsRuntimeFreedCountPtr(JSRuntime *rt)
final Pointer<Int32> Function(Pointer<JSRuntime>) _jsRuntimeFreedCountPtr =
    _qjsLib
        .lookup<NativeFunction<Pointer<Int32> Function(Pointer<JSRuntime>)>>(
          'jsRuntimeFreedCountPtr',
        )
        .asFunction(isLeaf: true);

/// size_t jsDrainFreedDartObjects(JSRuntime *rt, uintptr_t *out, size_t cap)
final int Function(Pointer<JSRuntime>, Pointer<IntPtr>, int)
_jsDrainFreedDartObjects = _qjsLib
    .lookup<
      NativeFunction<Size Function(Pointer<JSRuntime>, Pointer<IntPtr>, Size)>
    >('jsDrainFreedDartObjects')
    .asFunction(isLeaf: true);

/// void *jsLibcAlloc(size_t size) — plugin CRT malloc for cross-DLL handoffs.
final Pointer<Void> Function(int size) jsLibcAlloc = _qjsLib
    .lookup<NativeFunction<Pointer<Void> Function(Size)>>('jsLibcAlloc')
    .asFunction(isLeaf: true);

/// void jsLibcFree(void *ptr) — plugin CRT free for cross-DLL handoffs.
final void Function(Pointer<Void> ptr) jsLibcFree = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<Void>)>>('jsLibcFree')
    .asFunction(isLeaf: true);

/// NativeFinalizerFunction pointer to plugin CRT `free`.
final Pointer<NativeFinalizerFunction> jsLibcFreeFinalizer = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<Void>)>>('jsLibcFree');

final NativeFinalizer _libcBufFinalizer = NativeFinalizer(jsLibcFreeFinalizer);

/// Native buffer allocated via [jsLibcAlloc] and freed either deterministically
/// via [dispose] or automatically by Dart GC / isolate shutdown via
/// [NativeFinalizer].
final class _ManagedNativeBuf implements Finalizable {
  Pointer<Void> _ptr;
  final int byteLength;

  _ManagedNativeBuf(this.byteLength) : _ptr = jsLibcAlloc(byteLength) {
    if (_ptr.address == 0) {
      throw StateError(
        'Out of memory allocating native scratch ($byteLength bytes)',
      );
    }
    _libcBufFinalizer.attach(
      this,
      _ptr,
      detach: this,
      externalSize: byteLength,
    );
  }

  Pointer<Void> get ptr => _ptr;

  void dispose() {
    final p = _ptr;
    if (p.address == 0) return;
    _ptr = nullptr;
    _libcBufFinalizer.detach(this);
    jsLibcFree(p);
  }
}

const int _kFreedDrainCap = 64;
const int _kEvalScratchBytes = 8192;
const int _kStrScratchBytes = 4096;

/// Consolidated isolate-local native scratch buffers backed by one managed
/// CRT allocation so worker isolates release all scratch deterministically on
/// exit (and via [NativeFinalizer] if terminated abruptly).
final class _IsolateNativeScratch {
  static const int _freedDrainOff = 0; // 64 * 8 = 512
  static const int _objectInfoOff = 512; // 8 * 8 = 64
  static const int _resourceUsageOff = 576; // 11 * 8 = 88
  static const int _rawStrLenOff = 664; // 8
  static const int _rawStrIsWideOff = 672; // 8
  static const int _rawStrOwnedOff = 680; // 8
  static const int _cStringLenOff = 688; // 8
  static const int _pendingJobsErrOff = 696; // 8
  static const int _zeroedPrefixBytes = 704;
  static const int _strScratchOff = 704; // 4096
  static const int _evalScratchOff = 4800; // 8192
  static const int _totalBytes = _evalScratchOff + _kEvalScratchBytes;

  final _ManagedNativeBuf _buf;
  late final Pointer<IntPtr> freedDrainBuf;
  late final Pointer<Int64> jsObjectInfoOut;
  late final Int64List jsObjectInfoView;
  late final Pointer<Int64> resourceUsageOut;
  late final Pointer<Uint32> rawStrLenOut;
  late final Pointer<Int32> rawStrIsWideOut;
  late final Pointer<Pointer<JSValue>> rawStrOwnedOut;
  late final Pointer<IntPtr> cStringLength;
  late final Pointer<Int32> pendingJobsErrorOut;
  late final Pointer<Uint8> strScratchPtr;
  late final Uint8List strScratchU8;
  late final Uint16List strScratchU16;
  late final Pointer<Uint8> evalScratchPtr;
  late final Uint8List evalScratchView;

  _IsolateNativeScratch() : _buf = _ManagedNativeBuf(_totalBytes) {
    final base = _buf.ptr.cast<Uint8>();
    base.asTypedList(_zeroedPrefixBytes).fillRange(0, _zeroedPrefixBytes, 0);
    freedDrainBuf = (base + _freedDrainOff).cast<IntPtr>();
    jsObjectInfoOut = (base + _objectInfoOff).cast<Int64>();
    jsObjectInfoView = jsObjectInfoOut.asTypedList(8);
    resourceUsageOut = (base + _resourceUsageOff).cast<Int64>();
    rawStrLenOut = (base + _rawStrLenOff).cast<Uint32>();
    rawStrIsWideOut = (base + _rawStrIsWideOff).cast<Int32>();
    rawStrOwnedOut = (base + _rawStrOwnedOff).cast<Pointer<JSValue>>();
    cStringLength = (base + _cStringLenOff).cast<IntPtr>();
    pendingJobsErrorOut = (base + _pendingJobsErrOff).cast<Int32>();
    strScratchPtr = base + _strScratchOff;
    strScratchU8 = strScratchPtr.asTypedList(_kStrScratchBytes);
    strScratchU16 = strScratchPtr.cast<Uint16>().asTypedList(
      _kStrScratchBytes ~/ 2,
    );
    evalScratchPtr = base + _evalScratchOff;
    evalScratchView = evalScratchPtr.asTypedList(_kEvalScratchBytes);
  }

  void dispose() => _buf.dispose();
}

_IsolateNativeScratch? _isolateScratch;
_IsolateNativeScratch get _scratch =>
    _isolateScratch ??= _IsolateNativeScratch();

/// Releases all isolate-local native scratch buffers (including [FastBridgeFrame]
/// pools) when not currently borrowed. Safe to call on worker isolate teardown;
/// subsequent calls lazily re-allocate if needed.
void releaseIsolateNativeScratch() {
  if (!_evalScratchInUse &&
      !_freedDrainBufInUse &&
      !_pendingJobsErrorOutInUse) {
    _isolateScratch?.dispose();
    _isolateScratch = null;
  }
  if (_fastFrameDepth == 0 && _fastFrames.isNotEmpty) {
    for (final frame in _fastFrames) {
      frame._dispose();
    }
    _fastFrames.clear();
  }
}

bool _freedDrainBufInUse = false;

/// Drains deferred native `DartObject` finalizers queued on [rt].
///
/// Checking when the queue is empty is a single native memory load with zero
/// FFI overhead.
void drainFreedDartObjects(Pointer<JSRuntime> rt, [RuntimeOpaque? opaque]) {
  final op = opaque ?? runtimeOpaques[rt];
  if (op == null || op.drainingFreedDartObjects) return;
  final countPtr = op.freedCountPtr;
  if (countPtr.address == 0 || countPtr.value == 0) return;
  op.drainingFreedDartObjects = true;
  final useSharedBuf = !_freedDrainBufInUse;
  final Pointer<IntPtr> drainBuf;
  if (useSharedBuf) {
    _freedDrainBufInUse = true;
    drainBuf = _scratch.freedDrainBuf;
  } else {
    drainBuf = malloc<IntPtr>(_kFreedDrainCap);
  }
  try {
    while (countPtr.value > 0) {
      final n = _jsDrainFreedDartObjects(rt, drainBuf, _kFreedDrainCap);
      if (n == 0) break;
      for (var i = 0; i < n; i++) {
        try {
          op.refById(drainBuf[i])?.free();
        } catch (_) {}
      }
    }
  } finally {
    if (useSharedBuf) {
      _freedDrainBufInUse = false;
    } else {
      malloc.free(drainBuf);
    }
    op.drainingFreedDartObjects = false;
  }
}

typedef _JSChannel =
    Pointer<JSValue> Function(
      Pointer<JSContext> ctx,
      int method,
      Pointer<JSValue> argv,
    );
typedef _JSChannelNative =
    Pointer<JSValue> Function(
      Pointer<JSContext> ctx,
      IntPtr method,
      Pointer<JSValue> argv,
    );

/// JSRuntime *jsNewRuntime(JSChannel channel)
final Pointer<JSRuntime> Function(
  Pointer<NativeFunction<_JSChannelNative>>,
  int,
)
_jsNewRuntime = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSRuntime> Function(
          Pointer<NativeFunction<_JSChannelNative>>,
          Int64,
        )
      >
    >('jsNewRuntime')
    .asFunction();

class RuntimeOpaque {
  final _JSChannel _channel;
  final Map<int, JsRef> _ref = <int, JsRef>{};
  int _nextRefId = 1;
  bool eventLoopActive = false;

  /// True while a wake-up message for the [dispatch] loop is in flight, so
  /// bursts of evals/calls post at most one message per drain.
  bool drainScheduled = false;
  int activeCallDepth = 0;
  bool drainingFreedDartObjects = false;
  void Function(JsInterruptReason reason)? onNativeInterrupt;
  ReceivePort? port;
  final int? memoryLimit;
  final Pointer<Int32> freedCountPtr;
  int? _dartObjectClassId;
  RuntimeOpaque(this._channel, this.port, this.memoryLimit, this.freedCountPtr);

  int? get dartObjectClassId => _dartObjectClassId;

  int addRef(JsRef ref) {
    final id = _nextRefId++;
    ref._runtimeRefId = id;
    _ref[id] = ref;
    return id;
  }

  bool removeRef(JsRef ref) {
    final id = ref._runtimeRefId;
    if (id == null) return false;
    ref._runtimeRefId = null;
    return _ref.remove(id) != null;
  }

  JsRef? getRef(bool Function(JsRef ref) test) {
    for (final ref in _ref.values) {
      if (test(ref)) return ref;
    }
    return null;
  }

  JsRef? refById(int id) => _ref[id];
}

/// Wakes a running `dispatch()` loop when there is native work to drain
/// ([pending]: Promise jobs or deferred DartObject finalizers). Coalesced:
/// at most one message is queued until the loop processes it, and nothing is
/// posted when there is nothing to do.
void wakeEventLoop(RuntimeOpaque? opaque, bool pending) {
  if (!pending || opaque == null || !opaque.eventLoopActive) return;
  if (opaque.drainScheduled) return;
  final port = opaque.port;
  if (port == null) return;
  opaque.drainScheduled = true;
  port.sendPort.send(#drain);
}

/// Whether [rt] has Promise jobs or deferred DartObject finalizers queued.
bool hasNativeWork(Pointer<JSRuntime> rt, RuntimeOpaque? opaque) {
  if (opaque == null || !opaque.eventLoopActive) return false;
  final countPtr = opaque.freedCountPtr;
  if (countPtr.address != 0 && countPtr.value != 0) return true;
  return jsIsJobPending(rt) != 0;
}

int jsRuntimeReferenceCount(Pointer<JSRuntime> rt) {
  final opaque = runtimeOpaques[rt];
  if (opaque == null) return 0;
  drainFreedDartObjects(rt, opaque);
  return opaque._ref.length;
}

late final compileFn = _compile
    .asFunction<
      Pointer<Uint8> Function(
        Pointer<JSContext>,
        Pointer<Char>,
        Pointer<Char>,
        Pointer<IntPtr>,
      )
    >();
late final _compile = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<Uint8> Function(
          Pointer<JSContext>,
          Pointer<Char>,
          Pointer<Char>,
          Pointer<IntPtr>,
        )
      >
    >('CompileScript');

/// DLLEXPORT uint8_t *jsCompile(JSContext *, const char *script,
///     const char *fileName, int32_t eval_flags, size_t *lengthPtr)
late final compileWithFlagsFn = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<Uint8> Function(
          Pointer<JSContext>,
          Pointer<Char>,
          Pointer<Char>,
          Int32,
          Pointer<IntPtr>,
        )
      >
    >('jsCompile')
    .asFunction<
      Pointer<Uint8> Function(
        Pointer<JSContext>,
        Pointer<Char>,
        Pointer<Char>,
        int,
        Pointer<IntPtr>,
      )
    >();

/// DLLEXPORT uint8_t *jsCompileLen(JSContext *, const char *script,
///     size_t script_len, const char *fileName, int32_t eval_flags,
///     size_t *lengthPtr)
late final compileWithFlagsLenFn = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<Uint8> Function(
          Pointer<JSContext>,
          Pointer<Uint8>,
          Size,
          Pointer<Char>,
          Int32,
          Pointer<IntPtr>,
        )
      >
    >('jsCompileLen')
    .asFunction<
      Pointer<Uint8> Function(
        Pointer<JSContext>,
        Pointer<Uint8>,
        int,
        Pointer<Char>,
        int,
        Pointer<IntPtr>,
      )
    >();

/// DLLEXPORT int32_t jsReadModuleBytecode(JSContext *, size_t, uint8_t *, int32_t)
late final readModuleBytecodeFn = _qjsLib
    .lookup<
      NativeFunction<
        Int32 Function(Pointer<JSContext>, Size, Pointer<Uint8>, Int32)
      >
    >('jsReadModuleBytecode')
    .asFunction<int Function(Pointer<JSContext>, int, Pointer<Uint8>, int)>();

late final evaluateBytecodeFn = _evaluateBytecode
    .asFunction<
      Pointer<JSValue> Function(Pointer<JSContext>, int, Pointer<Uint8>)
    >();
late final _evaluateBytecode = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(Pointer<JSContext>, Size, Pointer<Uint8>)
      >
    >('EvaluateBytecode');

final Map<Pointer<JSRuntime>, RuntimeOpaque> runtimeOpaques = Map();

/// Context-address → [RuntimeOpaque] lookup with a 1-entry inline cache so hot
/// callbacks and helpers avoid a `jsGetRuntime(ctx)` FFI call + map lookup.
final Map<int, RuntimeOpaque> _contextOpaques = <int, RuntimeOpaque>{};
int _lastCtxAddr = 0;
RuntimeOpaque? _lastCtxOpaque;

RuntimeOpaque? runtimeOpaqueForContext(Pointer<JSContext> ctx) {
  final addr = ctx.address;
  if (addr == _lastCtxAddr) return _lastCtxOpaque;
  final op = _contextOpaques[addr] ?? runtimeOpaques[jsGetRuntime(ctx)];
  if (op != null) {
    _lastCtxAddr = addr;
    _lastCtxOpaque = op;
  }
  return op;
}

Pointer<JSValue> channelDispacher(
  Pointer<JSContext> ctx,
  int type,
  Pointer<JSValue> argv,
) {
  final RuntimeOpaque? runtimeOpaque;
  if (type == JSChannelType.FREE_OBJECT) {
    runtimeOpaque = runtimeOpaques[ctx.cast<JSRuntime>()];
  } else {
    runtimeOpaque = runtimeOpaqueForContext(ctx);
  }

  assert(
    runtimeOpaque != null,
    'The requested runtime opaque does not exist: $ctx',
  );

  return runtimeOpaque!._channel(ctx, type, argv);
}

Pointer<JSRuntime> jsNewRuntime(
  _JSChannel callback,
  int timeout,
  ReceivePort? port, {
  int? memoryLimit,
}) {
  final rt = _jsNewRuntime(Pointer.fromFunction(channelDispacher), timeout);
  if (rt.address == 0) {
    throw StateError('Out of memory allocating JSRuntime');
  }
  runtimeOpaques[rt] = RuntimeOpaque(
    callback,
    port,
    memoryLimit,
    _jsRuntimeFreedCountPtr(rt),
  );
  return rt;
}

/// DLLEXPORT void jsSetMaxStackSize(JSRuntime *rt, size_t stack_size)
final void Function(Pointer<JSRuntime>, int) jsSetMaxStackSize = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<JSRuntime>, IntPtr)>>(
      'jsSetMaxStackSize',
    )
    .asFunction(isLeaf: true);

/// DLLEXPORT void jsSetMemoryLimit(JSRuntime *rt, size_t limit);
final void Function(Pointer<JSRuntime>, int) jsSetMemoryLimit = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<JSRuntime>, IntPtr)>>(
      'jsSetMemoryLimit',
    )
    .asFunction(isLeaf: true);

/// DLLEXPORT int32_t jsIsJobPending(JSRuntime *rt)
final int Function(Pointer<JSRuntime>) jsIsJobPending = _qjsLib
    .lookup<NativeFunction<Int32 Function(Pointer<JSRuntime>)>>(
      'jsIsJobPending',
    )
    .asFunction(isLeaf: true);

/// DLLEXPORT void jsRunGC(JSRuntime *rt)
final void Function(Pointer<JSRuntime>) jsRunGC = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<JSRuntime>)>>('jsRunGC')
    .asFunction(isLeaf: true);

final int Function() _jsTrimNativeHeap = _qjsLib
    .lookup<NativeFunction<Int32 Function()>>('jsTrimNativeHeap')
    .asFunction(isLeaf: true);

/// Ask the C allocator to return free pages to the OS, and report whether it
/// released anything. Unsupported allocators return `false`.
///
/// Churning QuickJS engines (`dispose`, `JsRuntime.hardReset`) frees
/// thousands of small blocks whose pages the allocator keeps for reuse, so
/// process RSS stays high while the live heap is tiny. This is the lever for
/// giving those pages back; see `doc/wiki/guides/soak-rss-analysis.md`.
bool trimNativeHeap() => _jsTrimNativeHeap() != 0;

final void Function(Pointer<Int64>, int) _jsNativeHeapUsage = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<Int64>, Int32)>>(
      'jsNativeHeapUsage',
    )
    .asFunction(isLeaf: true);

/// C heap accounting: what the allocator holds vs what is actually live.
///
/// A growing [arenaBytes] with a flat [inUseBytes] is allocator residency or
/// fragmentation, not a leak. All fields are 0 where the platform allocator has
/// no equivalent (currently: everything but glibc ≥ 2.33).
final class JsNativeHeapUsage {
  const JsNativeHeapUsage({
    required this.arenaBytes,
    required this.inUseBytes,
    required this.freeBytes,
    required this.mmappedBytes,
  });

  /// Total bytes the allocator obtained from the OS for its main arena.
  final int arenaBytes;

  /// Bytes handed out and not yet freed.
  final int inUseBytes;

  /// Bytes free inside the arena — held by the process, unused by the program.
  final int freeBytes;

  /// Bytes in blocks the allocator mapped separately (returned to the OS on
  /// free, so they do not accumulate).
  final int mmappedBytes;

  bool get isSupported => arenaBytes != 0 || mmappedBytes != 0;

  Map<String, int> toJson() => <String, int>{
    'arena': arenaBytes,
    'inUse': inUseBytes,
    'free': freeBytes,
    'mmapped': mmappedBytes,
  };

  @override
  String toString() =>
      'JsNativeHeapUsage(arena=$arenaBytes, inUse=$inUseBytes, '
      'free=$freeBytes, mmapped=$mmappedBytes)';
}

/// Snapshot of [JsNativeHeapUsage] for the whole process.
JsNativeHeapUsage readNativeHeapUsage() {
  final out = calloc<Int64>(4);
  try {
    _jsNativeHeapUsage(out, 4);
    return JsNativeHeapUsage(
      arenaBytes: out[0],
      inUseBytes: out[1],
      freeBytes: out[2],
      mmappedBytes: out[3],
    );
  } finally {
    calloc.free(out);
  }
}

/// DLLEXPORT void jsComputeMemoryUsage(JSRuntime *rt, int64_t *out, int32_t n)
final void Function(Pointer<JSRuntime>, Pointer<Int64>, int)
_jsComputeMemoryUsage = _qjsLib
    .lookup<
      NativeFunction<Void Function(Pointer<JSRuntime>, Pointer<Int64>, Int32)>
    >('jsComputeMemoryUsage')
    .asFunction(isLeaf: true);

/// Snapshot of QuickJS `JSMemoryUsage` fields used for monitoring.
final class JsMemoryUsage {
  final int mallocSize;
  final int mallocLimit;
  final int memoryUsedSize;
  final int mallocCount;
  final int memoryUsedCount;
  final int atomCount;
  final int atomSize;
  final int strCount;
  final int strSize;
  final int objCount;
  final int objSize;
  final int propCount;
  final int propSize;
  final int shapeCount;
  final int shapeSize;
  final int jsFuncCount;
  final int jsFuncSize;
  final int jsFuncCodeSize;
  final int jsFuncPc2lineCount;
  final int jsFuncPc2lineSize;
  final int cFuncCount;
  final int arrayCount;
  final int fastArrayCount;
  final int fastArrayElements;
  final int binaryObjectCount;
  final int binaryObjectSize;

  const JsMemoryUsage({
    required this.mallocSize,
    required this.mallocLimit,
    required this.memoryUsedSize,
    required this.mallocCount,
    required this.memoryUsedCount,
    required this.atomCount,
    required this.atomSize,
    required this.strCount,
    required this.strSize,
    required this.objCount,
    required this.objSize,
    required this.propCount,
    required this.propSize,
    this.shapeCount = 0,
    this.shapeSize = 0,
    this.jsFuncCount = 0,
    this.jsFuncSize = 0,
    this.jsFuncCodeSize = 0,
    this.jsFuncPc2lineCount = 0,
    this.jsFuncPc2lineSize = 0,
    this.cFuncCount = 0,
    this.arrayCount = 0,
    this.fastArrayCount = 0,
    this.fastArrayElements = 0,
    this.binaryObjectCount = 0,
    this.binaryObjectSize = 0,
  });

  /// Plain-map form for crossing an isolate boundary.
  Map<String, int> toMap() => {
    'mallocSize': mallocSize,
    'mallocLimit': mallocLimit,
    'memoryUsedSize': memoryUsedSize,
    'mallocCount': mallocCount,
    'memoryUsedCount': memoryUsedCount,
    'atomCount': atomCount,
    'atomSize': atomSize,
    'strCount': strCount,
    'strSize': strSize,
    'objCount': objCount,
    'objSize': objSize,
    'propCount': propCount,
    'propSize': propSize,
    'shapeCount': shapeCount,
    'shapeSize': shapeSize,
    'jsFuncCount': jsFuncCount,
    'jsFuncSize': jsFuncSize,
    'jsFuncCodeSize': jsFuncCodeSize,
    'jsFuncPc2lineCount': jsFuncPc2lineCount,
    'jsFuncPc2lineSize': jsFuncPc2lineSize,
    'cFuncCount': cFuncCount,
    'arrayCount': arrayCount,
    'fastArrayCount': fastArrayCount,
    'fastArrayElements': fastArrayElements,
    'binaryObjectCount': binaryObjectCount,
    'binaryObjectSize': binaryObjectSize,
  };

  factory JsMemoryUsage.fromMap(Map<dynamic, dynamic> map) {
    int read(String key) => (map[key] as num?)?.toInt() ?? 0;
    return JsMemoryUsage(
      mallocSize: read('mallocSize'),
      mallocLimit: read('mallocLimit'),
      memoryUsedSize: read('memoryUsedSize'),
      mallocCount: read('mallocCount'),
      memoryUsedCount: read('memoryUsedCount'),
      atomCount: read('atomCount'),
      atomSize: read('atomSize'),
      strCount: read('strCount'),
      strSize: read('strSize'),
      objCount: read('objCount'),
      objSize: read('objSize'),
      propCount: read('propCount'),
      propSize: read('propSize'),
      shapeCount: read('shapeCount'),
      shapeSize: read('shapeSize'),
      jsFuncCount: read('jsFuncCount'),
      jsFuncSize: read('jsFuncSize'),
      jsFuncCodeSize: read('jsFuncCodeSize'),
      jsFuncPc2lineCount: read('jsFuncPc2lineCount'),
      jsFuncPc2lineSize: read('jsFuncPc2lineSize'),
      cFuncCount: read('cFuncCount'),
      arrayCount: read('arrayCount'),
      fastArrayCount: read('fastArrayCount'),
      fastArrayElements: read('fastArrayElements'),
      binaryObjectCount: read('binaryObjectCount'),
      binaryObjectSize: read('binaryObjectSize'),
    );
  }

  @override
  String toString() =>
      'JsMemoryUsage(malloc=$mallocSize, used=$memoryUsedSize, objs=$objCount)';
}

JsMemoryUsage jsComputeMemoryUsage(Pointer<JSRuntime> rt) {
  final out = calloc<Int64>(26);
  try {
    _jsComputeMemoryUsage(rt, out, 26);
    return JsMemoryUsage(
      mallocSize: out[0],
      mallocLimit: out[1],
      memoryUsedSize: out[2],
      mallocCount: out[3],
      memoryUsedCount: out[4],
      atomCount: out[5],
      atomSize: out[6],
      strCount: out[7],
      strSize: out[8],
      objCount: out[9],
      objSize: out[10],
      propCount: out[11],
      propSize: out[12],
      shapeCount: out[13],
      shapeSize: out[14],
      jsFuncCount: out[15],
      jsFuncSize: out[16],
      jsFuncCodeSize: out[17],
      jsFuncPc2lineCount: out[18],
      jsFuncPc2lineSize: out[19],
      cFuncCount: out[20],
      arrayCount: out[21],
      fastArrayCount: out[22],
      fastArrayElements: out[23],
      binaryObjectCount: out[24],
      binaryObjectSize: out[25],
    );
  } finally {
    calloc.free(out);
  }
}

/// void jsFreeRuntime(JSRuntime *rt)
final void Function(Pointer<JSRuntime>) _jsFreeRuntime = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<JSRuntime>)>>('jsFreeRuntime')
    .asFunction();

/// Release Dart-side references while [ctx] is still valid.
///
/// QuickJS contexts must be released before the runtime, but [JsRef] cleanup
/// needs the context to free JSValues. Returning the leak report lets callers
/// finish native teardown before surfacing the diagnostic.
String? jsReleaseRuntimeRefs(Pointer<JSRuntime> rt, Pointer<JSContext> ctx) {
  final referenceleak = <String>[];
  final opaque = runtimeOpaques[rt];
  if (opaque == null) return null;
  drainFreedDartObjects(rt, opaque);

  while (true) {
    JsRef? ref;
    for (final candidate in opaque._ref.values) {
      if (candidate is JSRefLeakable) {
        ref = candidate;
        break;
      }
    }
    if (ref == null) break;
    ref.destroy();
  }
  drainFreedDartObjects(rt, opaque);
  while (opaque._ref.isNotEmpty) {
    final ref = opaque._ref.values.first;
    final objStrs = ref.toString().split('\n');
    final objStr = objStrs.isNotEmpty ? objStrs[0] + " ..." : objStrs[0];
    referenceleak.add(
      "  ${identityHashCode(ref)}\t${ref._refCount + 1}\t${ref.runtimeType.toString()}\t$objStr",
    );
    ref.destroy();
  }
  return referenceleak.isEmpty
      ? null
      : 'reference leak:\n    ADDR\tREF\tTYPE\tPROP\n${referenceleak.join('\n')}';
}

void jsFreeRuntime(Pointer<JSRuntime> rt) {
  final referenceleak = <String>[];
  // Keep [runtimeOpaques] until after ref cleanup so nested [destroy]/[free]
  // can still [removeRef] (e.g. Future resolve/reject held by _DartObject).
  final opaque = runtimeOpaques[rt];
  if (opaque != null) {
    drainFreedDartObjects(rt, opaque);
    while (true) {
      JsRef? ref;
      for (final candidate in opaque._ref.values) {
        if (candidate is JSRefLeakable) {
          ref = candidate;
          break;
        }
      }
      if (ref == null) break;
      ref.destroy();
    }
    drainFreedDartObjects(rt, opaque);
    while (opaque._ref.isNotEmpty) {
      final ref = opaque._ref.values.first;
      final objStrs = ref.toString().split('\n');
      final objStr = objStrs.isNotEmpty ? objStrs[0] + " ..." : objStrs[0];
      referenceleak.add(
        "  ${identityHashCode(ref)}\t${ref._refCount + 1}\t${ref.runtimeType.toString()}\t$objStr",
      );
      ref.destroy();
    }
    jsInterruptHandleDetach(rt);
    runtimeOpaques.remove(rt);
    _contextOpaques.removeWhere((_, op) => identical(op, opaque));
    if (identical(_lastCtxOpaque, opaque)) {
      _lastCtxAddr = 0;
      _lastCtxOpaque = null;
    }
  } else {
    final existing = _attachedInterruptHandles.remove(rt);
    if (existing != null && existing._attachedRt == rt) {
      existing._attachedRt = null;
    }
  }
  _jsFreeRuntime(rt);
  if (referenceleak.isNotEmpty) {
    throw ('reference leak:\n    ADDR\tREF\tTYPE\tPROP\n' +
        referenceleak.join('\n'));
  }
}

/// JSValue *jsNewCFunction(JSContext *ctx, JSValue *funcData)
final Pointer<JSValue> Function(
  Pointer<JSContext> ctx,
  Pointer<JSValue> funcData,
)
jsNewCFunction = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(Pointer<JSContext>, Pointer<JSValue>)
      >
    >('jsNewCFunction')
    .asFunction(isLeaf: true);

/// JSContext *jsNewContext(JSRuntime *rt)
final Pointer<JSContext> Function(Pointer<JSRuntime> rt) _jsNewContext = _qjsLib
    .lookup<NativeFunction<Pointer<JSContext> Function(Pointer<JSRuntime>)>>(
      'jsNewContext',
    )
    .asFunction();

Pointer<JSContext> jsNewContext(Pointer<JSRuntime> rt) {
  final ctx = _jsNewContext(rt);
  if (ctx.address == 0) throw Exception('Context create failed!');
  final runtimeOpaque = runtimeOpaques[rt];
  if (runtimeOpaque == null) throw Exception('Runtime has been released!');
  runtimeOpaque._dartObjectClassId = jsNewClass(ctx, 'DartObject');
  final addr = ctx.address;
  _contextOpaques[addr] = runtimeOpaque;
  _lastCtxAddr = addr;
  _lastCtxOpaque = runtimeOpaque;
  return ctx;
}

/// void jsFreeContext(JSContext *ctx)
final void Function(Pointer<JSContext>) _jsFreeContext = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<JSContext>)>>('jsFreeContext')
    .asFunction();

void jsFreeContext(Pointer<JSContext> ctx) {
  final addr = ctx.address;
  _contextOpaques.remove(addr);
  if (_lastCtxAddr == addr) {
    _lastCtxAddr = 0;
    _lastCtxOpaque = null;
  }
  _jsFreeContext(ctx);
}

/// JSRuntime *jsGetRuntime(JSContext *ctx)
final Pointer<JSRuntime> Function(Pointer<JSContext>) jsGetRuntime = _qjsLib
    .lookup<NativeFunction<Pointer<JSRuntime> Function(Pointer<JSContext>)>>(
      'jsGetRuntime',
    )
    .asFunction(isLeaf: true);

/// void jsBeginCall(JSContext *ctx)
final void Function(Pointer<JSContext>) jsBeginCall = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<JSContext>)>>('jsBeginCall')
    .asFunction(isLeaf: true);

/// void jsEndCall(JSContext *ctx)
final void Function(Pointer<JSContext>) jsEndCall = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<JSContext>)>>('jsEndCall')
    .asFunction(isLeaf: true);

/// Guard for isolate-local eval scratch buffer in [_IsolateNativeScratch].
bool _evalScratchInUse = false;

/// Encodes [input] into UTF-8 (NUL-terminated) in [_scratch.evalScratchPtr]
/// when free and large enough, otherwise allocates with `malloc`. Returns
/// `(ptr, byteLen, mustFree)`.
(Pointer<Uint8>, int, bool) _encodeUtf8ToNative(String input) {
  final strLen = input.length;
  // Fast ASCII path directly into scratch buffer without allocating a Dart
  // Uint8List via utf8.encode().
  if (!_evalScratchInUse && strLen < _kEvalScratchBytes) {
    final scratch = _scratch;
    final view = scratch.evalScratchView;
    var allAscii = true;
    for (var i = 0; i < strLen; i++) {
      final c = input.codeUnitAt(i);
      if (c >= 0x80) {
        allAscii = false;
        break;
      }
      view[i] = c;
    }
    if (allAscii) {
      view[strLen] = 0;
      _evalScratchInUse = true;
      return (scratch.evalScratchPtr, strLen, false);
    }
  }
  final bytes = utf8.encode(input);
  final len = bytes.length;
  if (!_evalScratchInUse && len < _kEvalScratchBytes) {
    final scratch = _scratch;
    final view = scratch.evalScratchView;
    if (len > 0) view.setRange(0, len, bytes);
    view[len] = 0;
    _evalScratchInUse = true;
    return (scratch.evalScratchPtr, len, false);
  }
  final ptr = malloc<Uint8>(len + 1);
  if (len > 0) ptr.asTypedList(len).setRange(0, len, bytes);
  ptr[len] = 0;
  return (ptr, len, true);
}

/// Copies [bytes] into [_scratch.evalScratchPtr] when free and large enough,
/// else allocates with `malloc` (no zero-fill). Returns `(ptr, mustFree)`.
(Pointer<Uint8>, bool) copyBytesToNativeScratch(Uint8List bytes) {
  final len = bytes.length;
  if (!_evalScratchInUse && len <= _kEvalScratchBytes) {
    final scratch = _scratch;
    if (len > 0) scratch.evalScratchView.setRange(0, len, bytes);
    _evalScratchInUse = true;
    return (scratch.evalScratchPtr, false);
  }
  final ptr = malloc<Uint8>(len == 0 ? 1 : len);
  if (len > 0) ptr.asTypedList(len).setRange(0, len, bytes);
  return (ptr, true);
}

void releaseNativeScratch(Pointer<Uint8> ptr, bool mustFree) {
  if (mustFree) {
    malloc.free(ptr);
  } else {
    _evalScratchInUse = false;
  }
}

/// JSValue *jsEval(JSContext *ctx, const char *input, size_t input_len, const char *filename, int eval_flags)
final Pointer<JSValue> Function(
  Pointer<JSContext> ctx,
  Pointer<Utf8> input,
  int inputLen,
  Pointer<Utf8> filename,
  int evalFlags,
)
_jsEval = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(
          Pointer<JSContext>,
          Pointer<Utf8>,
          IntPtr,
          Pointer<Utf8>,
          Int32,
        )
      >
    >('jsEval')
    .asFunction();

/// JSValue *jsEvalJson(JSContext *ctx, const char *input, size_t input_len, const char *filename)
final Pointer<JSValue> Function(
  Pointer<JSContext> ctx,
  Pointer<Utf8> input,
  int inputLen,
  Pointer<Utf8> filename,
)
_jsEvalJson = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(
          Pointer<JSContext>,
          Pointer<Utf8>,
          IntPtr,
          Pointer<Utf8>,
        )
      >
    >('jsEvalJson')
    .asFunction();

/// int32_t jsSetGlobalProperty(JSContext *ctx, const char *name, JSValue *val)
final int Function(Pointer<JSContext>, Pointer<Utf8>, Pointer<JSValue>)
_jsSetGlobalProperty = _qjsLib
    .lookup<
      NativeFunction<
        Int32 Function(Pointer<JSContext>, Pointer<Utf8>, Pointer<JSValue>)
      >
    >('jsSetGlobalProperty')
    .asFunction();

int jsSetGlobalProperty(
  Pointer<JSContext> ctx,
  String name,
  Pointer<JSValue> val,
) {
  final (namePtr, _, mustFree) = _encodeUtf8ToNative(name);
  try {
    return _jsSetGlobalProperty(ctx, namePtr.cast<Utf8>(), val);
  } finally {
    releaseNativeScratch(namePtr, mustFree);
  }
}

Pointer<JSValue> jsEval(
  Pointer<JSContext> ctx,
  String input,
  String? filename,
  int evalFlags,
) {
  final (inputPtr, inputLen, freeInput) = _encodeUtf8ToNative(input);
  Pointer<Utf8> utf8filename = nullptr;
  final Pointer<JSValue> val;
  try {
    if (filename != null && filename != '<eval>') {
      utf8filename = filename.toNativeUtf8();
    }
    val = _jsEval(
      ctx,
      inputPtr.cast<Utf8>(),
      inputLen,
      utf8filename,
      evalFlags,
    );
  } finally {
    releaseNativeScratch(inputPtr, freeInput);
    if (utf8filename.address != 0) malloc.free(utf8filename);
  }
  final rt = jsGetRuntime(ctx);
  final opaque = runtimeOpaques[rt];
  wakeEventLoop(opaque, hasNativeWork(rt, opaque));
  return val;
}

Pointer<JSValue> jsEvalJson(
  Pointer<JSContext> ctx,
  String input,
  String? filename,
) {
  final (inputPtr, inputLen, freeInput) = _encodeUtf8ToNative(input);
  Pointer<Utf8> utf8filename = nullptr;
  final Pointer<JSValue> val;
  try {
    if (filename != null && filename != '<eval>') {
      utf8filename = filename.toNativeUtf8();
    }
    val = _jsEvalJson(ctx, inputPtr.cast<Utf8>(), inputLen, utf8filename);
  } finally {
    releaseNativeScratch(inputPtr, freeInput);
    if (utf8filename.address != 0) malloc.free(utf8filename);
  }
  final rt = jsGetRuntime(ctx);
  final opaque = runtimeOpaques[rt];
  wakeEventLoop(opaque, hasNativeWork(rt, opaque));
  return val;
}

/// Object classification kinds aligned with `QJS_OBJ_*` in `quickjs.h`.
abstract final class QjsObjKind {
  static const int plain = 0;
  static const int arrayBuffer = 1;
  static const int typedArray = 2;
  static const int function = 3;
  static const int error = 4;
  static const int promise = 5;
  static const int array = 6;
  static const int dartObject = 7;
}

/// int32_t jsInspectObject(JSContext *ctx, JSValueConst *val, uint32_t dart_class_id, int64_t *out_info)
final int Function(
  Pointer<JSContext> ctx,
  Pointer<JSValue> val,
  int dartClassId,
  Pointer<Int64> outInfo,
)
jsInspectObject = _qjsLib
    .lookup<
      NativeFunction<
        Int32 Function(
          Pointer<JSContext>,
          Pointer<JSValue>,
          Uint32,
          Pointer<Int64>,
        )
      >
    >('jsInspectObject')
    .asFunction(isLeaf: true);

/// Isolate-local out-buffer for [jsInspectObject] (8 Int64 slots).
Pointer<Int64> get jsObjectInfoOut => _scratch.jsObjectInfoOut;
Int64List get jsObjectInfoView => _scratch.jsObjectInfoView;

/// DLLEXPORT int32_t jsValueGetTag(JSValue *val)
final int Function(Pointer<JSValue> val) jsValueGetTag = _qjsLib
    .lookup<NativeFunction<Int32 Function(Pointer<JSValue>)>>('jsValueGetTag')
    .asFunction(isLeaf: true);

/// void *jsValueGetPtr(JSValue *val)
final int Function(Pointer<JSValue> val) jsValueGetPtr = _qjsLib
    .lookup<NativeFunction<IntPtr Function(Pointer<JSValue>)>>('jsValueGetPtr')
    .asFunction(isLeaf: true);

/// Whether [tag] represents a QuickJS float64 (pure Dart, zero FFI).
final bool _isNanBoxing = sizeOfJSValue == 8;
bool jsTagIsFloat64(int tag) => _isNanBoxing
    ? ((tag - JSTag.FIRST) & 0xffffffff) >= (JSTag.FLOAT64 - JSTag.FIRST)
    : tag == JSTag.FLOAT64;

/// JSValue *jsNewBool(JSContext *ctx, int val)
final Pointer<JSValue> Function(Pointer<JSContext> ctx, int val) jsNewBool =
    _qjsLib
        .lookup<
          NativeFunction<Pointer<JSValue> Function(Pointer<JSContext>, Int32)>
        >('jsNewBool')
        .asFunction(isLeaf: true);

/// JSValue *jsNewInt64(JSContext *ctx, int64_t val)
final Pointer<JSValue> Function(Pointer<JSContext> ctx, int val) jsNewInt64 =
    _qjsLib
        .lookup<
          NativeFunction<Pointer<JSValue> Function(Pointer<JSContext>, Int64)>
        >('jsNewInt64')
        .asFunction(isLeaf: true);

/// JSValue *jsNewBigInt64(JSContext *ctx, int64_t v)
final Pointer<JSValue> Function(Pointer<JSContext> ctx, int val) jsNewBigInt64 =
    _qjsLib
        .lookup<
          NativeFunction<Pointer<JSValue> Function(Pointer<JSContext>, Int64)>
        >('jsNewBigInt64')
        .asFunction(isLeaf: true);

/// JSValue *jsNewFloat64(JSContext *ctx, double val)
final Pointer<JSValue> Function(Pointer<JSContext> ctx, double val)
jsNewFloat64 = _qjsLib
    .lookup<
      NativeFunction<Pointer<JSValue> Function(Pointer<JSContext>, Double)>
    >('jsNewFloat64')
    .asFunction(isLeaf: true);

/// JSValue *jsNewStringLatin1(JSContext *ctx, const uint8_t *buf, uint32_t len)
final Pointer<JSValue> Function(
  Pointer<JSContext> ctx,
  Pointer<Uint8> buf,
  int len,
)
_jsNewStringLatin1 = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(Pointer<JSContext>, Pointer<Uint8>, Uint32)
      >
    >('jsNewStringLatin1')
    .asFunction(isLeaf: true);

/// JSValue *jsNewStringUtf16(JSContext *ctx, const uint16_t *buf, uint32_t len)
final Pointer<JSValue> Function(
  Pointer<JSContext> ctx,
  Pointer<Uint16> buf,
  int len,
)
_jsNewStringUtf16 = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(Pointer<JSContext>, Pointer<Uint16>, Uint32)
      >
    >('jsNewStringUtf16')
    .asFunction(isLeaf: true);

/// const void *jsGetStringRaw(JSContext *ctx, JSValueConst *val,
///     uint32_t *out_len, int32_t *out_is_wide, JSValue **out_owned_val)
final Pointer<Void> Function(
  Pointer<JSContext> ctx,
  Pointer<JSValue> val,
  Pointer<Uint32> outLen,
  Pointer<Int32> outIsWide,
  Pointer<Pointer<JSValue>> outOwnedVal,
)
_jsGetStringRaw = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<Void> Function(
          Pointer<JSContext>,
          Pointer<JSValue>,
          Pointer<Uint32>,
          Pointer<Int32>,
          Pointer<Pointer<JSValue>>,
        )
      >
    >('jsGetStringRaw')
    .asFunction(isLeaf: true);

/// Reads a QuickJS string (or rope) directly into a Dart [String] from its
/// internal Latin-1 (`str8`) or UTF-16 (`str16`) buffer, avoiding UTF-8
/// transcoding.
String jsReadRawString(Pointer<JSContext> ctx, Pointer<JSValue> val) {
  final scratch = _scratch;
  final ptr = _jsGetStringRaw(
    ctx,
    val,
    scratch.rawStrLenOut,
    scratch.rawStrIsWideOut,
    scratch.rawStrOwnedOut,
  );
  if (ptr.address == 0) {
    return jsToCString(ctx, val);
  }
  final len = scratch.rawStrLenOut.value;
  final isWide = scratch.rawStrIsWideOut.value != 0;
  final owned = scratch.rawStrOwnedOut.value;
  try {
    if (len == 0) return '';
    return isWide
        ? String.fromCharCodes(ptr.cast<Uint16>().asTypedList(len))
        : String.fromCharCodes(ptr.cast<Uint8>().asTypedList(len));
  } finally {
    if (owned.address != 0) jsFreeValue(ctx, owned);
  }
}

/// Converts a Dart [String] directly into a QuickJS Latin-1 or UTF-16 string
/// without UTF-8 transcoding (preserves embedded U+0000 and lone surrogates).
Pointer<JSValue> jsNewString(Pointer<JSContext> ctx, String str) {
  final len = str.length;
  final scratch = _scratch;
  if (len == 0) {
    return _jsNewStringLatin1(ctx, scratch.strScratchPtr, 0);
  }
  if (len <= _kStrScratchBytes) {
    final u8 = scratch.strScratchU8;
    var wideIdx = -1;
    for (var i = 0; i < len; i++) {
      final c = str.codeUnitAt(i);
      if (c > 0xFF) {
        wideIdx = i;
        break;
      }
      u8[i] = c;
    }
    if (wideIdx < 0) {
      return _jsNewStringLatin1(ctx, scratch.strScratchPtr, len);
    }
    if (len * 2 <= _kStrScratchBytes) {
      final u16 = scratch.strScratchU16;
      // Fill backwards up to wideIdx so overwriting strScratchPtr in-place
      // never clobbers unread Latin-1 bytes.
      for (var i = len - 1; i >= wideIdx; i--) {
        u16[i] = str.codeUnitAt(i);
      }
      for (var i = wideIdx - 1; i >= 0; i--) {
        u16[i] = u8[i];
      }
      return _jsNewStringUtf16(ctx, scratch.strScratchPtr.cast<Uint16>(), len);
    }
    final buf = malloc<Uint16>(len);
    try {
      final view = buf.asTypedList(len);
      for (var i = 0; i < len; i++) {
        view[i] = str.codeUnitAt(i);
      }
      return _jsNewStringUtf16(ctx, buf, len);
    } finally {
      malloc.free(buf);
    }
  }
  // Long string (> _kStrScratchBytes): check whether any code unit > 0xFF.
  var isWide = false;
  for (var i = 0; i < len; i++) {
    if (str.codeUnitAt(i) > 0xFF) {
      isWide = true;
      break;
    }
  }
  if (!isWide) {
    final buf = malloc<Uint8>(len);
    try {
      final view = buf.asTypedList(len);
      for (var i = 0; i < len; i++) {
        view[i] = str.codeUnitAt(i);
      }
      return _jsNewStringLatin1(ctx, buf, len);
    } finally {
      malloc.free(buf);
    }
  }
  final buf = malloc<Uint16>(len);
  try {
    final view = buf.asTypedList(len);
    for (var i = 0; i < len; i++) {
      view[i] = str.codeUnitAt(i);
    }
    return _jsNewStringUtf16(ctx, buf, len);
  } finally {
    malloc.free(buf);
  }
}

/* ---- Fused single-FFI fast bridge (jsEvalFast / jsCallFast) ---- */

/// Argument tags aligned with `FastArgTag` in `cxx/ffi.cpp`.
abstract final class FastArgTag {
  static const int undefined = 0;
  static const int boolFalse = 1;
  static const int boolTrue = 2;
  static const int int64 = 3;
  static const int float64 = 4;
  static const int str8 = 5;
  static const int str16 = 6;
  static const int typedArrayOwned = 7;
  static const int arrayBufferOwned = 8;
  static const int jsValueHandle = 9;
  static const int bigInt64 = 10;
  static const int typedArrayTransfer = 11;
  static const int list = 12;
  static const int map = 13;
  static const int backref = 14;
  static const int typedArrayInline = 15;
  static const int arrayBufferInline = 16;
  static const int typedArrayPooled = 17;
  static const int arrayBufferPooled = 18;
}

/// Result kinds aligned with `FastResKind` in `cxx/ffi.cpp`.
abstract final class FastResKind {
  static const int nullOrUndef = 0;
  static const int boolean = 1;
  static const int int64 = 2;
  static const int float64 = 3;
  static const int str8Inline = 4;
  static const int str16Inline = 5;
  static const int strLong = 6;
  static const int typedArrayInline = 7;
  static const int typedArrayExternal = 8;
  static const int arrayBufferInline = 9;
  static const int arrayBufferExternal = 10;
  static const int exception = 11;
  static const int handle = 12;
  static const int bigInt64 = 13;
  static const int dartObject = 14;
  static const int wireInline = 15;
  static const int wireAlloc = 16;
}

/// Wire opcodes aligned with `QJS_WIRE_*` in `cxx/quickjs/quickjs.h`.
abstract final class QjsWireTag {
  static const int nullVal = 0;
  static const int boolFalse = 1;
  static const int boolTrue = 2;
  static const int int32 = 3;
  static const int float64 = 4;
  static const int str8Tiny = 5;
  static const int str8 = 6;
  static const int str16 = 7;
  static const int bigInt64 = 8;
  static const int backref = 9;
  static const int array = 10;
  static const int int32Array = 11;
  static const int float64Array = 12;
  static const int object = 13;
  static const int keyDef8Tiny = 14;
  static const int keyDef8 = 15;
  static const int keyDef16 = 16;
  static const int keyRefU8 = 17;
  static const int keyRefU32 = 18;
  static const int dartObject = 19;
  static const int typedArrayInline = 20;
  static const int typedArrayExternal = 21;
  static const int arrayBufferInline = 22;
  static const int arrayBufferExternal = 23;
  static const int handle = 24;
}

const int kFastResHeaderBytes = 64;
const int kFastResPayloadBytes = 65536;
const int kFastResBufBytes = kFastResHeaderBytes + kFastResPayloadBytes;
const int _kFastArgInitialCap = 16384;
const int _kFastArgMaxRetainedCap = 256 * 1024;
const int _kMaxRetainedFastFrames = 4;

/// Re-entrant native scratch frame for fused `jsEvalFast` / `jsCallFast` calls.
final class FastBridgeFrame {
  _ManagedNativeBuf _argBuf;
  Pointer<Uint8> argPtr;
  int argCap;
  Uint8List argBytes;
  ByteData argData;

  final _ManagedNativeBuf _resBuf;
  final Pointer<Uint8> resPtr;
  final Int64List resHeader;
  final Float64List resFloat64;
  final Uint8List resPayloadBytes;
  final ByteData resPayloadData;
  final Uint16List resPayloadU16;
  final List<Pointer<JSValue>> tempHandles = <Pointer<JSValue>>[];
  final List<Pointer<Uint8>> ownedBuffers = <Pointer<Uint8>>[];
  final List<Pointer<Uint8>> pooledBuffers = <Pointer<Uint8>>[];

  FastBridgeFrame._(
    this._argBuf,
    this.argPtr,
    this.argCap,
    this.argBytes,
    this.argData,
    this._resBuf,
    this.resPtr,
    this.resHeader,
    this.resFloat64,
    this.resPayloadBytes,
    this.resPayloadData,
    this.resPayloadU16,
  );

  factory FastBridgeFrame() {
    final argBuf = _ManagedNativeBuf(_kFastArgInitialCap);
    final _ManagedNativeBuf resBuf;
    try {
      resBuf = _ManagedNativeBuf(kFastResBufBytes);
    } catch (_) {
      argBuf.dispose();
      rethrow;
    }
    final argPtr = argBuf.ptr.cast<Uint8>();
    final argBytes = argPtr.asTypedList(_kFastArgInitialCap);
    final resPtr = resBuf.ptr.cast<Uint8>();
    final payloadPtr = resPtr + kFastResHeaderBytes;
    final payloadBytes = payloadPtr.asTypedList(kFastResPayloadBytes);
    return FastBridgeFrame._(
      argBuf,
      argPtr,
      _kFastArgInitialCap,
      argBytes,
      ByteData.sublistView(argBytes),
      resBuf,
      resPtr,
      resPtr.cast<Int64>().asTypedList(8),
      resPtr.cast<Double>().asTypedList(8),
      payloadBytes,
      ByteData.sublistView(payloadBytes),
      payloadPtr.cast<Uint16>().asTypedList(kFastResPayloadBytes ~/ 2),
    );
  }

  /// Ensures [argPtr] has at least [needed] bytes, preserving `[0, preserve)`.
  void ensureArgCapacity(int needed, int preserve) {
    if (needed <= argCap) return;
    var nextCap = argCap * 2;
    while (nextCap < needed) {
      nextCap *= 2;
    }
    final nextBuf = _ManagedNativeBuf(nextCap);
    final nextPtr = nextBuf.ptr.cast<Uint8>();
    final nextBytes = nextPtr.asTypedList(nextCap);
    if (preserve > 0) {
      nextBytes.setRange(0, preserve, argBytes);
    }
    _argBuf.dispose();
    _argBuf = nextBuf;
    argPtr = nextPtr;
    argCap = nextCap;
    argBytes = nextBytes;
    argData = ByteData.sublistView(nextBytes);
  }

  void _shrinkArgIfOversized() {
    if (argCap <= _kFastArgMaxRetainedCap) return;
    final nextBuf = _ManagedNativeBuf(_kFastArgInitialCap);
    final nextPtr = nextBuf.ptr.cast<Uint8>();
    final nextBytes = nextPtr.asTypedList(_kFastArgInitialCap);
    _argBuf.dispose();
    _argBuf = nextBuf;
    argPtr = nextPtr;
    argCap = _kFastArgInitialCap;
    argBytes = nextBytes;
    argData = ByteData.sublistView(nextBytes);
  }

  void _dispose() {
    _argBuf.dispose();
    _resBuf.dispose();
  }
}

final List<FastBridgeFrame> _fastFrames = <FastBridgeFrame>[];
int _fastFrameDepth = 0;

FastBridgeFrame acquireFastBridgeFrame() {
  final idx = _fastFrameDepth++;
  if (idx < _fastFrames.length) return _fastFrames[idx];
  final frame = FastBridgeFrame();
  _fastFrames.add(frame);
  return frame;
}

void releaseFastBridgeFrame({bool shrink = true}) {
  final idx = --_fastFrameDepth;
  if (!shrink) return;
  if (idx >= 0 && idx < _fastFrames.length) {
    _fastFrames[idx]._shrinkArgIfOversized();
  }
  if (idx == 0 && _fastFrames.length > _kMaxRetainedFastFrames) {
    for (var i = _fastFrames.length - 1; i >= _kMaxRetainedFastFrames; i--) {
      _fastFrames[i]._dispose();
      _fastFrames.removeLast();
    }
  }
}

int get debugFastBridgeFrameCount => _fastFrames.length;
int get debugFastBridgeFrame0ArgCap =>
    _fastFrames.isEmpty ? 0 : _fastFrames[0].argCap;

/// void jsEvalFast(JSContext *ctx, const char *input, size_t input_len,
///     const char *filename, int32_t eval_flags, uint32_t dart_class_id,
///     uint8_t *res_buf, size_t res_cap)
final void Function(
  Pointer<JSContext> ctx,
  Pointer<Utf8> input,
  int inputLen,
  Pointer<Utf8> filename,
  int evalFlags,
  int dartClassId,
  Pointer<Uint8> resBuf,
  int resCap,
)
jsEvalFast = _qjsLib
    .lookup<
      NativeFunction<
        Void Function(
          Pointer<JSContext>,
          Pointer<Utf8>,
          Size,
          Pointer<Utf8>,
          Int32,
          Uint32,
          Pointer<Uint8>,
          Size,
        )
      >
    >('jsEvalFast')
    .asFunction();

/// void jsEvalJsonFast(JSContext *ctx, const char *input, size_t input_len,
///     const char *filename, uint8_t *res_buf, size_t res_cap)
final void Function(
  Pointer<JSContext> ctx,
  Pointer<Utf8> input,
  int inputLen,
  Pointer<Utf8> filename,
  Pointer<Uint8> resBuf,
  int resCap,
)
jsEvalJsonFast = _qjsLib
    .lookup<
      NativeFunction<
        Void Function(
          Pointer<JSContext>,
          Pointer<Utf8>,
          Size,
          Pointer<Utf8>,
          Pointer<Uint8>,
          Size,
        )
      >
    >('jsEvalJsonFast')
    .asFunction();

/// void jsCallFast(JSContext *ctx, JSValueConst *func_obj,
///     JSValueConst *this_obj, const uint8_t *arg_buf, size_t arg_bytes,
///     int32_t argc, uint32_t dart_class_id, uint8_t *res_buf, size_t res_cap)
final void Function(
  Pointer<JSContext> ctx,
  Pointer<JSValue> funcObj,
  Pointer<JSValue> thisObj,
  Pointer<Uint8> argBuf,
  int argBytes,
  int argc,
  int dartClassId,
  Pointer<Uint8> resBuf,
  int resCap,
)
jsCallFast = _qjsLib
    .lookup<
      NativeFunction<
        Void Function(
          Pointer<JSContext>,
          Pointer<JSValue>,
          Pointer<JSValue>,
          Pointer<Uint8>,
          Size,
          Int32,
          Uint32,
          Pointer<Uint8>,
          Size,
        )
      >
    >('jsCallFast')
    .asFunction();

/// JSValue *jsNewArrayBufferCopy(JSContext *ctx, const uint8_t *buf, size_t len)
final Pointer<JSValue> Function(
  Pointer<JSContext> ctx,
  Pointer<Uint8> buf,
  int len,
)
jsNewArrayBufferCopy = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(Pointer<JSContext>, Pointer<Uint8>, IntPtr)
      >
    >('jsNewArrayBufferCopy')
    .asFunction(isLeaf: true);

final Pointer<Uint8> Function(int len) _jsAllocBuffer = _qjsLib
    .lookup<NativeFunction<Pointer<Uint8> Function(IntPtr)>>('jsAllocBuffer')
    .asFunction(isLeaf: true);

final void Function(Pointer<Uint8> buf) _jsFreeBuffer = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<Uint8>)>>('jsFreeBuffer')
    .asFunction(isLeaf: true);

final Pointer<Uint8> Function(int len) jsAllocPooledBuffer = _qjsLib
    .lookup<NativeFunction<Pointer<Uint8> Function(IntPtr)>>(
      'jsAllocPooledBuffer',
    )
    .asFunction(isLeaf: true);

final void Function(Pointer<Uint8> buf) jsFreePooledBuffer = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<Uint8>)>>('jsFreePooledBuffer')
    .asFunction(isLeaf: true);

final Pointer<NativeFinalizerFunction> jsFreeBufferFinalizer = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<Void>)>>('jsFreeBuffer');

final Pointer<NativeFinalizerFunction> jsFreePooledBufferFinalizer = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<Void>)>>('jsFreePooledBuffer');

final Pointer<NativeFinalizerFunction> jsReleaseExternalBufferFinalizer =
    _qjsLib.lookup<NativeFunction<Void Function(Pointer<Void>)>>(
      'jsReleaseExternalBuffer',
    );

final void Function(Pointer<Void> token) jsReleaseExternalBuffer = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<Void>)>>(
      'jsReleaseExternalBuffer',
    )
    .asFunction(isLeaf: true);

final Pointer<NativeFinalizerFunction> jsReleaseRawBufferFinalizer = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<Void>)>>('jsReleaseRawBuffer');

final void Function(Pointer<Void> ptr) jsReleaseRawBuffer = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<Void>)>>('jsReleaseRawBuffer')
    .asFunction(isLeaf: true);

final void Function(Pointer<Uint8>, Pointer<Uint8>, int) _jsMemcpy = _qjsLib
    .lookup<
      NativeFunction<Void Function(Pointer<Uint8>, Pointer<Uint8>, IntPtr)>
    >('jsMemcpy')
    .asFunction(isLeaf: true);

/// Allocates [byteLength] bytes on the native C heap tracked by bridge stats.
///
/// Release with [jsFreeBuffer] unless ownership is transferred to QuickJS.
Pointer<Uint8> jsAllocBuffer(int byteLength) => _jsAllocBuffer(byteLength);

/// Frees a native [buffer] previously allocated by [jsAllocBuffer].
void jsFreeBuffer(Pointer<Uint8> buffer) => _jsFreeBuffer(buffer);

/// Copies [byteLength] bytes from [source] to [destination] on the native heap
/// (recorded in `readBridgeStatsReport()`).
void jsMemcpy(
  Pointer<Uint8> destination,
  Pointer<Uint8> source,
  int byteLength,
) => _jsMemcpy(destination, source, byteLength);

/// Native bridge operation counters used by diagnostic tests and profiling.
final void Function() jsBridgeStatsReset = _qjsLib
    .lookup<NativeFunction<Void Function()>>('jsBridgeStatsReset')
    .asFunction();

final int Function() jsBridgeStatsAllocCalls = _qjsLib
    .lookup<NativeFunction<Uint64 Function()>>('jsBridgeStatsAllocCalls')
    .asFunction();

final int Function() jsBridgeStatsAllocBytes = _qjsLib
    .lookup<NativeFunction<Uint64 Function()>>('jsBridgeStatsAllocBytes')
    .asFunction();

final int Function() jsBridgeStatsFreeCalls = _qjsLib
    .lookup<NativeFunction<Uint64 Function()>>('jsBridgeStatsFreeCalls')
    .asFunction();

final int Function() jsBridgeStatsMemcpyCalls = _qjsLib
    .lookup<NativeFunction<Uint64 Function()>>('jsBridgeStatsMemcpyCalls')
    .asFunction();

final int Function() jsBridgeStatsMemcpyBytes = _qjsLib
    .lookup<NativeFunction<Uint64 Function()>>('jsBridgeStatsMemcpyBytes')
    .asFunction();

final void Function(int) jsBridgeStatsRecordCopy = _qjsLib
    .lookup<NativeFunction<Void Function(IntPtr)>>('jsBridgeStatsRecordCopy')
    .asFunction(isLeaf: true);

final int Function() jsBridgeStatsCopyCalls = _qjsLib
    .lookup<NativeFunction<Uint64 Function()>>('jsBridgeStatsCopyCalls')
    .asFunction();

final int Function() jsBridgeStatsCopyBytes = _qjsLib
    .lookup<NativeFunction<Uint64 Function()>>('jsBridgeStatsCopyBytes')
    .asFunction();

final int Function() jsBridgeStatsOwnedTypedArrayCalls = _qjsLib
    .lookup<NativeFunction<Uint64 Function()>>(
      'jsBridgeStatsOwnedTypedArrayCalls',
    )
    .asFunction();

final int Function() jsBridgeStatsTypedArrayDataCalls = _qjsLib
    .lookup<NativeFunction<Uint64 Function()>>(
      'jsBridgeStatsTypedArrayDataCalls',
    )
    .asFunction();

/// Strongly typed snapshot of native bridge allocation and transfer counters.
final class JsBridgeStats {
  const JsBridgeStats({
    required this.allocCalls,
    required this.allocBytes,
    required this.freeCalls,
    required this.memcpyCalls,
    required this.memcpyBytes,
    required this.copyCalls,
    required this.copyBytes,
    required this.ownedTypedArrayCalls,
    required this.typedArrayDataCalls,
  });

  final int allocCalls;
  final int allocBytes;
  final int freeCalls;
  final int memcpyCalls;
  final int memcpyBytes;
  final int copyCalls;
  final int copyBytes;
  final int ownedTypedArrayCalls;
  final int typedArrayDataCalls;

  Map<String, int> toMap() => <String, int>{
    'allocCalls': allocCalls,
    'allocBytes': allocBytes,
    'freeCalls': freeCalls,
    'memcpyCalls': memcpyCalls,
    'memcpyBytes': memcpyBytes,
    'copyCalls': copyCalls,
    'copyBytes': copyBytes,
    'ownedTypedArrayCalls': ownedTypedArrayCalls,
    'typedArrayDataCalls': typedArrayDataCalls,
  };

  Map<String, int> toJson() => toMap();

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is JsBridgeStats &&
          allocCalls == other.allocCalls &&
          allocBytes == other.allocBytes &&
          freeCalls == other.freeCalls &&
          memcpyCalls == other.memcpyCalls &&
          memcpyBytes == other.memcpyBytes &&
          copyCalls == other.copyCalls &&
          copyBytes == other.copyBytes &&
          ownedTypedArrayCalls == other.ownedTypedArrayCalls &&
          typedArrayDataCalls == other.typedArrayDataCalls;

  @override
  int get hashCode => Object.hash(
    allocCalls,
    allocBytes,
    freeCalls,
    memcpyCalls,
    memcpyBytes,
    copyCalls,
    copyBytes,
    ownedTypedArrayCalls,
    typedArrayDataCalls,
  );

  @override
  String toString() =>
      'JsBridgeStats(allocCalls=$allocCalls, allocBytes=$allocBytes, '
      'freeCalls=$freeCalls, memcpyCalls=$memcpyCalls, '
      'memcpyBytes=$memcpyBytes, copyCalls=$copyCalls, copyBytes=$copyBytes, '
      'ownedTypedArrayCalls=$ownedTypedArrayCalls, '
      'typedArrayDataCalls=$typedArrayDataCalls)';
}

/// Reads the current native bridge counters as a typed [JsBridgeStats] report.
JsBridgeStats readBridgeStatsReport() => JsBridgeStats(
  allocCalls: jsBridgeStatsAllocCalls(),
  allocBytes: jsBridgeStatsAllocBytes(),
  freeCalls: jsBridgeStatsFreeCalls(),
  memcpyCalls: jsBridgeStatsMemcpyCalls(),
  memcpyBytes: jsBridgeStatsMemcpyBytes(),
  copyCalls: jsBridgeStatsCopyCalls(),
  copyBytes: jsBridgeStatsCopyBytes(),
  ownedTypedArrayCalls: jsBridgeStatsOwnedTypedArrayCalls(),
  typedArrayDataCalls: jsBridgeStatsTypedArrayDataCalls(),
);

/// Resets the process-wide native bridge counters to zero.
void resetBridgeStats() => jsBridgeStatsReset();

/// JSValue *jsNewArrayBufferOwned(JSContext *ctx, uint8_t *buf, size_t len)
final Pointer<JSValue> Function(
  Pointer<JSContext> ctx,
  Pointer<Uint8> buf,
  int len,
)
jsNewArrayBufferOwned = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(Pointer<JSContext>, Pointer<Uint8>, IntPtr)
      >
    >('jsNewArrayBufferOwned')
    .asFunction(isLeaf: true);

/// JSValue *jsNewArray(JSContext *ctx)
final Pointer<JSValue> Function(Pointer<JSContext> ctx) jsNewArray = _qjsLib
    .lookup<NativeFunction<Pointer<JSValue> Function(Pointer<JSContext>)>>(
      'jsNewArray',
    )
    .asFunction(isLeaf: true);

/// JSValue *jsNewObject(JSContext *ctx)
final Pointer<JSValue> Function(Pointer<JSContext> ctx) jsNewObject = _qjsLib
    .lookup<NativeFunction<Pointer<JSValue> Function(Pointer<JSContext>)>>(
      'jsNewObject',
    )
    .asFunction(isLeaf: true);

/// void jsFreeValue(JSContext *ctx, JSValue *val, int32_t free)
final void Function(Pointer<JSContext> ctx, Pointer<JSValue> val, int free)
_jsFreeValue = _qjsLib
    .lookup<
      NativeFunction<Void Function(Pointer<JSContext>, Pointer<JSValue>, Int32)>
    >('jsFreeValue')
    .asFunction(isLeaf: true);

void jsFreeValue(
  Pointer<JSContext> ctx,
  Pointer<JSValue> val, {
  bool free = true,
}) {
  _jsFreeValue(ctx, val, free ? 1 : 0);
}

/// void jsFreeValue(JSRuntime *rt, JSValue *val, int32_t free)
final void Function(Pointer<JSRuntime> rt, Pointer<JSValue> val, int free)
_jsFreeValueRT = _qjsLib
    .lookup<
      NativeFunction<Void Function(Pointer<JSRuntime>, Pointer<JSValue>, Int32)>
    >('jsFreeValueRT')
    .asFunction(isLeaf: true);

void jsFreeValueRT(
  Pointer<JSRuntime> rt,
  Pointer<JSValue> val, {
  bool free = true,
}) {
  _jsFreeValueRT(rt, val, free ? 1 : 0);
}

/// JSValue *jsDupValue(JSContext *ctx, JSValueConst *v)
final Pointer<JSValue> Function(Pointer<JSContext> ctx, Pointer<JSValue> val)
jsDupValue = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(Pointer<JSContext>, Pointer<JSValue>)
      >
    >('jsDupValue')
    .asFunction(isLeaf: true);

/// JSValue *jsDupValueRT(JSRuntime *rt, JSValue *v)
final Pointer<JSValue> Function(Pointer<JSRuntime> rt, Pointer<JSValue> val)
jsDupValueRT = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(Pointer<JSRuntime>, Pointer<JSValue>)
      >
    >('jsDupValueRT')
    .asFunction(isLeaf: true);

/// int32_t jsToBool(JSContext *ctx, JSValueConst *val)
final int Function(Pointer<JSContext> ctx, Pointer<JSValue> val) jsToBool =
    _qjsLib
        .lookup<
          NativeFunction<Int32 Function(Pointer<JSContext>, Pointer<JSValue>)>
        >('jsToBool')
        .asFunction(isLeaf: true);

/// int64_t jsToFloat64(JSContext *ctx, JSValueConst *val)
final int Function(Pointer<JSContext> ctx, Pointer<JSValue> val) jsToInt64 =
    _qjsLib
        .lookup<
          NativeFunction<Int64 Function(Pointer<JSContext>, Pointer<JSValue>)>
        >('jsToInt64')
        .asFunction();

/// double jsToFloat64(JSContext *ctx, JSValueConst *val)
final double Function(Pointer<JSContext> ctx, Pointer<JSValue> val)
jsToFloat64 = _qjsLib
    .lookup<
      NativeFunction<Double Function(Pointer<JSContext>, Pointer<JSValue>)>
    >('jsToFloat64')
    .asFunction(isLeaf: true);

/// const char *jsToCString(JSContext *ctx, JSValue *val, size_t *plen)
final Pointer<Utf8> Function(
  Pointer<JSContext> ctx,
  Pointer<JSValue> val,
  Pointer<IntPtr> plen,
)
_jsToCString = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<Utf8> Function(
          Pointer<JSContext>,
          Pointer<JSValue>,
          Pointer<IntPtr>,
        )
      >
    >('jsToCString')
    .asFunction();

/// void jsFreeCString(JSContext *ctx, const char *ptr)
final void Function(Pointer<JSContext> ctx, Pointer<Utf8> val)
jsFreeCString = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<JSContext>, Pointer<Utf8>)>>(
      'jsFreeCString',
    )
    .asFunction(isLeaf: true);

String jsToCString(Pointer<JSContext> ctx, Pointer<JSValue> val) {
  final lenPtr = _scratch.cStringLength;
  final ptr = _jsToCString(ctx, val, lenPtr);
  if (ptr.address == 0) {
    final exc = jsGetException(ctx);
    if (exc.address != 0) jsFreeValue(ctx, exc);
    throw Exception('JSValue cannot convert to string');
  }
  try {
    final length = lenPtr.value;
    if (length == 0) return '';
    final bytes = ptr.cast<Uint8>().asTypedList(length);
    // Utf8Decoder silently drops a leading BOM: decode past it and restore it.
    if (length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      return '\uFEFF${utf8.decode(Uint8List.sublistView(bytes, 3), allowMalformed: true)}';
    }
    return utf8.decode(bytes, allowMalformed: true);
  } finally {
    jsFreeCString(ctx, ptr);
  }
}

/// DLLEXPORT uint32_t jsNewClass(JSContext *ctx, const char *name)
final int Function(Pointer<JSContext> ctx, Pointer<Utf8> name)
_jsNewClass = _qjsLib
    .lookup<NativeFunction<Uint32 Function(Pointer<JSContext>, Pointer<Utf8>)>>(
      'jsNewClass',
    )
    .asFunction();

int jsNewClass(Pointer<JSContext> ctx, String name) {
  final utf8name = name.toNativeUtf8();
  try {
    return _jsNewClass(ctx, utf8name);
  } finally {
    malloc.free(utf8name);
  }
}

/// DLLEXPORT JSValue *jsNewObjectClass(JSContext *ctx, uint32_t QJSClassId, void *opaque)
final Pointer<JSValue> Function(Pointer<JSContext> ctx, int classId, int opaque)
jsNewObjectClass = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(Pointer<JSContext>, Uint32, IntPtr)
      >
    >('jsNewObjectClass')
    .asFunction(isLeaf: true);

/// DLLEXPORT void *jsGetObjectOpaque(JSValue *obj, uint32_t classid)
final int Function(Pointer<JSValue> obj, int classid) jsGetObjectOpaque =
    _qjsLib
        .lookup<NativeFunction<IntPtr Function(Pointer<JSValue>, Uint32)>>(
          'jsGetObjectOpaque',
        )
        .asFunction(isLeaf: true);

/// uint8_t *jsGetArrayBuffer(JSContext *ctx, size_t *psize, JSValueConst *obj)
final Pointer<Uint8> Function(
  Pointer<JSContext> ctx,
  Pointer<IntPtr> psize,
  Pointer<JSValue> val,
)
jsGetArrayBuffer = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<Uint8> Function(
          Pointer<JSContext>,
          Pointer<IntPtr>,
          Pointer<JSValue>,
        )
      >
    >('jsGetArrayBuffer')
    .asFunction(isLeaf: true);

/// TypedArray element kinds aligned strictly with QuickJS `JSTypedArrayEnum`.
enum JsTypedArrayKind {
  uint8Clamped(0, 1),
  int8(1, 1),
  uint8(2, 1),
  int16(3, 2),
  uint16(4, 2),
  int32(5, 4),
  uint32(6, 4),
  bigInt64(7, 8),
  bigUint64(8, 8),
  float16(9, 2),
  float32(10, 4),
  float64(11, 8);

  const JsTypedArrayKind(this._nativeType, this.bytesPerElement);

  final int _nativeType;

  /// Byte width of a single element of this TypedArray kind.
  final int bytesPerElement;
}

/// Package-internal conversion helpers for [JsTypedArrayKind].
int jsTypedArrayKindNativeValue(JsTypedArrayKind kind) => kind._nativeType;

JsTypedArrayKind? jsTypedArrayKindFromNative(int value) {
  if (value < 0 || value >= JsTypedArrayKind.values.length) return null;
  final candidate = JsTypedArrayKind.values[value];
  return candidate._nativeType == value ? candidate : null;
}

/// A native buffer whose ownership can be transferred to a QuickJS TypedArray.
///
/// The buffer is allocated outside the Dart heap. Call [dispose] when it is
/// no longer needed, unless it has been passed to `QuickJsRuntime`, in which
/// case QuickJS owns it and will release it during garbage collection.
final class JsTypedArrayTransfer {
  final Pointer<Uint8> pointer;
  final int byteLength;

  /// Strongly typed element kind for this transfer buffer.
  final JsTypedArrayKind kind;
  bool _transferred = false;

  JsTypedArrayTransfer(this.pointer, this.byteLength, this.kind) {
    if (byteLength < 0) {
      throw ArgumentError.value(byteLength, 'byteLength', 'must be >= 0');
    }
    if (pointer.address == 0) {
      throw ArgumentError.value(pointer, 'pointer', 'must not be nullptr');
    }
    if (byteLength % kind.bytesPerElement != 0) {
      throw ArgumentError.value(
        byteLength,
        'byteLength',
        'must be a multiple of ${kind.bytesPerElement} for $kind',
      );
    }
    if ((pointer.address & (kind.bytesPerElement - 1)) != 0) {
      throw ArgumentError.value(
        pointer,
        'pointer',
        'must be ${kind.bytesPerElement}-byte aligned for $kind',
      );
    }
  }

  /// Allocate a buffer for [elementCount] elements of [kind] for a zero-copy
  /// Dart-to-native handoff.
  factory JsTypedArrayTransfer.of(JsTypedArrayKind kind, int elementCount) {
    if (elementCount < 0) {
      throw ArgumentError.value(elementCount, 'elementCount');
    }
    // Guard against signed 64-bit integer overflow when multiplying
    // `elementCount * kind.bytesPerElement`.
    const maxInt64 = 0x7fffffffffffffff;
    final maxElements = maxInt64 ~/ kind.bytesPerElement;
    if (elementCount > maxElements) {
      throw ArgumentError.value(
        elementCount,
        'elementCount',
        'byteLength overflow',
      );
    }
    final byteLength = elementCount * kind.bytesPerElement;
    final pointer = jsAllocBuffer(byteLength);
    if (pointer.address == 0) throw StateError('Out of memory');
    return JsTypedArrayTransfer(pointer, byteLength, kind);
  }

  /// The native-owned bytes. Writes are visible to the eventual JS view.
  Uint8List get bytes {
    if (_transferred) {
      throw StateError('TypedArray buffer was already transferred or disposed');
    }
    return pointer.asTypedList(byteLength);
  }

  /// Whether ownership of this native buffer has been transferred to QuickJS
  /// or released via [dispose].
  bool get isTransferred => _transferred;

  /// Release the buffer if ownership has not been transferred.
  void dispose() {
    if (_transferred) return;
    _transferred = true;
    jsFreeBuffer(pointer);
  }

  Pointer<Uint8> takeOwnership() {
    if (_transferred) {
      throw StateError('TypedArray buffer was already transferred or disposed');
    }
    _transferred = true;
    return pointer;
  }
}

/// Package-internal accessor for the native QuickJS TypedArray kind tag.
int jsTypedArrayTransferNativeType(JsTypedArrayTransfer transfer) =>
    transfer.kind._nativeType;

/// JSValue *jsNewTypedArray(JSContext *ctx, const uint8_t *buf, size_t len, int32_t type)
final Pointer<JSValue> Function(
  Pointer<JSContext> ctx,
  Pointer<Uint8> buf,
  int len,
  int type,
)
jsNewTypedArray = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(
          Pointer<JSContext>,
          Pointer<Uint8>,
          IntPtr,
          Int32,
        )
      >
    >('jsNewTypedArray')
    .asFunction(isLeaf: true);

/// JSValue *jsNewTypedArrayOwned(JSContext *ctx, uint8_t *buf, size_t len, int32_t type)
final Pointer<JSValue> Function(
  Pointer<JSContext> ctx,
  Pointer<Uint8> buf,
  int len,
  int type,
)
jsNewTypedArrayOwned = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(
          Pointer<JSContext>,
          Pointer<Uint8>,
          IntPtr,
          Int32,
        )
      >
    >('jsNewTypedArrayOwned')
    .asFunction(isLeaf: true);

/// uint8_t *jsGetTypedArrayData(JSContext *ctx, JSValueConst *val, size_t *plength, int32_t *ptype)
final Pointer<Uint8> Function(
  Pointer<JSContext> ctx,
  Pointer<JSValue> val,
  Pointer<IntPtr> plength,
  Pointer<Int32> ptype,
)
jsGetTypedArrayData = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<Uint8> Function(
          Pointer<JSContext>,
          Pointer<JSValue>,
          Pointer<IntPtr>,
          Pointer<Int32>,
        )
      >
    >('jsGetTypedArrayData')
    .asFunction(isLeaf: true);

/// int32_t jsIsFunction(JSContext *ctx, JSValueConst *val)
final int Function(Pointer<JSContext> ctx, Pointer<JSValue> val) jsIsFunction =
    _qjsLib
        .lookup<
          NativeFunction<Int32 Function(Pointer<JSContext>, Pointer<JSValue>)>
        >('jsIsFunction')
        .asFunction(isLeaf: true);

/// int32_t jsIsPromise(JSContext *ctx, JSValueConst *val)
final int Function(Pointer<JSContext> ctx, Pointer<JSValue> val) jsIsPromise =
    _qjsLib
        .lookup<
          NativeFunction<Int32 Function(Pointer<JSContext>, Pointer<JSValue>)>
        >('jsIsPromise')
        .asFunction(isLeaf: true);

/// int32_t jsIsArray(JSContext *ctx, JSValueConst *val)
final int Function(Pointer<JSContext> ctx, Pointer<JSValue> val) jsIsArray =
    _qjsLib
        .lookup<
          NativeFunction<Int32 Function(Pointer<JSContext>, Pointer<JSValue>)>
        >('jsIsArray')
        .asFunction(isLeaf: true);

/// DLLEXPORT int32_t jsIsError(JSContext *ctx, JSValueConst *val);
final int Function(Pointer<JSContext> ctx, Pointer<JSValue> val) jsIsError =
    _qjsLib
        .lookup<
          NativeFunction<Int32 Function(Pointer<JSContext>, Pointer<JSValue>)>
        >('jsIsError')
        .asFunction(isLeaf: true);

/// DLLEXPORT JSValue *jsNewError(JSContext *ctx);
final Pointer<JSValue> Function(Pointer<JSContext> ctx) jsNewError = _qjsLib
    .lookup<NativeFunction<Pointer<JSValue> Function(Pointer<JSContext>)>>(
      'jsNewError',
    )
    .asFunction(isLeaf: true);

/// JSValue *jsGetProperty(JSContext *ctx, JSValueConst *this_obj,
///                           JSAtom prop)
final Pointer<JSValue> Function(
  Pointer<JSContext> ctx,
  Pointer<JSValue> thisObj,
  int prop,
)
jsGetProperty = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(Pointer<JSContext>, Pointer<JSValue>, Uint32)
      >
    >('jsGetProperty')
    .asFunction();

/// int jsDefinePropertyValue(JSContext *ctx, JSValueConst *this_obj,
///                           JSAtom prop, JSValue *val, int flags)
final int Function(
  Pointer<JSContext> ctx,
  Pointer<JSValue> thisObj,
  int prop,
  Pointer<JSValue> val,
  int flag,
)
jsDefinePropertyValue = _qjsLib
    .lookup<
      NativeFunction<
        Int32 Function(
          Pointer<JSContext>,
          Pointer<JSValue>,
          Uint32,
          Pointer<JSValue>,
          Int32,
        )
      >
    >('jsDefinePropertyValue')
    .asFunction(isLeaf: true);

/// void jsFreeAtom(JSContext *ctx, JSAtom v)
final void Function(Pointer<JSContext> ctx, int v) jsFreeAtom = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<JSContext>, Uint32)>>(
      'jsFreeAtom',
    )
    .asFunction(isLeaf: true);

/// JSValue *jsGetPropertyUint32(JSContext *ctx, JSValueConst *this_obj, uint32_t idx)
final Pointer<JSValue> Function(
  Pointer<JSContext> ctx,
  Pointer<JSValue> thisObj,
  int idx,
)
jsGetPropertyUint32 = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(Pointer<JSContext>, Pointer<JSValue>, Uint32)
      >
    >('jsGetPropertyUint32')
    .asFunction();

/// int jsDefinePropertyValueUint32(JSContext *ctx, JSValueConst *this_obj,
///                                 uint32_t idx, JSValue *val, int flags)
final int Function(
  Pointer<JSContext> ctx,
  Pointer<JSValue> thisObj,
  int idx,
  Pointer<JSValue> val,
  int flag,
)
jsDefinePropertyValueUint32 = _qjsLib
    .lookup<
      NativeFunction<
        Int32 Function(
          Pointer<JSContext>,
          Pointer<JSValue>,
          Uint32,
          Pointer<JSValue>,
          Int32,
        )
      >
    >('jsDefinePropertyValueUint32')
    .asFunction(isLeaf: true);

/// JSAtom jsValueToAtom(JSContext *ctx, JSValueConst *val)
final int Function(Pointer<JSContext> ctx, Pointer<JSValue> val) jsValueToAtom =
    _qjsLib
        .lookup<
          NativeFunction<Uint32 Function(Pointer<JSContext>, Pointer<JSValue>)>
        >('jsValueToAtom')
        .asFunction();

/// JSValue *jsAtomToValue(JSContext *ctx, JSAtom val)
final Pointer<JSValue> Function(Pointer<JSContext> ctx, int val) jsAtomToValue =
    _qjsLib
        .lookup<
          NativeFunction<Pointer<JSValue> Function(Pointer<JSContext>, Uint32)>
        >('jsAtomToValue')
        .asFunction(isLeaf: true);

/// int jsGetOwnPropertyNames(JSContext *ctx, JSPropertyEnum **ptab,
///                           uint32_t *plen, JSValueConst *obj, int flags)
final int Function(
  Pointer<JSContext> ctx,
  Pointer<Pointer<JSPropertyEnum>> ptab,
  Pointer<Uint32> plen,
  Pointer<JSValue> obj,
  int flags,
)
jsGetOwnPropertyNames = _qjsLib
    .lookup<
      NativeFunction<
        Int32 Function(
          Pointer<JSContext>,
          Pointer<Pointer<JSPropertyEnum>>,
          Pointer<Uint32>,
          Pointer<JSValue>,
          Int32,
        )
      >
    >('jsGetOwnPropertyNames')
    .asFunction();

/// JSAtom jsPropertyEnumGetAtom(JSPropertyEnum *ptab, int i)
final int Function(Pointer<JSPropertyEnum> ptab, int i)
jsPropertyEnumGetAtom = _qjsLib
    .lookup<NativeFunction<Uint32 Function(Pointer<JSPropertyEnum>, Int32)>>(
      'jsPropertyEnumGetAtom',
    )
    .asFunction(isLeaf: true);

/// uint32_t sizeOfJSValue()
final int Function() _sizeOfJSValue = _qjsLib
    .lookup<NativeFunction<Uint32 Function()>>('sizeOfJSValue')
    .asFunction(isLeaf: true);

final sizeOfJSValue = _sizeOfJSValue();

/// void setJSValueList(JSValue *list, int i, JSValue *val)
final void Function(Pointer<JSValue> list, int i, Pointer<JSValue> val)
setJSValueList = _qjsLib
    .lookup<
      NativeFunction<Void Function(Pointer<JSValue>, Uint32, Pointer<JSValue>)>
    >('setJSValueList')
    .asFunction(isLeaf: true);

/// JSValue *jsCall(JSContext *ctx, JSValueConst *func_obj, JSValueConst *this_obj,
///                 int argc, JSValueConst *argv)
final Pointer<JSValue> Function(
  Pointer<JSContext> ctx,
  Pointer<JSValue> funcObj,
  Pointer<JSValue> thisObj,
  int argc,
  Pointer<JSValue> argv,
)
_jsCall = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(
          Pointer<JSContext>,
          Pointer<JSValue>,
          Pointer<JSValue>,
          Int32,
          Pointer<JSValue>,
        )
      >
    >('jsCall')
    .asFunction();

Pointer<JSValue> jsCall(
  Pointer<JSContext> ctx,
  Pointer<JSValue> funcObj,
  Pointer<JSValue> thisObj,
  List<Pointer<JSValue>> argv,
) {
  final jsArgs = calloc<Uint8>(
    argv.isNotEmpty ? sizeOfJSValue * argv.length : 1,
  ).cast<JSValue>();
  final Pointer<JSValue> jsRet;
  try {
    for (int i = 0; i < argv.length; ++i) {
      Pointer<JSValue> jsArg = argv[i];
      setJSValueList(jsArgs, i, jsArg);
    }
    // Native jsCall dups the callee for the duration of the call, so no extra
    // Dart-side dup/free round trip (2 FFI + 1 heap cell) is needed.
    jsRet = _jsCall(ctx, funcObj, thisObj, argv.length, jsArgs);
  } finally {
    calloc.free(jsArgs);
  }
  // Only wake a running [dispatch] loop, and only when there is work for it.
  // Without the guard the message queues on a ReceivePort nobody listens to
  // and the engine's port buffer grows for the life of the runtime.
  final rt = jsGetRuntime(ctx);
  final opaque = runtimeOpaques[rt];
  wakeEventLoop(opaque, hasNativeWork(rt, opaque));
  return jsRet;
}

/// int jsIsException(JSValueConst *val)
final int Function(Pointer<JSValue> val) jsIsException = _qjsLib
    .lookup<NativeFunction<Int32 Function(Pointer<JSValue>)>>('jsIsException')
    .asFunction(isLeaf: true);

/// JSValue *jsGetException(JSContext *ctx)
final Pointer<JSValue> Function(Pointer<JSContext> ctx) jsGetException = _qjsLib
    .lookup<NativeFunction<Pointer<JSValue> Function(Pointer<JSContext>)>>(
      'jsGetException',
    )
    .asFunction(isLeaf: true);

/// int jsExecutePendingJob(JSRuntime *rt)
final int Function(Pointer<JSRuntime> ctx) jsExecutePendingJob = _qjsLib
    .lookup<NativeFunction<Int32 Function(Pointer<JSRuntime>)>>(
      'jsExecutePendingJob',
    )
    .asFunction();

/// int32_t jsExecutePendingJobs(JSRuntime *rt, int32_t max_jobs,
///     int32_t *out_error)
final int Function(Pointer<JSRuntime>, int, Pointer<Int32>)
_jsExecutePendingJobs = _qjsLib
    .lookup<
      NativeFunction<Int32 Function(Pointer<JSRuntime>, Int32, Pointer<Int32>)>
    >('jsExecutePendingJobs')
    .asFunction();

bool _pendingJobsErrorOutInUse = false;

/// Runs up to [maxJobs] pending jobs in one FFI transition / accounting
/// window. Returns `(completed, failed)`; when `failed` is true the failing
/// job's exception is pending on the context.
(int, bool) jsExecutePendingJobsBatch(Pointer<JSRuntime> rt, int maxJobs) {
  if (maxJobs <= 0) return (0, false);
  final clamped = maxJobs > 0x7fffffff ? 0x7fffffff : maxJobs;
  if (!_pendingJobsErrorOutInUse) {
    _pendingJobsErrorOutInUse = true;
    final out = _scratch.pendingJobsErrorOut;
    out.value = 0;
    try {
      final n = _jsExecutePendingJobs(rt, clamped, out);
      return (n, out.value != 0);
    } finally {
      _pendingJobsErrorOutInUse = false;
    }
  }
  final tempOut = calloc<Int32>();
  try {
    final n = _jsExecutePendingJobs(rt, clamped, tempOut);
    return (n, tempOut.value != 0);
  } finally {
    calloc.free(tempOut);
  }
}

/// JSValue *jsNewPromiseCapability(JSContext *ctx, JSValue *resolving_funcs)
final Pointer<JSValue> Function(
  Pointer<JSContext> ctx,
  Pointer<JSValue> resolvingFuncs,
)
jsNewPromiseCapability = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(Pointer<JSContext>, Pointer<JSValue>)
      >
    >('jsNewPromiseCapability')
    .asFunction();

/// void jsFree(JSContext *ctx, void *ptab)
final void Function(Pointer<JSContext> ctx, Pointer<JSPropertyEnum> ptab)
jsFree = _qjsLib
    .lookup<
      NativeFunction<Void Function(Pointer<JSContext>, Pointer<JSPropertyEnum>)>
    >('jsFree')
    .asFunction(isLeaf: true);

/// JS_STRIP_SOURCE: drop function source text from compiled code.
const int jsStripSource = 1 << 0;

/// void jsSetStripInfo(JSRuntime *rt, int32_t flags)
final void Function(Pointer<JSRuntime> rt, int flags) jsSetStripInfo = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<JSRuntime>, Int32)>>(
      'jsSetStripInfo',
    )
    .asFunction(isLeaf: true);

/// int32_t jsGetStripInfo(JSRuntime *rt)
final int Function(Pointer<JSRuntime> rt) jsGetStripInfo = _qjsLib
    .lookup<NativeFunction<Int32 Function(Pointer<JSRuntime>)>>(
      'jsGetStripInfo',
    )
    .asFunction(isLeaf: true);

/// JSValue *jsNewWebNatives(JSContext *ctx)
final Pointer<JSValue> Function(Pointer<JSContext> ctx) jsNewWebNatives =
    _qjsLib
        .lookup<NativeFunction<Pointer<JSValue> Function(Pointer<JSContext>)>>(
          'jsNewWebNatives',
        )
        .asFunction();
