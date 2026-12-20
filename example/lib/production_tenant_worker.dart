// Reference production posture for multi-tenant / high-churn scripts.
// See doc/wiki/guides/production-checklist.md and
// doc/wiki/recipes/multi-tenant-pool.md.
//
// Patterns:
// - JsRuntimePool with modest maxSize
// - JsResetMode.soft between tenants (prefer over hard)
// - evalJson for data-only results; eval for mixed/callable
// - TypedArray / Uint8List for binary (not number[])
// - Cache JsInvokable across calls within a lease; dispose() when done
// - Cap large Dart→JS buffer size / frequency
// - dispose the pool at feature/app teardown
// - do not call createJsRuntime() per request

import 'dart:typed_data';

import 'package:flutter_qjs_next/diagnostics.dart';
import 'package:flutter_qjs_next/flutter_qjs_next.dart';

/// Snapshot of engine + bridge counters for host metrics (pair with process RSS).
class TenantWorkerDiagnostics {
  TenantWorkerDiagnostics({
    required this.poolSize,
    required this.idleCount,
    required this.inUseCount,
    required this.poolResetCount,
    required this.memoryUsage,
    required this.bridgeStats,
  });

  final int poolSize;
  final int idleCount;
  final int inUseCount;
  final int poolResetCount;
  final JsMemoryUsage? memoryUsage;
  final JsBridgeStats bridgeStats;

  @override
  String toString() =>
      'TenantWorkerDiagnostics(pool=$poolSize idle=$idleCount inUse=$inUseCount '
      'resets=$poolResetCount mem=$memoryUsage bridge=$bridgeStats)';
}

/// Limits for hot-path Dart → JS bulk copies (bridge is copy-based, not zero-copy).
class TenantPayloadBudget {
  const TenantPayloadBudget({
    this.maxDartToJsBytes = 4 * 1024 * 1024,
    this.maxEvaluateJsonChars = 8 * 1024 * 1024,
  });

  /// Reject [ProductionTenantWorker.pushBytes] above this size.
  final int maxDartToJsBytes;

  /// Soft guard for source length on [asJson] eval paths (0 = off).
  final int maxEvaluateJsonChars;
}

/// Bounded multi-tenant worker. Own and [dispose] at shutdown.
///
/// Prefer this over `createJsRuntime()` per request. Multi-tenant default
/// is [JsResetMode.soft]; use [ProductionTenantWorker.warmReuse] when the
/// same trusted globals may stay warm across leases.
class ProductionTenantWorker {
  ProductionTenantWorker({
    int maxSize = 4,
    int timeoutMs = 2000,
    int memoryLimit = 32 * 1024 * 1024,
    JsResetMode resetMode = JsResetMode.soft,
    this.payloadBudget = const TenantPayloadBudget(),
  }) : _pool = JsRuntimePool(
          maxSize: maxSize,
          config: JsRuntimePoolConfig(
            callTimeout: Duration(milliseconds: timeoutMs),
            memoryLimit: memoryLimit,
            resetMode: resetMode,
          ),
        );

  /// Same-tenant / trusted warm reuse (best RSS; no global wipe between leases).
  factory ProductionTenantWorker.warmReuse({
    int maxSize = 4,
    int timeoutMs = 3000,
    int memoryLimit = 64 * 1024 * 1024,
    TenantPayloadBudget payloadBudget = const TenantPayloadBudget(),
  }) {
    return ProductionTenantWorker(
      maxSize: maxSize,
      timeoutMs: timeoutMs,
      memoryLimit: memoryLimit,
      resetMode: JsResetMode.none,
      payloadBudget: payloadBudget,
    );
  }

  final JsRuntimePool _pool;
  final TenantPayloadBudget payloadBudget;
  bool _disposed = false;

  int get idleCount => _pool.idleCount;
  int get inUseCount => _pool.inUseCount;
  int get size => _pool.size;
  int get resetCount => _pool.resetCount;

  /// Run a script with isolation policy from pool [JsResetMode].
  ///
  /// [asJson] uses [JsRuntime.evalJson] (throws on error; no functions/Promises
  /// in the result tree). Otherwise uses [JsRuntime.eval] and wraps [JsError]
  /// into [StateError].
  ///
  /// Re-register host bridges in [setup] when using soft/hard reset.
  Future<Object?> run(
    String source, {
    bool asJson = false,
    void Function(JsRuntime js)? setup,
  }) {
    _ensureOpen();
    if (asJson &&
        payloadBudget.maxEvaluateJsonChars > 0 &&
        source.length > payloadBudget.maxEvaluateJsonChars) {
      throw ArgumentError.value(
        source.length,
        'source.length',
        'exceeds maxEvaluateJsonChars=${payloadBudget.maxEvaluateJsonChars}',
      );
    }
    return _pool.withEngine((js) async {
      setup?.call(js);
      if (asJson) {
        return js.evalJson(source);
      }
      try {
        return js.eval(source);
      } on JsError catch (e) {
        throw StateError(e.toString());
      }
    });
  }

