/* START PARTS IMPORT QJS ENGINE */
import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../eval_mode.dart';
import '../logger.dart';
import '../module_bundle.dart';
import '../runtime_base.dart';
import '../web/web_apis.dart'
    show
        JsFetchOptions,
        JsWebApis,
        JsWebModule,
        WebApiHost,
        createIsolateFetchOptions,
        lookupWebModuleByName;
import 'ffi.dart';

export 'ffi.dart'
    show
        JsBridgeStats,
        JsInterruptHandle,
        JsInterruptReason,
        JsNativeHeapUsage,
        JsRef,
        JsResourceUsage,
        JsTypedArrayKind,
        JsTypedArrayTransfer,
        readBridgeStatsReport,
        readNativeHeapUsage,
        resetBridgeStats,
        trimNativeHeap;

part 'isolate.dart';
part 'isolate_bridge.dart';
part 'object.dart';
part 'wrapper_external_buffers.dart';
part 'wrapper_fast_encoder.dart';
part 'wrapper_legacy_codec.dart';
part 'wrapper_wire_decoder.dart';

int _nextEngineSerial = 0;

String _newEngineInstanceId() =>
    'qjs-${Isolate.current.hashCode}-${_nextEngineSerial++}-'
    '${DateTime.now().microsecondsSinceEpoch}';

(int, Pointer<Utf8>) _writeEvalInputToFrame(
  FastBridgeFrame frame,
  String code,
  String? sourceUrl,
) {
  final hasCustomUrl = sourceUrl != null && sourceUrl != '<eval>';
  final codeLen = code.length;
  var inputLen = codeLen;
  var asciiOk = !hasCustomUrl && codeLen < frame.argCap;
  if (asciiOk) {
    final bytes = frame.argBytes;
    for (var i = 0; i < codeLen; i++) {
      final c = code.codeUnitAt(i);
      if (c >= 0x80) {
        asciiOk = false;
        break;
      }
      bytes[i] = c;
    }
    if (asciiOk) {
      bytes[codeLen] = 0;
      return (inputLen, nullptr);
    }
  }
  final codeBytes = utf8.encode(code);
  inputLen = codeBytes.length;
  if (hasCustomUrl) {
    final urlBytes = utf8.encode(sourceUrl);
    final total = inputLen + 1 + urlBytes.length + 1;
    frame.ensureArgCapacity(total, 0);
    final bytes = frame.argBytes;
    if (inputLen > 0) bytes.setRange(0, inputLen, codeBytes);
    bytes[inputLen] = 0;
    final urlOff = inputLen + 1;
    if (urlBytes.isNotEmpty) {
      bytes.setRange(urlOff, urlOff + urlBytes.length, urlBytes);
    }
    bytes[urlOff + urlBytes.length] = 0;
    return (inputLen, (frame.argPtr + urlOff).cast<Utf8>());
  }
  frame.ensureArgCapacity(inputLen + 1, 0);
  final bytes = frame.argBytes;
  if (inputLen > 0) bytes.setRange(0, inputLen, codeBytes);
  bytes[inputLen] = 0;
  return (inputLen, nullptr);
}

/// Package-internal set of bundle module names already registered in
/// [runtime]'s current QuickJS context (cleared on reset/close).
Set<String>? registeredBundleModulesFor(JsRuntime runtime) =>
    runtime is QuickJsRuntime ? runtime._registeredBundleModules : null;

/// QuickJS runtime for same-thread Dart/Flutter execution.
class QuickJsRuntime with JsRuntimeDefaults implements JsRuntime {
  Pointer<JSRuntime>? _rt;
  Pointer<JSContext>? _ctx;
  RuntimeOpaque? _opaque;
  WebApiHost? _webApiHost;

  /// Stable unique id for channel maps (not [identityHashCode]).
  late String _engineInstanceId = _newEngineInstanceId();

  bool _disposed = false;
  bool _closing = false;
  bool _needsInitialization = false;
  bool _initializing = false;
  JsError? _lastPendingJobError;
  void Function(JsInterruptReason reason)? _onNativeInterrupt;
  final Set<String> _registeredBundleModules = <String>{};

  @override
  bool get isDisposed => _disposed;

