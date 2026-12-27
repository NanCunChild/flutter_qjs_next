part of 'quickjs_runtime.dart';

abstract class _IsolateEncodable {
  Map<dynamic, dynamic> _encode();
}

const int _kIsolateCodecRecLimit = 64;

/// Minimum byte length at which cross-isolate [TypedData] payloads switch from
/// inline `SendPort` copying to zero-copy [TransferableTypedData] transfer.
const int _kTransferableTypedDataThreshold = 4096;

const int _kTdUint8 = 0;
const int _kTdInt8 = 1;
const int _kTdUint8Clamped = 2;
const int _kTdInt16 = 3;
const int _kTdUint16 = 4;
const int _kTdInt32 = 5;
const int _kTdUint32 = 6;
const int _kTdInt64 = 7;
const int _kTdUint64 = 8;
const int _kTdFloat32 = 9;
const int _kTdFloat64 = 10;
const int _kTdByteData = 11;
const int _kTdInt32x4 = 12;
const int _kTdFloat32x4 = 13;
const int _kTdFloat64x2 = 14;

final Expando<TypedData> _materializedTransferCache = Expando<TypedData>(
  '_materializedTransferCache',
);

int? _typedDataTransferKind(TypedData td) {
  if (td is Uint8List) return _kTdUint8;
  if (td is Int8List) return _kTdInt8;
  if (td is Uint8ClampedList) return _kTdUint8Clamped;
  if (td is Int16List) return _kTdInt16;
  if (td is Uint16List) return _kTdUint16;
  if (td is Int32List) return _kTdInt32;
  if (td is Uint32List) return _kTdUint32;
  if (td is Int64List) return _kTdInt64;
  if (td is Uint64List) return _kTdUint64;
  if (td is Float32List) return _kTdFloat32;
  if (td is Float64List) return _kTdFloat64;
  if (td is ByteData) return _kTdByteData;
  if (td is Int32x4List) return _kTdInt32x4;
  if (td is Float32x4List) return _kTdFloat32x4;
  if (td is Float64x2List) return _kTdFloat64x2;
  return null;
}

TypedData _materializeTypedData(ByteBuffer buf, int kind) {
  switch (kind) {
    case _kTdUint8:
      return buf.asUint8List();
    case _kTdInt8:
      return buf.asInt8List();
    case _kTdUint8Clamped:
      return buf.asUint8ClampedList();
    case _kTdInt16:
      return buf.asInt16List();
    case _kTdUint16:
      return buf.asUint16List();
    case _kTdInt32:
      return buf.asInt32List();
    case _kTdUint32:
      return buf.asUint32List();
    case _kTdInt64:
      return buf.asInt64List();
    case _kTdUint64:
      return buf.asUint64List();
    case _kTdFloat32:
      return buf.asFloat32List();
    case _kTdFloat64:
      return buf.asFloat64List();
    case _kTdByteData:
      return buf.asByteData();
    case _kTdInt32x4:
      return buf.asInt32x4List();
    case _kTdFloat32x4:
      return buf.asFloat32x4List();
    case _kTdFloat64x2:
      return buf.asFloat64x2List();
    default:
      return buf.asUint8List();
  }
}

bool _needsTypedDataTransfer(TypedData td) =>
    td.lengthInBytes >= _kTransferableTypedDataThreshold &&
    _typedDataTransferKind(td) != null;

bool _isIsolateEncodePrimitive(dynamic v) =>
    v == null ||
    v is num ||
    v is bool ||
    v is String ||
    (v is TypedData && !_needsTypedDataTransfer(v));

bool _isIsolateDecodePrimitive(dynamic v) =>
    v == null || v is num || v is bool || v is String || v is TypedData;

Map<Symbol, Object> _encodeTypedData(
  TypedData td,
  Map<dynamic, dynamic>? activeCache,
) {
  if (activeCache != null) {
    final cached = activeCache[td];
    if (cached is Map<Symbol, Object>) return cached;
  }
  final kind = _typedDataTransferKind(td)!;
  final wrapped = <Symbol, Object>{
    #jsTypedData: TransferableTypedData.fromList(<TypedData>[td]),
    #kind: kind,
  };
  if (activeCache != null) {
    activeCache[td] = wrapped;
  }
  return wrapped;
}

