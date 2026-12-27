part of '../web_apis.dart';

/// Web API state of one JS context: retained JS function handles, Dart timers
/// and in-flight host work. Created during runtime initialization and released
/// before the context is freed.
class WebApiHost {
  WebApiHost._(this._runtime, this.config);

  final JsRuntime _runtime;
  final JsWebApis config;
  final List<JsRef> _refs = [];
  final Map<int, Timer> _timers = {};
  JsInvokable? _fireTimer;
  _FetchHost? _fetch;
  bool _disposed = false;

  /// Module bytecode, compiled once per isolate and shared by all engines in
  /// that isolate.
  static final Map<String, Uint8List> _bytecode = {};
  static int _debugScratchRuntimeCount = 0;
  static final Random _random = Random.secure();

  /// Number of scratch [QuickJsRuntime] instances created on this isolate to
  /// compile Web API module sources.
  @visibleForTesting
  static int get debugScratchRuntimeCount => _debugScratchRuntimeCount;

  /// Clears this isolate's cached Web API module bytecode and resets
  /// [debugScratchRuntimeCount].
  @visibleForTesting
  static void debugResetBytecodeCache() {
    _bytecode.clear();
    _debugScratchRuntimeCount = 0;
  }

  /// Precompiles all resolved modules enabled by [config] in at most one
  /// shared scratch runtime and returns an unmodifiable `{moduleName: bytecode}`
  /// snapshot for seeding worker isolates via [seedBytecodeCache].
  static Map<String, Uint8List> precompileModules(JsWebApis config) {
    final order = config.resolvedModules;
    if (order.isEmpty) return const <String, Uint8List>{};
    _validateModules(config, order);
    _ensureCompiled(order);
    return Map<String, Uint8List>.unmodifiable({
      for (final module in order) module.name: _bytecode[module.name]!,
    });
  }

  /// Seeds this isolate's Web API bytecode cache with precompiled bytecodes
  /// produced by [precompileModules] so subsequent runtime installations skip
  /// JS parsing and scratch runtime creation.
  ///
  /// Existing cache entries are preserved; unknown keys and empty buffers are
  /// ignored.
  static void seedBytecodeCache(Map<String, Uint8List> modules) {
    if (modules.isEmpty) return;
    modules.forEach((key, bytes) {
      if (bytes.isEmpty || !_webModulesByName.containsKey(key)) return;
      _bytecode.putIfAbsent(key, () => Uint8List.fromList(bytes));
    });
  }

  static void _validateModules(JsWebApis config, List<JsWebModule> order) {
    for (final module in order) {
      if (identical(module, JsWebModule.fetch) && config.fetch == null) {
        throw ArgumentError.value(
          module,
          'modules',
          'JsWebModule.fetch needs ${module.hostConfig}; '
              'pass JsWebApis(fetch: ...)',
        );
      }
    }
  }

  /// Compiles any modules in [modules] not yet present in [_bytecode] using a
  /// single temporary scratch engine so parsing peak memory is not charged to
  /// target runtimes and cold start pays engine setup at most once.
  static void _ensureCompiled(Iterable<JsWebModule> modules) {
    List<JsWebModule>? missing;
    for (final module in modules) {
      if (!_bytecode.containsKey(module.name)) {
        (missing ??= <JsWebModule>[]).add(module);
      }
    }
    if (missing == null) return;

    _debugScratchRuntimeCount++;
    final scratch = QuickJsRuntime(
      memoryLimit: 0,
      webApis: const JsWebApis.none(),
    );
    try {
      for (final module in missing) {
        _bytecode[module.name] ??= scratch.compile(
          module._source,
          'web:${module.name}',
          stripSource: true,
        );
      }
    } finally {
      scratch.dispose();
    }
  }

  /// Install the configured modules into [runtime]'s current context.
  /// Takes ownership of [natives].
  static WebApiHost install(
    JsRuntime runtime,
    JsWebApis config,
    Object? natives,
  ) {
    final host = WebApiHost._(runtime, config);
    try {
      host._install(natives);
    } catch (_) {
      host.dispose();
      rethrow;
    } finally {
      if (natives is JsRef) natives.free();
    }
    return host;
  }

  void _install(Object? natives) {
    final order = config.resolvedModules;
    if (order.isEmpty) return;
    _validateModules(config, order);
    _ensureCompiled(order);

    // Every module requires `core`, so the closure puts it first.
    final core = _load(JsWebModule.core);
    final Map<String, JsInvokable> exports;
    try {
      exports = _retain(core.invoke([natives, _coreHost()]));
    } finally {
      core.free();
    }
    _fireTimer = exports['fire'];
    final install = exports['install']!;

    for (final module in order.skip(1)) {
      _installModule(install, module);
    }
  }

  /// Host functions a module needs, and the wiring for modules that own host
  /// state. Pure modules get an empty object.
  Map<String, JsInvokable> _installModule(
    JsInvokable install,
    JsWebModule module,
  ) {
    if (identical(module, JsWebModule.crypto)) {
      return _invokeModule(install, module, {'digest': _digest, 'hmac': _hmac});
    }
    if (identical(module, JsWebModule.navigator)) {
      return _invokeModule(install, module, {
        'userAgent': () => config.userAgent,
      });
    }
    if (identical(module, JsWebModule.fetch)) {
      final options = config.fetch!;
      final fetchHost = _FetchHost(this, options, config.userAgent);
      _fetch = fetchHost;
      final exports = _invokeModule(install, module, fetchHost.hostFunctions());
      fetchHost.bind(exports);
      return exports;
    }
    return _invokeModule(install, module, const {});
  }

