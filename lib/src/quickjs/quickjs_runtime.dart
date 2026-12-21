/* START PARTS IMPORT QJS ENGINE */
import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../eval_result.dart';
import '../logger.dart';
import '../module_bundle.dart';
import '../runtime_base.dart';
import '../web/web_apis.dart'
    show
        JsFetchOptions,
        JsWebApis,
        JsWebModule,
        createIsolateFetchOptions,
        lookupWebModuleByName;
import 'ffi.dart';

export 'ffi.dart'
    show
        JSEvalFlag,
        JSRef,
        JSTypedArrayType,
        JsBridgeStats,
        JsInterruptHandle,
        JsInterruptReason,
        JsNativeHeapUsage,
        JsRef,
        JsResourceUsage,
        JsTypedArrayKind,
        JsTypedArrayTransfer,
        NativeHeapUsage,
        readBridgeStats,
        readBridgeStatsReport,
        readNativeHeapUsage,
        resetBridgeStats,
        trimNativeHeap;

part 'isolate.dart';
part 'object.dart';
part 'wrapper.dart';

// ignore: deprecated_member_use_from_same_package
typedef _LegacyEvalResult = JsEvalResult;

@Deprecated('Use QuickJsRuntime instead. Will be removed in 2.0.0.')
typedef QuickJsRuntime2 = QuickJsRuntime;

/// Handler function to manage js module.
typedef _JsModuleHandler = String Function(String name);

/// Handler to manage unhandled promise rejection.
typedef _JsHostPromiseRejectionHandler = void Function(dynamic reason);

int _nextEngineSerial = 0;

String _newEngineInstanceId() =>
    'qjs-${Isolate.current.hashCode}-${_nextEngineSerial++}-'
    '${DateTime.now().microsecondsSinceEpoch}';

/// QuickJS runtime for same-thread Dart/Flutter execution.
class QuickJsRuntime extends JsRuntime {
  Pointer<JSRuntime>? _rt;
  Pointer<JSContext>? _ctx;
  Pointer<JSValue>? _jsonStringifyFn;

  /// Stable unique id for channel maps (not [identityHashCode]).
  late String _engineInstanceId = _newEngineInstanceId();

  bool _disposed = false;
  bool _needsInitialization = false;
  bool _initializing = false;

  /// When true (default), [eval] / [evalJson] / [evalBytecode] drain Promise
  /// microtasks via [executePendingJobs] after the call.
  bool autoExecutePendingJobs;

  /// Max stack size for quickjs.
  int stackSize;

  final int? _timeoutMs;

  /// Per-call wall-clock timeout for outermost JS execution windows (`null` or
  /// non-positive = off). Sub-millisecond positive values round up to 1 ms.
  final Duration? callTimeout;

  /// Interrupt after this many ms of wall-clock JS work (`null`/`0` = off).
  @Deprecated('Use callTimeout instead. Will be removed in 2.0.0.')
  int? get timeout => _timeoutMs;

  /// Optional shared interrupt handle attached to the native runtime.
  /// Not owned or disposed by this runtime.
  final JsInterruptHandle? interruptHandle;

  /// QuickJS heap limit in bytes (`0` = unlimited; `null` or negative falls
  /// back to [kDefaultJsMemoryLimit]).
  final int? memoryLimit;

  ReceivePort _port = ReceivePort();

  /// Message Port for event loop. Close it to stop dispatching event loop.
  @Deprecated(
    'Use debugEventLoopPort from package:flutter_qjs_next/diagnostics.dart '
    'in tests. Will be removed in 2.0.0.',
  )
  ReceivePort get port => _port;

  @Deprecated('Will be removed in 2.0.0.')
  set port(ReceivePort value) => _port = value;

  /// Handler function to manage js module.
  final _JsModuleHandler? moduleHandler;

  /// Handler for unhandled JS Promise rejections.
  final _JsHostPromiseRejectionHandler? hostPromiseRejectionHandler;

