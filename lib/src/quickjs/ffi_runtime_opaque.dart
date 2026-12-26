part of 'ffi.dart';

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