  /// Evaluate once to a [JsInvokable], invoke many times, then dispose.
  ///
  /// Prefer this over re-evaluating the same function expression each call.
  Future<List<Object?>> mapWithCachedFunction(
    String functionSource,
    List<List<Object?>> callArgs, {
    void Function(JsRuntime js)? setup,
  }) {
    _ensureOpen();
    return _pool.withEngine((js) async {
      setup?.call(js);
      final dynamic fn;
      try {
        fn = js.eval(functionSource);
      } on JsError catch (e) {
        throw StateError(e.toString());
      }
      if (fn is! JsInvokable) {
        throw StateError(
          'Expected JsInvokable from functionSource, got ${fn.runtimeType}',
        );
      }
      try {
        final out = <Object?>[];
        for (final args in callArgs) {
          out.add(fn.invoke(args));
        }
        return out;
      } finally {
        fn.dispose();
      }
    });
  }

  /// Push binary as TypedArray (preferred over `number[]`).
  ///
  /// Uses a normal [Uint8List] copy path by default. For native-owned handoff
  /// (optional zero-copy into QuickJS ownership), set [preferTransfer].
  Future<int> pushBytes(
    Uint8List bytes, {
    String globalName = '__payload',
    bool preferTransfer = false,
    void Function(JsRuntime js)? setup,
  }) {
    _ensureOpen();
    if (bytes.lengthInBytes > payloadBudget.maxDartToJsBytes) {
      throw ArgumentError.value(
        bytes.lengthInBytes,
        'bytes.lengthInBytes',
        'exceeds maxDartToJsBytes=${payloadBudget.maxDartToJsBytes}',
      );
    }
    return _pool.withEngine((js) async {
      setup?.call(js);
      final setGlobal =
          js.eval('(k,v)=>{globalThis[k]=v;}') as JsInvokable;
      try {
        if (preferTransfer) {
          final xfer = JsTypedArrayTransfer.of(
            JsTypedArrayKind.uint8,
            bytes.lengthInBytes,
          );
          xfer.bytes.setAll(0, bytes);
          setGlobal.invoke([globalName, xfer]);
        } else {
          setGlobal.invoke([globalName, bytes]);
        }
      } finally {
        setGlobal.dispose();
      }
      final dynamic n;
      try {
        n = js.eval('globalThis.$globalName.byteLength');
      } on JsError catch (e) {
        throw StateError(e.toString());
      }
      if (n is int) return n;
      if (n is num) return n.toInt();
      throw StateError('byteLength not numeric: $n');
    });
  }

  /// Pull binary from JS as [Uint8List] (TypedArray path).
  Future<Uint8List> pullBytes(
    String expression, {
    void Function(JsRuntime js)? setup,
  }) {
    _ensureOpen();
    return _pool.withEngine((js) async {
      setup?.call(js);
      final dynamic v;
      try {
        v = js.eval(expression);
      } on JsError catch (e) {
        throw StateError(e.toString());
      }
      if (v is Uint8List) return v;
      if (v is TypedData) {
        return Uint8List.view(
          v.buffer,
          v.offsetInBytes,
          v.lengthInBytes,
        );
      }
      throw StateError(
        'Expected TypedArray/Uint8List from expression, got ${v.runtimeType}',
      );
    });
  }

  /// Optional GC + usage snapshot on an idle engine (does not reclaim all RSS).
  Future<TenantWorkerDiagnostics> diagnostics({bool runGc = false}) {
    _ensureOpen();
    return _pool.withEngine((js) async {
      if (runGc) {
        js.runGC();
      }
      return TenantWorkerDiagnostics(
        poolSize: _pool.size,
        idleCount: _pool.idleCount,
        inUseCount: _pool.inUseCount,
        poolResetCount: _pool.resetCount,
        memoryUsage: js.getMemoryUsage(),
        bridgeStats: readBridgeStatsReport(),
      );
    });
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _pool.dispose();
  }

  void _ensureOpen() {
    if (_disposed) {
      throw StateError('ProductionTenantWorker is disposed');
    }
  }
}