  /// Web platform APIs installed into every context. See [JsWebApis].
  @override
  final JsWebApis webApis;

  QuickJsRuntime({
    this.moduleHandler,
    int? stackSize,
    Duration? callTimeout,
    @Deprecated('Use callTimeout instead. Will be removed in 2.0.0.')
    int? timeout,
    this.interruptHandle,
    int? memoryLimit = kDefaultJsMemoryLimit,
    this.hostPromiseRejectionHandler,
    this.autoExecutePendingJobs = true,
    this.webApis = const JsWebApis(),
  }) : stackSize = stackSize ?? kDefaultJsStackSize,
       _timeoutMs = resolveCallTimeoutMs(callTimeout, timeout),
       callTimeout = callTimeout ?? durationFromTimeoutMs(timeout),
       memoryLimit = normalizeJsMemoryLimitInternal(memoryLimit) {
    _runInit();
  }

  void _runInit() {
    _initializing = true;
    try {
      init();
    } finally {
      _initializing = false;
    }
    _attachInterruptHandle();
  }

  void _attachInterruptHandle() {
    final rt = _rt;
    final interrupt = interruptHandle;
    if (rt != null && interrupt != null && !interrupt.isDisposed) {
      jsInterruptHandleAttach(interrupt, rt);
    }
  }

  void _captureJsonStringify(Pointer<JSContext> ctx) {
    final fn = jsEval(ctx, 'JSON.stringify', '<json>', kJsEvalFlagGlobal);
    if (jsIsException(fn) != 0) {
      jsFreeValue(ctx, fn);
      // Clear any exception (e.g. OOM on tiny memory limits) so callers see a clean ctx.
      final exc = jsGetException(ctx);
      jsFreeValue(ctx, exc);
      _jsonStringifyFn = null;
    } else {
      _jsonStringifyFn = fn;
    }
  }

  void _ensureEngine() {
    if (_disposed) {
      throw StateError('QuickJsRuntime is disposed');
    }
    if (_rt != null) return;
    final resolvedMemoryLimit = this.memoryLimit ?? 0;
    final rt = jsNewRuntime(
      (ctx, type, ptr) {
        try {
          switch (type) {
            case JSChannelType.METHON:
              final pdata = ptr.cast<Pointer<JSValue>>();
              final argc = (pdata + 1).value.cast<Int32>().value;
              final pargs = <dynamic>[];
              dynamic thisVal;
              late final JsInvokable func;
              try {
                for (var i = 0; i < argc; ++i) {
                  pargs.add(
                    _jsToDart(
                      ctx,
                      Pointer.fromAddress(
                        (pdata + 2).value.address + sizeOfJSValue * i,
                      ),
                    ),
                  );
                }
                func = _jsToDart(ctx, (pdata + 3).value);
                thisVal = _jsToDart(ctx, (pdata + 0).value);
              } catch (_) {
                JsRef.freeRecursive(pargs);
                JsRef.freeRecursive(thisVal);
                rethrow;
              }
              return _dartToJs(ctx, func.invoke(pargs, thisVal));
            case JSChannelType.MODULE:
              if (moduleHandler == null) throw JsError('No ModuleHandler');
              // Ownership transferred to native js_module_loader (free(str)).
              final ret = moduleHandler!(
                ptr.cast<Utf8>().toDartString(),
              ).toNativeUtf8();
              return ret.cast();
            case JSChannelType.PROMISE_TRACK:
              final err = _parseJSException(ctx, ptr);
              if (hostPromiseRejectionHandler != null) {
                hostPromiseRejectionHandler!(err);
              } else {
                JsLogger.warning('Unhandled promise rejection', err);
              }
              return nullptr;
            case JSChannelType.FREE_OBJECT:
              final rt = ctx.cast<JSRuntime>();
              _DartObject.fromAddress(rt, ptr.address)?.free();
              return nullptr;
          }
          throw JsError('call channel with wrong type');
        } catch (e) {
          if (type == JSChannelType.FREE_OBJECT) {
            JsLogger.error('DartObject release error', e);
            return nullptr;
          }
          if (type == JSChannelType.MODULE) {
            JsLogger.error('Module handler error', e);
            // Throw `e` onto ctx so js_module_loader preserves structured
            // errors (code / category / interruptReason) instead of replacing
            // them with a generic ReferenceError.
            try {
              final throwObj = _dartToJs(ctx, e);
              final err = jsThrow(ctx, throwObj);
              jsFreeValue(ctx, throwObj);
              jsFreeValue(ctx, err);
            } catch (_) {}
            return nullptr;
          }
          final throwObj = _dartToJs(ctx, e);
          final err = jsThrow(ctx, throwObj);
          jsFreeValue(ctx, throwObj);
          return err;
        }
      },
      _timeoutMs ?? 0,
      _port,
      memoryLimit: resolvedMemoryLimit,
    );
    final stackSize = this.stackSize;
    if (stackSize > 0) jsSetMaxStackSize(rt, stackSize);
    if (resolvedMemoryLimit > 0) {
      jsSetMemoryLimit(rt, resolvedMemoryLimit);
    }
    _rt = rt;
    final ctx = jsNewContext(rt);
    _ctx = ctx;
    _captureJsonStringify(ctx);
    if (_needsInitialization) {
      _needsInitialization = false;
      _runInit();
    } else if (!_initializing) {
      _attachInterruptHandle();
    }
  }