  bool get _isCallActive => (_opaque?.activeCallDepth ?? 0) > 0;

  void _setNativeInterruptCallback(
    void Function(JsInterruptReason reason)? cb,
  ) {
    _onNativeInterrupt = cb;
    _opaque?.onNativeInterrupt = cb;
  }

  /// When true (default), [eval] / [evalJson] / [evalBytecode] drain Promise
  /// microtasks via [executePendingJobs] after the call.
  bool autoExecutePendingJobs;

  /// Max stack size for quickjs.
  final int stackSize;

  final int? _timeoutMs;

  /// Per-call wall-clock timeout for outermost JS execution windows (`null` or
  /// non-positive = off). Sub-millisecond positive values round up to 1 ms.
  final Duration? callTimeout;

  /// Optional shared interrupt handle attached to the native runtime.
  /// Not owned or disposed by this runtime.
  final JsInterruptHandle? interruptHandle;

  /// QuickJS heap limit in bytes (`0` = unlimited; `null` or negative falls
  /// back to [kDefaultJsMemoryLimit]).
  final int memoryLimit;

  ReceivePort? _port;
  bool _dispatching = false;

  /// Handler function to manage js module.
  final String Function(String name)? moduleHandler;

  /// Handler for unhandled JS Promise rejections.
  final void Function(dynamic reason)? hostPromiseRejectionHandler;

  /// Web platform APIs installed into every context. See [JsWebApis].
  @override
  final JsWebApis webApis;

  QuickJsRuntime({
    this.moduleHandler,
    int? stackSize,
    this.callTimeout,
    this.interruptHandle,
    int? memoryLimit = kDefaultJsMemoryLimit,
    this.hostPromiseRejectionHandler,
    this.autoExecutePendingJobs = true,
    this.webApis = const JsWebApis(),
  }) : stackSize = stackSize ?? kDefaultJsStackSize,
       _timeoutMs = resolveCallTimeoutMs(callTimeout),
       memoryLimit = normalizeJsMemoryLimitInternal(memoryLimit) {
    try {
      _runInit();
    } catch (_) {
      dispose();
      rethrow;
    }
  }

  void _runInit() {
    _initializing = true;
    try {
      _initChannelFunctions();
      _webApiHost = WebApiHost.install(this, webApis, _createWebNatives());
    } finally {
      _initializing = false;
    }
    _attachInterruptHandle();
  }

  void _releaseHostCaches() {
    final host = _webApiHost;
    _webApiHost = null;
    host?.dispose();
  }

  void _attachInterruptHandle() {
    final rt = _rt;
    final interrupt = interruptHandle;
    if (rt != null && interrupt != null && !interrupt.isDisposed) {
      jsInterruptHandleAttach(interrupt, rt);
    }
  }

  ReceivePort _ensurePort() {
    if (_disposed) {
      throw StateError('QuickJsRuntime is disposed');
    }
    final existing = _port;
    if (existing != null) return existing;
    final created = ReceivePort();
    _port = created;
    final rt = _rt;
    if (rt != null) {
      runtimeOpaques[rt]?.port = created;
    }
    return created;
  }

