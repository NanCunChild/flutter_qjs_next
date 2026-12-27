part of 'quickjs_runtime.dart';

/// Returns true iff [typeStr] (a Dart `Function.runtimeType.toString()`)
/// declares an outer named parameter literally named `thisVal` (ignoring
/// substrings like `thisValue` and nested callback parameter lists).
bool _hasNamedThisValParam(String typeStr) {
  final openParen = typeStr.indexOf('(');
  if (openParen < 0) return false;
  var parenDepth = 0;
  var braceStart = -1;
  var braceEnd = -1;
  for (var i = openParen; i < typeStr.length; i++) {
    final c = typeStr.codeUnitAt(i);
    if (c == 0x28 /* '(' */ ) {
      parenDepth++;
    } else if (c == 0x29 /* ')' */ ) {
      parenDepth--;
      if (parenDepth == 0) break;
    } else if (c == 0x7B /* '{' */ && parenDepth == 1 && braceStart < 0) {
      braceStart = i + 1;
    } else if (c == 0x7D /* '}' */ && parenDepth == 1 && braceStart >= 0) {
      braceEnd = i;
      break;
    }
  }
  if (braceStart < 0 || braceEnd <= braceStart) return false;
  // Strip any nested parenthesized/angled/braced type expressions inside the
  // outer named parameter block so nested callback signatures like
  // `void Function({dynamic thisVal}) cb` cannot false-match.
  final topLevel = StringBuffer();
  var depth = 0;
  for (var i = braceStart; i < braceEnd; i++) {
    final c = typeStr.codeUnitAt(i);
    if (c == 0x28 || c == 0x3C || c == 0x7B) {
      depth++;
    } else if (c == 0x29 || c == 0x3E || c == 0x7D) {
      if (depth > 0) depth--;
    } else if (depth == 0) {
      topLevel.writeCharCode(c);
    }
  }
  return RegExp(r'\bthisVal\b').hasMatch(topLevel.toString());
}

/// Callable handle to a JavaScript or Dart function across the QuickJS bridge.
abstract class JsInvokable extends JsRef {
  dynamic invoke(List<dynamic> args, [dynamic thisVal]);

  /// Decrements this reference count by one, releasing the underlying native
  /// handle once the count drops below zero (alias of [free]).
  ///
  /// If [dup] was called to retain an additional reference, call [dispose] or
  /// [free] once per matching retention.
  void dispose() => free();

  static dynamic _wrap(dynamic func) {
    return func is JsInvokable
        ? func
        : func is Function
        ? _DartFunction(func)
        : func;
  }
}

class _DartFunction extends JsInvokable {
  final Function _func;
  _DartFunction(this._func);

  /// Whether [_func] takes an outer named `thisVal` parameter (computed once).
  late final bool _passThis = _hasNamedThisValParam(
    _func.runtimeType.toString(),
  );

