/*
 * @Description: isolate
 * @Author: ekibun
 * @Date: 2020-10-02 13:49:03
 * @LastEditors: ekibun
 * @LastEditTime: 2020-10-03 22:21:31
 */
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

void _runJsIsolate(Map spawnMessage) async {
  SendPort sendPort = spawnMessage[#port];
  ReceivePort port = ReceivePort();
  final interruptAddress = spawnMessage[#interruptHandle] as int? ?? 0;
  final interruptHandle = interruptAddress == 0
      ? null
      : jsInterruptHandleFromAddress(interruptAddress);
  final wallDeadlineMs = spawnMessage[#wallDeadlineMs] as int?;
  final executionBudgetMs = spawnMessage[#executionBudgetMs] as int?;
  // Sources the worker can resolve on its own. Anything found here costs no
  // isolate round trip, which is the whole point of
  // [JsIsolateRuntime.moduleSources] and [JsIsolateRuntime.bundle].
  final Map<String, String> localSources = Map<String, String>.from(
    (spawnMessage[#moduleSources] as Map?)?.cast<String, String>() ?? const {},
  );
  final bundleBytes = spawnMessage[#bundle] as Uint8List?;
  final hasRemoteHandler = spawnMessage[#hasModuleHandler] == true;
  JsWebApis workerWebApis = const JsWebApis();
  final workerSession = _IsolateHostSession();
  final rawWebModuleNames = (spawnMessage[#webApiModules] as List?)
      ?.cast<String>();
  if (rawWebModuleNames != null) {
    final modules = <JsWebModule>{
      for (final name in rawWebModuleNames)
        if (lookupWebModuleByName(name) case final mod?
            when mod.name != JsWebModule.fetch.name)
          mod,
    };
    JsFetchOptions? fetchOptions;
    if (spawnMessage[#webApiFetch] == true) {
      final rawAllow = spawnMessage[#webApiFetchAllowUrl];
      final allowFn = rawAllow == null
          ? null
          : _decodeData(rawAllow, session: workerSession) as JsInvokable;
      final timeoutUs = spawnMessage[#webApiFetchConnectionTimeoutUs] as int?;
      fetchOptions = createIsolateFetchOptions(
        allowUrlAsync: allowFn == null
            ? null
            : (Uri uri) async {
                final res =
                    await (allowFn.invoke([uri.toString()]) as Future<dynamic>);
                return res == true;
              },
        maxResponseBytes:
            (spawnMessage[#webApiFetchMaxResponseBytes] as int?) ??
            kDefaultJsMemoryLimit,
        maxRedirects: (spawnMessage[#webApiFetchMaxRedirects] as int?) ?? 20,
        connectionTimeout: timeoutUs == null
            ? null
            : Duration(microseconds: timeoutUs),
      );
    }
    final userAgent =
        (spawnMessage[#webApiUserAgent] as String?) ?? 'flutter_qjs_next';
    workerWebApis = JsWebApis(
      modules: modules,
      fetch: fetchOptions,
      userAgent: userAgent,
    );
  }
  QuickJsRuntime? initQjs;
  final JsModuleBundle? bundle;
  try {
    final timeoutMs = spawnMessage[#timeout] as int?;
    initQjs = QuickJsRuntime(
      stackSize: spawnMessage[#stackSize],
      callTimeout: timeoutMs != null && timeoutMs > 0
          ? Duration(milliseconds: timeoutMs)
          : null,
      memoryLimit: spawnMessage[#memoryLimit],
      interruptHandle: interruptHandle,
      webApis: workerWebApis,
      hostPromiseRejectionHandler: (reason) {
        sendPort.send({
          #type: #hostPromiseRejection,
          #reason: _encodeData(reason, session: workerSession),
        });
      },
      moduleHandler: (name) {
        final local = localSources[name];
        if (local != null) return local;
        if (!hasRemoteHandler) {
          throw JsError(
            'Module Not found: $name',
            null,
            JsErrorCode.moduleNotFound,
            'ModuleError',
          );
        }
        // Fallback: QuickJS's module loader is synchronous, while host
        // resolution lives on another isolate. Use a ref-counted native
        // condition-variable slot so late host replies or interruptions can
        // never use-after-free or leak memory.
        final slot = jsNewModuleSlot();
        if (slot.address == 0) {
          throw JsError('Out of memory allocating module slot');
        }
        sendPort.send({#type: #module, #name: name, #slot: slot.address});
        final (status, source) = jsModuleSlotWaitString(slot, interruptHandle);
        if (status == 0 && source != null) return source;
        if (status == 2 ||
            (interruptHandle != null &&
                interruptHandle.reason != JsInterruptReason.none)) {
          final reason = interruptHandle?.reason ?? JsInterruptReason.cancelled;
          throw JsError(
            'Module load interrupted: $name',
            null,
            JsErrorCode.cancelled,
            'CancellationError',
            reason,
          );
        }
        throw JsError(
          'Module Not found: $name',
          null,
          JsErrorCode.moduleNotFound,
          'ModuleError',
        );
      },
    );
    // Registering non-entry bundle dependencies up front means every `import`
    // in the entry resolves inside the worker's context without duplicating
    // entry registration when evalBundleEntry runs evalBytecode(entry).
    bundle = bundleBytes == null ? null : JsModuleBundle.fromBytes(bundleBytes);
    if (bundle != null) {
      installModuleBundleDependencies(bundle, initQjs);
    }
  } catch (e) {
    workerSession.close();
    try {
      initQjs?.dispose();
    } catch (_) {}
    releaseIsolateNativeScratch();
    sendPort.send({
      #type: #initError,
      #error: _encodeData(_normalizeIsolateError(e)),
    });
    port.close();
    return;
  }
  final qjs = initQjs;
  var bundleEntryRegistered = false;

  // Publish command port only after runtime & bundle initialization succeeded.
  sendPort.send(port.sendPort);

  var interruptsArmed = false;
  void armInterrupts() {
    if (interruptsArmed) return;
    interruptsArmed = true;
    final handle = interruptHandle;
    if (handle == null) return;
    if (executionBudgetMs != null && executionBudgetMs > 0) {
      handle.resetBudget(Duration(milliseconds: executionBudgetMs));
    }
    if (wallDeadlineMs != null && wallDeadlineMs > 0) {
      handle.setDeadlineIn(Duration(milliseconds: wallDeadlineMs));
    }
  }

  var closed = false;
  JsError? cancelError;
  final cancelCompleter = Completer<void>();
  Future<void> commandQueue = Future.value();

  JsError currentCancelError() {
    if (cancelError != null) return cancelError!;
    final reason = interruptHandle?.reason ?? JsInterruptReason.cancelled;
    return JsError(
      reason == JsInterruptReason.wallDeadline
          ? 'wall deadline exceeded'
          : (reason == JsInterruptReason.executionBudget
                ? 'execution budget exceeded'
                : 'cancelled'),
      null,
      JsErrorCode.cancelled,
      'CancellationError',
      reason,
    );
  }

  void triggerCancel(String message, JsInterruptReason reason) {
    cancelError ??= JsError(
      message,
      null,
      JsErrorCode.cancelled,
      'CancellationError',
      reason,
    );
    qjs._cancelHostWork();
    if (!cancelCompleter.isCompleted) cancelCompleter.complete();
  }

  qjs._setNativeInterruptCallback((reason) {
    if (reason == JsInterruptReason.executionBudget ||
        reason == JsInterruptReason.wallDeadline ||
        reason == JsInterruptReason.cancelled) {
      final message = reason == JsInterruptReason.wallDeadline
          ? 'wall deadline exceeded'
          : (reason == JsInterruptReason.executionBudget
                ? 'execution budget exceeded'
                : 'cancelled');
      triggerCancel(message, reason);
    }
  });

  Future<dynamic> awaitResult(dynamic rawResult) async {
    if (rawResult is! Future) return rawResult;
    // Prevent late failures on an abandoned Promise from becoming unhandled.
    rawResult.then<void>((_) {}, onError: (_) {});
    if (cancelCompleter.isCompleted) {
      throw currentCancelError();
    }
    return Future.any<dynamic>([
      rawResult,
      cancelCompleter.future.then<dynamic>((_) => throw currentCancelError()),
    ]);
  }

  void replyClosedIfNeeded(dynamic msg) {
    if (msg is! Map) return;
    final reqId = msg[#id];
    final SendPort? msgPort = msg[#port];
    if (reqId == null && msgPort == null) return;
    final err = _encodeData(
      JsError(
        'JsIsolateRuntime closed',
        null,
        JsErrorCode.cancelled,
        'CancellationError',
        JsInterruptReason.cancelled,
      ),
    );
    if (reqId != null) {
      sendPort.send({#type: #reply, #id: reqId, #error: err});
    } else if (msgPort != null) {
      msgPort.send({#error: err});
    }
  }

  Future<void> processMessage(dynamic msg) async {
    dynamic data;
    final reqId = msg[#id];
    SendPort? msgPort = msg[#port];
    try {
      final type = msg[#type];
      if (type == #evaluate ||
          type == #evaluateBundleEntry ||
          type == #evalJson) {
        if (cancelError != null) throw cancelError!;
        final handleReason = interruptHandle?.reason ?? JsInterruptReason.none;
        if (handleReason != JsInterruptReason.none) {
          throw currentCancelError();
        }
      }
      // Host function channel: bind provided Dart closures onto globalThis
      // before evaluating. Each is an IsolateFunction routed back to the
      // spawning isolate; returning a Future yields a JS Promise (via
      // _dartToJs). Inject-once semantics: only the message that carries
      // #functions binds them; persists across later evaluates on the same
      // engine.
      final encodedFns = msg[#functions];
      if (encodedFns != null) {
        final fns = _decodeData(encodedFns, session: workerSession) as Map;
        fns.forEach((k, v) => qjs._setGlobalProperty('$k', v));
      }
      switch (type) {
        case #evaluate:
          armInterrupts();
          final perRunSources = msg[#moduleSources];
          if (perRunSources is Map) {
            localSources.addAll(perRunSources.cast<String, String>());
          }
          final rawEvalFlags = (msg[#flag] as int?) ?? kJsEvalFlagGlobal;
          if (bundle != null &&
              !bundleEntryRegistered &&
              rawEvalFlags == kJsEvalFlagModule) {
            qjs.registerModuleBytecode(bundle.modules[bundle.entry]!);
            bundleEntryRegistered = true;
          }
          final raw = qjs._evalRaw(
            msg[#command] as String,
            sourceUrl: msg[#name] as String?,
            rawEvalFlags: rawEvalFlags,
          );
          data = await awaitResult(raw);
          break;
        case #evaluateBundleEntry:
          armInterrupts();
          final perRunSources = msg[#moduleSources];
          if (perRunSources is Map) {
            localSources.addAll(perRunSources.cast<String, String>());
          }
          if (bundle == null) {
            throw JsError('JsIsolateRuntime has no module bundle');
          }
          bundleEntryRegistered = true;
          final raw = qjs.evalBytecode(bundle.modules[bundle.entry]!);
          data = await awaitResult(raw);
          break;
        case #evalJson:
          armInterrupts();
          data = qjs._evalJsonString(
            msg[#command] as String,
            sourceUrl: msg[#name] as String?,
          );
          break;
        case #runGC:
          qjs.runGC();
          data = null;
          break;
        case #close:
          closed = true;
          data = false;
          workerSession.close();
          _IsolateFunction._disposeAllLocal();
          qjs.stopDispatch();
          try {
            qjs.close();
          } finally {
            port.close();
          }
          data = true;
          break;
      }
      if (reqId != null) {
        sendPort.send({
          #type: #reply,
          #id: reqId,
          #value: _encodeData(data, session: workerSession),
        });
      } else if (msgPort != null) {
        msgPort.send(_encodeData(data, session: workerSession));
      }
    } catch (e) {
      final err = _normalizeIsolateError(
        e,
        reason: cancelError?.interruptReason ?? interruptHandle?.reason,
      );
      if (reqId != null) {
        sendPort.send({
          #type: #reply,
          #id: reqId,
          #error: _encodeData(err, session: workerSession),
        });
      } else if (msgPort != null) {
        msgPort.send({#error: _encodeData(err, session: workerSession)});
      }
    }
  }

  port.listen((msg) {
    final type = msg is Map ? msg[#type] : null;
    // Out-of-band read-only memory snapshot: responds immediately whenever the
    // worker's Dart event loop is free (e.g. while an evaluate awaits a
    // Promise), without queueing behind long-running async evaluations.
    if (type == #memory) {
      final reqId = msg[#id];
      final SendPort? msgPort = msg[#port];
      if (reqId != null || msgPort != null) {
        try {
          final snap = closed ? null : qjs.getMemoryUsage()?.toMap();
          if (reqId != null) {
            sendPort.send({#type: #reply, #id: reqId, #value: snap});
          } else {
            msgPort!.send(snap);
          }
        } catch (e) {
          final encodedErr = _encodeData(_normalizeIsolateError(e));
          if (reqId != null) {
            sendPort.send({#type: #reply, #id: reqId, #error: encodedErr});
          } else {
            msgPort!.send({#error: encodedErr});
          }
        }
      }
      return;
    }
    // Out-of-band cancellation: wakes any Promise suspended in awaitResult and
    // cancels Web API timers without waiting for commandQueue.
    if (type == #cancel) {
      final rawReason = msg[#interruptReason];
      final reason =
          (rawReason is int &&
              rawReason >= 0 &&
              rawReason < JsInterruptReason.values.length)
          ? JsInterruptReason.values[rawReason]
          : JsInterruptReason.cancelled;
      final message = (msg[#reason] as String?) ?? 'cancelled';
      triggerCancel(message, reason);
      return;
    }
    commandQueue = commandQueue
        .then((_) async {
          if (closed) {
            replyClosedIfNeeded(msg);
            return;
          }
          await processMessage(msg);
        })
        .catchError((e) {
          JsLogger.error('JsIsolateRuntime worker command failed', e);
        });
  });
  try {
    await qjs.dispatch();
  } finally {
    workerSession.close();
    releaseIsolateNativeScratch();
  }
}

typedef _JsAsyncModuleHandler = Future<String> Function(String name);

/// QuickJS runtime executing on a dedicated background Dart [Isolate].
class JsIsolateRuntime {
  Future<SendPort>? _sendPort;
  Completer<SendPort>? _sendPortCompleter;
  SendPort? _resolvedSendPort;
  Future<Isolate>? _isolateFuture;
  Isolate? _isolate;
  ReceivePort? _port;
  ReceivePort? _errorPort;
  ReceivePort? _exitPort;
  Completer<void>? _exitCompleter;
  JsInterruptHandle? _interruptHandle;
  _IsolateHostSession _hostSession = _IsolateHostSession();
  final Map<int, Completer<dynamic>> _pendingRequests = {};
  int _nextRequestId = 1;
  Future<void>? _closeFuture;
  Future<void>? _terminatedFuture;
  Timer? _wallTimer;
  bool _deadlineArmed = false;
  bool _closing = false;
  bool _terminating = false;
  bool _terminated = false;
  bool _interrupted = false;
  bool _pendingInterrupt = false;
  bool _handleFreePending = false;
  bool _deadlineExpired = false;
  bool _terminalErrorReported = false;
  int _engineGeneration = 0;
  String? _cancelReason;
  JsInterruptReason _lastInterruptReason = JsInterruptReason.none;

  /// Max C-stack size for QuickJS in bytes (defaults to [kDefaultJsStackSize]).
  final int stackSize;

  final int? _timeoutMs;

  /// Per-call wall-clock timeout in an outermost engine call (`null` or
  /// non-positive = off). Sub-millisecond positive values round up to 1 ms.
  /// This is not cumulative across async chunks; prefer [executionBudget] for
  /// a budget across awaits and [wallDeadline] for a whole run deadline.
  final Duration? callTimeout;

  /// QuickJS heap limit in bytes (`0` = unlimited; `null` or negative falls
  /// back to [kDefaultJsMemoryLimit]).
  final int memoryLimit;

  /// Maximum wall-clock duration from the first [eval] until the run is
  /// abandoned (`null` or non-positive = off). Unlike [callTimeout], this spans
  /// async chunks; a host Timer also abandons pending host calls and unsettled
  /// JS Promises at the deadline while JS is idle.
  final Duration? wallDeadline;

  /// Cumulative JS-execution time budget across calls and async chunks
  /// (`null` or non-positive = off). Time spent waiting on host Futures or
  /// remote module resolution does not consume it.
  final Duration? executionBudget;

  /// Asynchronous handler to resolve JS modules.
  ///
  /// QuickJS resolves imports synchronously, so every module this handler
  /// serves costs a round trip to the spawning isolate while the worker waits.
  /// Prefer [bundle] (or [moduleSources] / per-evaluate sources) when the
  /// import graph is known up front; keep this handler for genuinely dynamic
  /// resolution.
  final _JsAsyncModuleHandler? moduleHandler;

  /// Modules compiled to bytecode ahead of time. They are registered in the
  /// worker's context before the first [eval], so imports of their names
  /// resolve locally: no [moduleHandler] round trip, no parked worker, and no
  /// per-module parse cost at runtime.
  final JsModuleBundle? bundle;

  /// Module sources the worker resolves on its own, as a fallback for graphs
  /// that are known but not precompiled. Cheaper than [moduleHandler] (no round
  /// trip) but still parses on every load; [bundle] is the faster option.
  final Map<String, String>? moduleSources;

  /// Handler for unhandled JS Promise rejections.
  final _JsHostPromiseRejectionHandler? hostPromiseRejectionHandler;

  /// Web platform APIs installed into the worker runtime.
  ///
  /// Only module names and scalar network options cross `Isolate.spawn`;
  /// module JS sources are resolved locally inside the worker. When
  /// [JsFetchOptions.allowUrl] is set, each request and redirect hop invokes
  /// the closure on this (spawning) isolate through the active host session.
  final JsWebApis webApis;

  /// Constructor-supplied host functions preserved across [close] / reopen.
  final Map<String, Function> _initialHostFunctions;

  /// Pending raw host functions to wrap and bind on the next worker session.
  final Map<String, Function> _pendingHostFunctions = {};

  /// Active wrapped host functions bound into the current worker session.
  final Map<String, _IsolateFunction> _hostFunctions = {};
  _IsolateFunction? _fetchAllowUrlFn;
  bool _hostFunctionsBound = false;

  /// QuickJS engine running on a background Dart [Isolate].
  ///
  /// Register host callbacks via [hostFunctions] or [setHostFunctions] before
  /// calling [eval]; those callbacks execute on the spawning isolate.
  /// Callbacks passed to the constructor [hostFunctions] parameter are
  /// preserved and rebound automatically if the worker is reopened after
  /// [close].
  JsIsolateRuntime({
    this.moduleHandler,
    this.bundle,
    this.moduleSources,
    int? stackSize,
    this.callTimeout,
    int? memoryLimit = kDefaultJsMemoryLimit,
    this.wallDeadline,
    this.executionBudget,
    this.hostPromiseRejectionHandler,
    this.webApis = const JsWebApis(),
    Map<String, Function>? hostFunctions,
  }) : stackSize = stackSize ?? kDefaultJsStackSize,
       _timeoutMs = resolveCallTimeoutMs(callTimeout),
       memoryLimit = normalizeJsMemoryLimitInternal(memoryLimit),
       _initialHostFunctions = hostFunctions == null || hostFunctions.isEmpty
           ? const {}
           : Map<String, Function>.unmodifiable(hostFunctions) {
    final fetchOptions = webApis.fetch;
    if (fetchOptions?.handler != null) {
      throw ArgumentError(
        'JsIsolateRuntime does not support a custom JsFetchOptions.handler '
        'closure across isolates; use allowUrl policy with the built-in '
        'worker HttpClient.',
      );
    }
    if (webApis.modules.contains(JsWebModule.fetch) && fetchOptions == null) {
      throw ArgumentError.value(
        webApis,
        'webApis',
        'JsWebModule.fetch needs JsFetchOptions; pass JsWebApis(fetch: ...)',
      );
    }
    if (_initialHostFunctions.isNotEmpty) {
      _pendingHostFunctions.addAll(_initialHostFunctions);
    }
  }

  /// Register host functions callable from JS as `globalThis[name](...)`.
  ///
  /// Each value is a Dart closure (may return a Future → JS Promise). The
  /// closure runs on **this** (spawning) isolate, not the worker — args are
  /// marshalled in, the return value (or resolved Future) marshalled back; the
  /// worker/JS never sees Dart closure internals.
  ///
  /// Multiple pre-[eval] calls merge by key (overwriting colliding keys).
  /// **Inject-once per worker session**: must be called before the first
  /// evaluation (or after [close] before reopening); mutating an active
  /// session throws [StateError].
  void setHostFunctions(Map<String, Function> functions) {
    if (_terminated) throw StateError('JsIsolateRuntime was terminated');
    if (_closing) throw StateError('JsIsolateRuntime is closing');
    if (_hostFunctionsBound) {
      throw StateError(
        'host functions must be registered before eval (inject-once)',
      );
    }
    _pendingHostFunctions.addAll(functions);
  }

  void _cleanupHostState() {
    _hostSession.close();
    try {
      _fetchAllowUrlFn?._destroy();
    } catch (_) {}
    _fetchAllowUrlFn = null;
    for (final handler in _hostFunctions.values) {
      try {
        handler._destroy();
      } catch (_) {}
    }
    _hostFunctions.clear();
    _pendingHostFunctions.clear();
    if (!_terminated && !_terminating && _initialHostFunctions.isNotEmpty) {
      _pendingHostFunctions.addAll(_initialHostFunctions);
    }
    _hostFunctionsBound = false;
    _hostSession = _IsolateHostSession();
  }

  void _sendWorkerCancel(String message, JsInterruptReason reason) {
    final sendPort = _resolvedSendPort;
    if (sendPort == null) return;
    try {
      sendPort.send({
        #type: #cancel,
        #reason: message,
        #interruptReason: reason.index,
      });
    } catch (_) {}
  }

  JsError _currentInterruptError() {
    final reason = _deadlineExpired
        ? JsInterruptReason.wallDeadline
        : (_lastInterruptReason != JsInterruptReason.none
              ? _lastInterruptReason
              : (_interruptHandle?.reason ?? JsInterruptReason.cancelled));
    final message =
        _cancelReason ??
        (reason == JsInterruptReason.wallDeadline
            ? 'wall deadline exceeded'
            : (reason == JsInterruptReason.executionBudget
                  ? 'execution budget exceeded'
                  : 'cancelled'));
    return JsError(
      message,
      null,
      JsErrorCode.cancelled,
      'CancellationError',
      reason,
    );
  }

  void _armDeadline() {
    if (_deadlineArmed) return;
    _deadlineArmed = true;
    final deadline = wallDeadline;
    if (deadline == null || deadline <= Duration.zero) return;
    _wallTimer = Timer(deadline, () {
      if (_terminated || _sendPort == null) return;
      _deadlineExpired = true;
      _interrupted = true;
      _lastInterruptReason = JsInterruptReason.wallDeadline;
      _cancelReason ??= 'wall deadline exceeded';
      _interruptHandle?.expireDeadline();
      // Wake JS waiting on a host Future AND cancel any unsettled pure-JS
      // Promise or timer on the worker.
      _hostSession.close(
        reason: JsInterruptReason.wallDeadline,
        message: 'wall deadline exceeded',
      );
      _sendWorkerCancel(
        'wall deadline exceeded',
        JsInterruptReason.wallDeadline,
      );
    });
  }

  void _failPending(JsError error) {
    final completer = _sendPortCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.completeError(error);
    }
    final snapshot = List<Completer<dynamic>>.of(_pendingRequests.values);
    _pendingRequests.clear();
    for (final req in snapshot) {
      if (!req.isCompleted) {
        req.completeError(error);
      }
    }
  }

  dynamic _decorateError(dynamic error) {
    if (error is JsError) {
      final handle = _interruptHandle;
      final reason = _deadlineExpired
          ? JsInterruptReason.wallDeadline
          : (handle == null || handle.isDisposed
                ? JsInterruptReason.none
                : handle.reason);
      var decorated = error;
      if (decorated.interruptReason == null &&
          reason != JsInterruptReason.none) {
        decorated = decorated.copyWith(interruptReason: reason);
      }
      if (decorated.interruptReason != null &&
          decorated.interruptReason != JsInterruptReason.none) {
        _lastInterruptReason = decorated.interruptReason!;
      }
      return _normalizeIsolateError(decorated);
    }
    return error;
  }

  Future<dynamic> _sendRequest(
    SendPort sendPort,
    Map<dynamic, dynamic> msg,
  ) async {
    final id = _nextRequestId++;
    final completer = Completer<dynamic>();
    _pendingRequests[id] = completer;
    msg[#id] = id;
    sendPort.send(msg);
    try {
      return await completer.future;
    } finally {
      _pendingRequests.remove(id);
    }
  }

  Future<bool> _waitForExit(Duration timeout) async {
    final completer = _exitCompleter;
    if (completer == null) return true;
    if (completer.isCompleted) return true;
    try {
      await completer.future.timeout(timeout);
      return true;
    } on TimeoutException {
      return completer.isCompleted;
    }
  }

  void _teardown({
    required bool freeHandle,
    bool closeExitPort = true,
    bool resetInterruptState = false,
  }) {
    _wallTimer?.cancel();
    _wallTimer = null;
    _deadlineArmed = false;
    _deadlineExpired = false;
    // Fail any lingering requests before closing `_port` so no caller can hang.
    if (_pendingRequests.isNotEmpty ||
        (_sendPortCompleter != null && !_sendPortCompleter!.isCompleted)) {
      _failPending(
        JsError(
          'JsIsolateRuntime closed',
          null,
          JsErrorCode.cancelled,
          'CancellationError',
          JsInterruptReason.cancelled,
        ),
      );
    }
    _sendPort = null;
    _sendPortCompleter = null;
    _resolvedSendPort = null;
    _isolate = null;
    _isolateFuture = null;
    if (resetInterruptState) {
      _interrupted = false;
      _pendingInterrupt = false;
      _cancelReason = null;
      _lastInterruptReason = JsInterruptReason.none;
    }
    try {
      _port?.close();
    } catch (_) {}
    try {
      _errorPort?.close();
    } catch (_) {}
    _port = null;
    _errorPort = null;
    if (closeExitPort) {
      try {
        _exitPort?.close();
      } catch (_) {}
      _exitPort = null;
      _exitCompleter = null;
    }
    _cleanupHostState();
    if (freeHandle) {
      try {
        _interruptHandle?.dispose();
      } catch (_) {}
      _interruptHandle = null;
      _handleFreePending = false;
    } else if (_interruptHandle != null) {
      _handleFreePending = true;
    }
  }

  void _handleExit() {
    final completer = _exitCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
    if (_handleFreePending) {
      try {
        _interruptHandle?.dispose();
      } catch (_) {}
      _interruptHandle = null;
      _handleFreePending = false;
      try {
        _exitPort?.close();
      } catch (_) {}
      _exitPort = null;
      _exitCompleter = null;
      return;
    }
    if (!_closing && !_terminated && !_terminating && _sendPort != null) {
      final exitGen = _engineGeneration;
      // Yield one event-loop turn before closing `_port`/`_errorPort` so any
      // already-enqueued `#initError` or uncaught error message is delivered
      // instead of being overwritten with a generic `isolateExited` error.
      Timer.run(() {
        if (exitGen != _engineGeneration) return;
        if (_closing || _terminated || _terminating || _sendPort == null) {
          return;
        }
        if (!_terminalErrorReported) {
          final error = JsError(
            'JsIsolateRuntime worker exited unexpectedly',
            null,
            JsErrorCode.isolateExited,
            'IsolateError',
          );
          _failPending(error);
        }
        _teardown(freeHandle: true);
      });
    }
  }

  void _ensureEngine() {
    if (_terminated) throw StateError('JsIsolateRuntime was terminated');
    if (_closing) throw StateError('JsIsolateRuntime is closing');
    if (_sendPort != null) return;
    final port = ReceivePort();
    final errorPort = ReceivePort();
    final exitPort = ReceivePort();
    final exitCompleter = Completer<void>();
    final handle = JsInterruptHandle.create();
    _port = port;
    _errorPort = errorPort;
    _exitPort = exitPort;
    _exitCompleter = exitCompleter;
    _interruptHandle = handle;
    _handleFreePending = false;
    _terminalErrorReported = false;
    _engineGeneration++;
    final generation = _engineGeneration;
    if (_pendingInterrupt) {
      _pendingInterrupt = false;
      handle.cancel();
    }
    final completer = Completer<SendPort>();
    // Prevent unhandled zone errors if startup fails during terminate().
    completer.future.then<void>((_) {}, onError: (_) {});
    _sendPortCompleter = completer;
    _sendPort = completer.future;
    final resolvedWebModules = webApis.resolvedModules
        .map((m) => m.name)
        .toList(growable: false);
    final fetchOptions = webApis.fetch;
    Map<dynamic, dynamic>? encodedAllowUrl;
    if (fetchOptions?.allowUrl != null) {
      final hostAllow = fetchOptions!.allowUrl!;
      _fetchAllowUrlFn?._destroy();
      _fetchAllowUrlFn = _IsolateFunction._withSession(
        (String url) => hostAllow(Uri.parse(url)),
        _hostSession,
      );
      encodedAllowUrl = _fetchAllowUrlFn!._encode();
    }
    final isolateFuture = Isolate.spawn(
      _runJsIsolate,
      {
        #port: port.sendPort,
        #stackSize: stackSize,
        #timeout: _timeoutMs,
        #memoryLimit: memoryLimit,
        #bundle: bundle?.toBytes(),
        #moduleSources: moduleSources,
        #hasModuleHandler: moduleHandler != null,
        #interruptHandle: jsInterruptHandleAddress(handle),
        #wallDeadlineMs: resolveCallTimeoutMs(wallDeadline),
        #executionBudgetMs: resolveCallTimeoutMs(executionBudget),
        #webApiModules: resolvedWebModules,
        #webApiUserAgent: webApis.userAgent,
        if (fetchOptions != null) ...{
          #webApiFetch: true,
          #webApiFetchMaxResponseBytes: fetchOptions.maxResponseBytes,
          #webApiFetchMaxRedirects: fetchOptions.maxRedirects,
          #webApiFetchConnectionTimeoutUs:
              fetchOptions.connectionTimeout?.inMicroseconds,
          if (encodedAllowUrl != null) #webApiFetchAllowUrl: encodedAllowUrl,
        },
      },
      errorsAreFatal: true,
      onError: errorPort.sendPort,
      onExit: exitPort.sendPort,
      debugName: 'JsIsolateRuntime',
    );
    _isolateFuture = isolateFuture;
    isolateFuture.then(
      (isolate) {
        if (_isolateFuture == isolateFuture) _isolate = isolate;
      },
      onError: (Object error, StackTrace stack) {
        if (generation != _engineGeneration) return;
        final err = JsError(
          'JsIsolateRuntime spawn failed: $error',
          stack.toString(),
          JsErrorCode.isolateSpawnFailed,
          'IsolateError',
        );
        _failPending(err);
        _teardown(freeHandle: true);
      },
    );
    errorPort.listen((msg) {
      if (generation != _engineGeneration || _terminating || _terminated) {
        return;
      }
      _terminalErrorReported = true;
      dynamic detail = msg;
      String? stack;
      if (msg is List && msg.isNotEmpty) {
        detail = msg[0];
        if (msg.length > 1 && msg[1] != null) stack = msg[1].toString();
      }
      _failPending(
        JsError(
          'JsIsolateRuntime worker error: $detail',
          stack,
          JsErrorCode.isolateError,
          'IsolateError',
        ),
      );
    });
    exitPort.listen((_) {
      if (generation != _engineGeneration) {
        try {
          handle.dispose();
        } catch (_) {}
        try {
          exitPort.close();
        } catch (_) {}
        return;
      }
      _handleExit();
    });
    port.listen((msg) async {
      if (msg is SendPort) {
        if (generation == _engineGeneration) {
          _resolvedSendPort = msg;
          if (_terminating || _terminated) {
            try {
              msg.send({#type: #close});
            } catch (_) {}
            return;
          }
          if (!completer.isCompleted) {
            completer.complete(msg);
          }
          if (_interrupted || _deadlineExpired) {
            final err = _currentInterruptError();
            _sendWorkerCancel(
              err.message,
              err.interruptReason ?? JsInterruptReason.cancelled,
            );
          }
        }
        return;
      }
      if (msg is! Map) return;
      switch (msg[#type]) {
        case #reply:
          if (generation != _engineGeneration) return;
          final reqId = msg[#id] as int?;
          final req = reqId == null ? null : _pendingRequests.remove(reqId);
          if (req == null || req.isCompleted) return;
          if (msg.containsKey(#error)) {
            req.completeError(
              _decorateError(_decodeData(msg[#error], session: _hostSession)),
            );
          } else {
            req.complete(_decodeData(msg[#value], session: _hostSession));
          }
          break;
        case #initError:
          if (generation != _engineGeneration) return;
          _terminalErrorReported = true;
          final rawErr = _decodeData(msg[#error]);
          final err = rawErr is JsError
              ? rawErr
              : JsError(
                  rawErr,
                  null,
                  JsErrorCode.isolateInitFailed,
                  'IsolateError',
                );
          _failPending(err);
          final exited = _exitCompleter?.isCompleted ?? false;
          _teardown(freeHandle: exited, closeExitPort: exited);
          break;
        case #hostPromiseRejection:
          try {
            final err = _decodeData(msg[#reason], session: _hostSession);
            if (hostPromiseRejectionHandler != null) {
              hostPromiseRejectionHandler!(err);
            } else {
              JsLogger.warning('Unhandled promise rejection', err);
            }
          } catch (e) {
            JsLogger.error('Host promise rejection handler error', e);
          }
          break;
        case #module:
          final slot = Pointer<JSModuleSlotOpaque>.fromAddress(
            msg[#slot] as int,
          );
          final requestSession = _hostSession;
          if (moduleHandler == null ||
              requestSession.closed ||
              generation != _engineGeneration) {
            jsModuleSlotReject(slot);
            break;
          }
          try {
            final work = Future<String>.sync(
              () => moduleHandler!(msg[#name] as String),
            );
            work.then<void>((_) {}, onError: (_) {});
            final source = await Future.any<String?>([
              work,
              requestSession.closedFuture.then<String?>((_) => null),
            ]);
            if (source == null ||
                requestSession.closed ||
                _hostSession != requestSession ||
                generation != _engineGeneration) {
              jsModuleSlotReject(slot);
            } else {
              jsModuleSlotResolveString(slot, source);
            }
          } catch (_) {
            jsModuleSlotReject(slot);
          }
          break;
      }
    });
  }

  /// Immediately requests cooperative interruption from the host isolate.
  ///
  /// The native atomic cancel flag is visible to QuickJS's interrupt polling
  /// without passing a message through the blocked worker. Pending host calls
  /// and unsettled JS Promises are rejected with a structured cancellation
  /// error carrying [reason].
  void interrupt([String reason = 'cancelled']) {
    _cancelReason = reason;
    _interrupted = true;
    _lastInterruptReason = JsInterruptReason.cancelled;
    if (_sendPort == null) {
      _pendingInterrupt = true;
      return;
    }
    _hostSession.close(reason: JsInterruptReason.cancelled, message: reason);
    _interruptHandle?.cancel();
    _sendWorkerCancel(reason, JsInterruptReason.cancelled);
  }

  /// Last interruption reason observed on this isolate wrapper.
  JsInterruptReason get lastInterruptReason {
    if (_lastInterruptReason != JsInterruptReason.none) {
      return _lastInterruptReason;
    }
    final handle = _interruptHandle;
    if (handle == null || handle.isDisposed) return JsInterruptReason.none;
    return handle.reason;
  }

  /// Number of host-function invocations currently awaited by the bridge.
  int get pendingHostCallCount => _hostSession.pendingHostCalls;

  /// Live, non-blocking O(1) memory & CPU snapshot for this worker container.
  ///
  /// Reads the shared native metrics block directly on the host isolate without
  /// queueing a message on the worker, so it stays responsive even while JS is
  /// inside a tight synchronous loop or awaiting a Promise. Returns `null`
  /// when no worker has been started or after the handle has been freed.
  JsResourceUsage? getResourceUsage() {
    final handle = _interruptHandle;
    if (handle == null || handle.isDisposed) return null;
    return handle.getResourceUsage();
  }

  /// Query the worker's detailed QuickJS heap usage (`JS_ComputeMemoryUsage`).
  ///
  /// Handled out-of-band by the worker so it does not wait behind an [eval]
  /// suspended on an `await`. Note that if the worker thread is blocked inside
  /// a tight synchronous JS loop, prefer the non-blocking [getResourceUsage].
  /// Returns `null` when no engine is running (or after disposal/termination).
  Future<JsMemoryUsage?> getMemoryUsage() async {
    final sendPortFuture = _sendPort;
    if (sendPortFuture == null || _terminated || _terminating || _closing) {
      return null;
    }
    try {
      final sendPort = await sendPortFuture;
      if (_terminated || _terminating || _closing || _sendPort == null) {
        return null;
      }
      final data = await _sendRequest(sendPort, {#type: #memory});
      if (data is Map) return JsMemoryUsage.fromMap(data);
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Gracefully frees the worker runtime and closes its isolate thread so it
  /// can be recreated cleanly when evaluated again.
  ///
  /// Unlike [terminate] / [dispose], a closed runtime can be reopened by a
  /// subsequent [eval] / [evalJson] / [evalBundleEntry] call (preserving
  /// constructor-supplied `bundle`, `moduleSources`, `moduleHandler`,
  /// `webApis`, and `hostFunctions`). Idempotent and a no-op when no worker is
  /// running or after termination.
  Future<void> close() {
    if (_terminated) return Future<void>.value();
    final existing = _closeFuture;
    if (existing != null) return existing;
    if (_sendPort == null) {
      _cleanupHostState();
      _interrupted = false;
      _pendingInterrupt = false;
      _cancelReason = null;
      _lastInterruptReason = JsInterruptReason.none;
      return Future<void>.value();
    }
    _closing = true;
    final future = () async {
      try {
        final sendPort = await _sendPort!;
        await _sendRequest(sendPort, {#type: #close});
        final exited = await _waitForExit(const Duration(seconds: 2));
        if (!_terminated && !_terminating) {
          _teardown(
            freeHandle: exited,
            closeExitPort: exited,
            resetInterruptState: true,
          );
        }
      } catch (e) {
        if (_terminated || _terminating) {
          // terminate() took over while close() was awaiting #close: wait for
          // termination to finish and complete cleanly.
          final term = _terminatedFuture;
          if (term != null) await term;
          return;
        }
        final exited = await _waitForExit(const Duration(seconds: 2));
        if (!_terminated && !_terminating) {
          _teardown(
            freeHandle: exited,
            closeExitPort: exited,
            resetInterruptState: true,
          );
        }
        rethrow;
      } finally {
        _closeFuture = null;
        if (!_terminated && !_terminating) _closing = false;
      }
    }();
    _closeFuture = future;
    return future;
  }

  /// Interrupts any running JS, rejects pending host calls, and waits for the
  /// worker to exit within [grace], force-killing it as a fallback.
  Future<void> terminate({Duration grace = const Duration(seconds: 1)}) {
    final existing = _terminatedFuture;
    if (existing != null) return existing;
    final future = _terminateInternal(grace);
    _terminatedFuture = future;
    return future;
  }

  /// Terminal disposal of this isolate runtime (equivalent to [terminate]).
  ///
  /// Unlike [close], a disposed runtime cannot be reopened by subsequent
  /// [eval] calls.
  Future<void> dispose({Duration grace = const Duration(seconds: 1)}) =>
      terminate(grace: grace);

  Future<void> _terminateInternal(Duration grace) async {
    _terminating = true;
    _closing = true;
    _interrupted = true;
    if (_lastInterruptReason == JsInterruptReason.none) {
      _lastInterruptReason = JsInterruptReason.cancelled;
    }
    _cancelReason ??= 'JsIsolateRuntime terminated';
    _interruptHandle?.cancel();
    _hostSession.close(
      reason: JsInterruptReason.cancelled,
      message: _cancelReason,
    );
    _sendWorkerCancel(_cancelReason!, JsInterruptReason.cancelled);
    _failPending(
      JsError(
        _cancelReason!,
        null,
        JsErrorCode.cancelled,
        'CancellationError',
        JsInterruptReason.cancelled,
      ),
    );
    final sendPortFuture = _sendPort;
    if (sendPortFuture == null) {
      _terminated = true;
      _teardown(freeHandle: true);
      _closing = false;
      _terminating = false;
      return;
    }
    final resolved = _resolvedSendPort;
    if (resolved != null) {
      try {
        resolved.send({#type: #close});
      } catch (_) {}
    } else {
      try {
        final sendPort = await sendPortFuture.timeout(grace);
        sendPort.send({#type: #close});
      } catch (_) {}
    }
    var exited = await _waitForExit(grace);
    if (!exited) {
      Isolate? isolate = _isolate;
      if (isolate == null && _isolateFuture != null) {
        try {
          isolate = await _isolateFuture!.timeout(
            const Duration(milliseconds: 100),
          );
        } catch (_) {}
      }
      try {
        isolate?.kill(priority: Isolate.immediate);
      } catch (_) {}
      exited = await _waitForExit(grace);
    }
    _terminated = true;
    _teardown(freeHandle: exited, closeExitPort: exited);
    _closing = false;
    _terminating = false;
  }

  Future<SendPort> _acquireReadySendPort() async {
    if (_terminated || _terminating) {
      throw StateError('JsIsolateRuntime was terminated');
    }
    if (_closing) throw StateError('JsIsolateRuntime is closing');
    if (_interrupted || _deadlineExpired) throw _currentInterruptError();
    final handle = _interruptHandle;
    if (handle != null &&
        !handle.isDisposed &&
        handle.reason != JsInterruptReason.none) {
      _lastInterruptReason = handle.reason;
      throw _currentInterruptError();
    }
    _armDeadline();
    _ensureEngine();
    final sendPort = await _sendPort!;
    // Re-check terminal/cancel states after startup, while still allowing an
    // evaluate started *before* a graceful close() to proceed before #close.
    if (_terminated || _terminating) {
      throw StateError('JsIsolateRuntime was terminated');
    }
    if (_interrupted || _deadlineExpired) throw _currentInterruptError();
    return sendPort;
  }

  void _attachHostFunctions(Map<dynamic, dynamic> msg) {
    // Inject host functions once, on the first evaluation of a worker session.
    // Encoded as cross-isolate function refs bound to the active [_hostSession].
    if (_pendingHostFunctions.isNotEmpty && !_hostFunctionsBound) {
      _pendingHostFunctions.forEach((k, v) {
        _hostFunctions[k]?._destroy();
        _hostFunctions[k] = _IsolateFunction._withSession(v, _hostSession);
      });
      msg[#functions] = _encodeData(_hostFunctions);
      _hostFunctionsBound = true;
    }
  }

  Future<dynamic> _evalInternal(
    String command, {
    String? sourceUrl,
    int? rawEvalFlags,
    Map<String, String>? moduleSources,
  }) async {
    final sendPort = await _acquireReadySendPort();
    final msg = <dynamic, dynamic>{
      #type: #evaluate,
      #command: command,
      #name: sourceUrl,
      #flag: rawEvalFlags,
    };
    if (moduleSources != null && moduleSources.isNotEmpty) {
      msg[#moduleSources] = Map<String, String>.from(moduleSources);
    }
    _attachHostFunctions(msg);
    return _sendRequest(sendPort, msg);
  }

  /// Evaluates [code] in the worker isolate and resolves with the converted
  /// Dart value (automatically awaiting a returned JS Promise).
  ///
  /// Rejects with [JsError] on JavaScript syntax/runtime errors or
  /// interruptions. Optional [moduleSources] adds or updates module names for
  /// this worker before evaluation without a [moduleHandler] round trip.
  Future<dynamic> eval(
    String code, {
    String? sourceUrl,
    JsEvalMode evalMode = JsEvalMode.global,
    Map<String, String>? moduleSources,
  }) => _evalInternal(
    code,
    sourceUrl: sourceUrl,
    rawEvalFlags: jsEvalModeToNativeFlag(evalMode),
    moduleSources: moduleSources,
  );

  /// Evaluates [code] in the worker isolate and decodes the result through a
  /// single `JSON.stringify` transfer instead of recursive per-element FFI
  /// and cross-isolate marshaling.
  ///
  /// The serialized JSON string crosses the isolate boundary once and is
  /// decoded directly on the caller's isolate. Results must be synchronous and
  /// JSON-serializable: functions / `undefined` decode to `null`, Promises are
  /// **not** awaited and serialize as empty objects (`{}`), and cyclic
  /// references throw [JsError]. Does not accept `moduleSources` or `evalMode`;
  /// use [eval] when awaiting Promises or supplying per-run module sources.
  Future<dynamic> evalJson(String code, {String? sourceUrl}) async {
    final sendPort = await _acquireReadySendPort();
    final msg = <dynamic, dynamic>{
      #type: #evalJson,
      #command: code,
      #name: sourceUrl,
    };
    _attachHostFunctions(msg);
    final raw = await _sendRequest(sendPort, msg);
    return raw is String ? jsonDecode(raw) : null;
  }

  /// Evaluates multiple JSON-serializable JavaScript expressions in order in
  /// the worker isolate and returns their decoded values in a single JSON
  /// round-trip.
  Future<List<dynamic>> evalJsonBatch(
    Iterable<String> expressions, {
    String? sourceUrl,
  }) async {
    if (_terminated || _terminating) {
      throw StateError('JsIsolateRuntime was terminated');
    }
    if (_closing) throw StateError('JsIsolateRuntime is closing');
    final items = expressions.toList(growable: false);
    if (items.isEmpty) return const [];
    final result = await evalJson(
      buildEvalJsonBatchCode(items),
      sourceUrl: sourceUrl,
    );
    return (result as List<dynamic>?) ?? const [];
  }

  /// Forces a QuickJS garbage-collection pass inside the worker isolate.
  ///
  /// No-op if no worker has been started or the runtime is closing or
  /// terminated.
  Future<void> runGC() async {
    final sendPortFuture = _sendPort;
    if (sendPortFuture == null || _terminated || _terminating || _closing) {
      return;
    }
    try {
      final sendPort = await sendPortFuture;
      if (_terminated || _terminating || _closing || _sendPort == null) {
        return;
      }
      await _sendRequest(sendPort, {#type: #runGC});
    } catch (_) {
      if (!_terminated && !_terminating && !_closing) rethrow;
    }
  }

  /// Evaluates the entry module of [bundle] in the worker.
  ///
  /// The whole graph is already compiled and registered, so this runs the entry
  /// without parsing anything and without a single module round trip. Throws a
  /// [JsError] when the instance was built without a bundle.
  Future<dynamic> evalBundleEntry({Map<String, String>? moduleSources}) async {
    if (bundle == null) {
      throw JsError('JsIsolateRuntime was created without a module bundle');
    }
    final sendPort = await _acquireReadySendPort();
    final msg = <dynamic, dynamic>{#type: #evaluateBundleEntry};
    if (moduleSources != null && moduleSources.isNotEmpty) {
      msg[#moduleSources] = Map<String, String>.from(moduleSources);
    }
    _attachHostFunctions(msg);
    return _sendRequest(sendPort, msg);
  }
}