  void _ensureEngine() {
    if (_disposed) {
      throw StateError('QuickJsRuntime is disposed');
    }
    if (_rt != null) return;
    final resolvedMemoryLimit = memoryLimit;
    final Pointer<JSRuntime> rt;
    try {
      rt = jsNewRuntime(
        (ctx, type, ptr) {
          try {
            switch (type) {
              case JSChannelType.method:
                final pdata = ptr.cast<Pointer<JSValue>>();
                final argc = (pdata + 1).value.cast<Int32>().value;
                final pargs = argc == 0
                    ? const <dynamic>[]
                    : List<dynamic>.filled(argc, null, growable: true);
                dynamic thisVal;
                final JsInvokable func;
                final funcOpaque = (pdata + 4).value.address;
                final opaque = _opaque;
                final directObj = funcOpaque != 0
                    ? (opaque != null
                          ? _dartObjectById(opaque, funcOpaque)
                          : _DartObject.fromAddress(
                              jsGetRuntime(ctx),
                              funcOpaque,
                            ))
                    : null;
                // Native pre-classified argument records (see HostArgRec in
                // cxx/ffi.cpp): primitives / strings / DartObjects are read
                // straight from native memory with zero FFI calls per argument.
                final recs = (pdata + 5).value.cast<Int64>();
                JsInvokable? ownedFunc;
                try {
                  if (directObj != null && directObj._obj is JsInvokable) {
                    func = directObj._obj as JsInvokable;
                  } else {
                    func = _jsToDart(ctx, (pdata + 3).value) as JsInvokable;
                    ownedFunc = func;
                  }
                  final argvBase = (pdata + 2).value.address;
                  for (var i = 0; i < argc; ++i) {
                    pargs[i] = _readHostArg(ctx, opaque, recs, i, argvBase);
                  }
                  final needsThis = switch (func) {
                    _DartFunction(:final _passThis) => _passThis,
                    _IsolateFunction(:final _passThis) => _passThis,
                    _ => true,
                  };
                  if (needsThis) {
                    thisVal = _jsToDart(ctx, (pdata + 0).value);
                  }
                } catch (_) {
                  ownedFunc?.free();
                  JsRef.freeRecursive(pargs);
                  JsRef.freeRecursive(thisVal);
                  rethrow;
                }
                final retSlot = (pdata + 6).value;
                if (func is _DartFunction) {
                  try {
                    final result = func._invokeRaw(pargs, thisVal);
                    if (retSlot.address != 0 && _isFastHostReturn(result)) {
                      return _writeFastHostReturn(ctx, retSlot, result);
                    }
                    return _dartToJs(ctx, result);
                  } finally {
                    ownedFunc?.free();
                    JsRef.freeRecursive(pargs);
                    JsRef.freeRecursive(thisVal);
                  }
                }
                try {
                  final result = func.invoke(pargs, thisVal);
                  if (retSlot.address != 0 && _isFastHostReturn(result)) {
                    return _writeFastHostReturn(ctx, retSlot, result);
                  }
                  return _dartToJs(ctx, result);
                } finally {
                  ownedFunc?.free();
                }
              case JSChannelType.module:
                if (moduleHandler == null) {
                  throw JsError(
                    'No ModuleHandler',
                    null,
                    JsErrorCode.moduleNotFound,
                    'ModuleError',
                  );
                }
                // Ownership transferred to native js_module_loader (free(str)).
                // Allocate with plugin CRT malloc so Windows cross-CRT free() is safe.
                final source = moduleHandler!(ptr.cast<Utf8>().toDartString());
                final bytes = utf8.encode(source);
                final buf = jsLibcAlloc(bytes.length + 1).cast<Uint8>();
                if (buf.address == 0) throw JsError('Out of memory');
                if (bytes.isNotEmpty) {
                  buf.asTypedList(bytes.length).setAll(0, bytes);
                }
                buf[bytes.length] = 0;
                return buf.cast();
              case JSChannelType.promiseTrack:
                final err = _parseJSException(ctx, ptr);
                if (err is JsError &&
                    err.interruptReason != null &&
                    err.interruptReason != JsInterruptReason.none) {
                  _lastPendingJobError = err;
                }
                if (hostPromiseRejectionHandler != null) {
                  hostPromiseRejectionHandler!(err);
                } else {
                  JsLogger.warning('Unhandled promise rejection', err);
                }
                return nullptr;
            }
            throw JsError('call channel with wrong type');
          } catch (e) {
            if (type == JSChannelType.promiseTrack) {
              try {
                JsLogger.error('Host promise rejection handler error', e);
              } catch (_) {}
              return nullptr;
            }
            if (type == JSChannelType.module) {
              try {
                JsLogger.error('Module handler error', e);
              } catch (_) {}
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
            // Never let a marshaling failure escape Pointer.fromFunction
            // (which aborts the Dart VM): fall back to a plain string throw,
            // or nullptr which native js_channel turns into InternalError.
            try {
              final throwObj = _dartToJs(ctx, e);
              final err = jsThrow(ctx, throwObj);
              jsFreeValue(ctx, throwObj);
              return err;
            } catch (marshalError) {
              try {
                String msg;
                try {
                  msg = e.toString();
                } catch (_) {
                  msg = 'Host callback threw unconvertible ${e.runtimeType}';
                }
                final strObj = jsNewString(
                  ctx,
                  '$msg (error marshaling failed: $marshalError)',
                );
                if (jsIsException(strObj) != 0) {
                  jsFreeValue(ctx, strObj);
                  return nullptr;
                }
                final err = jsThrow(ctx, strObj);
                jsFreeValue(ctx, strObj);
                return err;
              } catch (_) {
                return nullptr;
              }
            }
          }
        },
        _timeoutMs ?? 0,
        _port,
        memoryLimit: resolvedMemoryLimit,
      );
    } catch (e) {
      throw e is JsError ? e : JsError(e);
    }
    final stackSize = this.stackSize;
    if (stackSize > 0) jsSetMaxStackSize(rt, stackSize);
    if (resolvedMemoryLimit > 0) {
      jsSetMemoryLimit(rt, resolvedMemoryLimit);
    }
    final opaque = runtimeOpaques[rt];
    if (_dispatching) {
      opaque?.eventLoopActive = true;
    }
    opaque?.onNativeInterrupt = _onNativeInterrupt;
    _rt = rt;
    _opaque = opaque;
    final Pointer<JSContext> ctx;
    try {
      ctx = jsNewContext(rt);
    } catch (e) {
      _rt = null;
      _opaque = null;
      try {
        jsFreeRuntime(rt);
      } catch (_) {}
      throw e is JsError ? e : JsError(e);
    }
    _ctx = ctx;
    if (_needsInitialization) {
      _needsInitialization = false;
      _runInit();
    } else if (!_initializing) {
      _attachInterruptHandle();
    }
  }

  /// Free Runtime and Context and stop any active [dispatch] loop.
  ///
  /// After [dispose], the engine cannot be reopened. After [close] without
  /// [dispose], the next [eval] recreates the engine cleanly.
  void close() {
    if (_isCallActive) {
      throw StateError('Cannot close QuickJsRuntime while a JS call is active');
    }
    if (_closing) return;
    _closing = true;
    bumpRuntimeLifecycleEpoch(this);
    try {
      stopDispatch();
      try {
        _releaseHostCaches();
      } catch (_) {}
      final rt = _rt;
      if (rt == null) return;
      try {
        _executePendingJob();
      } catch (_) {}
      _freeContext(rt);
      jsInterruptHandleDetach(rt);
      _rt = null;
      _opaque = null;
      _needsInitialization = true;
      jsFreeRuntime(rt);
    } finally {
      _closing = false;
    }
  }

  /// Release Dart-side refs and free the current JSContext, keeping [rt].
  void _freeContext(Pointer<JSRuntime> rt) {
    _registeredBundleModules.clear();
    final ctx = _ctx;
    if (ctx == null) return;
    jsReleaseRuntimeRefs(rt, ctx);
    _ctx = null;
    try {
      jsFreeContext(ctx);
    } catch (_) {}
  }

  /// Drop native heap + channels and re-run initialization (bridges, Web APIs).
  /// Used by `JsRuntimePool` when `JsResetMode.hard`.
  ///
  /// Also stops any active [dispatch] loop (via [close]).
  @override
  void hardReset() {
    if (_disposed) {
      throw StateError('QuickJsRuntime is disposed');
    }
    if (_isCallActive) {
      throw StateError(
        'Cannot hardReset QuickJsRuntime while a JS call is active',
      );
    }
    bumpRuntimeLifecycleEpoch(this);
    try {
      close();
    } catch (_) {}
    clearRuntimeChannelMap(this);
    _engineInstanceId = _newEngineInstanceId();
    _needsInitialization = false;
    _runInit();
  }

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
    if (_isCallActive) {
      throw StateError(
        'Cannot softReset QuickJsRuntime while a JS call is active',
      );
    }
    bumpRuntimeLifecycleEpoch(this);
    _releaseHostCaches();
    clearRuntimeChannelMap(this);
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
    _freeContext(rt);
    jsInterruptHandleDetach(rt);
    final Pointer<JSContext> ctx;
    try {
      ctx = jsNewContext(rt);
    } catch (_) {
      _rt = null;
      _opaque = null;
      _needsInitialization = true;
      try {
        jsFreeRuntime(rt);
      } catch (_) {}
      rethrow;
    }
    _ctx = ctx;
    try {
      runGC();
    } catch (_) {}
    // [_runInit] reinstalls sendMessage and the Web APIs, then re-attaches
    // [interruptHandle] so a triggered handle cannot break internal bootstrap.
    try {
      _runInit();
    } catch (_) {
      try {
        close();
      } catch (_) {}
      rethrow;
    }
  }

