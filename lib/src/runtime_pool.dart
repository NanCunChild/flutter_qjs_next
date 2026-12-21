import 'dart:async';
import 'dart:collection';

import 'eval_result.dart' show durationFromTimeoutMs, resolveCallTimeoutMs;
import 'quickjs/quickjs_runtime.dart';
import 'runtime_base.dart';
import 'web/web_apis.dart' show JsWebApis;

@Deprecated('Use JsResetMode instead. Will be removed in 2.0.0.')
typedef EngineResetMode = JsResetMode;

@Deprecated('Use JsRuntimePoolConfig instead. Will be removed in 2.0.0.')
typedef JsEnginePoolConfig = JsRuntimePoolConfig;

@Deprecated('Use JsRuntimePool instead. Will be removed in 2.0.0.')
typedef JsEnginePool = JsRuntimePool;

/// How [JsRuntimePool] prepares an engine for the next lease on [JsRuntimePool.release].
enum JsResetMode {
  /// Warm reuse — no wipe (default). Not multi-tenant safe.
  none,

  /// [JsRuntime.softReset]: clear globals/channels/timers, keep native heap.
  soft,

  /// [JsRuntime.hardReset]: full native rebuild between tenants.
  hard,
}

/// Configuration for engines created by [JsRuntimePool].
class JsRuntimePoolConfig {
  final int? stackSize;
  final Duration? _callTimeout;
  final int? _legacyTimeout;
  final int? memoryLimit;

  /// Web platform APIs installed into pooled engines.
  final JsWebApis webApis;

  /// Isolation strategy between leases. Default [JsResetMode.none].
  final JsResetMode resetMode;

  /// Per-call wall-clock timeout applied to pooled engines (`null` or
  /// non-positive = off).
  Duration? get callTimeout =>
      _callTimeout ?? durationFromTimeoutMs(_legacyTimeout);

  /// Legacy millisecond timeout getter. Prefer [callTimeout].
  @Deprecated('Use callTimeout instead. Will be removed in 2.0.0.')
  int? get timeout =>
      _legacyTimeout ?? resolveCallTimeoutMs(_callTimeout, null);

  /// When true, equivalent to [JsResetMode.hard] if [resetMode] is omitted
  /// (see constructor). Prefer setting [resetMode] explicitly.
  @Deprecated(
    'Use resetMode == JsResetMode.hard instead. Will be removed in 2.0.0.',
  )
  bool get resetOnRelease => resetMode == JsResetMode.hard;

  const JsRuntimePoolConfig({
    this.stackSize,
    Duration? callTimeout,
    @Deprecated('Use callTimeout instead. Will be removed in 2.0.0.')
    int? timeout,
    this.memoryLimit = kDefaultJsMemoryLimit,
    this.webApis = const JsWebApis(),
    JsResetMode resetMode = JsResetMode.none,
    @Deprecated(
      'Use resetMode: JsResetMode.hard instead. Will be removed in 2.0.0.',
    )
    bool resetOnRelease = false,
  }) : assert(
         callTimeout == null || timeout == null,
         'Specify either callTimeout or timeout, not both.',
       ),
       _callTimeout = callTimeout,
       _legacyTimeout = timeout,
       resetMode = resetOnRelease && resetMode == JsResetMode.none
           ? JsResetMode.hard
           : resetMode;
}

/// Bounded pool of [JsRuntime] instances for multi-engine workloads.
///
/// Engines are created lazily up to [maxSize]. Call [acquire] / [release], or
/// use [withEngine]. Always [dispose] the pool when finished.
///
/// Default [JsRuntimePoolConfig.resetMode] is [JsResetMode.none] (warm reuse).
/// Use [JsResetMode.soft] or [JsResetMode.hard] when tenants must not share
/// `globalThis` / channels.
class JsRuntimePool {
  final int maxSize;
  final JsRuntimePoolConfig config;
  final JsRuntime Function()? _factory;

  final ListQueue<JsRuntime> _idle = ListQueue();
  final Set<JsRuntime> _all = {};
  final Set<JsRuntime> _leased = {};
  final ListQueue<Completer<JsRuntime>> _waiters = ListQueue();
  bool _disposed = false;
  int _resetCount = 0;
  int _disposeCount = 0;

  JsRuntimePool({
    this.maxSize = 4,
    this.config = const JsRuntimePoolConfig(),
    JsRuntime Function()? factory,
  }) : assert(maxSize > 0),
       _factory = factory;

