import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'eval_mode.dart';
import 'quickjs/ffi.dart' show JsMemoryUsage, JsResourceUsage;
import 'web/web_apis.dart' show JsWebApis;

export 'quickjs/ffi.dart' show JsMemoryUsage, JsResourceUsage;

/// Default QuickJS heap limit for all runtime construction paths.
const int kDefaultJsMemoryLimit = 64 * 1024 * 1024;

/// Default QuickJS C-stack limit for all runtime construction paths.
///
/// It has to stay well below the OS thread stack, or the thread runs out of
/// stack before QuickJS reaches its own limit and can raise `InternalError:
/// stack overflow`. Windows threads get 1 MiB by default, where a 1 MiB limit
/// never triggers and a deeply nested value (`JSON.stringify` on 20 000 levels,
/// for instance) takes the process down; Linux and Apple threads start at
/// 8 MiB.
final int kDefaultJsStackSize = Platform.isWindows ? 256 * 1024 : 1024 * 1024;

/// Internal memory-limit normalization: zero is unlimited, while null and
/// negative values fall back to [kDefaultJsMemoryLimit].
int normalizeJsMemoryLimitInternal(int? value) {
  if (value == 0) return 0;
  if (value == null || value < 0) return kDefaultJsMemoryLimit;
  return value;
}

/// Package-internal helper that builds the JS array expression for
/// [JsRuntime.evalJsonBatch] and `JsIsolateRuntime.evalJsonBatch`.
///
/// Inserts a trailing newline inside each parenthesized expression so a
/// trailing `//` line comment cannot comment out the closing `)`.
String buildEvalJsonBatchCode(List<String> expressions) =>
    '[${expressions.map((expression) => '($expression\n)').join(',')}]';

/// Interface for same-thread JavaScript runtimes implemented by
/// `QuickJsRuntime`.
///
/// This interface defines the engine contract (`eval`, `evalBytecode`,
/// `evalJson`, `evalJsonBatch`, `awaitPromise`, `compile`,
/// `registerModuleBytecode`, `executePendingJob`, `executePendingJobs`,
/// `runGC`, `getMemoryUsage`, `getResourceUsage`, `softReset`, `hardReset`,
/// `onMessage`, `hasChannel`, `registeredChannels`, `removeChannel`,
/// `dispose`). Web API installation and `sendMessage` channel setup are
/// internal to `QuickJsRuntime`; external code cannot extend `JsRuntime` —
/// prefer composition, [onMessage], and [JsWebApis], or `implements JsRuntime`
/// for test fakes.
abstract interface class JsRuntime {
  /// Web platform APIs installed into this runtime and reinstalled after resets.
  JsWebApis get webApis;

  /// Stable unique identifier for this runtime instance.
  String get engineInstanceId;

  /// Whether this runtime has been permanently disposed.
  bool get isDisposed;

  static final Map<String, Map<String, Function(dynamic arg)>>
  _channelFunctionsRegistered = {};

  /// Evaluates [code] and returns the converted Dart value directly.
  ///
  /// Throws `JsError` on JavaScript syntax/runtime exceptions, interruptions,
  /// or value conversion failures.
  dynamic eval(
    String code, {
    String? sourceUrl,
    JsEvalMode evalMode = JsEvalMode.global,
  });

  /// Evaluates precompiled QuickJS [bytecode] and returns the converted Dart
  /// value directly, throwing `JsError` on failure.
  dynamic evalBytecode(Uint8List bytecode);

  /// Evaluates [code] and decodes the result through a single `JSON.stringify`
  /// round-trip instead of recursive per-element FFI marshaling.
  dynamic evalJson(String code, {String? sourceUrl});

  /// Evaluates multiple JavaScript expressions and decodes the results through
  /// one JSON round-trip. Expressions must be JSON-serializable and are
  /// evaluated in order in the same runtime.
  List<dynamic> evalJsonBatch(
    Iterable<String> expressions, {
    String? sourceUrl,
  });

