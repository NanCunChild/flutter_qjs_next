import 'dart:async';
import 'dart:collection';

import 'logger.dart';
import 'quickjs/quickjs_runtime.dart';
import 'runtime_base.dart';
import 'web/web_apis.dart' show JsWebApis;

/// How [JsRuntimePool] prepares an engine for the next lease on [JsRuntimePool.release].
enum JsResetMode {
  /// Warm reuse — no wipe (default). Not multi-tenant safe.
  none,

  /// [JsRuntime.softReset]: clear globals/channels/timers, keep native heap.
  soft,

  /// [JsRuntime.hardReset]: full native rebuild between tenants.
  hard,
}

/// Configuration for runtimes created by [JsRuntimePool].
final class JsRuntimePoolConfig {
  final int? stackSize;

  /// Per-call wall-clock timeout applied to pooled engines (`null` or
  /// non-positive = off).
  final Duration? callTimeout;

  final int? memoryLimit;

  /// Web platform APIs installed into pooled engines.
  final JsWebApis webApis;

  /// Isolation strategy between leases. Default [JsResetMode.none].
  final JsResetMode resetMode;

  const JsRuntimePoolConfig({
    this.stackSize,
    this.callTimeout,
    this.memoryLimit = kDefaultJsMemoryLimit,
    this.webApis = const JsWebApis(),
    this.resetMode = JsResetMode.none,
  });
}