  void _maybeDrainJobs() {
    final rt = _rt;
    if (!autoExecutePendingJobs || rt == null || _disposed) return;
    if (jsIsJobPending(rt) == 0) return;
    try {
      executePendingJobs();
    } catch (_) {}
  }

  /// Upper bound of jobs run per dispatch() wake-up, so a self-rescheduling
  /// Promise chain yields back to the Dart event loop between batches.
  static const int _kDispatchJobBatch = 10000;

  void _executePendingJob() {
    final rt = _rt;
    final ctx = _ctx;
    final opaque = _opaque;
    opaque?.drainScheduled = false;
    if (rt == null || ctx == null) return;
    if (opaque != null) opaque.activeCallDepth++;
    try {
      final (_, failed) = jsExecutePendingJobsBatch(rt, _kDispatchJobBatch);
      if (failed) {
        JsLogger.error('Pending JavaScript job failed', _parseJSException(ctx));
      }
      drainFreedDartObjects(rt, opaque);
      // A failing job used to end the drain, stranding every job queued behind
      // it until some unrelated eval/call woke the loop again. Re-arm instead
      // (asynchronously, so a permanently failing queue cannot spin).
      wakeEventLoop(opaque, hasNativeWork(rt, opaque));
    } finally {
      if (opaque != null) opaque.activeCallDepth--;
    }
  }