  /// Awaits a JavaScript Promise (marshaled as a Dart [Future]) while pumping
  /// QuickJS pending jobs every 4 ms until completion or [timeout].
  ///
  /// Non-Future values are returned directly. When [timeout] elapses, the 4 ms
  /// pump timer is cancelled immediately and the returned [Future] completes
  /// with a [TimeoutException]; the underlying JavaScript Promise is not
  /// cancelled automatically (pair with `JsInterruptHandle` or
  /// `JsIsolateRuntime.interrupt()` to abort JS execution).
  Future<dynamic> awaitPromise(Object? value, {Duration? timeout});

  /// Compile [code] to bytecode. [stripSource] drops function source text:
  /// a smaller heap, but `Function.prototype.toString` no longer shows it.
  ///
  /// With [asModule], [code] is compiled as an ES module and [fileName] becomes
  /// the name its importers resolve to. QuickJS resolves the module's imports
  /// while compiling it, so the engine's module handler must be able to reach
  /// every dependency, and compiling registers the module in the engine's
  /// current context — compile in a scratch engine rather than repeatedly in a
  /// long-lived one. `JsModuleBundle` does both for a whole import graph.
  Uint8List compile(
    String code,
    String fileName, {
    bool stripSource = false,
    bool asModule = false,
  });

  /// Register module [bytecode] in the current context without running it, so
  /// that `import` of its name resolves from the context instead of calling the
  /// module loader. With [resolve], the module's own imports are linked now
  /// (every dependency must already be registered).
  ///
  /// Registration belongs to one context: after [softReset] / [hardReset]
  /// the modules are gone and have to be registered again.
  void registerModuleBytecode(Uint8List bytecode, {bool resolve = false});

  /// Execute a single pending QuickJS job (microtask / Promise reaction).
  /// Returns `> 0` if a job ran, `0` if none were pending, or `< 0` on error.
  int executePendingJob();

  /// Drain the QuickJS job queue until empty or [maxJobs] jobs run.
  /// Returns the number of jobs executed, or stops early on error (`-1` job).
  int executePendingJobs({int maxJobs = 10000});

  /// Force a QuickJS GC pass. No-op if the engine is not ready / disposed.
  void runGC();

  /// QuickJS heap usage snapshot, or `null` if unavailable.
  JsMemoryUsage? getMemoryUsage();

  /// Live, O(1) per-container memory and CPU resource snapshot, or `null` if
  /// unavailable.
  JsResourceUsage? getResourceUsage();

  /// Drop native heap and re-run channel / Web API setup.
  /// Used by `JsRuntimePool` when resetting a leased engine with
  /// `JsResetMode.hard`.
  void hardReset();

  /// Clear tenant state without destroying the native QuickJS engine.
  ///
  /// Cancels pending timers and host work, wipes user globals (including global
  /// `var` / `let` / `const` bindings) and host maps, drops custom channels,
  /// then reinstalls the Web APIs. Prefer this over [hardReset] when isolation
  /// is needed but process RSS under churn matters.
  void softReset();

  /// Registers a Dart callback on [channelName] callable from JS via
  /// `sendMessage(channelName, payload)`.
  ///
  /// Returns `true` if registered, or `false` if [channelName] was already
  /// registered on this runtime instance.
  bool onMessage(String channelName, dynamic Function(dynamic args) fn);

  /// Whether [channelName] is currently registered on this runtime instance.
  bool hasChannel(String channelName);

  /// Unmodifiable snapshot of channel names registered on this runtime
  /// instance.
  Set<String> get registeredChannels;

  /// Unregisters [channelName] from this runtime instance without resetting
  /// JavaScript state.
  ///
  /// Returns `true` if a handler was registered and removed, or `false` if
  /// [channelName] was not registered.
  bool removeChannel(String channelName);

  /// Permanently release this runtime and all native/host resources.
  void dispose();
}