  Map<String, JsInvokable> _invokeModule(
    JsInvokable install,
    JsWebModule module,
    Map<String, Function> moduleHost,
  ) {
    final source = _load(module);
    try {
      return _retain(install.invoke([module.name, source, moduleHost]));
    } finally {
      source.free();
    }
  }

  JsInvokable _load(JsWebModule module) {
    var bytecode = _bytecode[module.name];
    if (bytecode == null) {
      _ensureCompiled([module]);
      bytecode = _bytecode[module.name]!;
    }
    return _runtime.evalBytecode(bytecode) as JsInvokable;
  }

  /// Take ownership of the JS functions in a module's exports object.
  Map<String, JsInvokable> _retain(dynamic exports) {
    final retained = <String, JsInvokable>{};
    if (exports is Map) {
      exports.forEach((key, value) {
        if (value is JsInvokable) {
          _refs.add(value);
          retained['$key'] = value;
        } else {
          JsRef.freeRecursive(value);
        }
      });
    }
    return retained;
  }

  static bool _shouldStopTimerOnError(Object error) {
    if (error is StateError) return true;
    if (error is JsError) {
      final reason = error.interruptReason;
      if (reason != null && reason != JsInterruptReason.none) {
        return true;
      }
      if (error.code == JsErrorCode.cancelled ||
          error.message.contains('JSValue released') ||
          error.message.contains('disposed')) {
        return true;
      }
    }
    return false;
  }

  /// Run one host task (timer, network event): call into JS, then perform the
  /// microtask checkpoint unless the runtime leaves job draining to the caller.
  ///
  /// Returns `true` if [callback] completed without throwing, `false` if the
  /// host is disposed, [callback] is null, or [callback] threw.
  bool _runTask(JsInvokable? callback, List<dynamic> args, {int? timerId}) {
    if (_disposed || callback == null) {
      if (timerId != null) _cancel(timerId);
      return false;
    }
    try {
      callback.invoke(args);
    } catch (e) {
      if (_disposed || (timerId != null && _shouldStopTimerOnError(e))) {
        if (timerId != null) _cancel(timerId);
      }
      JsLogger.error('Web API host task failed', e);
      return false;
    }
    final runtime = _runtime;
    if (_disposed ||
        (runtime is QuickJsRuntime &&
            (!runtime.autoExecutePendingJobs || !runtime.hasPendingJobs))) {
      return true;
    }
    try {
      runtime.executePendingJobs();
      if (runtime is QuickJsRuntime) {
        final jobErr = QuickJsRuntime.consumeLastPendingJobError(runtime);
        final interruptReason = runtime.takeInterruptReason();
        final shouldStop =
            _disposed ||
            (timerId != null &&
                ((jobErr != null && _shouldStopTimerOnError(jobErr)) ||
                    interruptReason != JsInterruptReason.none));
        if (shouldStop && timerId != null) {
          _cancel(timerId);
        }
      }
    } catch (e) {
      if (_disposed || (timerId != null && _shouldStopTimerOnError(e))) {
        if (timerId != null) _cancel(timerId);
      }
    }
    return true;
  }

  Map<String, Function> _coreHost() => {
    'log': _log,
    'schedule': _schedule,
    'cancel': _cancel,
    'randomBytes': _randomBytes,
  };

  static void _log(String level, String message) {
    switch (level) {
      case 'error':
        JsLogger.error(message);
      case 'warn':
        JsLogger.warning(message);
      case 'debug':
      case 'trace':
        JsLogger.debug(message);
      default:
        JsLogger.info(message);
    }
  }

  void _schedule(int id, num delay, bool repeat) {
    if (_disposed) return;
    _timers.remove(id)?.cancel();
    final duration = Duration(microseconds: (delay * 1000).round());
    if (repeat) {
      _timers[id] = Timer.periodic(
        duration < const Duration(milliseconds: 1)
            ? const Duration(milliseconds: 1)
            : duration,
        (_) => _runTask(_fireTimer, [id], timerId: id),
      );
    } else {
      _timers[id] = Timer(duration, () {
        _timers.remove(id);
        _runTask(_fireTimer, [id]);
      });
    }
  }

  void _cancel(int id) {
    _timers.remove(id)?.cancel();
  }

  static Uint8List _digest(String algorithm, Uint8List data) =>
      _Sha.digest(algorithm, data);

  static Uint8List _hmac(String algorithm, Uint8List key, Uint8List data) =>
      _Sha.hmac(algorithm, key, data);

  static Uint8List _randomBytes(int length) {
    final bytes = Uint8List(length);
    var i = 0;
    for (; i + 4 <= length; i += 4) {
      final value = _random.nextInt(0x100000000);
      bytes[i] = value;
      bytes[i + 1] = value >> 8;
      bytes[i + 2] = value >> 16;
      bytes[i + 3] = value >> 24;
    }
    for (; i < length; i++) {
      bytes[i] = _random.nextInt(256);
    }
    return bytes;
  }

  /// Cancel host work and release JS handles. Idempotent.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
    _fireTimer = null;
    _fetch?.dispose();
    _fetch = null;
    for (final ref in _refs) {
      try {
        ref.free();
      } catch (_) {}
    }
    _refs.clear();
  }
}