  /// Stops an active [dispatch] event loop cleanly without disposing the
  /// runtime.
  ///
  /// Closing the underlying event-loop port allows the `Future` returned by
  /// [dispatch] to complete and lets the isolate exit when idle. Subsequent
  /// [eval] calls continue working normally, and calling [dispatch] again
  /// starts a fresh loop.
  void stopDispatch() {
    _dispatching = false;
    final rt = _rt;
    if (rt != null) {
      final opaque = runtimeOpaques[rt];
      if (opaque != null) {
        opaque.eventLoopActive = false;
        opaque.drainScheduled = false;
        opaque.port = null;
      }
    }
    final port = _port;
    _port = null;
    if (port != null) {
      try {
        port.close();
      } catch (_) {}
    }
  }

  /// Dispatches the JavaScript event loop until [stopDispatch], [close],
  /// [hardReset], or [dispose] is called.
  ///
  /// Only one [dispatch] loop may run at a time on a runtime instance; calling
  /// [dispatch] while another loop is already active throws [StateError]
  /// without disturbing the running loop. Call [stopDispatch] first to restart
  /// the loop.
  Future<void> dispatch() async {
    if (_disposed) return;
    if (_dispatching) {
      throw StateError(
        'QuickJsRuntime.dispatch() is already running; call stopDispatch() first.',
      );
    }
    final port = _ensurePort();
    _dispatching = true;
    final rt = _rt;
    final opaque = rt == null ? null : runtimeOpaques[rt];
    if (opaque != null) {
      opaque.port = port;
      opaque.eventLoopActive = true;
      opaque.drainScheduled = false;
      // Pick up work queued before the loop started.
      wakeEventLoop(opaque, hasNativeWork(rt!, opaque));
    }
    try {
      await for (final _ in port) {
        _executePendingJob();
      }
    } finally {
      if (identical(_port, port)) {
        _dispatching = false;
        _port = null;
        final currentRt = _rt;
        final currentOpaque = currentRt == null
            ? null
            : runtimeOpaques[currentRt];
        if (currentOpaque != null && identical(currentOpaque.port, port)) {
          currentOpaque.eventLoopActive = false;
          currentOpaque.drainScheduled = false;
          currentOpaque.port = null;
        }
        try {
          port.close();
        } catch (_) {}
      }
    }
  }