  /// Free Runtime and Context. After [dispose], the engine cannot be reopened.
  /// After [close] without [dispose], the next [evaluate] recreates the engine.
  void close() {
    try {
      releaseHostCaches();
    } catch (_) {}
    final rt = _rt;
    if (rt == null) return;
    try {
      _executePendingJob();
    } catch (_) {}
    final referenceLeak = _freeContext(rt);
    _rt = null;
    // ignore: deprecated_member_use_from_same_package
    localContext.clear();
    // ignore: deprecated_member_use_from_same_package
    dartContext.clear();
    _needsInitialization = true;
    try {
      jsFreeRuntime(rt);
    } on String catch (e) {
      throw JsError(e);
    }
    if (referenceLeak != null) throw JsError(referenceLeak);
  }

  /// Release Dart-side refs and free the current JSContext, keeping [rt].
  /// Returns the reference leak report, if any.
  String? _freeContext(Pointer<JSRuntime> rt) {
    final ctx = _ctx;
    if (ctx == null) return null;
    final jsonStringifyFn = _jsonStringifyFn;
    _jsonStringifyFn = null;
    if (jsonStringifyFn != null) {
      try {
        jsFreeValue(ctx, jsonStringifyFn);
      } catch (_) {}
    }
    final referenceLeak = jsReleaseRuntimeRefs(rt, ctx);
    _ctx = null;
    try {
      jsFreeContext(ctx);
    } catch (_) {}
    return referenceLeak;
  }

  /// Drop native heap + channels and re-run [init] (bridges, Web APIs).
  /// Used by `JsRuntimePool` when `JsResetMode.hard`.
  @override
  void hardReset() {
    if (_disposed) {
      throw StateError('QuickJsRuntime is disposed');
    }
    try {
      close();
    } catch (_) {}
    try {
      disposeChannelFunctions();
    } catch (_) {}
    // ignore: deprecated_member_use_from_same_package
    localContext.clear();
    // ignore: deprecated_member_use_from_same_package
    dartContext.clear();
    _engineInstanceId = _newEngineInstanceId();
    _needsInitialization = false;
    _runInit();
  }

  @override
  @Deprecated('Use hardReset() instead. Will be removed in 2.0.0.')
  void reinitialize() => hardReset();

