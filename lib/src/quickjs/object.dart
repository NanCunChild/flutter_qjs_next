/*
 * @Description: wrap object
 * @Author: ekibun
 * @Date: 2020-10-02 13:49:03
 * @LastEditors: ekibun
 * @LastEditTime: 2020-10-03 22:21:31
 */
part of 'quickjs_runtime.dart';

@Deprecated('Use JsInvokable instead. Will be removed in 2.0.0.')
typedef JSInvokable = JsInvokable;

/// Callable handle to a JavaScript or Dart function across the QuickJS bridge.
abstract class JsInvokable extends JsRef {
  dynamic invoke(List args, [dynamic thisVal]);

  /// Releases this function reference (alias of [free]).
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

  @override
  dynamic invoke(List args, [thisVal]) {
    try {
      return Function.apply(
        _func,
        args,
        _passThis ? {#thisVal: thisVal} : null,
      );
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
  _DartObject(Pointer<JSContext> ctx, dynamic obj) {
    _ctx = ctx;
    _obj = obj;
    if (obj is JsRef) obj.dup();
    runtimeOpaques[jsGetRuntime(ctx)]?.addRef(this);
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
    _ctx = null;
    _obj = null;
    if (ctx == null) return;
    runtimeOpaques[jsGetRuntime(ctx)]?.removeRef(this);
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

@Deprecated('Use JsError instead. Will be removed in 2.0.0.')
typedef JSError = JsError;

/// JS Error wrapper
class JsError extends _IsolateEncodable implements Exception {
  late String _message;
  late String _stack;
  String? _code;
  String? _category;
  JsInterruptReason? _interruptReason;

  String get message => _message;

  @Deprecated('JsError will become immutable in 2.0.0; use copyWith() instead.')
  set message(String value) => _message = value;

  String get stack => _stack;

  @Deprecated('JsError will become immutable in 2.0.0; use copyWith() instead.')
  set stack(String value) => _stack = value;

  /// Optional stable machine-readable error code (for example
  /// [JsErrorCode.moduleNotFound] or a host-defined value).
  String? get code => _code;

  @Deprecated('JsError will become immutable in 2.0.0; use copyWith() instead.')
  set code(String? value) => _code = value;

  /// Optional error category / name (for example `ModuleError` or
  /// `CancellationError`).
  String? get category => _category;

  @Deprecated('JsError will become immutable in 2.0.0; use copyWith() instead.')
  set category(String? value) => _category = value;

  /// Set when execution stopped because a native interrupt fired.
  JsInterruptReason? get interruptReason => _interruptReason;

  @Deprecated('JsError will become immutable in 2.0.0; use copyWith() instead.')
  set interruptReason(JsInterruptReason? value) => _interruptReason = value;

  JsError._raw(
    this._message,
    this._stack,
    this._code,
    this._category,
    this._interruptReason,
  );

  JsError(
    Object? message, [
    Object? stack,
    String? code,
    String? category,
    JsInterruptReason? interruptReason,
  ]) {
    if (message is JsError) {
      _message = message._message;
      _stack = message._stack;
      _code = code ?? message._code;
      _category = category ?? message._category;
      _interruptReason = interruptReason ?? message._interruptReason;
    } else {
      _message = message.toString();
      _stack = (stack ?? StackTrace.current).toString();
      _code = code;
      _category = category;
      _interruptReason = interruptReason;
    }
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
  JsError copyWith({
    String? message,
    String? stack,
    String? code,
    String? category,
    JsInterruptReason? interruptReason,
  }) => JsError._raw(
    message ?? _message,
    stack ?? _stack,
    code ?? _code,
    category ?? _category,
    interruptReason ?? _interruptReason,
  );

  @override
  String toString() {
    return _stack.isEmpty ? _message : "$_message\n$_stack";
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
      #jsError: _message,
      #jsErrorStack: _stack,
      #jsErrorCode: _code,
      #jsErrorCategory: _category,
      #jsInterruptReason: _interruptReason?.index,
    };
  }
}

/// JS Object reference
/// call [free] to release js object.
class _JSObject extends JsRef implements JSRefLeakable {
  Pointer<JSValue>? _val;
  Pointer<JSContext>? _ctx;

  /// Create
  _JSObject(Pointer<JSContext> ctx, Pointer<JSValue> val) {
    this._ctx = ctx;
    final rt = jsGetRuntime(ctx);
    this._val = jsDupValue(ctx, val);
    runtimeOpaques[rt]?.addRef(this);
  }

  @override
  void destroy() {
    final ctx = _ctx;
    final val = _val;
    _val = null;
    _ctx = null;
    if (ctx == null || val == null) return;
    final rt = jsGetRuntime(ctx);
    runtimeOpaques[rt]?.removeRef(this);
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
  dynamic invoke(List<dynamic> arguments, [dynamic thisVal]) {
    final jsRet = _invoke(arguments, thisVal);
    final ctx = _ctx!;
    bool isException = jsIsException(jsRet) != 0;
    if (isException) {
      jsFreeValue(ctx, jsRet);
      throw _parseJSException(ctx);
    }
    try {
      return _jsToDart(ctx, jsRet);
    } finally {
      jsFreeValue(ctx, jsRet);
    }
  }

  Pointer<JSValue> _invoke(List<dynamic> arguments, [dynamic thisVal]) {
    final ctx = _ctx;
    final val = _val;
    if (ctx == null || val == null) {
      throw JsError("InternalError: JSValue released");
    }
    final args = arguments.map((e) => _dartToJs(ctx, e)).toList();
    final jsThis = _dartToJs(ctx, thisVal);
    final jsRet = jsCall(ctx, val, jsThis, args);
    jsFreeValue(ctx, jsThis);
    for (final jsArg in args) {
      jsFreeValue(ctx, jsArg);
    }
    return jsRet;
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

  Future<void> get closedFuture => _closed.future;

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

// Internal alias so library-internal references to IsolateFunction stay warning-free.
// ignore: deprecated_member_use_from_same_package
typedef _IsolateFunction = IsolateFunction;

/// Dart function wrapper for isolate.
@Deprecated(
  'Use JsInvokable as the public handle type. '
  'IsolateFunction will become private in 2.0.0.',
)
class IsolateFunction extends JsInvokable implements _IsolateEncodable {
  int? _isolateId;
  int? _localId;
  SendPort? _port;
  JsInvokable? _invokable;
  _IsolateHostSession? _session;
  IsolateFunction._fromId(this._isolateId, this._port);

  static int _nextLocalId = 1;

  IsolateFunction._new(this._invokable, {_IsolateHostSession? session})
    : _session = session {
    _localId = _nextLocalId++;
    _handlers[_localId!] = this;
  }

  @Deprecated(
    'Use JsIsolateRuntime.setHostFunctions() or pass hostFunctions to '
    'JsIsolateRuntime(). Will be removed in 2.0.0.',
  )
  IsolateFunction(Function func) : this._new(_DartFunction(func));

  IsolateFunction._withSession(Function func, _IsolateHostSession session)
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
        try {
          if (handler == null) {
            if (isControl) {
              if (msgPort != null) msgPort.send(null);
              return;
            }
            throw JsError('handler released');
          }
          if (isControl) {
            final ret = _encodeData(await handler._handle(body));
            if (msgPort != null) msgPort.send(ret);
            return;
          }
          final ret = _encodeData(await handler._handle(body));
          if (msgPort != null) msgPort.send(ret);
        } catch (e) {
          if (msgPort != null) msgPort.send({#error: _encodeData(e)});
        }
      });
    }
    return _invokeHandler!.sendPort;
  }

  Future<dynamic> _send(dynamic msg) async {
    final port = _port;
    if (port == null) return _handle(msg);
    final evaluatePort = ReceivePort();
    port.send({#handler: _isolateId, #msg: msg, #port: evaluatePort.sendPort});
    final result = await evaluatePort.first;
    evaluatePort.close();
    if (result is Map && result.containsKey(#error)) {
      throw _decodeData(result[#error]);
    }
    return _decodeData(result);
  }

  void _destroy() {
    final id = _localId;
    if (id != null) _handlers.remove(id);
    _invokable?.free();
    _invokable = null;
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
    final List args = _decodeData(msg[#args]);
    final thisVal = _decodeData(msg[#thisVal]);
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
  Future invoke(List positionalArguments, [thisVal]) async {
    final List dArgs = _encodeData(positionalArguments);
    final dThisVal = _encodeData(thisVal);
    return _send({#args: dArgs, #thisVal: dThisVal});
  }

  static _IsolateFunction? _decode(Map obj) {
    if (obj.containsKey(#jsFunctionPort)) {
      return _IsolateFunction._fromId(
        obj[#jsFunctionId],
        obj[#jsFunctionPort],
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
    _send(#dup);
  }

  @override
  void free() {
    _send(#free);
  }

  @override
  void destroy() {
    _send(#destroy);
  }
}