/// Package-internal default implementations shared by concrete [JsRuntime]
/// implementations such as `QuickJsRuntime`.
mixin JsRuntimeDefaults implements JsRuntime {
  int _lifecycleEpoch = 0;

  @override
  bool get isDisposed => false;

  @override
  JsWebApis get webApis => const JsWebApis();

  @override
  List<dynamic> evalJsonBatch(
    Iterable<String> expressions, {
    String? sourceUrl,
  }) {
    final items = expressions.toList(growable: false);
    if (items.isEmpty) return const [];
    final result = evalJson(
      buildEvalJsonBatchCode(items),
      sourceUrl: sourceUrl,
    );
    return (result as List<dynamic>?) ?? const [];
  }

  @override
  Future<dynamic> awaitPromise(Object? value, {Duration? timeout}) async {
    if (value is! Future) return value;

    final startEpoch = _lifecycleEpoch;
    if (isDisposed) {
      throw StateError('JsRuntime is disposed');
    }

    final abortCompleter = Completer<dynamic>();
    // Prevent unhandled zone errors if `value` settles first.
    abortCompleter.future.catchError((_) {});

    var completed = false;
    Timer? pumpTimer;
    void stopPumping() {
      completed = true;
      pumpTimer?.cancel();
      pumpTimer = null;
    }

    bool checkAborted() {
      if (isDisposed || _lifecycleEpoch != startEpoch) {
        stopPumping();
        if (!abortCompleter.isCompleted) {
          abortCompleter.completeError(
            StateError(
              isDisposed
                  ? 'JsRuntime was disposed while awaiting Promise'
                  : 'JsRuntime was reset or closed while awaiting Promise',
            ),
          );
        }
        return true;
      }
      return false;
    }

    void schedulePump() {
      if (completed || pumpTimer != null) return;
      if (checkAborted()) return;
      pumpTimer = Timer(const Duration(milliseconds: 4), () {
        pumpTimer = null;
        if (completed) return;
        if (checkAborted()) return;
        try {
          executePendingJobs();
        } catch (_) {
          if (checkAborted()) return;
        }
        if (!completed && !checkAborted()) {
          schedulePump();
        }
      });
    }

    // Drain any immediately pending microtasks synchronously first.
    executePendingJobs();

    // Mark completed as soon as `value` settles so already-resolved Promises
    // skip allocating a 4 ms pump Timer altogether.
    unawaited(
      value.then<void>((_) => stopPumping(), onError: (_) => stopPumping()),
    );
    scheduleMicrotask(() {
      if (!completed && !checkAborted()) {
        executePendingJobs();
        if (!completed && !checkAborted()) schedulePump();
      }
    });

    try {
      final race = Future.any<dynamic>([value, abortCompleter.future]);
      final Future<dynamic> awaited = timeout != null
          ? race.timeout(timeout)
          : race;
      return await awaited;
    } finally {
      stopPumping();
    }
  }

  @override
  int executePendingJobs({int maxJobs = 10000}) {
    var n = 0;
    while (n < maxJobs) {
      final r = executePendingJob();
      if (r <= 0) break;
      n++;
    }
    return n;
  }

  @override
  void runGC() {}

  @override
  JsMemoryUsage? getMemoryUsage() => null;

  @override
  JsResourceUsage? getResourceUsage() => null;

  @override
  void hardReset() {}

  @override
  void softReset() {}

  @override
  bool hasChannel(String channelName) =>
      JsRuntime._channelFunctionsRegistered[engineInstanceId]?.containsKey(
        channelName,
      ) ??
      false;

  @override
  Set<String> get registeredChannels => Set<String>.unmodifiable(
    JsRuntime._channelFunctionsRegistered[engineInstanceId]?.keys ??
        const Iterable<String>.empty(),
  );

  @override
  bool removeChannel(String channelName) =>
      JsRuntime._channelFunctionsRegistered[engineInstanceId]?.remove(
        channelName,
      ) !=
      null;
}

/// Package-internal channel registry helpers.
Map<String, Function(dynamic arg)> resetRuntimeChannelRegistry(
  JsRuntime runtime,
) {
  final map = <String, Function(dynamic arg)>{};
  JsRuntime._channelFunctionsRegistered[runtime.engineInstanceId] = map;
  return map;
}

Map<String, Function(dynamic arg)>? runtimeChannelRegistry(JsRuntime runtime) =>
    JsRuntime._channelFunctionsRegistered[runtime.engineInstanceId];

void disposeRuntimeChannelRegistry(JsRuntime runtime) {
  JsRuntime._channelFunctionsRegistered.remove(runtime.engineInstanceId);
}

/// Package-internal helper called when a runtime closes, resets, or disposes
/// so any pending [JsRuntimeDefaults.awaitPromise] pump stops promptly.
void bumpRuntimeLifecycleEpoch(JsRuntimeDefaults runtime) {
  runtime._lifecycleEpoch++;
}