  /// Wipe tenant state while keeping the same native runtime and instance id.
  /// Used by `JsRuntimePool` with `JsResetMode.soft`.
  ///
  /// Replaces the JSContext on the same JSRuntime: `globalThis`, global
  /// `var` / `let` / `const` / `class` bindings and builtin prototype changes
  /// are all dropped, while the native heap is kept.
  @override
  void softReset() {
    if (_disposed) {
      throw StateError('QuickJsRuntime is disposed');
    }
    releaseHostCaches();
    // ignore: deprecated_member_use_from_same_package
    localContext.clear();
    // ignore: deprecated_member_use_from_same_package
    dartContext.clear();
    try {
      disposeChannelFunctions();
    } catch (_) {}
    final rt = _rt;
    if (rt == null) {
      _needsInitialization = false;
      _runInit();
      return;
    }
    // Bounded drain: a self-rescheduling Promise chain must not hang reset.
    try {
      executePendingJobs();
    } catch (_) {}
    final referenceLeak = _freeContext(rt);
    jsInterruptHandleDetach(rt);
    final ctx = jsNewContext(rt);
    _ctx = ctx;
    _captureJsonStringify(ctx);
    try {
      runGC();
    } catch (_) {}
    // [_runInit] reinstalls sendMessage and the Web APIs, then re-attaches
    // [interruptHandle] so a triggered handle cannot break internal bootstrap.
    _runInit();
    if (referenceLeak != null) throw JsError(referenceLeak);
  }

  void _maybeDrainJobs() {
    if (!autoExecutePendingJobs || _rt == null || _disposed) return;
    try {
      executePendingJobs();
    } catch (_) {}
  }

  /// Convert and free [jsval]. Conversion errors (a throwing or timed-out
  /// getter, for example) are reported through `JsEvalResult.isError`.
  _LegacyEvalResult _toEvalResult(
    Pointer<JSContext> ctx,
    Pointer<JSValue> jsval,
  ) {
    dynamic result;
    try {
      result = _jsToDart(ctx, jsval);
    } catch (e) {
      final exception = e is JsError ? e : JsError(e);
      return _LegacyEvalResult(exception.toString(), exception, isError: true);
    } finally {
      jsFreeValue(ctx, jsval);
    }
    _maybeDrainJobs();
    return _LegacyEvalResult(
      result?.toString() ?? 'null',
      result,
      isPromise: result is Future,
      isError: result is JsError,
    );
  }

  void _executePendingJob() {
    final rt = _rt;
    final ctx = _ctx;
    if (rt == null || ctx == null) return;
    while (true) {
      int err = jsExecutePendingJob(rt);
      if (err <= 0) {
        if (err < 0) {
          JsLogger.error(
            'Pending JavaScript job failed',
            _parseJSException(ctx),
          );
        }
        break;
      }
    }
  }

  /// Dispatch JavaScript Event loop.
  Future<void> dispatch() async {
    final rt = _rt;
    final opaque = rt == null ? null : runtimeOpaques[rt];
    if (opaque != null) opaque.eventLoopActive = true;
    try {
      await for (final _ in _port) {
        _executePendingJob();
      }
    } finally {
      if (opaque != null) opaque.eventLoopActive = false;
    }
  }

  @override
  void runGC() {
    final rt = _rt;
    if (rt == null || _disposed) return;
    jsRunGC(rt);
  }

  @override
  JsMemoryUsage? getMemoryUsage() {
    final rt = _rt;
    if (rt == null || _disposed) return null;
    return jsComputeMemoryUsage(rt);
  }

  @override
  JsResourceUsage? getResourceUsage() {
    final rt = _rt;
    if (rt == null || _disposed) return null;
    return jsRuntimeResourceUsage(rt);
  }

  @override
  Object? createWebNatives() {
    _ensureEngine();
    final ctx = _ctx!;
    final natives = jsNewWebNatives(ctx);
    try {
      if (jsIsException(natives) != 0) throw _parseJSException(ctx);
      return _JSObject(ctx, natives);
    } finally {
      jsFreeValue(ctx, natives);
    }
  }

