part of 'quickjs_runtime.dart';

abstract class _IsolateEncodable {
  Map _encode();
}

const int _kIsolateCodecRecLimit = 64;

bool _isIsolatePrimitive(dynamic v) =>
    v == null || v is num || v is bool || v is String || v is TypedData;

bool _needsEncode(dynamic root) {
  if (_isIsolatePrimitive(root)) return false;
  if (root is _IsolateEncodable ||
      root is Error ||
      root is Exception ||
      root is Future) {
    return true;
  }
  if (root is! List && root is! Map) return false;
  final seen = Set<Object>.identity();
  final work = <dynamic>[root];
  while (work.isNotEmpty) {
    final data = work.removeLast();
    if (_isIsolatePrimitive(data)) continue;
    if (data is _IsolateEncodable ||
        data is Error ||
        data is Exception ||
        data is Future) {
      return true;
    }
    if (data is List) {
      if (data.isEmpty || !seen.add(data)) continue;
      for (var i = 0; i < data.length; i++) {
        final item = data[i];
        if (!_isIsolatePrimitive(item)) work.add(item);
      }
    } else if (data is Map) {
      if (data.isEmpty || !seen.add(data)) continue;
      for (final entry in data.entries) {
        final k = entry.key;
        if (!_isIsolatePrimitive(k)) work.add(k);
        final v = entry.value;
        if (!_isIsolatePrimitive(v)) work.add(v);
      }
    }
  }
  return false;
}