  int get size => _all.length;
  int get idleCount => _idle.length;
  int get inUseCount => _leased.length;
  int get resetCount => _resetCount;
  int get disposeCount => _disposeCount;

  /// Engines that can be inspected without taking part in pool scheduling.
  /// Diagnostic callers must only read engine state, never evaluate on them.
  List<JsRuntime> get idleEngines => List.unmodifiable(_idle);

  JsRuntime _create() {
    if (_factory != null) return _factory();
    final resolvedTimeoutMs = resolveCallTimeoutMs(
      config._callTimeout,
      config._legacyTimeout,
    );
    return QuickJsRuntime(
      stackSize: config.stackSize,
      callTimeout:
          config._callTimeout ?? durationFromTimeoutMs(resolvedTimeoutMs),
      memoryLimit: config.memoryLimit,
      webApis: config.webApis,
    );
  }

  /// Borrow an engine. Blocks (async) if all engines are in use until one is
  /// [release]d, unless [timeout] elapses.
  Future<JsRuntime> acquire({Duration? timeout}) async {
    if (_disposed) throw StateError('JsRuntimePool is disposed');

    if (_idle.isNotEmpty) {
      final engine = _idle.removeFirst();
      _leased.add(engine);
      return engine;
    }
    if (_all.length < maxSize) {
      final eng = _create();
      _all.add(eng);
      _leased.add(eng);
      return eng;
    }

    final c = Completer<JsRuntime>();
    _waiters.add(c);
    if (timeout != null) {
      return c.future.timeout(
        timeout,
        onTimeout: () {
          _waiters.remove(c);
          throw TimeoutException('JsRuntimePool.acquire', timeout);
        },
      );
    }
    return c.future;
  }

  void _prepareForReuse(JsRuntime engine) {
    switch (config.resetMode) {
      case JsResetMode.none:
        return;
      case JsResetMode.soft:
        _resetCount++;
        try {
          engine.softReset();
        } catch (_) {
          _destroy(engine);
        }
        return;
      case JsResetMode.hard:
        _resetCount++;
        try {
          engine.hardReset();
        } catch (_) {
          _destroy(engine);
        }
        return;
    }
  }

  /// Return an engine to the pool. Do not use [engine] after this call.
  void release(JsRuntime engine) {
    if (_disposed) {
      // [dispose] already disposed and counted every engine in [_all].
      // Only ensure teardown here without inflating [_disposeCount].
      try {
        engine.dispose();
      } catch (_) {}
      return;
    }
    if (!_all.contains(engine)) {
      throw ArgumentError('Engine not owned by this pool');
    }
    if (!_leased.remove(engine)) {
      throw StateError('Engine is not currently leased');
    }
    _prepareForReuse(engine);
    if (!_all.contains(engine)) {
      // Reset failed and engine was destroyed; try to fill an active waiter.
      while (_waiters.isNotEmpty) {
        final w = _waiters.removeFirst();
        if (!w.isCompleted && _all.length < maxSize) {
          final eng = _create();
          _all.add(eng);
          _leased.add(eng);
          w.complete(eng);
          return;
        }
      }
      return;
    }
    while (_waiters.isNotEmpty) {
      final w = _waiters.removeFirst();
      if (!w.isCompleted) {
        _leased.add(engine);
        w.complete(engine);
        return;
      }
    }
    _idle.addLast(engine);
  }

  /// Run [fn] with a borrowed engine, always releasing afterward.
  Future<T> withEngine<T>(
    FutureOr<T> Function(JsRuntime runtime) fn, {
    Duration? acquireTimeout,
  }) async {
    final eng = await acquire(timeout: acquireTimeout);
    try {
      return await fn(eng);
    } finally {
      release(eng);
    }
  }

  void _destroy(JsRuntime eng) {
    _disposeCount++;
    _all.remove(eng);
    _idle.remove(eng);
    try {
      eng.dispose();
    } catch (_) {}
  }

  /// Dispose all engines and fail any pending [acquire] waiters.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    while (_waiters.isNotEmpty) {
      final w = _waiters.removeFirst();
      if (!w.isCompleted) {
        w.completeError(StateError('JsRuntimePool is disposed'));
      }
    }
    final engines = List<JsRuntime>.from(_all);
    _idle.clear();
    _all.clear();
    _leased.clear();
    for (final e in engines) {
      _disposeCount++;
      try {
        e.dispose();
      } catch (_) {}
    }
  }
}