  @override
  @Deprecated('No-op legacy method; will be removed in 2.0.0.')
  void setInspectable(bool inspectable) {
    // Nothing to do.
  }

  /// Converts and frees [jsval] without allocating a wrapper or stringifying
  /// the value; throws [JsError] on conversion errors.
  dynamic _unwrapEvalValue(Pointer<JSContext> ctx, Pointer<JSValue> jsval) {
    final dynamic result;
    try {
      result = _jsToDart(ctx, jsval);
    } catch (e) {
      throw e is JsError ? e : JsError(e);
    } finally {
      jsFreeValue(ctx, jsval);
    }
    _maybeDrainJobs();
    return result;
  }

  dynamic _evalRaw(
    String code, {
    String? sourceUrl,
    required int rawEvalFlags,
  }) {
    _ensureEngine();
    final ctx = _ctx!;
    final jsval = jsEval(ctx, code, sourceUrl ?? '<eval>', rawEvalFlags);
    if (jsIsException(jsval) != 0) {
      jsFreeValue(ctx, jsval);
      throw _parseJSException(ctx);
    }
    return _unwrapEvalValue(ctx, jsval);
  }

  /// Evaluates [code] and returns the converted Dart value directly.
  ///
  /// Throws [JsError] on JavaScript syntax/runtime errors, interruptions, or
  /// value conversion errors. Avoids the legacy `JsEvalResult` wrapper and
  /// unconditional `.toString()` conversion.
  @override
  dynamic eval(
    String code, {
    String? sourceUrl,
    JsEvalMode evalMode = JsEvalMode.global,
  }) => _evalRaw(
    code,
    sourceUrl: sourceUrl,
    rawEvalFlags: jsEvalModeToNativeFlag(evalMode),
  );

  /// Evaluate js script (legacy wrapper returning `JsEvalResult`).
  @override
  @Deprecated('Use eval() instead. Will be removed in 2.0.0.')
  _LegacyEvalResult evaluate(
    String command, {
    String? name,
    int? evalFlags,
    String? sourceUrl,
  }) {
    _ensureEngine();
    final ctx = _ctx!;
    final jsval = jsEval(
      ctx,
      command,
      name ?? sourceUrl ?? '<eval>',
      evalFlags ?? kJsEvalFlagGlobal,
    );

    if (jsIsException(jsval) != 0) {
      jsFreeValue(ctx, jsval);
      JsError exception = _parseJSException(ctx);
      return _LegacyEvalResult(exception.toString(), exception, isError: true);
    }
    return _toEvalResult(ctx, jsval);
  }

  /// Evaluate js script and decode the result via a single `JSON.stringify`
  /// round-trip instead of recursive per-element FFI marshaling.
  ///
  /// This is dramatically faster for large arrays/objects, but the result must
  /// be JSON-serializable: functions, Promises and cyclic references are not
  /// supported (they decode to `null` / are dropped, as with `JSON.stringify`).
  @override
  dynamic evalJson(String command, {String? sourceUrl}) {
    _ensureEngine();
    final ctx = _ctx!;
    final jsval = jsEval(
      ctx,
      command,
      sourceUrl ?? '<eval>',
      kJsEvalFlagGlobal,
    );
    if (jsIsException(jsval) != 0) {
      jsFreeValue(ctx, jsval);
      throw _parseJSException(ctx);
    }
    var fnStringify = _jsonStringifyFn;
    if (fnStringify == null) {
      final resolved = jsEval(
        ctx,
        'JSON.stringify',
        '<json>',
        kJsEvalFlagGlobal,
      );
      if (jsIsException(resolved) != 0) {
        jsFreeValue(ctx, resolved);
        jsFreeValue(ctx, jsval);
        throw _parseJSException(ctx);
      }
      _jsonStringifyFn = fnStringify = resolved;
    }
    final thisObj = jsUNDEFINED();
    final jsonVal = jsCall(ctx, fnStringify, thisObj, [jsval]);
    jsFreeValue(ctx, thisObj);
    jsFreeValue(ctx, jsval);
    if (jsIsException(jsonVal) != 0) {
      jsFreeValue(ctx, jsonVal);
      throw _parseJSException(ctx);
    }
    final String jsonStr;
    try {
      final jsonTag = jsValueGetTag(jsonVal);
      if (jsonTag != JSTag.STRING && jsonTag != JSTag.STRING_ROPE) {
        return null;
      }
      jsonStr = jsToCString(ctx, jsonVal);
    } finally {
      jsFreeValue(ctx, jsonVal);
    }
    _maybeDrainJobs();
    return jsonDecode(jsonStr);
  }

