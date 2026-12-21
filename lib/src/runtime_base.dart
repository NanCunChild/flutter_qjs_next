import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'eval_result.dart';
import 'quickjs/ffi.dart' show JsMemoryUsage, JsResourceUsage;
import 'web/web_apis.dart';

export 'quickjs/ffi.dart' show JsMemoryUsage, JsResourceUsage;

// Package-internal alias so legacy signatures stay 0-warning within lib/.
// ignore: deprecated_member_use_from_same_package
typedef _LegacyEvalResult = JsEvalResult;

@Deprecated('Use JsRuntime instead. Will be removed in 2.0.0.')
typedef JavascriptRuntime = JsRuntime;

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

/// Resolves the public memory-limit contract: zero is unlimited, while null
/// and negative values fall back to the safe default.
@Deprecated(
  'Memory limit normalization is handled internally by QuickJsRuntime. '
  'Will be removed in 2.0.0.',
)
int normalizeJsMemoryLimit(int? value) => normalizeJsMemoryLimitInternal(value);

@Deprecated(
  'FlutterJsPlatformEmpty is an unused stub and will be removed in 2.0.0.',
)
class FlutterJsPlatformEmpty extends JsRuntime {
  @override
  _LegacyEvalResult callFunction(
    Pointer<NativeType> fn,
    Pointer<NativeType> obj,
  ) {
    throw UnimplementedError();
  }

  @override
  T? convertValue<T>(_LegacyEvalResult jsValue) {
    throw UnimplementedError();
  }

  @override
  void dispose() {}

  @override
  _LegacyEvalResult evaluate(String code, {String? sourceUrl}) {
    throw UnimplementedError();
  }

  @override
  Future<_LegacyEvalResult> evaluateAsync(String code, {String? sourceUrl}) {
    throw UnimplementedError();
  }

  @override
  int executePendingJob() {
    throw UnimplementedError();
  }

  @override
  String getEngineInstanceId() {
    throw UnimplementedError();
  }

  @override
  void initChannelFunctions() {
    throw UnimplementedError();
  }

  @override
  String jsonStringify(_LegacyEvalResult jsValue) {
    throw UnimplementedError();
  }

  @override
  dynamic evaluateJson(String code, {String? sourceUrl}) {
    throw UnimplementedError();
  }

  @override
  bool setupBridge(String channelName, void Function(dynamic args) fn) {
    throw UnimplementedError();
  }

  @override
  void setInspectable(bool inspectable) {
    throw UnimplementedError();
  }
}

/// Base interface for same-thread JavaScript runtimes.
abstract class JsRuntime {
  @Deprecated(
    'Use JsLogger.level = JsLogLevel.debug instead. Will be removed in 2.0.0.',
  )
  static bool debugEnabled = false;

  @protected
  JsRuntime init() {
    initChannelFunctions();
    _webApiHost = WebApiHost.install(this, webApis, createWebNatives());
    return this;
  }

  /// Web platform APIs installed by [init] and reinstalled after resets.
  JsWebApis get webApis => const JsWebApis();

  /// Engine-specific native helpers handed to the Web API layer, or `null`.
  @protected
  Object? createWebNatives() => null;

  WebApiHost? _webApiHost;

  @Deprecated('Will be removed in 2.0.0.')
  Map<String, dynamic> localContext = {};

  @Deprecated('Will be removed in 2.0.0.')
  Map<String, dynamic> dartContext = {};

  void dispose();

  static final Map<String, Map<String, Function(dynamic arg)>>
  _channelFunctionsRegistered = {};

  @Deprecated(
    'Use instance registeredChannels or hasChannel() instead. '
    'Will be removed in 2.0.0.',
  )
  static Map<String, Map<String, Function(dynamic arg)>>
  get channelFunctionsRegistered => _channelFunctionsRegistered;

  /// Evaluates [code] and returns the converted Dart value directly.
  ///
  /// Throws `JsError` on JavaScript syntax/runtime exceptions, interruptions,
  /// or value conversion failures.
  dynamic eval(
    String code, {
    String? sourceUrl,
    JsEvalMode evalMode = JsEvalMode.global,
  }) {
    // Fallback for legacy subclasses overriding only [evaluate].
    // ignore: deprecated_member_use_from_same_package
    final result = evaluate(code, sourceUrl: sourceUrl);
    if (result.isError) {
      final raw = result.rawResult;
      if (raw is Object) throw raw;
      throw StateError(result.stringResult);
    }
    return result.rawResult;
  }

  /// Evaluates precompiled QuickJS [bytecode] and returns the converted Dart
  /// value directly, throwing `JsError` on failure.
  dynamic evalBytecode(Uint8List bytecode) {
    // ignore: deprecated_member_use_from_same_package
    final result = evaluateBytecode(bytecode);
    if (result.isError) {
      final raw = result.rawResult;
      if (raw is Object) throw raw;
      throw StateError(result.stringResult);
    }
    return result.rawResult;
  }

