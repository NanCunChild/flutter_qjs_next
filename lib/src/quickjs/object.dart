/*
 * @Description: wrap object
 * @Author: ekibun
 * @Date: 2020-10-02 13:49:03
 * @LastEditors: ekibun
 * @LastEditTime: 2020-10-03 22:21:31
 */
part of 'quickjs_runtime.dart';

/// Callable handle to a JavaScript or Dart function across the QuickJS bridge.
abstract class JsInvokable extends JsRef {
  dynamic invoke(List args, [dynamic thisVal]);

  /// Decrements this reference count by one, releasing the underlying native
  /// handle once the count drops below zero (alias of [free]).
  ///
  /// If [dup] was called to retain an additional reference, call [dispose] or
  /// [free] once per matching retention.
  void dispose() => free();

  static dynamic _wrap(dynamic func) {
    return func is JsInvokable
        ? func
        : func is Function
        ? _DartFunction(func)
        : func;
  }
}

class _DartFunction extends JsInvokable {
  final Function _func;
  _DartFunction(this._func);

  /// Whether [_func] takes a named `thisVal` (computed once, not per call).
  late final bool _passThis = RegExp(
    '{.*thisVal.*}',
  ).hasMatch(_func.runtimeType.toString());

  dynamic _invokeRaw(List args, [dynamic thisVal]) {
    // Dynamic closure calls for common arities avoid Function.apply's
    // per-call argument-array / descriptor construction; semantics (arity
    // and type errors) are the same as Function.apply.
    final dynamic f = _func;
    if (!_passThis) {
      switch (args.length) {
        case 0:
          return f();
        case 1:
          return f(args[0]);
        case 2:
          return f(args[0], args[1]);
        case 3:
          return f(args[0], args[1], args[2]);
        case 4:
          return f(args[0], args[1], args[2], args[3]);
      }
      return Function.apply(_func, args);
    }
    switch (args.length) {
      case 0:
        return f(thisVal: thisVal);
      case 1:
        return f(args[0], thisVal: thisVal);
      case 2:
        return f(args[0], args[1], thisVal: thisVal);
    }
    return Function.apply(_func, args, {#thisVal: thisVal});
  }

  @override
  dynamic invoke(List args, [thisVal]) {
    try {
      return _invokeRaw(args, thisVal);
    } finally {
      // Release even when the host function throws.
      JsRef.freeRecursive(args);
      JsRef.freeRecursive(thisVal);
    }
  }

  @override
  String toString() {
    return _func.toString();
  }

  @override
  void destroy() {}
}

/// implement this to capture js object release.
class _DartObject extends JsRef implements JSRefLeakable {
  Object? _obj;
  Pointer<JSContext>? _ctx;
  RuntimeOpaque? _opaque;
  _DartObject(Pointer<JSContext> ctx, dynamic obj) {
    _ctx = ctx;
    _obj = obj;
    if (obj is JsRef) obj.dup();
    final op = runtimeOpaqueForContext(ctx);
    _opaque = op;
    op?.addRef(this);
  }

  static _DartObject? fromAddress(Pointer<JSRuntime> rt, int val) {
    final ref = runtimeOpaques[rt]?.refById(val);
    return ref is _DartObject ? ref : null;
  }

  @override
  String toString() {
    if (_ctx == null) return "DartObject(released)";
    return _obj.toString();
  }

  @override
  void destroy() {
    final ctx = _ctx;
    final obj = _obj;
    final op = _opaque;
    _ctx = null;
    _obj = null;
    _opaque = null;
    if (ctx == null) return;
    (op ?? runtimeOpaqueForContext(ctx))?.removeRef(this);
    if (obj is JsRef) obj.free();
  }
}

/// Standard machine-readable error codes populated on [JsError.code].
abstract final class JsErrorCode {
  static const String cancelled = 'cancelled';
  static const String moduleNotFound = 'module_not_found';
  static const String isolateExited = 'isolate_exited';
  static const String isolateSpawnFailed = 'isolate_spawn_failed';
  static const String isolateInitFailed = 'isolate_init_failed';
  static const String isolateError = 'isolate_error';
}

/// Immutable JavaScript exception wrapper implementing [Exception].
final class JsError extends _IsolateEncodable implements Exception {
  final String message;
  final String stack;

  /// Optional stable machine-readable error code (for example
  /// [JsErrorCode.moduleNotFound] or a host-defined value).
  final String? code;

  /// Optional error category / name (for example `ModuleError` or
  /// `CancellationError`).
  final String? category;

  /// Set when execution stopped because a native interrupt fired.
  final JsInterruptReason? interruptReason;

  JsError._raw(
    this.message,
    this.stack,
    this.code,
    this.category,
    this.interruptReason,
  );

  factory JsError(
    Object? message, [
    Object? stack,
    String? code,
    String? category,
    JsInterruptReason? interruptReason,
  ]) {
    if (message is JsError) {
      return JsError._raw(
        message.message,
        message.stack,
        code ?? message.code,
        category ?? message.category,
        interruptReason ?? message.interruptReason,
      );
    }
    return JsError._raw(
      message.toString(),
      (stack ?? StackTrace.current).toString(),
      code,
      category,
      interruptReason,
    );
  }

  /// Creates a structured [JsError] with named fields.
  factory JsError.structured({
    required String message,
    String? stack,
    String? code,
    String? category,
    JsInterruptReason? interruptReason,
  }) => JsError._raw(
    message,
    stack ?? StackTrace.current.toString(),
    code,
    category,
    interruptReason,
  );

  /// Returns a copy of this error with the given fields replaced.
  ///
  /// Set [clearCode], [clearCategory], or [clearInterruptReason] to `true` to
  /// explicitly reset the corresponding nullable field to `null`.
  JsError copyWith({
    String? message,
    String? stack,
    String? code,
    String? category,
    JsInterruptReason? interruptReason,
    bool clearCode = false,
    bool clearCategory = false,
    bool clearInterruptReason = false,
  }) => JsError._raw(
    message ?? this.message,
    stack ?? this.stack,
    clearCode ? null : (code ?? this.code),
    clearCategory ? null : (category ?? this.category),
    clearInterruptReason ? null : (interruptReason ?? this.interruptReason),
  );

  @override
  String toString() {
    return stack.isEmpty ? message : "$message\n$stack";
  }

  static JsError? _decode(Map obj) {
    if (obj.containsKey(#jsError)) {
      final rawReason = obj[#jsInterruptReason];
      JsInterruptReason? reason;
      if (rawReason is int &&
          rawReason >= 0 &&
          rawReason < JsInterruptReason.values.length) {
        reason = JsInterruptReason.values[rawReason];
      }
      return JsError(
        obj[#jsError],
        obj[#jsErrorStack],
        obj[#jsErrorCode] as String?,
        obj[#jsErrorCategory] as String?,
        reason,
      );
    }
    return null;
  }

  @override
  Map _encode() {
    return {
      #jsError: message,
      #jsErrorStack: stack,
      #jsErrorCode: code,
      #jsErrorCategory: category,
      #jsInterruptReason: interruptReason?.index,
    };
  }
}

/// JS Object reference
/// call [free] to release js object.
class _JSObject extends JsRef implements JSRefLeakable {
  Pointer<JSValue>? _val;
  Pointer<JSContext>? _ctx;
  Pointer<JSRuntime>? _rt;
  RuntimeOpaque? _opaque;

  /// Create
  _JSObject(Pointer<JSContext> ctx, Pointer<JSValue> val) {
    this._ctx = ctx;
    final rt = jsGetRuntime(ctx);
    this._rt = rt;
    final opaque = runtimeOpaques[rt];
    this._opaque = opaque;
    this._val = jsDupValue(ctx, val);
    opaque?.addRef(this);
  }

  @override
  void destroy() {
    final ctx = _ctx;
    final val = _val;
    final opaque = _opaque;
    _val = null;
    _ctx = null;
    _rt = null;
    _opaque = null;
    if (ctx == null || val == null) return;
    opaque?.removeRef(this);
    jsFreeValue(ctx, val);
  }

  @override
  String toString() {
    if (_ctx == null || _val == null) return "JSObject(released)";
    return jsToCString(_ctx!, _val!);
  }
}

/// JS function wrapper
class _JSFunction extends _JSObject implements JsInvokable, _IsolateEncodable {
  _JSFunction(Pointer<JSContext> ctx, Pointer<JSValue> val) : super(ctx, val);

  @override
  void dispose() => free();

  @override
  dynamic invoke(List<dynamic> args, [dynamic thisVal]) {
    final ctx = _ctx;
    final val = _val;
    final rt = _rt;
    if (ctx == null || val == null || rt == null) {
      throw JsError("InternalError: JSValue released");
    }
    final opaque = _opaque;
    if (opaque != null) opaque.activeCallDepth++;
    try {
      final frame = acquireFastBridgeFrame();
      final tempHandles = frame.tempHandles;
      final ownedBuffers = frame.ownedBuffers;
      final pooledBuffers = frame.pooledBuffers;
      Pointer<JSValue>? tempThis;
      var calledNative = false;
      try {
        var offset = 0;
        final argc = args.length;
        for (var i = 0; i < argc; i++) {
          offset = _encodeFastArg(ctx, frame, offset, args[i]);
        }
        final Pointer<JSValue> thisPtr;
        if (thisVal == null) {
          thisPtr = nullptr;
        } else if (thisVal is _JSObject) {
          final h = thisVal._val;
          if (h == null) throw JsError("InternalError: JSValue released");
          if (thisVal._ctx != ctx) {
            throw JsError(
              'TypeError: JsRef belongs to a different QuickJsRuntime',
            );
          }
          thisPtr = h;
        } else {
          tempThis = _dartToJs(ctx, thisVal);
          thisPtr = tempThis;
        }
        calledNative = true;
        jsCallFast(
          ctx,
          val,
          thisPtr,
          frame.argPtr,
          offset,
          argc,
          opaque?.dartObjectClassId ?? 0,
          frame.resPtr,
          kFastResBufBytes,
        );
      } catch (_) {
        if (!calledNative) {
          if (ownedBuffers.isNotEmpty) {
            for (var i = 0; i < ownedBuffers.length; i++) {
              jsFreeBuffer(ownedBuffers[i]);
            }
          }
          if (pooledBuffers.isNotEmpty) {
            for (var i = 0; i < pooledBuffers.length; i++) {
              jsFreePooledBuffer(pooledBuffers[i]);
            }
          }
        }
        ownedBuffers.clear();
        pooledBuffers.clear();
        releaseFastBridgeFrame();
        rethrow;
      } finally {
        ownedBuffers.clear();
        pooledBuffers.clear();
        var freedTemp = false;
        if (tempThis != null) {
          jsFreeValue(ctx, tempThis);
          freedTemp = true;
        }
        if (tempHandles.isNotEmpty) {
          for (var i = 0; i < tempHandles.length; i++) {
            jsFreeValue(ctx, tempHandles[i]);
          }
          tempHandles.clear();
          freedTemp = true;
        }
        if (freedTemp) {
          drainFreedDartObjects(rt, opaque);
        }
      }
      final flags = frame.resHeader[7];
      if (opaque == null || !opaque.eventLoopActive) {
        return _unpackFastResult(ctx, rt, opaque, frame, flags);
      }
      try {
        return _unpackFastResult(ctx, rt, opaque, frame, flags);
      } finally {
        // Coalesced wake-up, only when jobs / deferred finalizers are queued.
        wakeEventLoop(opaque, hasNativeWork(rt, opaque));
      }
    } finally {
      if (opaque != null) opaque.activeCallDepth--;
    }
  }

  Pointer<JSValue> _invoke(List<dynamic> args, [dynamic thisVal]) {
    final ctx = _ctx;
    final val = _val;
    if (ctx == null || val == null) {
      throw JsError("InternalError: JSValue released");
    }
    final opaque = _opaque;
    if (opaque != null) opaque.activeCallDepth++;
    final jsArgs = <Pointer<JSValue>>[];
    Pointer<JSValue>? jsThis;
    try {
      for (final arg in args) {
        jsArgs.add(_dartToJs(ctx, arg));
      }
      jsThis = _dartToJs(ctx, thisVal);
      return jsCall(ctx, val, jsThis, jsArgs);
    } finally {
      if (jsThis != null) jsFreeValue(ctx, jsThis);
      for (final jsArg in jsArgs) {
        jsFreeValue(ctx, jsArg);
      }
      if (opaque != null) opaque.activeCallDepth--;
    }
  }

  @override
  Map _encode() {
    return _IsolateFunction._new(this)._encode();
  }
}

/// Per-JsIsolateRuntime host-call session used to abandon pending calls on close
/// or termination and to keep handler registries scoped to one worker lifecycle.
class _IsolateHostSession {
  bool closed = false;
  int pendingHostCalls = 0;
  JsInterruptReason cancelReason = JsInterruptReason.cancelled;
  String cancelMessage = 'host call cancelled';
  final Completer<void> _closed = Completer<void>();
  final Set<void Function()> _cleanups = {};

  Future<void> get closedFuture => _closed.future;

  void addCleanup(void Function() fn) {
    if (closed) {
      try {
        fn();
      } catch (_) {}
      return;
    }
    _cleanups.add(fn);
  }

  void removeCleanup(void Function() fn) {
    _cleanups.remove(fn);
  }

  void close({
    JsInterruptReason reason = JsInterruptReason.cancelled,
    String? message,
  }) {
    if (!closed) {
      cancelReason = reason;
      if (message != null && message.isNotEmpty) {
        cancelMessage = message;
      }
    }
    closed = true;
    if (!_closed.isCompleted) _closed.complete();
    if (_cleanups.isNotEmpty) {
      final snapshot = List<void Function()>.of(_cleanups);
      _cleanups.clear();
      for (final fn in snapshot) {
        try {
          fn();
        } catch (_) {}
      }
    }
  }

  JsError cancelledError([String? fallbackMessage]) => JsError(
    cancelMessage.isNotEmpty
        ? cancelMessage
        : (fallbackMessage ?? 'host call cancelled'),
    null,
    JsErrorCode.cancelled,
    'CancellationError',
    cancelReason,
  );
}

/// Internal cross-isolate callable wrapper (exposed publicly only as [JsInvokable]).
class _IsolateFunction extends JsInvokable implements _IsolateEncodable {
  int? _isolateId;
  int? _localId;
  SendPort? _port;
  JsInvokable? _invokable;
  _IsolateHostSession? _session;
  _IsolateHostSession? _remoteSession;
  _IsolateFunction._fromId(
    this._isolateId,
    this._port, {
    _IsolateHostSession? remoteSession,
  }) : _remoteSession = remoteSession;

  static int _nextLocalId = 1;

  _IsolateFunction._new(this._invokable, {_IsolateHostSession? session})
    : _session = session {
    _localId = _nextLocalId++;
    _handlers[_localId!] = this;
  }

  _IsolateFunction._withSession(Function func, _IsolateHostSession session)
    : this._new(_DartFunction(func), session: session);

  static ReceivePort? _invokeHandler;
  static final Map<int, _IsolateFunction> _handlers = {};

  static SendPort get _handlePort {
    if (_invokeHandler == null) {
      _invokeHandler = ReceivePort();
      _invokeHandler!.listen((msg) async {
        final msgPort = msg[#port];
        final body = msg[#msg];
        final isControl = body == #dup || body == #free || body == #destroy;
        final handler = _handlers[msg[#handler]];
        final session = handler?._session;
        try {
          if (handler == null) {
            if (isControl) {
              if (msgPort != null) msgPort.send(null);
              return;
            }
            throw JsError('handler released');
          }
          if (isControl) {
            final ret = _encodeData(
              await handler._handle(body),
              session: session,
            );
            if (msgPort != null) msgPort.send(ret);
            return;
          }
          final ret = _encodeData(
            await handler._handle(body),
            session: session,
          );
          if (msgPort != null) msgPort.send(ret);
        } catch (e) {
          if (msgPort != null) {
            msgPort.send({#error: _encodeData(e, session: session)});
          }
        }
      });
    }
    return _invokeHandler!.sendPort;
  }

  Future<dynamic> _send(dynamic msg) async {
    final port = _port;
    if (port == null) return _handle(msg);
    final remoteSession = _remoteSession;
    if (remoteSession != null && remoteSession.closed) {
      throw remoteSession.cancelledError('JsIsolateRuntime closed');
    }
    final evaluatePort = ReceivePort();
    final completer = Completer<dynamic>();
    late final StreamSubscription<dynamic> sub;
    late final void Function() onSessionClosed;
    var done = false;
    void finishClose({bool cancelled = false}) {
      if (done) return;
      done = true;
      remoteSession?.removeCleanup(onSessionClosed);
      sub.cancel();
      evaluatePort.close();
      if (cancelled && !completer.isCompleted) {
        completer.completeError(
          remoteSession?.cancelledError('JsIsolateRuntime closed') ??
              JsError(
                'JsIsolateRuntime closed',
                null,
                JsErrorCode.cancelled,
                'CancellationError',
                JsInterruptReason.cancelled,
              ),
        );
      }
    }

    onSessionClosed = () => finishClose(cancelled: true);

    sub = evaluatePort.listen((result) {
      finishClose();
      if (completer.isCompleted) return;
      if (result is Map && result.containsKey(#error)) {
        completer.completeError(
          _decodeData(result[#error], session: remoteSession),
        );
      } else {
        completer.complete(_decodeData(result, session: remoteSession));
      }
    });
    remoteSession?.addCleanup(onSessionClosed);
    port.send({#handler: _isolateId, #msg: msg, #port: evaluatePort.sendPort});
    return completer.future;
  }

  static void _closeInvokeHandlerIfIdle() {
    if (_handlers.isEmpty) {
      _invokeHandler?.close();
      _invokeHandler = null;
    }
  }

  /// Releases every locally registered cross-isolate handler on this isolate
  /// and closes the shared static invoke [ReceivePort] so worker isolates can
  /// exit promptly.
  static void _disposeAllLocal() {
    final snapshot = List<_IsolateFunction>.of(_handlers.values);
    _handlers.clear();
    for (final handler in snapshot) {
      try {
        handler._invokable?.free();
      } catch (_) {}
      handler._invokable = null;
    }
    _invokeHandler?.close();
    _invokeHandler = null;
  }

  void _destroy() {
    final id = _localId;
    if (id != null) _handlers.remove(id);
    _invokable?.free();
    _invokable = null;
    _closeInvokeHandlerIfIdle();
  }

  void _sendControl(Symbol cmd) {
    final port = _port;
    if (port == null) {
      _handle(cmd);
      return;
    }
    port.send({#handler: _isolateId, #msg: cmd});
  }

  Future<dynamic> _handle(dynamic msg) async {
    switch (msg) {
      case #dup:
        _remoteRefCount++;
        return null;
      case #free:
        _remoteRefCount--;
        if (_remoteRefCount < 0) _destroy();
        return null;
      case #destroy:
        _destroy();
        return null;
    }
    final List args = _decodeData(msg[#args], session: _session);
    final thisVal = _decodeData(msg[#thisVal], session: _session);
    final session = _session;
    if (session == null) {
      return _invokable?.invoke(args, thisVal);
    }
    if (session.closed) {
      throw session.cancelledError('host call cancelled');
    }
    session.pendingHostCalls++;
    final work = Future<dynamic>.sync(() => _invokable?.invoke(args, thisVal));
    // Keep late failures from an abandoned host Future from becoming unhandled.
    work.then<void>((_) {}, onError: (_) {});
    try {
      return await Future.any<dynamic>([
        work,
        session.closedFuture.then<dynamic>((_) {
          throw session.cancelledError('host call cancelled');
        }),
      ]);
    } finally {
      session.pendingHostCalls--;
    }
  }

  @override
  Future invoke(List args, [thisVal]) async {
    final List dArgs = _encodeData(args, session: _remoteSession);
    final dThisVal = _encodeData(thisVal, session: _remoteSession);
    return _send({#args: dArgs, #thisVal: dThisVal});
  }

  static _IsolateFunction? _decode(Map obj, {_IsolateHostSession? session}) {
    if (obj.containsKey(#jsFunctionPort)) {
      return _IsolateFunction._fromId(
        obj[#jsFunctionId],
        obj[#jsFunctionPort],
        remoteSession: session,
      );
    }
    return null;
  }

  @override
  Map _encode() {
    return {
      #jsFunctionId: _isolateId ?? _localId ?? identityHashCode(this),
      #jsFunctionPort: _port ?? _IsolateFunction._handlePort,
    };
  }

  int _remoteRefCount = 0;

  @override
  void dup() {
    _sendControl(#dup);
  }

  @override
  void free() {
    _sendControl(#free);
  }

  @override
  void destroy() {
    _sendControl(#destroy);
  }
}