  @override
  @Deprecated('Use evalJson() instead. Will be removed in 2.0.0.')
  dynamic evaluateJson(String command, {String? sourceUrl}) =>
      evalJson(command, sourceUrl: sourceUrl);

  Pointer<JSValue> _evalBytecodeNative(
    Pointer<JSContext> ctx,
    Uint8List bytecode,
  ) {
    final Pointer<Uint8> pointer = calloc<Uint8>(
      bytecode.isEmpty ? 1 : bytecode.length,
    );
    try {
      if (bytecode.isNotEmpty) {
        pointer.asTypedList(bytecode.length).setAll(0, bytecode);
      }
      return evaluateBytecodeFn(ctx, bytecode.length, pointer);
    } finally {
      calloc.free(pointer);
    }
  }

  /// Evaluates precompiled QuickJS [bytecode] directly, returning the
  /// converted Dart value and throwing [JsError] on failure.
  @override
  dynamic evalBytecode(Uint8List bytecode) {
    _ensureEngine();
    final ctx = _ctx!;
    final value = _evalBytecodeNative(ctx, bytecode);
    if (value.address == 0 || jsIsException(value) != 0) {
      if (value.address != 0) jsFreeValue(ctx, value);
      throw _parseJSException(ctx);
    }
    return _unwrapEvalValue(ctx, value);
  }

  @override
  @Deprecated('Use evalBytecode() instead. Will be removed in 2.0.0.')
  _LegacyEvalResult evaluateBytecode(Uint8List bytecode) {
    _ensureEngine();
    final ctx = _ctx!;
    final value = _evalBytecodeNative(ctx, bytecode);

    if (value.address == 0 || jsIsException(value) != 0) {
      if (value.address != 0) jsFreeValue(ctx, value);
      JsError exception = _parseJSException(ctx);
      return _LegacyEvalResult(exception.toString(), exception, isError: true);
    }

    return _toEvalResult(ctx, value);
  }

  /// Register module [bytecode] in the current context without running it.
  /// See [JavascriptRuntime.registerModuleBytecode].
  @override
  void registerModuleBytecode(Uint8List bytecode, {bool resolve = false}) {
    _ensureEngine();
    final ctx = _ctx!;
    final pointer = calloc<Uint8>(bytecode.isEmpty ? 1 : bytecode.length);
    final int status;
    try {
      if (bytecode.isNotEmpty) {
        pointer.asTypedList(bytecode.length).setAll(0, bytecode);
      }
      status = readModuleBytecodeFn(
        ctx,
        bytecode.length,
        pointer,
        resolve ? 1 : 0,
      );
    } finally {
      calloc.free(pointer);
    }
    if (status != 0) throw _parseJSException(ctx);
  }