  /// Evaluates [code] and decodes the result through a single `JSON.stringify`
  /// round-trip instead of recursive per-element FFI marshaling.
  dynamic evalJson(String code, {String? sourceUrl}) {
    // ignore: deprecated_member_use_from_same_package
    return evaluateJson(code, sourceUrl: sourceUrl);
  }

  /// Evaluates multiple JavaScript expressions and decodes the results through
  /// one JSON round-trip. Expressions must be JSON-serializable and are
  /// evaluated in order in the same runtime.
  List<dynamic> evalJsonBatch(
    Iterable<String> expressions, {
    String? sourceUrl,
  }) {
    final items = expressions.toList(growable: false);
    if (items.isEmpty) return const [];
    final code = '[${items.map((expression) => '($expression)').join(',')}]';
    final result = evalJson(code, sourceUrl: sourceUrl);
    return (result as List<dynamic>?) ?? const [];
  }

  /// Awaits a JavaScript Promise (marshaled as a Dart [Future]) while pumping
  /// QuickJS pending jobs every 4 ms until completion or [timeout].
  ///
  /// Non-Future values are returned directly. For 1.7.x migration convenience,
  /// passing a legacy `JsEvalResult` unwraps `rawResult` (throwing `rawResult`
  /// when `isError` is true).
  Future<dynamic> awaitPromise(Object? value, {Duration? timeout}) async {
    Object? target = value;
    if (target is _LegacyEvalResult) {
      if (target.isError) {
        final raw = target.rawResult;
        if (raw is Object) throw raw;
        throw StateError(target.stringResult);
      }
      target = target.rawResult;
    }
    if (target is! Future) return target;

    var completed = false;
    Timer? pumpTimer;
    void stopPumping() {
      completed = true;
      pumpTimer?.cancel();
      pumpTimer = null;
    }

    void pumpJobs() {
      if (completed) return;
      executePendingJobs();
      if (!completed) {
        pumpTimer = Timer(const Duration(milliseconds: 4), pumpJobs);
      }
    }

    pumpJobs();
    try {
      final Future<dynamic> awaited = timeout != null
          ? target.timeout(timeout)
          : target;
      return await awaited;
    } finally {
      stopPumping();
    }
  }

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
  }) {
    throw UnimplementedError();
  }

  /// Register module [bytecode] in the current context without running it, so
  /// that `import` of its name resolves from the context instead of calling the
  /// module loader. With [resolve], the module's own imports are linked now
  /// (every dependency must already be registered).
  ///
  /// Registration belongs to one context: after [softReset] / [hardReset]
  /// the modules are gone and have to be registered again.
  void registerModuleBytecode(Uint8List bytecode, {bool resolve = false}) {
    throw UnimplementedError();
  }

  @Deprecated('Use eval() instead. Will be removed in 2.0.0.')
  _LegacyEvalResult evaluate(String code, {String? sourceUrl});

  @Deprecated('Use evalBytecode() instead. Will be removed in 2.0.0.')
  _LegacyEvalResult evaluateBytecode(Uint8List bytecode) {
    throw UnimplementedError();
  }

  @Deprecated(
    'Use evalBytecode() instead; evaluateAsyncBytecode was a synchronous '
    'Future.value wrapper. Will be removed in 2.0.0.',
  )
  Future<_LegacyEvalResult> evaluateAsyncBytecode(Uint8List bytecode) {
    throw UnimplementedError();
  }

  @Deprecated(
    'Use eval() instead; evaluateAsync was a synchronous Future.value '
    'wrapper. Will be removed in 2.0.0.',
  )
  Future<_LegacyEvalResult> evaluateAsync(String code, {String? sourceUrl});

  @Deprecated('Use evalJson() instead. Will be removed in 2.0.0.')
  dynamic evaluateJson(String code, {String? sourceUrl});

  @Deprecated('Use evalJsonBatch() instead. Will be removed in 2.0.0.')
  List<dynamic> evaluateJsonBatch(
    Iterable<String> expressions, {
    String? sourceUrl,
  }) => evalJsonBatch(expressions, sourceUrl: sourceUrl);

  @Deprecated('Use JsInvokable.invoke() instead. Will be removed in 2.0.0.')
  _LegacyEvalResult callFunction(Pointer fn, Pointer obj);

  @Deprecated(
    'Use eval() and Dart type casts directly. Will be removed in 2.0.0.',
  )
  T? convertValue<T>(_LegacyEvalResult jsValue);

  @Deprecated(
    'Use dart:convert jsonEncode(eval(...)) directly. Will be removed in 2.0.0.',
  )
  String jsonStringify(_LegacyEvalResult jsValue);

  @protected
  void initChannelFunctions();

  int executePendingJob();

  /// Drain the QuickJS job queue until empty or [maxJobs] jobs run.
  /// Returns the number of jobs executed, or stops early on error (`-1` job).
  int executePendingJobs({int maxJobs = 10000}) {
    var n = 0;
    while (n < maxJobs) {
      final r = executePendingJob();
      if (r <= 0) break;
      n++;
    }
    return n;
  }

  /// Force a QuickJS GC pass. No-op if the engine is not ready / disposed.
  void runGC() {}

  /// QuickJS heap usage snapshot, or `null` if unavailable.
  JsMemoryUsage? getMemoryUsage() => null;

  /// Live, O(1) per-container memory and CPU resource snapshot, or `null` if
  /// unavailable.
  JsResourceUsage? getResourceUsage() => null;

  /// Drop native heap and re-run channel / Web API setup.
  /// Used by `JsRuntimePool` when resetting a leased engine with
  /// `JsResetMode.hard`. Default is no-op.
  void hardReset() {
    // ignore: deprecated_member_use_from_same_package
    reinitialize();
  }

  @Deprecated('Use hardReset() instead. Will be removed in 2.0.0.')
  void reinitialize() {}

  /// Clear tenant state without destroying the native QuickJS engine.
  ///
  /// Cancels pending timers and host work, wipes user globals (including global
  /// `var` / `let` / `const` bindings) and host maps, drops custom channels,
  /// then reinstalls the Web APIs. Prefer this over [hardReset] when isolation
  /// is needed but process RSS under churn matters. Default is no-op;
  /// `QuickJsRuntime` implements a real wipe.
  void softReset() {}

  /// Free Dart-side JS refs that must not outlive `close`; call before native free.
  /// Cancels Web API timers and host work installed by [init].
  @protected
  void releaseHostCaches() {
    final host = _webApiHost;
    _webApiHost = null;
    host?.dispose();
  }

  /// Dart → JS message helper. Prefer not to inject untrusted strings into
  /// JS evaluation; use registered bridges + `sendMessage` from JS instead.
  @Deprecated('Prefer JS-side sendMessage bridges; string eval is unsafe')
  void sendMessage({
    required String channelName,
    required List<String> args,
    String? uuid,
  }) {
    final safeChannel = jsonEncode(channelName);
    final safeArgs = jsonEncode(args);
    if (uuid != null) {
      final safeUuid = jsonEncode(uuid);
      // ignore: deprecated_member_use_from_same_package
      evaluate(
        "DART_TO_QUICKJS_CHANNEL_sendMessage($safeChannel, $safeArgs, $safeUuid);",
      );
    } else {
      // ignore: deprecated_member_use_from_same_package
      evaluate("DART_TO_QUICKJS_CHANNEL_sendMessage($safeChannel, $safeArgs);");
    }
  }

  /// Registers a Dart callback on [channelName] callable from JS via
  /// `sendMessage(channelName, payload)`.
  ///
  /// Returns `true` if registered, or `false` if [channelName] was already
  /// registered on this runtime instance.
  bool onMessage(String channelName, dynamic Function(dynamic args) fn) {
    // ignore: deprecated_member_use_from_same_package
    return setupBridge(channelName, fn);
  }

  /// Whether [channelName] is currently registered on this runtime instance.
  bool hasChannel(String channelName) =>
      _channelFunctionsRegistered[engineInstanceId]?.containsKey(channelName) ??
      false;

  /// Unmodifiable snapshot of channel names registered on this runtime
  /// instance.
  Set<String> get registeredChannels => Set<String>.unmodifiable(
    _channelFunctionsRegistered[engineInstanceId]?.keys ??
        const Iterable<String>.empty(),
  );

  @Deprecated('Use onMessage() instead. Will be removed in 2.0.0.')
  bool setupBridge(String channelName, void Function(dynamic args) fn);

  /// Stable unique identifier for this runtime instance.
  String get engineInstanceId {
    // ignore: deprecated_member_use_from_same_package
    return getEngineInstanceId();
  }

  @Deprecated('Use engineInstanceId instead. Will be removed in 2.0.0.')
  String getEngineInstanceId();

  @Deprecated('No-op legacy method; will be removed in 2.0.0.')
  void setInspectable(bool inspectable);

  /// Removes channel registrations for this engine (call from [dispose]).
  void disposeChannelFunctions() {
    _channelFunctionsRegistered.remove(engineInstanceId);
  }
}

/// Package-internal channel registry helpers avoiding deprecated
/// [JsRuntime.channelFunctionsRegistered].
Map<String, Function(dynamic arg)> resetRuntimeChannelRegistry(
  JsRuntime runtime,
) {
  final map = <String, Function(dynamic arg)>{};
  JsRuntime._channelFunctionsRegistered[runtime.engineInstanceId] = map;
  return map;
}

Map<String, Function(dynamic arg)>? runtimeChannelRegistry(JsRuntime runtime) =>
    JsRuntime._channelFunctionsRegistered[runtime.engineInstanceId];