/// Bounded pool of [JsRuntime] instances for multi-engine workloads.
///
/// Runtimes are created lazily up to [maxSize]. Call [acquire] / [release], or
/// use [withRuntime]. Always [dispose] the pool when finished.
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
  final Set<JsRuntime> _pendingDispose = {};
  final Expando<bool> _ownedMarker = Expando<bool>('JsRuntimePool');
  final ListQueue<Completer<JsRuntime>> _waiters = ListQueue();
  bool _disposed = false;
  int _resetCount = 0;
  int _disposeCount = 0;

  JsRuntimePool({
    this.maxSize = 4,
    this.config = const JsRuntimePoolConfig(),
    JsRuntime Function()? factory,
  }) : _factory = factory {
    if (maxSize <= 0) {
      throw RangeError.value(maxSize, 'maxSize', 'must be > 0');
    }
  }

  int get size => _all.length;
  int get idleCount => _idle.length;
  int get inUseCount => _leased.length;
  int get resetCount => _resetCount;
  int get disposeCount => _disposeCount;

  /// Idle runtimes that can be inspected without taking part in pool
  /// scheduling. Diagnostic callers must only read runtime state, never
  /// evaluate on them.
  List<JsRuntime> get idleRuntimes => List.unmodifiable(_idle);

  JsRuntime _create() {
    if (_factory != null) return _factory();
    return QuickJsRuntime(
      stackSize: config.stackSize,
      callTimeout: config.callTimeout,
      memoryLimit: config.memoryLimit,
      webApis: config.webApis,
    );
  }

  /// Borrow an engine. Blocks (async) if all engines are in use until one is
  /// [release]d, unless [timeout] elapses.
  Future<JsRuntime> acquire({Duration? timeout}) async {
    if (_disposed) throw StateError('JsRuntimePool is disposed');

    while (_idle.isNotEmpty) {
      final engine = _idle.removeFirst();
      if (engine.isDisposed) {
        JsLogger.warning(
          'JsRuntimePool: discarding disposed idle runtime during acquire',
        );
        _destroy(engine);
        continue;
      }
      _leased.add(engine);
      return engine;
    }
    if (_all.length < maxSize) {
      final eng = _create();
      _ownedMarker[eng] = true;
      if (_disposed) {
        try {
          eng.dispose();
        } catch (_) {}
        throw StateError('JsRuntimePool is disposed');
      }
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
    if (engine.isDisposed) {
      JsLogger.warning(
        'JsRuntimePool: released runtime is already disposed; discarding',
      );
      _destroy(engine);
      return;
    }
    switch (config.resetMode) {
      case JsResetMode.none:
        return;
      case JsResetMode.soft:
        _resetCount++;
        try {
          engine.softReset();
        } catch (e) {
          JsLogger.warning(
            'JsRuntimePool: softReset failed; destroying runtime',
            e,
          );
          _destroy(engine);
        }
        return;
      case JsResetMode.hard:
        _resetCount++;
        try {
          engine.hardReset();
        } catch (e) {
          JsLogger.warning(
            'JsRuntimePool: hardReset failed; destroying runtime',
            e,
          );
          _destroy(engine);
        }
        return;
    }
  }

  /// Return an engine to the pool. Do not use [engine] after this call.
  void release(JsRuntime engine) {
    if (_disposed) {
      if (_pendingDispose.remove(engine)) {
        try {
          engine.dispose();
        } catch (_) {
          if (!engine.isDisposed) {
            _pendingDispose.add(engine);
            return;
          }
        }
        _disposeCount++;
        return;
      }
      if (_ownedMarker[engine] == true) {
        // Already disposed and counted by [dispose].
        return;
      }
      throw ArgumentError('Runtime not owned by this pool');
    }
    if (!_all.contains(engine)) {
      throw ArgumentError('Runtime not owned by this pool');
    }
    if (!_leased.remove(engine)) {
      throw StateError('Runtime is not currently leased');
    }
    _prepareForReuse(engine);
    if (_disposed) {
      if (_pendingDispose.remove(engine)) {
        try {
          engine.dispose();
        } catch (_) {
          if (!engine.isDisposed) {
            _pendingDispose.add(engine);
            return;
          }
        }
        _disposeCount++;
      }
      return;
    }
    if (!_all.contains(engine)) {
      // Reset failed or engine was disposed; try to fill one active waiter.
      JsRuntime? replacement;
      while (_waiters.isNotEmpty) {
        if (_disposed) return;
        final w = _waiters.removeFirst();
        if (w.isCompleted) continue;
        if (_all.length >= maxSize) {
          _waiters.addFirst(w);
          return;
        }
        final JsRuntime eng;
        try {
          eng = _create();
        } catch (e, st) {
          if (!w.isCompleted) {
            w.completeError(e, st);
          }
          // If no other runtime is leased or idle, no future release() will
          // ever arrive to wake subsequent waiters — fail them now instead of
          // deadlocking permanently.
          if (_leased.isEmpty && _idle.isEmpty) {
            while (_waiters.isNotEmpty) {
              final next = _waiters.removeFirst();
              if (!next.isCompleted) {
                next.completeError(e, st);
              }
            }
          }
          return;
        }
        if (_disposed) {
          try {
            eng.dispose();
          } catch (_) {}
          if (!w.isCompleted) {
            w.completeError(StateError('JsRuntimePool is disposed'));
          }
          return;
        }
        _ownedMarker[eng] = true;
        _all.add(eng);
        if (w.isCompleted) {
          // Hand the newly created engine directly to the next active waiter
          // below instead of stranding it in `_idle` while waiters remain.
          replacement = eng;
          break;
        }
        _leased.add(eng);
        w.complete(eng);
        return;
      }
      if (replacement == null) return;
      engine = replacement;
    }
    while (_waiters.isNotEmpty) {
      if (_disposed) {
        _destroy(engine);
        return;
      }
      final w = _waiters.removeFirst();
      if (!w.isCompleted) {
        _leased.add(engine);
        w.complete(engine);
        return;
      }
    }
    if (_disposed) {
      _destroy(engine);
      return;
    }
    _idle.addLast(engine);
  }

  /// Run [fn] with a borrowed runtime, always releasing afterward.
  Future<T> withRuntime<T>(
    FutureOr<T> Function(JsRuntime runtime) fn, {
    Duration? acquireTimeout,
  }) async {
    final runtime = await acquire(timeout: acquireTimeout);
    try {
      return await fn(runtime);
    } finally {
      release(runtime);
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
      try {
        e.dispose();
        _disposeCount++;
      } catch (_) {
        // An engine that is mid-call rejects dispose() with StateError. Retain
        // it so [release] completes teardown once the call unwinds.
        if (!e.isDisposed) {
          _pendingDispose.add(e);
        } else {
          _disposeCount++;
        }
      }
    }
  }
}