  @override
  Uint8List compile(
    String script,
    String fileName, {
    bool stripSource = false,
    bool asModule = false,
  }) {
    _ensureEngine();
    final ctx = _ctx!;
    final rt = _rt!;
    final scriptBytes = utf8.encode(script);
    final scriptPtr = malloc<Uint8>(
      scriptBytes.isEmpty ? 1 : scriptBytes.length + 1,
    );
    if (scriptBytes.isNotEmpty) {
      scriptPtr.asTypedList(scriptBytes.length).setAll(0, scriptBytes);
    }
    scriptPtr[scriptBytes.length] = 0;
    final fileNamePtr = fileName.toNativeUtf8().cast<Char>();
    final lengthPtr = calloc<IntPtr>();
    final stripInfo = jsGetStripInfo(rt);
    Pointer<Uint8> value = nullptr;
    try {
      if (stripSource) jsSetStripInfo(rt, stripInfo | jsStripSource);
      try {
        value = compileWithFlagsLenFn(
          ctx,
          scriptPtr,
          scriptBytes.length,
          fileNamePtr,
          asModule ? kJsEvalFlagModule : kJsEvalFlagGlobal,
          lengthPtr,
        );
      } finally {
        if (stripSource) jsSetStripInfo(rt, stripInfo);
      }
      if (value.address == 0) {
        throw _parseJSException(ctx);
      }
      final length = lengthPtr.value;
      return Uint8List.fromList(value.asTypedList(length));
    } finally {
      if (value.address != 0) {
        // Allocated by QuickJS (JS_WriteObject), not libc malloc.
        jsFree(ctx, value.cast());
      }
      malloc.free(scriptPtr);
      calloc.free(fileNamePtr);
      calloc.free(lengthPtr);
    }
  }

  @override
  @Deprecated(
    'Use evalBytecode() instead; evaluateAsyncBytecode was a synchronous '
    'Future.value wrapper. Will be removed in 2.0.0.',
  )
  Future<_LegacyEvalResult> evaluateAsyncBytecode(Uint8List bytecode) {
    // ignore: deprecated_member_use_from_same_package
    return Future.value(evaluateBytecode(bytecode));
  }

  @override
  @Deprecated('Use JsInvokable.invoke() instead. Will be removed in 2.0.0.')
  _LegacyEvalResult callFunction(
    Pointer<NativeType> fn,
    Pointer<NativeType> obj,
  ) {
    _ensureEngine();
    final ctx = _ctx!;
    final func = fn.cast<JSValue>();
    final thisObj = obj.cast<JSValue>();
    final jsRet = jsCall(ctx, func, thisObj, const []);
    if (jsIsException(jsRet) != 0) {
      jsFreeValue(ctx, jsRet);
      final exception = _parseJSException(ctx);
      return _LegacyEvalResult(exception.toString(), exception, isError: true);
    }
    return _toEvalResult(ctx, jsRet);
  }

  @override
  @Deprecated(
    'Use eval() and Dart type casts directly. Will be removed in 2.0.0.',
  )
  T? convertValue<T>(_LegacyEvalResult jsValue) {
    final raw = jsValue.rawResult;
    if (raw is T) return raw;
    return null;
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    try {
      disposeChannelFunctions();
    } catch (e) {
      JsLogger.error('disposeChannelFunctions failed', e);
    }
    try {
      _port.close();
    } catch (_) {}
    try {
      close();
    } on JsError catch (e) {
      // Surface unreclaimed JsRef (functions/objects) so callers can detect leaks.
      if (e.message.contains('reference leak')) rethrow;
      JsLogger.error('QuickJS dispose failed', e);
    } catch (e) {
      JsLogger.error('QuickJS dispose failed', e);
    }
  }

  @override
  @Deprecated(
    'Use eval() instead; evaluateAsync was a synchronous Future.value '
    'wrapper. Will be removed in 2.0.0.',
  )
  Future<_LegacyEvalResult> evaluateAsync(String code, {String? sourceUrl}) {
    // ignore: deprecated_member_use_from_same_package
    return Future.value(evaluate(code, sourceUrl: sourceUrl));
  }