  dynamic _invokeRaw(List<dynamic> args, [dynamic thisVal]) {
    // Dynamic closure calls for common arities avoid Function.apply's
    // per-call argument-array / descriptor construction; semantics (arity
    // and type errors) are the same as Function.apply.
    final dynamic f = _func;
    if (!_passThis) {
      switch (args.length) {
        case 0:
          return f();
        case 1:
          return f(args[0]);
        case 2:
          return f(args[0], args[1]);
        case 3:
          return f(args[0], args[1], args[2]);
        case 4:
          return f(args[0], args[1], args[2], args[3]);
      }
      return Function.apply(_func, args);
    }
    switch (args.length) {
      case 0:
        return f(thisVal: thisVal);
      case 1:
        return f(args[0], thisVal: thisVal);
      case 2:
        return f(args[0], args[1], thisVal: thisVal);
    }
    return Function.apply(_func, args, {#thisVal: thisVal});
  }

  @override
  dynamic invoke(List<dynamic> args, [dynamic thisVal]) {
    try {
      return _invokeRaw(args, thisVal);
    } finally {
      // Release even when the host function throws.
      JsRef.freeRecursive(args);
      JsRef.freeRecursive(thisVal);
    }
  }

  @override
  String toString() {
    return _func.toString();
  }

  @override
  void destroy() {}
}

/// Tracks a Dart object exposed to QuickJS until QuickJS releases it.
class _DartObject extends JsRef {
  Object? _obj;
  Pointer<JSContext>? _ctx;
  RuntimeOpaque? _opaque;
  _DartObject(Pointer<JSContext> ctx, dynamic obj) {
    _ctx = ctx;
    _obj = obj;
    if (obj is JsRef) obj.dup();
    final op = runtimeOpaqueForContext(ctx);
    _opaque = op;
    op?.addRef(this);
  }

  static _DartObject? fromAddress(Pointer<JSRuntime> rt, int val) {
    final ref = runtimeOpaques[rt]?.refById(val);
    return ref is _DartObject ? ref : null;
  }

  @override
  String toString() {
    if (_ctx == null) return "DartObject(released)";
    return _obj.toString();
  }

  @override
  void destroy() {
    final ctx = _ctx;
    final obj = _obj;
    final op = _opaque;
    _ctx = null;
    _obj = null;
    _opaque = null;
    if (ctx == null) return;
    (op ?? runtimeOpaqueForContext(ctx))?.removeRef(this);
    if (obj is JsRef) obj.free();
  }
}

/// Standard machine-readable error codes populated on [JsError.code].
abstract final class JsErrorCode {
  static const String cancelled = 'cancelled';
  static const String moduleNotFound = 'module_not_found';
  static const String isolateExited = 'isolate_exited';
  static const String isolateSpawnFailed = 'isolate_spawn_failed';
  static const String isolateInitFailed = 'isolate_init_failed';
  static const String isolateError = 'isolate_error';
}

/// Immutable JavaScript exception wrapper implementing [Exception].
final class JsError extends _IsolateEncodable implements Exception {
  final String message;
  final String stack;

  /// Optional stable machine-readable error code (for example
  /// [JsErrorCode.moduleNotFound] or a host-defined value).
  final String? code;

  /// Optional error category / name (for example `ModuleError` or
  /// `CancellationError`).
  final String? category;

  /// Set when execution stopped because a native interrupt fired.
  final JsInterruptReason? interruptReason;

  JsError._raw(
    this.message,
    this.stack,
    this.code,
    this.category,
    this.interruptReason,
  );

  factory JsError(
    Object? message, [
    Object? stack,
    String? code,
    String? category,
    JsInterruptReason? interruptReason,
  ]) {
    if (message is JsError) {
      return JsError._raw(
        message.message,
        message.stack,
        code ?? message.code,
        category ?? message.category,
        interruptReason ?? message.interruptReason,
      );
    }
    return JsError._raw(
      message.toString(),
      (stack ?? StackTrace.current).toString(),
      code,
      category,
      interruptReason,
    );
  }

  /// Creates a structured [JsError] with named fields.
  factory JsError.structured({
    required String message,
    String? stack,
    String? code,
    String? category,
    JsInterruptReason? interruptReason,
  }) => JsError._raw(
    message,
    stack ?? StackTrace.current.toString(),
    code,
    category,
    interruptReason,
  );

  /// Returns a copy of this error with the given fields replaced.
  ///
  /// Set [clearCode], [clearCategory], or [clearInterruptReason] to `true` to
  /// explicitly reset the corresponding nullable field to `null`.
  JsError copyWith({
    String? message,
    String? stack,
    String? code,
    String? category,
    JsInterruptReason? interruptReason,
    bool clearCode = false,
    bool clearCategory = false,
    bool clearInterruptReason = false,
  }) => JsError._raw(
    message ?? this.message,
    stack ?? this.stack,
    clearCode ? null : (code ?? this.code),
    clearCategory ? null : (category ?? this.category),
    clearInterruptReason ? null : (interruptReason ?? this.interruptReason),
  );

  @override
  String toString() {
    return stack.isEmpty ? message : "$message\n$stack";
  }

  static JsError? _decode(Map<dynamic, dynamic> obj) {
    if (obj.containsKey(#jsError)) {
      final rawReason = obj[#jsInterruptReason];
      JsInterruptReason? reason;
      if (rawReason is int &&
          rawReason >= 0 &&
          rawReason < JsInterruptReason.values.length) {
        reason = JsInterruptReason.values[rawReason];
      }
      return JsError(
        obj[#jsError],
        obj[#jsErrorStack],
        obj[#jsErrorCode] as String?,
        obj[#jsErrorCategory] as String?,
        reason,
      );
    }
    return null;
  }

  @override
  Map<dynamic, dynamic> _encode() {
    return {
      #jsError: message,
      #jsErrorStack: stack,
      #jsErrorCode: code,
      #jsErrorCategory: category,
      #jsInterruptReason: interruptReason?.index,
    };
  }
}

/// JS Object reference
/// call [free] to release js object.
class _JSObject extends JsRef {
  Pointer<JSValue>? _val;
  Pointer<JSContext>? _ctx;
  Pointer<JSRuntime>? _rt;
  RuntimeOpaque? _opaque;

  /// Create
  _JSObject(Pointer<JSContext> ctx, Pointer<JSValue> val) {
    _ctx = ctx;
    final rt = jsGetRuntime(ctx);
    _rt = rt;
    final opaque = runtimeOpaques[rt];
    _opaque = opaque;
    _val = jsDupValue(ctx, val);
    opaque?.addRef(this);
  }

  @override
  void destroy() {
    final ctx = _ctx;
    final val = _val;
    final opaque = _opaque;
    _val = null;
    _ctx = null;
    _rt = null;
    _opaque = null;
    if (ctx == null || val == null) return;
    opaque?.removeRef(this);
    jsFreeValue(ctx, val);
  }

  @override
  String toString() {
    final ctx = _ctx;
    final val = _val;
    if (ctx == null || val == null) return "JSObject(released)";
    final opaque = _opaque;
    if (opaque != null) opaque.activeCallDepth++;
    try {
      return jsToCString(ctx, val);
    } finally {
      if (opaque != null) opaque.activeCallDepth--;
    }
  }
}

/// JS function wrapper
class _JSFunction extends _JSObject implements JsInvokable, _IsolateEncodable {
  _JSFunction(super.ctx, super.val);

  @override
  void dispose() => free();

  @override
  dynamic invoke(List<dynamic> args, [dynamic thisVal]) {
    final ctx = _ctx;
    final val = _val;
    final rt = _rt;
    if (ctx == null || val == null || rt == null) {
      throw JsError("InternalError: JSValue released");
    }
    final opaque = _opaque;
    final scrub = opaque?.scrubMemoryOnFree ?? false;
    if (opaque != null) opaque.activeCallDepth++;
    var freedTemp = false;
    try {
      final frame = acquireFastBridgeFrame();
      final tempHandles = frame.tempHandles;
      final ownedBuffers = frame.ownedBuffers;
      final ownedBufferLengths = frame.ownedBufferLengths;
      final pooledBuffers = frame.pooledBuffers;
      Pointer<JSValue>? tempThis;
      var calledNative = false;
      var argUsed = 0;
      frame.encodedBinaryBytes = 0;
      try {
        var offset = 0;
        final argc = args.length;
        for (var i = 0; i < argc; i++) {
          offset = _encodeFastArg(ctx, frame, offset, args[i]);
        }
        argUsed = offset;
        final Pointer<JSValue> thisPtr;
        if (thisVal == null) {
          thisPtr = nullptr;
        } else if (thisVal is _JSObject) {
          final h = thisVal._val;
          if (h == null) throw JsError("InternalError: JSValue released");
          if (thisVal._ctx != ctx) {
            throw JsError(
              'TypeError: JsRef belongs to a different QuickJsRuntime',
            );
          }
          thisPtr = h;
        } else {
          tempThis = _dartToJs(ctx, thisVal);
          thisPtr = tempThis;
        }
        // Re-read `_val` after argument / `thisVal` encoding in case a
        // fallback `_dartToJs` trap disposed this function handle.
        final liveVal = _val;
        if (liveVal == null) {
          throw JsError("InternalError: JSValue released");
        }
        calledNative = true;
        jsCallFast(
          ctx,
          liveVal,
          thisPtr,
          frame.argPtr,
          offset,
          argc,
          opaque?.dartObjectClassId ?? 0,
          frame.resPtr,
          kFastResBufBytes,
        );
      } catch (_) {
        if (!calledNative) {
          if (ownedBuffers.isNotEmpty) {
            for (var i = 0; i < ownedBuffers.length; i++) {
              if (scrub && i < ownedBufferLengths.length) {
                final len = ownedBufferLengths[i];
                if (len > 0) {
                  jsSecureZero(ownedBuffers[i].cast<Void>(), len);
                }
              }
              jsFreeBuffer(ownedBuffers[i]);
            }
          }
          if (pooledBuffers.isNotEmpty) {
            for (var i = 0; i < pooledBuffers.length; i++) {
              jsFreePooledBuffer(pooledBuffers[i]);
            }
          }
        }
        ownedBuffers.clear();
        ownedBufferLengths.clear();
        pooledBuffers.clear();
        if (scrub && argUsed > 0) {
          frame.scrubArgPrefix(argUsed);
        }
        if (tempThis != null) {
          jsFreeValue(ctx, tempThis);
          tempThis = null;
          freedTemp = true;
        }
        if (tempHandles.isNotEmpty) {
          for (var i = 0; i < tempHandles.length; i++) {
            jsFreeValue(ctx, tempHandles[i]);
          }
          tempHandles.clear();
          freedTemp = true;
        }
        releaseFastBridgeFrame();
        rethrow;
      } finally {
        frame.encodedBinaryBytes = 0;
        ownedBuffers.clear();
        ownedBufferLengths.clear();
        pooledBuffers.clear();
        if (scrub && argUsed > 0) {
          frame.scrubArgPrefix(argUsed);
        }
        if (tempThis != null) {
          jsFreeValue(ctx, tempThis);
          tempThis = null;
          freedTemp = true;
        }
        if (tempHandles.isNotEmpty) {
          for (var i = 0; i < tempHandles.length; i++) {
            jsFreeValue(ctx, tempHandles[i]);
          }
          tempHandles.clear();
          freedTemp = true;
        }
      }
      final flags = frame.resHeader[7];
      return _unpackFastResult(ctx, rt, opaque, frame, flags);
    } finally {
      try {
        if (freedTemp) {
          drainFreedDartObjects(rt, opaque);
        }
        if (opaque != null && opaque.eventLoopActive) {
          // Coalesced wake-up, only when jobs / deferred finalizers are queued.
          wakeEventLoop(opaque, hasNativeWork(rt, opaque));
        }
      } finally {
        if (opaque != null) opaque.activeCallDepth--;
      }
    }
  }

  Pointer<JSValue> _invoke(List<dynamic> args, [dynamic thisVal]) {
    final ctx = _ctx;
    final val = _val;
    if (ctx == null || val == null) {
      throw JsError("InternalError: JSValue released");
    }
    final opaque = _opaque;
    if (opaque != null) opaque.activeCallDepth++;
    final fnDup = jsDupValue(ctx, val);
    final jsArgs = <Pointer<JSValue>>[];
    Pointer<JSValue>? jsThis;
    try {
      for (final arg in args) {
        jsArgs.add(_dartToJs(ctx, arg));
      }
      jsThis = _dartToJs(ctx, thisVal);
      return jsCall(ctx, fnDup, jsThis, jsArgs);
    } finally {
      if (jsThis != null) jsFreeValue(ctx, jsThis);
      for (final jsArg in jsArgs) {
        jsFreeValue(ctx, jsArg);
      }
      jsFreeValue(ctx, fnDup);
      if (opaque != null) opaque.activeCallDepth--;
    }
  }

  @override
  Map<dynamic, dynamic> _encode() {
    return _IsolateFunction._new(this)._encode();
  }
}
