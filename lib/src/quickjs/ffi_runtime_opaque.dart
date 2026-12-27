part of 'ffi.dart';

/// int32_t *jsRuntimeFreedCountPtr(JSRuntime *rt)
final Pointer<Int32> Function(Pointer<JSRuntime>) _jsRuntimeFreedCountPtr =
    _qjsLib
        .lookup<NativeFunction<Pointer<Int32> Function(Pointer<JSRuntime>)>>(
          'jsRuntimeFreedCountPtr',
        )
        .asFunction(isLeaf: true);

/// size_t jsDrainFreedDartObjects(JSRuntime *rt, uintptr_t *out, size_t cap)
final int Function(Pointer<JSRuntime>, Pointer<UintPtr>, int)
_jsDrainFreedDartObjects = _qjsLib
    .lookup<
      NativeFunction<Size Function(Pointer<JSRuntime>, Pointer<UintPtr>, Size)>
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
  final useSharedBuf = !_freedDrainBufInUse;
  final Pointer<UintPtr> drainBuf;
  if (useSharedBuf) {
    drainBuf = _scratch.freedDrainBuf;
    _freedDrainBufInUse = true;
  } else {
    drainBuf = malloc<UintPtr>(_kFreedDrainCap);
  }
  op.drainingFreedDartObjects = true;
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

typedef JSChannelCallback =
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

/// JSRuntime *jsNewRuntimeEx(JSChannel channel, int64_t timeout,
///     int32_t scrub_memory_on_free)
final Pointer<JSRuntime> Function(
  Pointer<NativeFunction<_JSChannelNative>>,
  int,
  int,
)
_jsNewRuntimeEx = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSRuntime> Function(
          Pointer<NativeFunction<_JSChannelNative>>,
          Int64,
          Int32,
        )
      >
    >('jsNewRuntimeEx')
    .asFunction();

class RuntimeOpaque {
  final JSChannelCallback _channel;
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
  final bool scrubMemoryOnFree;
  final Pointer<Int32> freedCountPtr;
  int? _dartObjectClassId;

  /// Captured native `BigInt` constructor from context bootstrap (before any
  /// user script runs), freed when the context is destroyed.
  Pointer<JSValue>? intrinsicBigInt;

  RuntimeOpaque(
    this._channel,
    this.port,
    this.memoryLimit,
    this.freedCountPtr, {
    this.scrubMemoryOnFree = false,
  });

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

final Map<Pointer<JSRuntime>, RuntimeOpaque> runtimeOpaques =
    <Pointer<JSRuntime>, RuntimeOpaque>{};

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
  try {
    final runtimeOpaque = runtimeOpaqueForContext(ctx);
    assert(
      runtimeOpaque != null,
      'The requested runtime opaque does not exist: $ctx',
    );
    if (runtimeOpaque == null) return nullptr;
    return runtimeOpaque._channel(ctx, type, argv);
  } catch (_) {
    // Never allow a Dart exception to escape a Pointer.fromFunction callback
    // (which aborts the Dart VM). Native js_channel / js_module_loader handle
    // nullptr safely.
    return nullptr;
  }
}

Pointer<JSRuntime> jsNewRuntime(
  JSChannelCallback callback,
  int timeout,
  ReceivePort? port, {
  int? memoryLimit,
  bool scrubMemoryOnFree = false,
}) {
  final rt = _jsNewRuntimeEx(
    Pointer.fromFunction(channelDispacher),
    timeout,
    scrubMemoryOnFree ? 1 : 0,
  );
  if (rt.address == 0) {
    throw StateError('Out of memory allocating JSRuntime');
  }
  runtimeOpaques[rt] = RuntimeOpaque(
    callback,
    port,
    memoryLimit,
    _jsRuntimeFreedCountPtr(rt),
    scrubMemoryOnFree: scrubMemoryOnFree,
  );
  return rt;
}

/// void jsFreeRuntime(JSRuntime *rt)
final void Function(Pointer<JSRuntime>) _jsFreeRuntime = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<JSRuntime>)>>('jsFreeRuntime')
    .asFunction();

/// Release all Dart-side references while [ctx] is still valid.
///
/// QuickJS contexts must be released before the runtime, and [JsRef] cleanup
/// needs the context to free underlying `JSValue` handles.
void jsReleaseRuntimeRefs(Pointer<JSRuntime> rt, Pointer<JSContext> ctx) {
  final opaque = runtimeOpaques[rt];
  if (opaque == null) return;
  drainFreedDartObjects(rt, opaque);
  while (opaque._ref.isNotEmpty) {
    opaque._ref.values.first.destroy();
  }
  drainFreedDartObjects(rt, opaque);
}

void jsFreeRuntime(Pointer<JSRuntime> rt) {
  // Keep [runtimeOpaques] until after ref cleanup so nested [destroy]/[free]
  // can still [removeRef] (e.g. Future resolve/reject held by _DartObject).
  final opaque = runtimeOpaques[rt];
  if (opaque != null) {
    drainFreedDartObjects(rt, opaque);
    while (opaque._ref.isNotEmpty) {
      opaque._ref.values.first.destroy();
    }
    drainFreedDartObjects(rt, opaque);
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
}

/// JSContext *jsNewContext(JSRuntime *rt)
final Pointer<JSContext> Function(Pointer<JSRuntime> rt) _jsNewContext = _qjsLib
    .lookup<NativeFunction<Pointer<JSContext> Function(Pointer<JSRuntime>)>>(
      'jsNewContext',
    )
    .asFunction();

Pointer<JSContext> jsNewContext(Pointer<JSRuntime> rt) {
  final ctx = _jsNewContext(rt);
  if (ctx.address == 0) throw StateError('Context create failed');
  final runtimeOpaque = runtimeOpaques[rt];
  if (runtimeOpaque == null) {
    _jsFreeContext(ctx);
    throw StateError('Runtime has been released');
  }
  runtimeOpaque._dartObjectClassId = jsNewClass(ctx, 'DartObject');
  final addr = ctx.address;
  _contextOpaques[addr] = runtimeOpaque;
  _lastCtxAddr = addr;
  _lastCtxOpaque = runtimeOpaque;
  // Capture intrinsic BigInt constructor before any user code can tamper with
  // `globalThis.BigInt`.
  final bigIntVal = jsEval(ctx, 'BigInt', '<intrinsic>', kJsEvalFlagGlobal);
  if (bigIntVal.address != 0 && jsIsException(bigIntVal) == 0) {
    runtimeOpaque.intrinsicBigInt = bigIntVal;
  } else if (bigIntVal.address != 0) {
    jsFreeValue(ctx, bigIntVal);
    final exc = jsGetException(ctx);
    if (exc.address != 0) jsFreeValue(ctx, exc);
  }
  return ctx;
}

/// void jsFreeContext(JSContext *ctx)
final void Function(Pointer<JSContext>) _jsFreeContext = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<JSContext>)>>('jsFreeContext')
    .asFunction();

void jsFreeContext(Pointer<JSContext> ctx) {
  final addr = ctx.address;
  final op = _contextOpaques.remove(addr);
  final intrinsicBigInt = op?.intrinsicBigInt;
  if (intrinsicBigInt != null) {
    op!.intrinsicBigInt = null;
    jsFreeValue(ctx, intrinsicBigInt);
  }
  if (_lastCtxAddr == addr) {
    _lastCtxAddr = 0;
    _lastCtxOpaque = null;
  }
  _jsFreeContext(ctx);
}