bool _needsEncode(dynamic root) {
  if (_isIsolateEncodePrimitive(root)) return false;
  if (root is TypedData ||
      root is _IsolateEncodable ||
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
    if (_isIsolateEncodePrimitive(data)) continue;
    if (data is TypedData ||
        data is _IsolateEncodable ||
        data is Error ||
        data is Exception ||
        data is Future) {
      return true;
    }
    if (data is List) {
      if (data.isEmpty || !seen.add(data)) continue;
      for (var i = 0; i < data.length; i++) {
        final item = data[i];
        if (!_isIsolateEncodePrimitive(item)) work.add(item);
      }
    } else if (data is Map) {
      if (data.isEmpty || !seen.add(data)) continue;
      for (final entry in data.entries) {
        final k = entry.key;
        if (!_isIsolateEncodePrimitive(k)) work.add(k);
        final v = entry.value;
        if (!_isIsolateEncodePrimitive(v)) work.add(v);
      }
    }
  }
  return false;
}

bool _needsDecode(dynamic root) {
  if (_isIsolateDecodePrimitive(root)) return false;
  if (root is! List && root is! Map) return false;
  final seen = Set<Object>.identity();
  final work = <dynamic>[root];
  while (work.isNotEmpty) {
    final data = work.removeLast();
    if (_isIsolateDecodePrimitive(data)) continue;
    if (data is List) {
      if (data.isEmpty || !seen.add(data)) continue;
      for (var i = 0; i < data.length; i++) {
        final item = data[i];
        if (!_isIsolateDecodePrimitive(item)) work.add(item);
      }
    } else if (data is Map) {
      if (data.isEmpty) continue;
      if (data.containsKey(#jsTypedData) ||
          data.containsKey(#jsError) ||
          data.containsKey(#jsFunctionPort) ||
          data.containsKey(#jsFuturePort)) {
        return true;
      }
      if (!seen.add(data)) continue;
      for (final entry in data.entries) {
        final k = entry.key;
        if (!_isIsolateDecodePrimitive(k)) work.add(k);
        final v = entry.value;
        if (!_isIsolateDecodePrimitive(v)) work.add(v);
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
        try {
          port.send(_encodeData(value, session: session));
        } catch (encodeErr) {
          try {
            port.send({#error: _encodeData(_normalizeIsolateError(encodeErr))});
          } catch (_) {}
        }
      }
    },
    onError: (e) async {
      final port = await replyPortCompleter.future;
      closePort();
      if (port != null) {
        try {
          port.send({#error: _encodeData(e, session: session)});
        } catch (encodeErr) {
          try {
            port.send({
              #error: _encodeData(
                _normalizeIsolateError(
                  JsError('Future error encoding failed: $encodeErr'),
                ),
              ),
            });
          } catch (_) {}
        }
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
  if (_isIsolateEncodePrimitive(data)) return data;
  if (data is TypedData) {
    return _encodeTypedData(data, activeCache);
  }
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
    if (container is TypedData) {
      return _encodeLeaf(container, activeCache, session);
    }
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
    if ((rawVal is List && rawVal is! TypedData) || rawVal is Map) {
      encodedVal = allocate(rawVal as Object);
    } else {
      encodedVal = _encodeLeaf(rawVal, activeCache, session);
    }
    if (dst is List) {
      dst[rawKeyOrIdx as int] = encodedVal;
    } else if (dst is Map) {
      final encodedKey =
          ((rawKeyOrIdx is List && rawKeyOrIdx is! TypedData) ||
              rawKeyOrIdx is Map)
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
  if (_isIsolateEncodePrimitive(data)) {
    return data;
  }
  if (data is TypedData) {
    return _encodeTypedData(data, cache);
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
    try {
      if (value is Map && value.containsKey(#error)) {
        futureCompleter.completeError(
          _decodeData(value[#error], session: session),
        );
      } else {
        futureCompleter.complete(_decodeData(value, session: session));
      }
    } catch (e, st) {
      if (!futureCompleter.isCompleted) {
        futureCompleter.completeError(e, st);
      }
    }
  });
  session?.addCleanup(onSessionClosed);
  try {
    port.send(futurePort.sendPort);
  } catch (e, st) {
    closePort();
    if (!futureCompleter.isCompleted) {
      futureCompleter.completeError(e, st);
    }
  }
  return futureCompleter.future;
}

dynamic _decodeSpecialMap(
  Map<dynamic, dynamic> obj,
  _IsolateHostSession? session,
) {
  if (obj.containsKey(#jsTypedData)) {
    final raw = obj[#jsTypedData];
    if (raw is TransferableTypedData) {
      final existing = _materializedTransferCache[raw];
      if (existing != null) return existing;
      final kind = (obj[#kind] as int?) ?? _kTdUint8;
      final materialized = _materializeTypedData(raw.materialize(), kind);
      _materializedTransferCache[raw] = materialized;
      return materialized;
    }
  }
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
    if (container is TypedData) return container;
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
      if (special != null) {
        if (container.containsKey(#jsTypedData)) {
          activeCache[container] = special;
        }
        return special;
      }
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
  if (_isIsolateDecodePrimitive(data)) {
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
    if (cache != null && cache.containsKey(data)) return cache[data];
    final special = _decodeSpecialMap(data, session);
    if (special != null) {
      if (cache != null && data.containsKey(#jsTypedData)) {
        cache[data] = special;
      }
      return special;
    }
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
/// or termination, multiplex cross-isolate callable replies over one persistent
/// [ReceivePort], and keep handler registries scoped to one worker lifecycle.
class _IsolateHostSession {
  bool closed = false;
  int pendingHostCalls = 0;
  JsInterruptReason cancelReason = JsInterruptReason.cancelled;
  String cancelMessage = 'host call cancelled';
  final Completer<void> _closed = Completer<void>();
  final Set<void Function()> _cleanups = {};

  ReceivePort? _replyPort;
  int _nextCallId = 1;
  final Map<int, Completer<Object?>> _pendingCalls = {};

  Future<void> get closedFuture => _closed.future;

  SendPort _ensureReplySendPort() {
    final existing = _replyPort;
    if (existing != null) return existing.sendPort;
    final port = ReceivePort();
    _replyPort = port;
    port.listen((raw) {
      if (raw is! Map) return;
      final callId = raw[#callId] as int?;
      if (callId == null) return;
      final completer = _pendingCalls.remove(callId);
      if (completer == null || completer.isCompleted) return;
      if (raw.containsKey(#error)) {
        try {
          completer.completeError(
            _decodeData(raw[#error], session: this) as Object,
          );
        } catch (e, st) {
          completer.completeError(e, st);
        }
      } else {
        try {
          completer.complete(_decodeData(raw[#value], session: this));
        } catch (e, st) {
          completer.completeError(e, st);
        }
      }
    });
    return port.sendPort;
  }

  Future<Object?> sendCall(SendPort targetPort, int? handlerId, Object? body) {
    if (closed) {
      return Future<Object?>.error(cancelledError('JsIsolateRuntime closed'));
    }
    final replySendPort = _ensureReplySendPort();
    final callId = _nextCallId++;
    final completer = Completer<Object?>();
    completer.future.then<void>((_) {}, onError: (_) {});
    _pendingCalls[callId] = completer;
    try {
      targetPort.send({
        #handler: handlerId,
        #msg: body,
        #port: replySendPort,
        #callId: callId,
      });
    } catch (e, st) {
      _pendingCalls.remove(callId);
      return Future<Object?>.error(e, st);
    }
    return completer.future;
  }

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
    final port = _replyPort;
    _replyPort = null;
    if (port != null) {
      try {
        port.close();
      } catch (_) {}
    }
    if (_pendingCalls.isNotEmpty) {
      final err = cancelledError('JsIsolateRuntime closed');
      final snapshot = List<Completer<Object?>>.of(_pendingCalls.values);
      _pendingCalls.clear();
      for (final completer in snapshot) {
        if (!completer.isCompleted) {
          completer.completeError(err);
        }
      }
    }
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
  final bool _passThis;

  static bool _shouldPassThis(JsInvokable? invokable) {
    if (invokable is _DartFunction) return invokable._passThis;
    if (invokable is _IsolateFunction) return invokable._passThis;
    return true;
  }

  _IsolateFunction._fromId(
    this._isolateId,
    this._port, {
    _IsolateHostSession? remoteSession,
    bool passThis = true,
  }) : _remoteSession = remoteSession,
       _passThis = passThis;

  static int _nextLocalId = 1;

  _IsolateFunction._new(
    this._invokable, {
    _IsolateHostSession? session,
    bool? passThis,
  }) : _session = session,
       _passThis = passThis ?? _shouldPassThis(_invokable) {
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
        final SendPort? msgPort = msg[#port];
        final int? callId = msg[#callId] as int?;
        final body = msg[#msg];
        final isControl = body == #dup || body == #free || body == #destroy;
        final handler = _handlers[msg[#handler]];
        final session = handler?._session;
        void sendValue(Object? encodedValue) {
          if (msgPort == null) return;
          if (callId != null) {
            msgPort.send({#callId: callId, #value: encodedValue});
          } else {
            msgPort.send(encodedValue);
          }
        }

        void sendError(Object? encodedErr) {
          if (msgPort == null) return;
          if (callId != null) {
            msgPort.send({#callId: callId, #error: encodedErr});
          } else {
            msgPort.send({#error: encodedErr});
          }
        }

        try {
          if (handler == null) {
            if (isControl) {
              sendValue(null);
              return;
            }
            throw JsError('handler released');
          }
          final ret = _encodeData(
            await handler._handle(body),
            session: session,
          );
          sendValue(ret);
        } catch (e) {
          try {
            sendError(_encodeData(e, session: session));
          } catch (encodeErr) {
            try {
              sendError(
                _encodeData(
                  JsError('Host handler error ($encodeErr): $e'),
                  session: session,
                ),
              );
            } catch (_) {}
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
    if (remoteSession != null) {
      return remoteSession.sendCall(port, _isolateId, msg);
    }
    final evaluatePort = ReceivePort();
    final completer = Completer<dynamic>();
    late final StreamSubscription<dynamic> sub;
    sub = evaluatePort.listen((result) {
      sub.cancel();
      evaluatePort.close();
      if (completer.isCompleted) return;
      try {
        if (result is Map && result.containsKey(#error)) {
          completer.completeError(_decodeData(result[#error]));
        } else {
          completer.complete(_decodeData(result));
        }
      } catch (e, st) {
        if (!completer.isCompleted) {
          completer.completeError(e, st);
        }
      }
    });
    try {
      port.send({
        #handler: _isolateId,
        #msg: msg,
        #port: evaluatePort.sendPort,
      });
    } catch (e, st) {
      unawaited(sub.cancel());
      evaluatePort.close();
      if (!completer.isCompleted) {
        completer.completeError(e, st);
      }
    }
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
    final List<dynamic> args = _decodeData(msg[#args], session: _session);
    final thisVal = _passThis && msg is Map && msg.containsKey(#thisVal)
        ? _decodeData(msg[#thisVal], session: _session)
        : null;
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
    unawaited(work.then<void>((_) {}, onError: (_) {}));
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
  Future<dynamic> invoke(List<dynamic> args, [dynamic thisVal]) async {
    final List<dynamic> dArgs = _encodeData(args, session: _remoteSession);
    if (!_passThis) {
      return _send({#args: dArgs});
    }
    final dThisVal = _encodeData(thisVal, session: _remoteSession);
    return _send({#args: dArgs, #thisVal: dThisVal});
  }

  static _IsolateFunction? _decode(
    Map<dynamic, dynamic> obj, {
    _IsolateHostSession? session,
  }) {
    if (obj.containsKey(#jsFunctionPort)) {
      return _IsolateFunction._fromId(
        obj[#jsFunctionId],
        obj[#jsFunctionPort],
        remoteSession: session,
        passThis: (obj[#passThis] as bool?) ?? true,
      );
    }
    return null;
  }

  @override
  Map<dynamic, dynamic> _encode() {
    return {
      #jsFunctionId: _isolateId ?? _localId ?? identityHashCode(this),
      #jsFunctionPort: _port ?? _IsolateFunction._handlePort,
      #passThis: _passThis,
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