  @override
  int executePendingJob() {
    final rt = _rt;
    if (rt == null) return 0;
    final err = jsExecutePendingJob(rt);
    if (err < 0 && _ctx != null) {
      JsLogger.error('Pending JavaScript job failed', _parseJSException(_ctx!));
    }
    return err;
  }

  /// True if QuickJS has at least one pending job (Promise reactions, etc.).
  bool get hasPendingJobs {
    final rt = _rt;
    if (rt == null || _disposed) return false;
    return jsIsJobPending(rt) != 0;
  }

  /// Last native interruption reason observed on this runtime, clearing it.
  JsInterruptReason takeInterruptReason() {
    final rt = _rt;
    if (rt == null || _disposed) return JsInterruptReason.none;
    return jsTakeRuntimeInterruptReason(rt);
  }

  @override
  String get engineInstanceId => _engineInstanceId;

  @override
  @Deprecated('Use engineInstanceId instead. Will be removed in 2.0.0.')
  String getEngineInstanceId() => _engineInstanceId;

  /// Internal helper used by [JsIsolateRuntime] to cancel pending Web API
  /// timers and host tasks immediately on out-of-band cancellation.
  void _cancelHostWork() {
    try {
      releaseHostCaches();
    } catch (_) {}
  }

  @override
  void initChannelFunctions() {
    resetRuntimeChannelRegistry(this);
    final setup = eval("(key, val) => { this[key] = val; }");
    if (setup is! JsInvokable) {
      throw JsError('initChannelFunctions: bridge setup eval returned $setup');
    }
    try {
      setup.invoke([
        'sendMessage',
        (String channelName, dynamic message) {
          final channelFunctions = runtimeChannelRegistry(this);

          if (channelFunctions == null ||
              !channelFunctions.containsKey(channelName)) {
            JsLogger.warning('No channel $channelName registered');
            return null;
          }

          dynamic payload = message;
          if (message is String) {
            try {
              payload = jsonDecode(message);
            } catch (_) {
              payload = message;
            }
          }
          return channelFunctions[channelName]!.call(payload);
        },
      ]);
    } finally {
      setup.free();
    }
  }

  @override
  @Deprecated(
    'Use dart:convert jsonEncode(eval(...)) directly. Will be removed in 2.0.0.',
  )
  String jsonStringify(_LegacyEvalResult jsValue) {
    return jsonEncode(jsValue.rawResult);
  }

  @override
  bool onMessage(String channelName, dynamic Function(dynamic args) fn) {
    final channelFunctionCallbacks =
        runtimeChannelRegistry(this) ?? resetRuntimeChannelRegistry(this);

    if (channelFunctionCallbacks.containsKey(channelName)) return false;

    channelFunctionCallbacks[channelName] = fn;
    return true;
  }

  @override
  @Deprecated('Use onMessage() instead. Will be removed in 2.0.0.')
  bool setupBridge(String channelName, void Function(dynamic args) fn) =>
      onMessage(channelName, fn);
}

/// Diagnostic and low-level inspection extensions on [QuickJsRuntime].
///
/// Exported by `package:flutter_qjs_next/diagnostics.dart`.
extension QuickJsRuntimeDiagnostics on QuickJsRuntime {
  /// Diagnostic count of active Dart-tracked JS references on this runtime.
  int get debugReferenceCount =>
      _rt == null ? 0 : jsRuntimeReferenceCount(_rt!);

  /// Event-loop [ReceivePort] used by [QuickJsRuntime.dispatch], exposed for
  /// tests verifying zero message backlog when `dispatch()` is not running.
  @visibleForTesting
  ReceivePort get debugEventLoopPort => _port;

  /// Evaluates [code] with raw QuickJS `JS_EVAL_*` bitmask flags.
  dynamic evalRaw(
    String code, {
    String? sourceUrl,
    required int rawEvalFlags,
  }) => _evalRaw(code, sourceUrl: sourceUrl, rawEvalFlags: rawEvalFlags);
}