bool _needsDecode(dynamic root) {
  if (_isIsolatePrimitive(root)) return false;
  if (root is! List && root is! Map) return false;
  final seen = Set<Object>.identity();
  final work = <dynamic>[root];
  while (work.isNotEmpty) {
    final data = work.removeLast();
    if (_isIsolatePrimitive(data)) continue;
    if (data is List) {
      if (data.isEmpty || !seen.add(data)) continue;
      for (var i = 0; i < data.length; i++) {
        final item = data[i];
        if (!_isIsolatePrimitive(item)) work.add(item);
      }
    } else if (data is Map) {
      if (data.isEmpty) continue;
      if (data.containsKey(#jsError) ||
          data.containsKey(#jsFunctionPort) ||
          data.containsKey(#jsFuturePort)) {
        return true;
      }
      if (!seen.add(data)) continue;
      for (final entry in data.entries) {
        final k = entry.key;
        if (!_isIsolatePrimitive(k)) work.add(k);
        final v = entry.value;
        if (!_isIsolatePrimitive(v)) work.add(v);
      }
    }
  }
  return false;
}

Map<dynamic, dynamic> _encodeFuture(
  Future<dynamic> data,
  _IsolateHostSession? session,
) {
  final futurePort = ReceivePort();
  final replyPortCompleter = Completer<SendPort?>();
  late final StreamSubscription<dynamic> sub;
  var portClosed = false;
  void closePort() {
    if (portClosed) return;
    portClosed = true;
    session?.removeCleanup(closePort);
    sub.cancel();
    futurePort.close();
    if (!replyPortCompleter.isCompleted) {
      replyPortCompleter.complete(null);
    }
  }

  sub = futurePort.listen((msg) {
    if (msg is SendPort && !replyPortCompleter.isCompleted) {
      replyPortCompleter.complete(msg);
    }
    closePort();
  });
  session?.addCleanup(closePort);

  data.then(
    (value) async {
      final port = await replyPortCompleter.future;
      closePort();
      if (port != null) {
        port.send(_encodeData(value, session: session));
      }
    },
    onError: (e) async {
      final port = await replyPortCompleter.future;
      closePort();
      if (port != null) {
        port.send({#error: _encodeData(e, session: session)});
      }
    },
  );
  return {#jsFuturePort: futurePort.sendPort};
}

dynamic _encodeLeaf(
  dynamic data,
  Map<dynamic, dynamic> activeCache,
  _IsolateHostSession? session,
) {
  if (_isIsolatePrimitive(data)) return data;
  if (data is _JSFunction) {
    if (activeCache.containsKey(data)) {
      // Retain an extra ref when the same _JSFunction appears multiple times
      // in one message so each remote handle owns its own ref count.
      data.dup();
    }
    final encoded = _IsolateFunction._new(data, session: session)._encode();
    activeCache[data] = encoded;
    return encoded;
  }
  if (data is _IsolateEncodable) return data._encode();
  if (data is Error) return JsError(data, data.stackTrace)._encode();
  if (data is Exception) return JsError(data)._encode();
  if (data is Future) return _encodeFuture(data, session);
  return data;
}

dynamic _encodeDataIterative(
  Object root,
  Map<dynamic, dynamic> activeCache,
  _IsolateHostSession? session,
) {
  final work = <Object?>[]; // triples: (dstContainer, keyOrIndex, srcVal)
  dynamic allocate(Object container) {
    final existing = activeCache[container];
    if (existing != null) return existing;
    if (container is List) {
      final dst = List<dynamic>.filled(container.length, null, growable: true);
      activeCache[container] = dst;
      for (var i = container.length - 1; i >= 0; i--) {
        work.add(dst);
        work.add(i);
        work.add(container[i]);
      }
      return dst;
    }
    if (container is Map) {
      final dst = <dynamic, dynamic>{};
      activeCache[container] = dst;
      final entries = container.entries.toList(growable: false);
      for (var i = entries.length - 1; i >= 0; i--) {
        work.add(dst);
        work.add(entries[i].key);
        work.add(entries[i].value);
      }
      return dst;
    }
    return container;
  }

  final rootDst = allocate(root);
  while (work.isNotEmpty) {
    final rawVal = work.removeLast();
    final rawKeyOrIdx = work.removeLast();
    final dst = work.removeLast();
    final dynamic encodedVal;
    if (rawVal is List || rawVal is Map) {
      encodedVal = allocate(rawVal as Object);
    } else {
      encodedVal = _encodeLeaf(rawVal, activeCache, session);
    }
    if (dst is List) {
      dst[rawKeyOrIdx as int] = encodedVal;
    } else if (dst is Map) {
      final encodedKey = (rawKeyOrIdx is List || rawKeyOrIdx is Map)
          ? allocate(rawKeyOrIdx as Object)
          : _encodeLeaf(rawKeyOrIdx, activeCache, session);
      dst[encodedKey] = encodedVal;
    }
  }
  return rootDst;
}

dynamic _encodeData(
  dynamic data, {
  Map<dynamic, dynamic>? cache,
  _IsolateHostSession? session,
  int depth = 0,
}) {
  if (_isIsolatePrimitive(data)) {
    return data;
  }
  // Copy-on-write fast path: return plain Lists/Maps untouched without
  // deep-cloning when no nested value requires cross-isolate wrapping.
  if (cache == null && (data is List || data is Map) && !_needsEncode(data)) {
    return data;
  }
  if (data is _JSFunction) {
    final activeCache = cache ?? Map<dynamic, dynamic>.identity();
    return _encodeLeaf(data, activeCache, session);
  }
  // Check _IsolateEncodable before Exception/Error: JsError implements
  // Exception and would otherwise recurse infinitely.
  if (data is _IsolateEncodable) return data._encode();
  if (data is Error) {
    return _encodeData(
      JsError(data, data.stackTrace),
      cache: cache,
      session: session,
      depth: depth + 1,
    );
  }
  if (data is Exception) {
    return _encodeData(
      JsError(data),
      cache: cache,
      session: session,
      depth: depth + 1,
    );
  }
  if (data is Future) {
    return _encodeFuture(data, session);
  }
  if (data is List) {
    final activeCache = cache ?? Map<dynamic, dynamic>.identity();
    if (activeCache.containsKey(data)) return activeCache[data];
    if (depth >= _kIsolateCodecRecLimit) {
      return _encodeDataIterative(data, activeCache, session);
    }
    final ret = List<dynamic>.filled(data.length, null, growable: true);
    activeCache[data] = ret;
    for (int i = 0; i < data.length; ++i) {
      ret[i] = _encodeData(
        data[i],
        cache: activeCache,
        session: session,
        depth: depth + 1,
      );
    }
    return ret;
  }
  if (data is Map) {
    final activeCache = cache ?? Map<dynamic, dynamic>.identity();
    if (activeCache.containsKey(data)) return activeCache[data];
    if (depth >= _kIsolateCodecRecLimit) {
      return _encodeDataIterative(data, activeCache, session);
    }
    final ret = <dynamic, dynamic>{};
    activeCache[data] = ret;
    for (final entry in data.entries) {
      ret[_encodeData(
        entry.key,
        cache: activeCache,
        session: session,
        depth: depth + 1,
      )] = _encodeData(
        entry.value,
        cache: activeCache,
        session: session,
        depth: depth + 1,
      );
    }
    return ret;
  }
  return data;
}

Future<dynamic> _decodeFuturePort(SendPort port, _IsolateHostSession? session) {
  final futureCompleter = Completer<dynamic>();
  futureCompleter.future.catchError((e) {});
  if (session != null && session.closed) {
    futureCompleter.completeError(
      session.cancelledError('JsIsolateRuntime closed'),
    );
    return futureCompleter.future;
  }
  final futurePort = ReceivePort();
  late final StreamSubscription<dynamic> sub;
  late final void Function() onSessionClosed;
  var portClosed = false;
  void closePort({bool cancelled = false}) {
    if (portClosed) return;
    portClosed = true;
    session?.removeCleanup(onSessionClosed);
    sub.cancel();
    futurePort.close();
    if (cancelled && !futureCompleter.isCompleted) {
      futureCompleter.completeError(
        session?.cancelledError('JsIsolateRuntime closed') ??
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

  onSessionClosed = () => closePort(cancelled: true);

  sub = futurePort.listen((value) {
    closePort();
    if (futureCompleter.isCompleted) return;
    if (value is Map && value.containsKey(#error)) {
      futureCompleter.completeError(
        _decodeData(value[#error], session: session),
      );
    } else {
      futureCompleter.complete(_decodeData(value, session: session));
    }
  });
  session?.addCleanup(onSessionClosed);
  port.send(futurePort.sendPort);
  return futureCompleter.future;
}

dynamic _decodeSpecialMap(Map obj, _IsolateHostSession? session) {
  final err = JsError._decode(obj);
  if (err != null) return err;
  final fn = _IsolateFunction._decode(obj, session: session);
  if (fn != null) return fn;
  if (obj.containsKey(#jsFuturePort)) {
    return _decodeFuturePort(obj[#jsFuturePort] as SendPort, session);
  }
  return null;
}

dynamic _decodeDataIterative(
  Object root,
  Map<dynamic, dynamic> activeCache,
  _IsolateHostSession? session,
) {
  final work = <Object?>[]; // triples: (dstContainer, keyOrIndex, srcVal)
  dynamic allocate(Object container) {
    final existing = activeCache[container];
    if (existing != null) return existing;
    if (container is List) {
      final dst = List<dynamic>.filled(container.length, null, growable: true);
      activeCache[container] = dst;
      for (var i = container.length - 1; i >= 0; i--) {
        work.add(dst);
        work.add(i);
        work.add(container[i]);
      }
      return dst;
    }
    if (container is Map) {
      final special = _decodeSpecialMap(container, session);
      if (special != null) return special;
      final dst = <dynamic, dynamic>{};
      activeCache[container] = dst;
      final entries = container.entries.toList(growable: false);
      for (var i = entries.length - 1; i >= 0; i--) {
        work.add(dst);
        work.add(entries[i].key);
        work.add(entries[i].value);
      }
      return dst;
    }
    return container;
  }

  final rootDst = allocate(root);
  while (work.isNotEmpty) {
    final rawVal = work.removeLast();
    final rawKeyOrIdx = work.removeLast();
    final dst = work.removeLast();
    final dynamic decodedVal = (rawVal is List || rawVal is Map)
        ? allocate(rawVal as Object)
        : rawVal;
    if (dst is List) {
      dst[rawKeyOrIdx as int] = decodedVal;
    } else if (dst is Map) {
      final decodedKey = (rawKeyOrIdx is List || rawKeyOrIdx is Map)
          ? allocate(rawKeyOrIdx as Object)
          : rawKeyOrIdx;
      dst[decodedKey] = decodedVal;
    }
  }
  return rootDst;
}

dynamic _decodeData(
  dynamic data, {
  Map<dynamic, dynamic>? cache,
  _IsolateHostSession? session,
  int depth = 0,
}) {
  if (_isIsolatePrimitive(data)) {
    return data;
  }
  // Copy-on-write fast path: plain Lists/Maps without wire sentinels need no
  // deep clone after crossing Isolate SendPort.
  if (cache == null && (data is List || data is Map) && !_needsDecode(data)) {
    return data;
  }
  if (data is List) {
    final activeCache = cache ?? Map<dynamic, dynamic>.identity();
    if (activeCache.containsKey(data)) return activeCache[data];
    if (depth >= _kIsolateCodecRecLimit) {
      return _decodeDataIterative(data, activeCache, session);
    }
    final ret = List<dynamic>.filled(data.length, null, growable: true);
    activeCache[data] = ret;
    for (int i = 0; i < data.length; ++i) {
      ret[i] = _decodeData(
        data[i],
        cache: activeCache,
        session: session,
        depth: depth + 1,
      );
    }
    return ret;
  }
  if (data is Map) {
    final special = _decodeSpecialMap(data, session);
    if (special != null) return special;
    final activeCache = cache ?? Map<dynamic, dynamic>.identity();
    if (activeCache.containsKey(data)) return activeCache[data];
    if (depth >= _kIsolateCodecRecLimit) {
      return _decodeDataIterative(data, activeCache, session);
    }
    final ret = <dynamic, dynamic>{};
    activeCache[data] = ret;
    for (final entry in data.entries) {
      ret[_decodeData(
        entry.key,
        cache: activeCache,
        session: session,
        depth: depth + 1,
      )] = _decodeData(
        entry.value,
        cache: activeCache,
        session: session,
        depth: depth + 1,
      );
    }
    return ret;
  }
  return data;
}

dynamic _normalizeIsolateError(dynamic error, {JsInterruptReason? reason}) {
  if (error is JsError) {
    return _normalizeJsError(error, reason: reason);
  }
  return error;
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