  @override
  void runGC() {
    final rt = _rt;
    if (rt == null || _disposed) return;
    jsRunGC(rt);
    drainFreedDartObjects(rt, _opaque);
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

  Object? _createWebNatives() {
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
      final rt = _rt;
      if (rt != null) drainFreedDartObjects(rt, _opaque);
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
    final rt = _rt!;
    final opaque = _opaque;
    if (opaque != null) opaque.activeCallDepth++;
    try {
      final frame = acquireFastBridgeFrame();
      try {
        final (inputLen, filenamePtr) = _writeEvalInputToFrame(
          frame,
          code,
          sourceUrl,
        );
        jsEvalFast(
          ctx,
          frame.argPtr.cast<Utf8>(),
          inputLen,
          filenamePtr,
          rawEvalFlags,
          opaque?.dartObjectClassId ?? 0,
          frame.resPtr,
          kFastResBufBytes,
        );
      } catch (_) {
        releaseFastBridgeFrame();
        rethrow;
      }
      final kind = frame.resHeader[0];
      final hasWireHandles =
          (kind == FastResKind.wireInline || kind == FastResKind.wireAlloc) &&
          frame.resHeader[2] != 0;
      final flags = frame.resHeader[7];
      try {
        final result = _unpackFastResult(ctx, rt, opaque, frame, flags);
        if (autoExecutePendingJobs && !_disposed) {
          if ((flags & 1) != 0 ||
              ((kind == FastResKind.handle || hasWireHandles) &&
                  jsIsJobPending(rt) != 0)) {
            try {
              executePendingJobs();
            } catch (_) {}
          }
        }
        return result;
      } finally {
        // Wake a running dispatch() loop only if work is actually left over
        // (coalesced to one in-flight message), instead of once per eval.
        if (opaque != null && opaque.eventLoopActive && !_disposed) {
          wakeEventLoop(opaque, hasNativeWork(rt, opaque));
        }
      }
    } finally {
      if (opaque != null) opaque.activeCallDepth--;
    }
  }

  /// Evaluates [code] and returns the converted Dart value directly.
  ///
  /// Throws [JsError] on JavaScript syntax/runtime errors, interruptions, or
  /// value conversion errors.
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

  String? _evalJsonString(String code, {String? sourceUrl}) {
    _ensureEngine();
    final ctx = _ctx!;
    final rt = _rt!;
    final opaque = _opaque;
    if (opaque != null) opaque.activeCallDepth++;
    try {
      final frame = acquireFastBridgeFrame();
      try {
        final (inputLen, filenamePtr) = _writeEvalInputToFrame(
          frame,
          code,
          sourceUrl,
        );
        jsEvalJsonFast(
          ctx,
          frame.argPtr.cast<Utf8>(),
          inputLen,
          filenamePtr,
          frame.resPtr,
          kFastResBufBytes,
        );
      } catch (_) {
        releaseFastBridgeFrame();
        rethrow;
      }
      final flags = frame.resHeader[7];
      try {
        final dynamic unpacked = _unpackFastResult(
          ctx,
          rt,
          opaque,
          frame,
          flags,
        );
        if (autoExecutePendingJobs && !_disposed && (flags & 1) != 0) {
          try {
            executePendingJobs();
          } catch (_) {}
        }
        return unpacked is String ? unpacked : null;
      } finally {
        if (opaque != null && opaque.eventLoopActive && !_disposed) {
          wakeEventLoop(opaque, hasNativeWork(rt, opaque));
        }
      }
    } finally {
      if (opaque != null) opaque.activeCallDepth--;
    }
  }

  /// Evaluates [code] and returns the result decoded via native `JSON.stringify`
  /// plus Dart `jsonDecode`.
  ///
  /// On [QuickJsRuntime], direct [eval] (which uses the single-FFI binary wire
  /// codec since `2.1.0`) is typically faster for large arrays and nested
  /// objects. Prefer `evalJson` / `evalJsonBatch` when you specifically need
  /// JSON-normalized semantics, batched expression evaluation, or single-string
  /// transfer across isolates on `JsIsolateRuntime`.
  ///
  /// The result must be JSON-serializable: functions / `undefined` decode to
  /// `null`, Promises serialize as empty objects (`{}`), and cyclic references
  /// throw [JsError] (matching `JSON.stringify`).
  @override
  dynamic evalJson(String code, {String? sourceUrl}) {
    final jsonStr = _evalJsonString(code, sourceUrl: sourceUrl);
    return jsonStr == null ? null : jsonDecode(jsonStr);
  }

  Pointer<JSValue> _evalBytecodeNative(
    Pointer<JSContext> ctx,
    Uint8List bytecode,
  ) {
    final (pointer, mustFree) = copyBytesToNativeScratch(bytecode);
    try {
      return evaluateBytecodeFn(ctx, bytecode.length, pointer);
    } finally {
      releaseNativeScratch(pointer, mustFree);
    }
  }

  /// Evaluates precompiled QuickJS [bytecode] directly, returning the
  /// converted Dart value and throwing [JsError] on failure.
  @override
  dynamic evalBytecode(Uint8List bytecode) {
    _ensureEngine();
    final ctx = _ctx!;
    final rt = _rt!;
    final opaque = _opaque;
    if (opaque != null) opaque.activeCallDepth++;
    try {
      final value = _evalBytecodeNative(ctx, bytecode);
      if (value.address == 0 || jsIsException(value) != 0) {
        if (value.address != 0) jsFreeValue(ctx, value);
        throw _parseJSException(ctx);
      }
      return _unwrapEvalValue(ctx, value);
    } finally {
      try {
        if (opaque != null && opaque.eventLoopActive && !_disposed) {
          wakeEventLoop(opaque, hasNativeWork(rt, opaque));
        }
      } finally {
        if (opaque != null) opaque.activeCallDepth--;
      }
    }
  }

  /// Register module [bytecode] in the current context without running it.
  /// See [JsRuntime.registerModuleBytecode].
  @override
  void registerModuleBytecode(Uint8List bytecode, {bool resolve = false}) {
    _ensureEngine();
    final ctx = _ctx!;
    final opaque = _opaque;
    if (opaque != null) opaque.activeCallDepth++;
    try {
      final (pointer, mustFree) = copyBytesToNativeScratch(bytecode);
      final int status;
      try {
        status = readModuleBytecodeFn(
          ctx,
          bytecode.length,
          pointer,
          resolve ? 1 : 0,
        );
      } finally {
        releaseNativeScratch(pointer, mustFree);
      }
      if (status != 0) throw _parseJSException(ctx);
    } finally {
      if (opaque != null) opaque.activeCallDepth--;
    }
  }

  @override
  Uint8List compile(
    String code,
    String fileName, {
    bool stripSource = false,
    bool asModule = false,
  }) {
    _ensureEngine();
    final ctx = _ctx!;
    final rt = _rt!;
    final opaque = _opaque;
    if (opaque != null) opaque.activeCallDepth++;
    Pointer<Uint8>? scriptPtr;
    Pointer<Char>? fileNamePtr;
    Pointer<IntPtr>? lengthPtr;
    Pointer<Uint8> value = nullptr;
    try {
      final scriptBytes = utf8.encode(code);
      scriptPtr = malloc<Uint8>(
        scriptBytes.isEmpty ? 1 : scriptBytes.length + 1,
      );
      if (scriptBytes.isNotEmpty) {
        scriptPtr.asTypedList(scriptBytes.length).setAll(0, scriptBytes);
      }
      scriptPtr[scriptBytes.length] = 0;
      fileNamePtr = fileName.toNativeUtf8().cast<Char>();
      lengthPtr = calloc<IntPtr>();
      final stripInfo = jsGetStripInfo(rt);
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
      if (scriptPtr != null) malloc.free(scriptPtr);
      if (fileNamePtr != null) calloc.free(fileNamePtr);
      if (lengthPtr != null) calloc.free(lengthPtr);
      if (opaque != null) opaque.activeCallDepth--;
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    if (_isCallActive) {
      throw StateError(
        'Cannot dispose QuickJsRuntime while a JS call is active',
      );
    }
    _disposed = true;
    bumpRuntimeLifecycleEpoch(this);
    clearRuntimeChannelMap(this);
    stopDispatch();
    try {
      close();
    } catch (e) {
      JsLogger.error('QuickJS dispose failed', e);
    }
  }

  @override
  int executePendingJob() {
    final rt = _rt;
    if (rt == null) return 0;
    final opaque = _opaque;
    if (opaque != null) opaque.activeCallDepth++;
    try {
      final err = jsExecutePendingJob(rt);
      if (err < 0 && _ctx != null) {
        JsLogger.error(
          'Pending JavaScript job failed',
          _parseJSException(_ctx!),
        );
      }
      drainFreedDartObjects(rt, opaque);
      return err;
    } finally {
      if (opaque != null) opaque.activeCallDepth--;
    }
  }

  /// Batched override: runs the jobs in native chunks (one FFI transition and
  /// one accounting window per chunk instead of per job) with the same
  /// observable semantics as the per-job loop in [JsRuntime]: stops at the
  /// first failing job (logged, not counted) and returns the number of jobs
  /// that completed.
  @override
  int executePendingJobs({int maxJobs = 10000}) {
    _lastPendingJobError = null;
    final rt = _rt;
    if (rt == null || maxJobs <= 0) return 0;
    final opaque = _opaque;
    if (opaque != null) opaque.activeCallDepth++;
    try {
      final (n, failed) = jsExecutePendingJobsBatch(rt, maxJobs);
      if (failed && _ctx != null) {
        final err = _parseJSException(_ctx!);
        if (err is JsError) {
          _lastPendingJobError = err;
        }
        JsLogger.error('Pending JavaScript job failed', err);
      }
      drainFreedDartObjects(rt, opaque);
      return n;
    } finally {
      if (opaque != null) opaque.activeCallDepth--;
    }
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

  JsError? _consumeLastPendingJobError() {
    final err = _lastPendingJobError;
    _lastPendingJobError = null;
    return err;
  }

  /// Internal helper exposed to `lib/src/web` (not exported by the package root).
  static JsError? consumeLastPendingJobError(QuickJsRuntime runtime) =>
      runtime._consumeLastPendingJobError();

  @override
  String get engineInstanceId => _engineInstanceId;

  /// Internal helper used by [JsIsolateRuntime] to cancel pending Web API
  /// timers and host tasks immediately on out-of-band cancellation.
  void _cancelHostWork() {
    try {
      _releaseHostCaches();
    } catch (_) {}
  }

  void _setGlobalProperty(String name, dynamic value) {
    _ensureEngine();
    final ctx = _ctx!;
    final opaque = _opaque;
    if (opaque != null) opaque.activeCallDepth++;
    try {
      final jsVal = _dartToJs(ctx, value);
      if (jsSetGlobalProperty(ctx, name, jsVal) < 0) {
        throw _parseJSException(ctx);
      }
    } finally {
      if (opaque != null) opaque.activeCallDepth--;
    }
  }

  void _initChannelFunctions() {
    clearRuntimeChannelMap(this);
    _ensureEngine();
    final ctx = _ctx!;
    final jsSendMessage = _dartToJs(ctx, (String channelName, dynamic message) {
      final channelFunctions = runtimeChannelMap(this);

      if (!channelFunctions.containsKey(channelName)) {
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
    });
    if (jsSetGlobalProperty(ctx, 'sendMessage', jsSendMessage) < 0) {
      throw _parseJSException(ctx);
    }
  }

  @override
  bool onMessage(String channelName, dynamic Function(dynamic args) fn) {
    final channelFunctionCallbacks = runtimeChannelMap(this);

    if (channelFunctionCallbacks.containsKey(channelName)) return false;

    channelFunctionCallbacks[channelName] = fn;
    return true;
  }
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
  ///
  /// Lazily creates a port on first access, returns a fresh port after
  /// [QuickJsRuntime.stopDispatch] / [QuickJsRuntime.close] /
  /// [QuickJsRuntime.hardReset], and throws [StateError] after
  /// [QuickJsRuntime.dispose].
  @visibleForTesting
  ReceivePort get debugEventLoopPort => _ensurePort();

  /// Evaluates [code] with raw QuickJS `JS_EVAL_*` bitmask flags.
  dynamic evalRaw(
    String code, {
    String? sourceUrl,
    required int rawEvalFlags,
  }) => _evalRaw(code, sourceUrl: sourceUrl, rawEvalFlags: rawEvalFlags);
}
