/*
 * @Description: isolate
 * @Author: ekibun
 * @Date: 2020-10-02 13:49:03
 * @LastEditors: ekibun
 * @LastEditTime: 2020-10-03 22:21:31
 */
part of 'quickjs_runtime2.dart';

typedef _Decode = dynamic Function(Map obj);
List<_Decode> _decoders = [JSError._decode, IsolateFunction._decode];

abstract class _IsolateEncodable {
  Map _encode();
}

dynamic _encodeData(dynamic data, {Map<dynamic, dynamic>? cache}) {
  if (cache == null) cache = Map();
  if (cache.containsKey(data)) return cache[data];
  if (data is Error || data is Exception) {
    return _encodeData(JSError(data), cache: cache);
  }
  if (data is _IsolateEncodable) return data._encode();
  if (data is List) {
    final ret = [];
    cache[data] = ret;
    for (int i = 0; i < data.length; ++i) {
      ret.add(_encodeData(data[i], cache: cache));
    }
    return ret;
  }
  if (data is Map) {
    final ret = {};
    cache[data] = ret;
    for (final entry in data.entries) {
      ret[_encodeData(entry.key, cache: cache)] = _encodeData(
        entry.value,
        cache: cache,
      );
    }
    return ret;
  }
  if (data is Future) {
    final futurePort = ReceivePort();
    data.then(
      (value) {
        futurePort.first.then((port) {
          futurePort.close();
          (port as SendPort).send(_encodeData(value));
        });
      },
      onError: (e) {
        futurePort.first.then((port) {
          futurePort.close();
          (port as SendPort).send({#error: _encodeData(e)});
        });
      },
    );
    return {#jsFuturePort: futurePort.sendPort};
  }
  return data;
}

dynamic _decodeData(dynamic data, {Map<dynamic, dynamic>? cache}) {
  if (cache == null) cache = Map();
  if (cache.containsKey(data)) return cache[data];
  if (data is List) {
    final ret = [];
    cache[data] = ret;
    for (int i = 0; i < data.length; ++i) {
      ret.add(_decodeData(data[i], cache: cache));
    }
    return ret;
  }
  if (data is Map) {
    for (final decoder in _decoders) {
      final decodeObj = decoder(data);
      if (decodeObj != null) return decodeObj;
    }
    if (data.containsKey(#jsFuturePort)) {
      SendPort port = data[#jsFuturePort];
      final futurePort = ReceivePort();
      port.send(futurePort.sendPort);
      final futureCompleter = Completer();
      futureCompleter.future.catchError((e) {});
      futurePort.first.then((value) {
        futurePort.close();
        if (value is Map && value.containsKey(#error)) {
          futureCompleter.completeError(_decodeData(value[#error]));
        } else {
          futureCompleter.complete(_decodeData(value));
        }
      });
      return futureCompleter.future;
    }
    final ret = {};
    cache[data] = ret;
    for (final entry in data.entries) {
      ret[_decodeData(entry.key, cache: cache)] = _decodeData(
        entry.value,
        cache: cache,
      );
    }
    return ret;
  }
  return data;
}

dynamic _normalizeIsolateError(dynamic error, {JsInterruptReason? reason}) {
  if (error is JSError) {
    if (reason != null && reason != JsInterruptReason.none) {
      error.interruptReason ??= reason;
    }
    final message = error.message;
    if (error.interruptReason == null) {
      if (message.contains('InternalError: out of memory')) {
        error.interruptReason = JsInterruptReason.memoryLimit;
      } else if (message.contains('InternalError: stack overflow')) {
        error.interruptReason = JsInterruptReason.stack;
      }
    }
    if (error.code == null &&
        (message.contains('could not load module') ||
            message.contains('Module Not found'))) {
      error.code = 'module_not_found';
      error.category ??= 'ModuleError';
    }
  }
  return error;
}

void _runJsIsolate(Map spawnMessage) async {
  SendPort sendPort = spawnMessage[#port];
  ReceivePort port = ReceivePort();
  sendPort.send(port.sendPort);
  final interruptAddress = spawnMessage[#interruptHandle] as int? ?? 0;
  final interruptHandle = interruptAddress == 0
      ? null
      : JsInterruptHandle.fromAddress(interruptAddress);
  final wallDeadlineMs = spawnMessage[#wallDeadlineMs] as int?;
  final executionBudgetMs = spawnMessage[#executionBudgetMs] as int?;
  // Sources the worker can resolve on its own. Anything found here costs no
  // isolate round trip, which is the whole point of [IsolateQjs.moduleSources]
  // and [IsolateQjs.bundle].
  final Map<String, String> localSources = Map<String, String>.from(
    (spawnMessage[#moduleSources] as Map?)?.cast<String, String>() ?? const {},
  );
  final bundleBytes = spawnMessage[#bundle] as Uint8List?;
  final hasRemoteHandler = spawnMessage[#hasModuleHandler] == true;
  final qjs = QuickJsRuntime2(
    stackSize: spawnMessage[#stackSize],
    timeout: spawnMessage[#timeout],
    memoryLimit: spawnMessage[#memoryLimit],
    interruptHandle: interruptHandle,
    hostPromiseRejectionHandler: (reason) {
      sendPort.send({
        #type: #hostPromiseRejection,
        #reason: _encodeData(reason),
      });
    },
    moduleHandler: (name) {
      final local = localSources[name];
      if (local != null) return local;
      if (!hasRemoteHandler) {
        throw JSError(
          'Module Not found: $name',
          null,
          'module_not_found',
          'ModuleError',
        );
      }
      // Fallback: QuickJS's module loader is synchronous, but host resolution
      // lives on another isolate. The reply is a native source string pointer
      // written into [slot] (0 = pending, -1 = error) and the worker parks with
      // 1ms sleeps. Every module costs at least one such round trip, so prefer
      // [IsolateQjs.bundle] / [IsolateQjs.moduleSources] / the per-evaluate
      // `moduleSources` argument for known graphs.
      final slot = calloc<IntPtr>();
      slot.value = 0;
      sendPort.send({#type: #module, #name: name, #slot: slot.address});
      while (slot.value == 0) {
        sleep(const Duration(milliseconds: 1));
        if (interruptHandle != null &&
            interruptHandle.reason != JsInterruptReason.none) {
          calloc.free(slot);
          throw JSError(
            'Module load interrupted: $name',
            null,
            'cancelled',
            'CancellationError',
            interruptHandle.reason,
          );
        }
      }
      final addr = slot.value;
      calloc.free(slot);
      if (addr == -1) {
        throw JSError(
          'Module Not found: $name',
          null,
          'module_not_found',
          'ModuleError',
        );
      }
      final ret = Pointer<Utf8>.fromAddress(addr);
      final retString = ret.toDartString();
      malloc.free(ret);
      return retString;
    },
  );
  // Registering the bundle up front means every `import` in it resolves inside
  // the worker's own context; the module loader above is never reached.
  final bundle = bundleBytes == null
      ? null
      : JsModuleBundle.fromBytes(bundleBytes);
  bundle?.install(qjs);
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
  Future<void> commandQueue = Future.value();

  Future<void> processMessage(dynamic msg) async {
    dynamic data;
    SendPort? msgPort = msg[#port];
    try {
      // Host function channel: bind provided Dart closures onto globalThis
      // before evaluating. Each is an IsolateFunction routed back to the
      // spawning isolate; returning a Future yields a JS Promise (via
      // _dartToJs). Inject-once semantics: only the message that carries
      // #functions binds them; persists across later evaluates on the same
      // engine.
      final encodedFns = msg[#functions];
      if (encodedFns != null) {
        final fns = _decodeData(encodedFns) as Map;
        final setter = qjs.evaluate('(k,v)=>{globalThis[k]=v;}').rawResult;
        try {
          fns.forEach((k, v) => (setter as JSInvokable).invoke([k, v]));
        } finally {
          if (setter is JSRef) setter.free();
        }
      }
      switch (msg[#type]) {
        case #evaluate:
          armInterrupts();
          final perRunSources = msg[#moduleSources];
          if (perRunSources is Map) {
            localSources.addAll(perRunSources.cast<String, String>());
          }
          // QuickJsRuntime2.evaluate wraps the result in a JsEvalResult and
          // reports errors via isError instead of throwing. Unwrap here so the
          // error travels back through the #error channel and Promises resolve
          // to their settled value.
          final r = qjs.evaluate(
            msg[#command],
            name: msg[#name],
            evalFlags: msg[#flag],
          );
          if (r.isError) throw _normalizeIsolateError(r.rawResult);
          data = await r.rawResult;
          break;
        case #evaluateBundleEntry:
          armInterrupts();
          final perRunSources = msg[#moduleSources];
          if (perRunSources is Map) {
            localSources.addAll(perRunSources.cast<String, String>());
          }
          if (bundle == null) throw JSError('IsolateQjs has no module bundle');
          final r = qjs.evaluateBytecode(bundle.modules[bundle.entry]!);
          if (r.isError) throw _normalizeIsolateError(r.rawResult);
          data = await r.rawResult;
          break;
        case #memory:
          data = qjs.getMemoryUsage()?.toMap();
          break;
        case #close:
          closed = true;
          data = false;
          qjs.port.close();
          qjs.close();
          port.close();
          data = true;
          break;
      }
      if (msgPort != null) msgPort.send(_encodeData(data));
    } catch (e) {
      final err = _normalizeIsolateError(e);
      if (msgPort != null) msgPort.send({#error: _encodeData(err)});
    }
  }

  port.listen((msg) {
    commandQueue = commandQueue
        .then((_) async {
          if (closed) return;
          await processMessage(msg);
        })
        .catchError((e) {
          FlutterQjsLogger.error('IsolateQjs worker command failed', e);
        });
  });
  await qjs.dispatch();
}

typedef _JsAsyncModuleHandler = Future<String> Function(String name);

class IsolateQjs {
  Future<SendPort>? _sendPort;
  Future<Isolate>? _isolateFuture;
  Isolate? _isolate;
  ReceivePort? _port;
  ReceivePort? _errorPort;
  ReceivePort? _exitPort;
  Completer<void>? _exitCompleter;
  JsInterruptHandle? _interruptHandle;
  _IsolateHostSession _hostSession = _IsolateHostSession();
  final Map<ReceivePort, Completer<dynamic>> _pendingRequests = {};
  Future<dynamic>? _closeFuture;
  Future<void>? _terminatedFuture;
  Timer? _wallTimer;
  bool _deadlineArmed = false;
  bool _closing = false;
  bool _terminated = false;
  bool _pendingInterrupt = false;
  bool _handleFreePending = false;
  bool _deadlineExpired = false;
  int _engineGeneration = 0;
  String? _cancelReason;
  JsInterruptReason _lastInterruptReason = JsInterruptReason.none;

  /// Max stack size for quickjs.
  final int? stackSize;

  /// Interrupt after this many milliseconds of wall-clock JS work in an
  /// outermost engine call (`null`/`0` = off). This is a per-call timeout; it
  /// is not cumulative across async chunks. Prefer [executionBudget] for a
  /// budget across awaits and [wallDeadline] for a whole run deadline.
  final int? timeout;

  /// Max memory for quickjs.
  final int? memoryLimit;

  /// Maximum wall-clock duration from the first evaluate until the run is
  /// abandoned (`null` or non-positive = off). Unlike [timeout], this spans
  /// async chunks; a host Timer also abandons pending host calls at the
  /// deadline while JS is idle.
  final Duration? wallDeadline;

  /// Cumulative JS-execution time budget across calls and async chunks
  /// (`null` or non-positive = off). Time spent waiting on host Futures does
  /// not consume it.
  final Duration? executionBudget;

  /// Asynchronously handler to manage js module.
  ///
  /// QuickJS resolves imports synchronously, so every module this handler
  /// serves costs a round trip to the spawning isolate while the worker is
  /// parked. Prefer [bundle] (or [moduleSources] / per-evaluate sources) when
  /// the import graph is known up front; keep this handler for genuinely
  /// dynamic resolution.
  final _JsAsyncModuleHandler? moduleHandler;

  /// Modules compiled to bytecode ahead of time. They are registered in the
  /// worker's context before the first [evaluate], so imports of their names
  /// resolve locally: no [moduleHandler] round trip, no parked worker, and no
  /// per-module parse cost at runtime.
  final JsModuleBundle? bundle;

  /// Module sources the worker resolves on its own, as a fallback for graphs
  /// that are known but not precompiled. Cheaper than [moduleHandler] (no round
  /// trip) but still parses on every load; [bundle] is the faster option.
  final Map<String, String>? moduleSources;

  /// Handler function to manage js module.
  final _JsHostPromiseRejectionHandler? hostPromiseRejectionHandler;

  /// Host functions to expose on `globalThis`, wrapped as cross-isolate
  /// [IsolateFunction]s. Bound onto the worker's globalThis on the first
  /// [evaluate] (inject-once); invoking from JS routes back to this isolate,
  /// and a returned Future becomes a JS Promise.
  final Map<String, IsolateFunction> _hostFunctions = {};
  bool _hostFunctionsBound = false;

  /// Quickjs engine runing on isolate thread.
  ///
  /// Pass handlers to implement js-dart interaction and resolving modules. The `methodHandler` is
  /// used in isolate, so **the handler function must be a top-level function or a static method**.
  IsolateQjs({
    this.moduleHandler,
    this.bundle,
    this.moduleSources,
    this.stackSize,
    this.timeout,
    this.memoryLimit,
    this.wallDeadline,
    this.executionBudget,
    this.hostPromiseRejectionHandler,
  });

  /// Register host functions callable from JS as `globalThis[name](...)`.
  ///
  /// Each value is a Dart closure (may return a Future → JS Promise). The
  /// closure runs on **this** (spawning) isolate, not the worker — args are
  /// marshalled in, the return value (or resolved Future) marshalled back; the
  /// worker/JS never sees Dart closure internals. **Inject-once**: must be
  /// called before the first [evaluate]; runtime mutation is rejected.
  void setHostFunctions(Map<String, Function> functions) {
    if (_terminated) throw StateError('IsolateQjs was terminated');
    if (_closing) throw StateError('IsolateQjs is closing');
    if (_hostFunctionsBound) {
      throw StateError(
        'host functions must be registered before evaluate (inject-once)',
      );
    }
    functions.forEach((k, v) {
      // Dispose any prior registration for this key so repeated/accumulating
      // pre-evaluate calls don't leak IsolateFunction handlers.
      _hostFunctions[k]?._destroy();
      _hostFunctions[k] = IsolateFunction._withSession(v, _hostSession);
    });
  }

  void _cleanupHostState() {
    _hostSession.close();
    for (final handler in _hostFunctions.values) {
      try {
        handler._destroy();
      } catch (_) {}
    }
    _hostFunctions.clear();
    _hostFunctionsBound = false;
    _hostSession = _IsolateHostSession();
  }

  void _armDeadline() {
    if (_deadlineArmed) return;
    _deadlineArmed = true;
    final deadline = wallDeadline;
    if (deadline == null || deadline.inMilliseconds <= 0) return;
    _wallTimer = Timer(deadline, () {
      if (_terminated || _sendPort == null) return;
      _deadlineExpired = true;
      _lastInterruptReason = JsInterruptReason.wallDeadline;
      // Wake JS that is waiting for a host Future; native deadline handles
      // active JS polling.
      _hostSession.close(reason: JsInterruptReason.wallDeadline);
    });
  }

  void _failPending(JSError error) {
    for (final completer in List<Completer<dynamic>>.from(
      _pendingRequests.values,
    )) {
      if (!completer.isCompleted) {
        completer.completeError(error);
      }
    }
  }

  dynamic _decorateError(dynamic error) {
    if (error is JSError) {
      final handle = _interruptHandle;
      final reason = _deadlineExpired
          ? JsInterruptReason.wallDeadline
          : (handle == null ? JsInterruptReason.none : handle.reason);
      if (error.interruptReason == null && reason != JsInterruptReason.none) {
        error.interruptReason = reason;
      }
      if (error.interruptReason != null &&
          error.interruptReason != JsInterruptReason.none) {
        _lastInterruptReason = error.interruptReason!;
      }
      return _normalizeIsolateError(error);
    }
    return error;
  }

  Future<dynamic> _sendRequest(SendPort sendPort, Map msg) async {
    final receivePort = ReceivePort();
    final completer = Completer<dynamic>();
    _pendingRequests[receivePort] = completer;
    receivePort.listen((result) {
      if (completer.isCompleted) return;
      if (result is Map && result.containsKey(#error)) {
        completer.completeError(_decorateError(_decodeData(result[#error])));
      } else {
        completer.complete(_decodeData(result));
      }
    });
    sendPort.send({...msg, #port: receivePort.sendPort});
    try {
      return await completer.future;
    } finally {
      _pendingRequests.remove(receivePort);
      receivePort.close();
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

  void _teardown({required bool freeHandle, bool closeExitPort = true}) {
    _wallTimer?.cancel();
    _wallTimer = null;
    _deadlineArmed = false;
    _deadlineExpired = false;
    _sendPort = null;
    _isolate = null;
    _isolateFuture = null;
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
    if (!_closing && !_terminated && _sendPort != null) {
      final error = JSError(
        'IsolateQjs worker exited unexpectedly',
        null,
        'isolate_exited',
        'IsolateError',
      );
      _failPending(error);
      _teardown(freeHandle: true);
    }
  }

  void _ensureEngine() {
    if (_terminated) throw StateError('IsolateQjs was terminated');
    if (_closing) throw StateError('IsolateQjs is closing');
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
    _engineGeneration++;
    final generation = _engineGeneration;
    if (_pendingInterrupt) {
      _pendingInterrupt = false;
      handle.cancel();
    }
    final completer = Completer<SendPort>();
    _sendPort = completer.future;
    final isolateFuture = Isolate.spawn(
      _runJsIsolate,
      {
        #port: port.sendPort,
        #stackSize: stackSize,
        #timeout: timeout,
        #memoryLimit: memoryLimit,
        #bundle: bundle?.toBytes(),
        #moduleSources: moduleSources,
        #hasModuleHandler: moduleHandler != null,
        #interruptHandle: handle.address,
        #wallDeadlineMs: wallDeadline?.inMilliseconds,
        #executionBudgetMs: executionBudget?.inMilliseconds,
      },
      errorsAreFatal: true,
      onError: errorPort.sendPort,
      onExit: exitPort.sendPort,
      debugName: 'IsolateQjs',
    );
    _isolateFuture = isolateFuture;
    isolateFuture.then(
      (isolate) {
        if (_isolateFuture == isolateFuture) _isolate = isolate;
      },
      onError: (Object error, StackTrace stack) {
        if (_sendPort != completer.future) return;
        _failPending(
          JSError(
            'IsolateQjs spawn failed: $error',
            stack.toString(),
            'isolate_spawn_failed',
            'IsolateError',
          ),
        );
      },
    );
    errorPort.listen((msg) {
      if (generation != _engineGeneration) return;
      dynamic detail = msg;
      String? stack;
      if (msg is List && msg.isNotEmpty) {
        detail = msg[0];
        if (msg.length > 1 && msg[1] != null) stack = msg[1].toString();
      }
      _failPending(
        JSError(
          'IsolateQjs worker error: $detail',
          stack,
          'isolate_error',
          'IsolateError',
        ),
      );
    });
    exitPort.listen((_) {
      if (generation != _engineGeneration) return;
      _handleExit();
    });
    port.listen((msg) async {
      if (msg is SendPort && !completer.isCompleted) {
        completer.complete(msg);
        return;
      }
      switch (msg[#type]) {
        case #hostPromiseRejection:
          try {
            final err = _decodeData(msg[#reason]);
            if (hostPromiseRejectionHandler != null) {
              hostPromiseRejectionHandler!(err);
            } else {
              FlutterQjsLogger.warning('Unhandled promise rejection', err);
            }
          } catch (e) {
            FlutterQjsLogger.error('Host promise rejection handler error', e);
          }
          break;
        case #module:
          final slot = Pointer<IntPtr>.fromAddress(msg[#slot] as int);
          final requestSession = _hostSession;
          try {
            if (moduleHandler == null) {
              if (!requestSession.closed &&
                  _hostSession == requestSession &&
                  generation == _engineGeneration) {
                slot.value = -1;
              }
            } else {
              final source = await moduleHandler!(msg[#name] as String);
              if (requestSession.closed ||
                  _hostSession != requestSession ||
                  generation != _engineGeneration) {
                return;
              }
              slot.value = source.toNativeUtf8().address;
            }
          } catch (e) {
            if (!requestSession.closed &&
                _hostSession == requestSession &&
                generation == _engineGeneration) {
              slot.value = -1;
            }
          }
          break;
      }
    });
  }

  /// Immediately requests cooperative interruption from the host isolate.
  ///
  /// The native atomic cancel flag is visible to QuickJS's interrupt polling
  /// without passing a message through the blocked worker. Pending host calls
  /// are rejected with a structured cancellation error.
  void interrupt([String reason = 'cancelled']) {
    _cancelReason = reason;
    _lastInterruptReason = JsInterruptReason.cancelled;
    if (_sendPort == null) {
      _pendingInterrupt = true;
      return;
    }
    _hostSession.close();
    _interruptHandle?.cancel();
  }

  /// Last interruption reason observed on this isolate wrapper.
  JsInterruptReason get lastInterruptReason {
    if (_lastInterruptReason != JsInterruptReason.none) {
      return _lastInterruptReason;
    }
    final handle = _interruptHandle;
    return handle == null ? JsInterruptReason.none : handle.reason;
  }

  /// Number of host-function invocations currently awaited by the bridge.
  int get pendingHostCallCount => _hostSession.pendingHostCalls;

  /// Query the worker's QuickJS heap usage. Returns `null` when no engine is
  /// running (or after disposal/termination).
  Future<JsMemoryUsage?> memoryUsage() async {
    final sendPortFuture = _sendPort;
    if (sendPortFuture == null || _terminated) return null;
    try {
      final sendPort = await sendPortFuture;
      final data = await _sendRequest(sendPort, {#type: #memory});
      if (data is Map) return JsMemoryUsage.fromMap(data);
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Free Runtime and close isolate thread that can be recreate when evaluate again.
  Future<dynamic>? close() {
    if (_terminated) return null;
    if (_closeFuture != null) return _closeFuture;
    if (_sendPort == null) {
      _cleanupHostState();
      return null;
    }
    _closing = true;
    final future = () async {
      try {
        final sendPort = await _sendPort!;
        final result = await _sendRequest(sendPort, {#type: #close});
        await _waitForExit(const Duration(seconds: 2));
        _teardown(freeHandle: true);
        return result;
      } catch (e) {
        if (!_terminated) _teardown(freeHandle: true);
        rethrow;
      } finally {
        _closeFuture = null;
        if (!_terminated) _closing = false;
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

  Future<void> _terminateInternal(Duration grace) async {
    _closing = true;
    _lastInterruptReason = JsInterruptReason.cancelled;
    _cancelReason ??= 'cancelled';
    _interruptHandle?.cancel();
    _hostSession.close();
    _failPending(
      JSError(
        'IsolateQjs terminated',
        null,
        'cancelled',
        'CancellationError',
        JsInterruptReason.cancelled,
      ),
    );
    if (_sendPort == null) {
      _teardown(freeHandle: true);
      _terminated = true;
      _closing = false;
      return;
    }
    try {
      final sendPort = await _sendPort!.timeout(grace);
      sendPort.send({#type: #close});
    } catch (_) {}
    var exited = await _waitForExit(grace);
    if (!exited) {
      try {
        _isolate?.kill(priority: Isolate.immediate);
      } catch (_) {}
      exited = await _waitForExit(grace);
    }
    _terminated = true;
    _teardown(freeHandle: exited, closeExitPort: exited);
    _closing = false;
  }

  /// Evaluate js script.
  ///
  /// Optional [moduleSources] adds or updates module names for this worker
  /// before evaluation (they remain available to later imports in the same
  /// worker lifecycle), avoiding a [moduleHandler] round trip.
  Future<dynamic> evaluate(
    String command, {
    String? name,
    int? evalFlags,
    Map<String, String>? moduleSources,
  }) async {
    if (_terminated) throw StateError('IsolateQjs was terminated');
    if (_closing) throw StateError('IsolateQjs is closing');
    _armDeadline();
    _ensureEngine();
    final sendPort = await _sendPort!;
    final msg = <dynamic, dynamic>{
      #type: #evaluate,
      #command: command,
      #name: name,
      #flag: evalFlags,
    };
    if (moduleSources != null && moduleSources.isNotEmpty) {
      msg[#moduleSources] = Map<String, String>.from(moduleSources);
    }
    // Inject host functions once, on the first evaluate that follows
    // setHostFunctions. Encoded as IsolateFunction refs (id + handle port).
    if (_hostFunctions.isNotEmpty && !_hostFunctionsBound) {
      msg[#functions] = _encodeData(_hostFunctions);
      _hostFunctionsBound = true;
    }
    return _sendRequest(sendPort, msg);
  }

  /// Evaluate the entry module of [bundle] in the worker.
  ///
  /// The whole graph is already compiled and registered, so this runs the entry
  /// without parsing anything and without a single module round trip. Throws a
  /// [JSError] when the instance was built without a bundle.
  Future<dynamic> evaluateBundleEntry({
    Map<String, String>? moduleSources,
  }) async {
    if (bundle == null) {
      throw JSError('IsolateQjs was created without a module bundle');
    }
    if (_terminated) throw StateError('IsolateQjs was terminated');
    if (_closing) throw StateError('IsolateQjs is closing');
    _armDeadline();
    _ensureEngine();
    final sendPort = await _sendPort!;
    final msg = <dynamic, dynamic>{#type: #evaluateBundleEntry};
    if (moduleSources != null && moduleSources.isNotEmpty) {
      msg[#moduleSources] = Map<String, String>.from(moduleSources);
    }
    if (_hostFunctions.isNotEmpty && !_hostFunctionsBound) {
      msg[#functions] = _encodeData(_hostFunctions);
      _hostFunctionsBound = true;
    }
    return _sendRequest(sendPort, msg);
  }
}
