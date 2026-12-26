/*
 * @Description: wrapper
 * @Author: ekibun
 * @Date: 2020-09-19 22:07:47
 * @LastEditors: ekibun
 * @LastEditTime: 2020-12-02 11:14:03
 */
part of 'quickjs_runtime.dart';

JsError _normalizeJsError(JsError error, {JsInterruptReason? reason}) {
  var nextReason = error.interruptReason;
  if (reason != null && reason != JsInterruptReason.none) {
    nextReason ??= reason;
  }
  final message = error.message;
  if (nextReason == null) {
    if (message.contains('InternalError: out of memory')) {
      nextReason = JsInterruptReason.memoryLimit;
    } else if (message.contains('InternalError: stack overflow')) {
      nextReason = JsInterruptReason.stack;
    }
  }
  var nextCode = error.code;
  var nextCategory = error.category;
  if (nextCode == null &&
      (message.contains('could not load module') ||
          message.contains('Module Not found'))) {
    nextCode = JsErrorCode.moduleNotFound;
    nextCategory ??= 'ModuleError';
  }
  if (nextReason != error.interruptReason ||
      nextCode != error.code ||
      nextCategory != error.category) {
    return error.copyWith(
      code: nextCode,
      category: nextCategory,
      interruptReason: nextReason,
    );
  }
  return error;
}

dynamic _parseJSException(Pointer<JSContext> ctx, [Pointer<JSValue>? perr]) {
  final e = perr ?? jsGetException(ctx);
  dynamic err;
  try {
    err = _jsToDart(ctx, e);
  } catch (exception) {
    err = exception;
  }
  if (perr == null) jsFreeValue(ctx, e);
  // A failing native call does not always leave an exception behind. Callers
  // `throw` this, so returning null would surface as a TypeError with no clue
  // about what actually failed.
  err ??= JsError('QuickJS reported a failure without an exception');
  JsError jsErr = err is JsError ? err : JsError(err);
  final runtimeReason = jsTakeRuntimeInterruptReason(jsGetRuntime(ctx));
  jsErr = _normalizeJsError(jsErr, reason: runtimeReason);
  final effectiveReason = runtimeReason != JsInterruptReason.none
      ? runtimeReason
      : jsErr.interruptReason;
  if (effectiveReason != null && effectiveReason != JsInterruptReason.none) {
    runtimeOpaqueForContext(ctx)?.onNativeInterrupt?.call(effectiveReason);
  }
  return jsErr;
}

String? _readOptionalStringProperty(
  Pointer<JSContext> ctx,
  Pointer<JSValue> obj,
  String name,
) {
  final prop = _jsGetPropertyValue(ctx, obj, name);
  try {
    final tag = jsValueGetTag(prop);
    if (tag == JSTag.UNDEFINED || tag == JSTag.NULL) return null;
    if (tag != JSTag.STRING && tag != JSTag.STRING_ROPE) return null;
    return jsReadRawString(ctx, prop);
  } finally {
    jsFreeValue(ctx, prop);
  }
}

void _definePropertyValue(
  Pointer<JSContext> ctx,
  Pointer<JSValue> obj,
  dynamic key,
  dynamic val, {
  Map<dynamic, Pointer<JSValue>>? cache,
}) {
  final jsAtomVal = _dartToJs(ctx, key, cache: cache);
  var jsAtom = 0;
  try {
    jsAtom = jsValueToAtom(ctx, jsAtomVal);
    final jsVal = _dartToJs(ctx, val, cache: cache);
    jsDefinePropertyValue(ctx, obj, jsAtom, jsVal, JSProp.C_W_E);
  } finally {
    if (jsAtom != 0) jsFreeAtom(ctx, jsAtom);
    jsFreeValue(ctx, jsAtomVal);
  }
}

Pointer<JSValue> _jsGetPropertyValue(
  Pointer<JSContext> ctx,
  Pointer<JSValue> obj,
  dynamic key, {
  Map<dynamic, Pointer<JSValue>>? cache,
}) {
  final jsAtomVal = _dartToJs(ctx, key, cache: cache);
  final jsAtom = jsValueToAtom(ctx, jsAtomVal);
  final jsProp = jsGetProperty(ctx, obj, jsAtom);
  jsFreeAtom(ctx, jsAtom);
  jsFreeValue(ctx, jsAtomVal);
  return jsProp;
}

JsTypedArrayKind? _typedDataKind(TypedData val) {
  if (val is Uint8List) return JsTypedArrayKind.uint8;
  if (val is Int8List) return JsTypedArrayKind.int8;
  if (val is Uint8ClampedList) return JsTypedArrayKind.uint8Clamped;
  if (val is Int16List) return JsTypedArrayKind.int16;
  if (val is Uint16List) return JsTypedArrayKind.uint16;
  if (val is Int32List) return JsTypedArrayKind.int32;
  if (val is Uint32List) return JsTypedArrayKind.uint32;
  if (val is Int64List) return JsTypedArrayKind.bigInt64;
  if (val is Uint64List) return JsTypedArrayKind.bigUint64;
  if (val is Float32List) return JsTypedArrayKind.float32;
  if (val is Float64List) return JsTypedArrayKind.float64;
  return null;
}

/// Fast path: copy a Dart [TypedData] view directly into a JS TypedArray via a
/// single memcpy, bypassing per-element marshaling. Returns null for typed data
/// kinds without a matching JS TypedArray (falls back to the generic path).
Pointer<JSValue>? _typedDataToJs(Pointer<JSContext> ctx, TypedData val) {
  final kind = _typedDataKind(val);
  if (kind == null) return null;
  final byteLength = val.lengthInBytes;
  _checkBridgeBufferLimit(ctx, byteLength);
  final ptr = jsAllocBuffer(byteLength);
  if (ptr.address == 0) throw JsError('Out of memory');
  try {
    final Uint8List bytes = val is Uint8List
        ? val
        : val.buffer.asUint8List(val.offsetInBytes, byteLength);
    jsBridgeStatsRecordCopy(byteLength);
    if (byteLength > 0) {
      ptr.asTypedList(byteLength).setAll(0, bytes);
    }
  } catch (_) {
    jsFreeBuffer(ptr);
    rethrow;
  }
  return jsNewTypedArrayOwned(
    ctx,
    ptr,
    byteLength,
    jsTypedArrayKindNativeValue(kind),
  );
}

/// Byte threshold at or above which JS → Dart binary copies allocate a
/// Dart-GC-managed external buffer (`malloc` + `malloc.nativeFree`) and copy
/// directly via native [jsMemcpy], avoiding Dart old-space zero-fill and
/// page-fault overhead while remaining 100% Dart-owned and Isolate-sendable.
///
/// Smaller payloads stay on Dart's fast bump-pointer new-space nursery.
const int _kExternalCopyThreshold = 16 * 1024;

/// Copies [byteLength] native bytes from [data] into a Dart-owned [Uint8List].
Uint8List _copyNativeBytesToDart(Pointer<Uint8> data, int byteLength) {
  if (byteLength >= _kExternalCopyThreshold) {
    final dst = malloc<Uint8>(byteLength);
    try {
      jsMemcpy(dst, data, byteLength);
      return dst.asTypedList(byteLength, finalizer: malloc.nativeFree);
    } catch (_) {
      malloc.free(dst);
      rethrow;
    }
  }
  final copy = Uint8List(byteLength);
  if (byteLength > 0) {
    copy.setRange(0, byteLength, data.asTypedList(byteLength));
  }
  return copy;
}

/// Wraps a Dart-owned byte copy in the typed view matching QuickJS [type].
TypedData _wrapCopiedBytesAsTypedData(Uint8List copy, int type) {
  final bd = copy.buffer;
  switch (jsTypedArrayKindFromNative(type)) {
    case JsTypedArrayKind.int8:
      return bd.asInt8List();
    case JsTypedArrayKind.uint8:
      return copy;
    case JsTypedArrayKind.uint8Clamped:
      // Reuse the copied buffer; fromList would copy it a second time.
      return bd.asUint8ClampedList();
    case JsTypedArrayKind.int16:
      return bd.asInt16List();
    case JsTypedArrayKind.uint16:
      return bd.asUint16List();
    case JsTypedArrayKind.int32:
      return bd.asInt32List();
    case JsTypedArrayKind.uint32:
      return bd.asUint32List();
    case JsTypedArrayKind.bigInt64:
      return bd.asInt64List();
    case JsTypedArrayKind.bigUint64:
      return bd.asUint64List();
    case JsTypedArrayKind.float32:
      return bd.asFloat32List();
    case JsTypedArrayKind.float64:
      return bd.asFloat64List();
    case JsTypedArrayKind.float16:
    case null:
      return copy;
  }
}

void _checkBridgeBufferLimit(
  Pointer<JSContext> ctx,
  int byteLength, [
  RuntimeOpaque? opaque,
]) {
  final limit = (opaque ?? runtimeOpaqueForContext(ctx))?.memoryLimit;
  if (limit == null || limit <= 0) return;
  if (byteLength > limit) {
    throw JsError(
      'Bridge buffer exceeds the runtime memory limit',
      null,
      null,
      'InternalError',
      JsInterruptReason.memoryLimit,
    );
  }
  if (byteLength > 0) {
    final rt = jsGetRuntime(ctx);
    if (jsRuntimeTrackedBytes(rt) + byteLength > limit) {
      jsRunGC(rt);
      if (jsRuntimeTrackedBytes(rt) + byteLength > limit) {
        throw JsError(
          'Bridge buffer exceeds the runtime memory limit',
          null,
          null,
          'InternalError',
          JsInterruptReason.memoryLimit,
        );
      }
    }
  }
}

Pointer<JSValue> _dartToJs(
  Pointer<JSContext> ctx,
  dynamic val, {
  Map<dynamic, Pointer<JSValue>>? cache,
}) {
  if (val == null) return jsUNDEFINED();
  // Check JsError before Error/Exception: JsError implements Exception and
  // would otherwise recurse infinitely.
  if (val is JsError) {
    final ret = jsNewError(ctx);
    _definePropertyValue(ctx, ret, "name", val.category ?? "Error");
    _definePropertyValue(ctx, ret, "message", val.message);
    _definePropertyValue(ctx, ret, "stack", val.stack);
    if (val.code != null) {
      _definePropertyValue(ctx, ret, "code", val.code!);
    }
    if (val.category != null) {
      _definePropertyValue(ctx, ret, "category", val.category!);
    }
    final reason = val.interruptReason;
    if (reason != null && reason != JsInterruptReason.none) {
      _definePropertyValue(ctx, ret, "interruptReason", reason.name);
    }
    return ret;
  }
  if (val is Error) return _dartToJs(ctx, JsError(val, val.stackTrace));
  if (val is Exception) return _dartToJs(ctx, JsError(val));
  if (val is _JSObject) {
    final handle = val._val;
    if (handle == null) throw JsError('InternalError: JSValue released');
    if (val._ctx != ctx) {
      throw JsError('TypeError: JsRef belongs to a different QuickJsRuntime');
    }
    return jsDupValue(ctx, handle);
  }
  if (val is Future) {
    final resolvingFunc = calloc<Uint8>(sizeOfJSValue * 2).cast<JSValue>();
    final resolvingFunc2 = Pointer<JSValue>.fromAddress(
      resolvingFunc.address + sizeOfJSValue,
    );
    Pointer<JSValue>? ret;
    _JSFunction? res;
    _JSFunction? rej;
    try {
      ret = jsNewPromiseCapability(ctx, resolvingFunc);
      if (jsIsException(ret) != 0) {
        return ret;
      }
      try {
        res = _jsToDart(ctx, resolvingFunc) as _JSFunction;
        rej = _jsToDart(ctx, resolvingFunc2) as _JSFunction;
      } finally {
        jsFreeValue(ctx, resolvingFunc, free: false);
        jsFreeValue(ctx, resolvingFunc2, free: false);
      }
    } catch (_) {
      res?.free();
      rej?.free();
      if (ret != null) jsFreeValue(ctx, ret);
      rethrow;
    } finally {
      calloc.free(resolvingFunc);
    }
    final resFn = res;
    final rejFn = rej;
    final refRes = _DartObject(ctx, resFn);
    final refRej = _DartObject(ctx, rejFn);
    resFn.free();
    rejFn.free();
    val
        .then(
          (value) {
            // Engine may already be disposed (JSValue released).
            if (resFn._val == null) return;
            try {
              resFn.invoke([value]);
            } catch (e) {
              // If marshaling/delivering `value` failed while the runtime is
              // still alive, reject the JS Promise instead of leaving it
              // unsettled forever.
              if (rejFn._val != null) {
                try {
                  rejFn.invoke([e]);
                } catch (_) {}
              }
            }
          },
          onError: (e) {
            if (rejFn._val == null) return;
            try {
              rejFn.invoke([e]);
            } catch (_) {}
          },
        )
        .whenComplete(() {
          refRes.free();
          refRej.free();
        });
    return ret;
  }
  if (val is bool) return jsNewBool(ctx, val ? 1 : 0);
  if (val is int) return jsNewInt64(ctx, val);
  if (val is BigInt) {
    if (val.bitLength <= 63) {
      return jsNewBigInt64(ctx, val.toInt());
    }
    final code = 'BigInt("${val.toString()}")';
    final jsVal = jsEval(ctx, code, '<bigint>', kJsEvalFlagGlobal);
    if (jsIsException(jsVal) != 0) {
      jsFreeValue(ctx, jsVal);
      throw JsError('Failed to create BigInt from Dart value');
    }
    return jsVal;
  }
  if (val is double) return jsNewFloat64(ctx, val);
  if (val is String) return jsNewString(ctx, val);
  if (val is JsTypedArrayTransfer) {
    _checkBridgeBufferLimit(ctx, val.byteLength);
    return jsNewTypedArrayOwned(
      ctx,
      val.takeOwnership(),
      val.byteLength,
      jsTypedArrayTransferNativeType(val),
    );
  }
  if (val is TypedData) {
    final ta = _typedDataToJs(ctx, val);
    if (ta != null) return ta;
  }
  // ByteBuffer without a TypedArray view → ArrayBuffer.
  if (val is ByteBuffer) {
    final bytes = val.asUint8List();
    _checkBridgeBufferLimit(ctx, bytes.length);
    final ptr = jsAllocBuffer(bytes.length);
    if (ptr.address == 0) throw JsError('Out of memory');
    try {
      if (bytes.isNotEmpty) {
        ptr.asTypedList(bytes.length).setAll(0, bytes);
      }
    } catch (_) {
      jsFreeBuffer(ptr);
      rethrow;
    }
    return jsNewArrayBufferOwned(ctx, ptr, bytes.length);
  }
  if (cache == null) {
    // The top-level call owns the cache. Entries hold their own duplicated
    // handles: jsDefinePropertyValue* deletes the value pointer it consumes.
    final ownedCache = Map<dynamic, Pointer<JSValue>>.identity();
    try {
      return _dartToJs(ctx, val, cache: ownedCache);
    } finally {
      for (final cached in ownedCache.values) {
        jsFreeValue(ctx, cached);
      }
    }
  }
  if (cache.containsKey(val)) {
    return jsDupValue(ctx, cache[val]!);
  }
  if (val is List) {
    final ret = jsNewArray(ctx);
    cache[val] = jsDupValue(ctx, ret);
    try {
      for (int i = 0; i < val.length; ++i) {
        final jsItem = _dartToJs(ctx, val[i], cache: cache);
        jsDefinePropertyValueUint32(ctx, ret, i, jsItem, JSProp.C_W_E);
      }
      return ret;
    } catch (_) {
      jsFreeValue(ctx, ret);
      rethrow;
    }
  }
  if (val is Map) {
    final ret = jsNewObject(ctx);
    cache[val] = jsDupValue(ctx, ret);
    try {
      for (MapEntry<dynamic, dynamic> entry in val.entries) {
        _definePropertyValue(ctx, ret, entry.key, entry.value, cache: cache);
      }
      return ret;
    } catch (_) {
      jsFreeValue(ctx, ret);
      rethrow;
    }
  }
  // wrap Function to JsInvokable
  final valWrap = JsInvokable._wrap(val);
  final dartObjectClassId =
      runtimeOpaqueForContext(ctx)?.dartObjectClassId ?? 0;
  if (dartObjectClassId == 0) return jsUNDEFINED();
  final dartObjectRef = _DartObject(ctx, valWrap);
  final dartObject = jsNewObjectClass(
    ctx,
    dartObjectClassId,
    jsRefRuntimeId(dartObjectRef)!,
  );
  if (valWrap is JsInvokable) {
    final ret = jsNewCFunction(ctx, dartObject);
    jsFreeValue(ctx, dartObject);
    return ret;
  }
  return dartObject;
}

/// Maximum recursion depth for fallback Dart-side [_jsToDart] traversal so
/// deeply nested exotic objects/Proxies fail cleanly with [JsError] well before
/// Dart's native call stack overflows inside a `finally { jsFreeValue(...); }`
/// cleanup block.
const int _kMaxJsToDartDepth = 512;

dynamic _jsToDart(
  Pointer<JSContext> ctx,
  Pointer<JSValue> val, {
  Map<int, dynamic>? cache,
  int depth = 0,
}) {
  if (depth > _kMaxJsToDartDepth) {
    throw JsError('RangeError: Maximum object conversion depth exceeded');
  }
  final tag = jsValueGetTag(val);
  if (jsTagIsFloat64(tag)) {
    return jsToFloat64(ctx, val);
  }
  switch (tag) {
    case JSTag.BOOL:
      return jsToBool(ctx, val) != 0;
    case JSTag.INT:
      return jsToInt64(ctx, val);
    case JSTag.SHORT_BIG_INT:
    case JSTag.BIG_INT:
      final bigIntStr = jsToCString(ctx, val);
      return BigInt.parse(bigIntStr);
    case JSTag.STRING:
    // Concatenation with a right operand over 512 chars yields a rope;
    // jsReadRawString flattens it without UTF-8 transcoding.
    case JSTag.STRING_ROPE:
      return jsReadRawString(ctx, val);
    case JSTag.EXCEPTION:
      throw _parseJSException(ctx);
    case JSTag.OBJECT:
      if (cache == null) {
        // Getters and Proxy traps run JS during conversion: keep the whole
        // top-level conversion inside one timeout window and active call guard.
        final op = runtimeOpaqueForContext(ctx);
        if (op != null) op.activeCallDepth++;
        jsBeginCall(ctx);
        try {
          return _jsToDart(ctx, val, cache: {}, depth: depth);
        } finally {
          jsEndCall(ctx);
          if (op != null) op.activeCallDepth--;
        }
      }
      final opaque = runtimeOpaqueForContext(ctx);
      final dartObjectClassId = opaque?.dartObjectClassId ?? 0;
      if (jsInspectObject(ctx, val, dartObjectClassId, jsObjectInfoOut) < 0) {
        throw _parseJSException(ctx);
      }
      // Snapshot all fields immediately before any recursive call can reuse
      // the isolate-local [jsObjectInfoOut] buffer.
      final kind = jsObjectInfoView[0];
      final taType = jsObjectInfoView[1];
      final dataAddr = jsObjectInfoView[2];
      final byteLength = jsObjectInfoView[3];
      final opaqueId = jsObjectInfoView[4];
      final fastArrayLen = jsObjectInfoView[5];
      final isFastArray = jsObjectInfoView[6] != 0;
      final valptr = jsObjectInfoView[7];

      if (kind == QjsObjKind.dartObject) {
        final dartObject = opaque != null
            ? _dartObjectById(opaque, opaqueId)
            : _DartObject.fromAddress(jsGetRuntime(ctx), opaqueId);
        if (dartObject != null) return dartObject._obj;
      } else if (kind == QjsObjKind.arrayBuffer) {
        return byteLength == 0 || dataAddr == 0
            ? Uint8List(0)
            : _copyNativeBytesToDart(
                Pointer<Uint8>.fromAddress(dataAddr),
                byteLength,
              );
      } else if (kind == QjsObjKind.typedArray) {
        jsBridgeStatsRecordCopy(byteLength);
        final copy = byteLength == 0 || dataAddr == 0
            ? Uint8List(0)
            : _copyNativeBytesToDart(
                Pointer<Uint8>.fromAddress(dataAddr),
                byteLength,
              );
        return _wrapCopiedBytesAsTypedData(copy, taType);
      }
      if (cache.containsKey(valptr)) {
        return cache[valptr];
      }
      if (kind == QjsObjKind.function) {
        return _JSFunction(ctx, val);
      } else if (kind == QjsObjKind.error) {
        final err = jsToCString(ctx, val);
        final pstack = _jsGetPropertyValue(ctx, val, 'stack');
        final String? stack;
        try {
          stack = jsToBool(ctx, pstack) != 0 ? jsToCString(ctx, pstack) : null;
        } finally {
          jsFreeValue(ctx, pstack);
        }
        final code = _readOptionalStringProperty(ctx, val, 'code');
        final category =
            _readOptionalStringProperty(ctx, val, 'category') ??
            _readOptionalStringProperty(ctx, val, 'name');
        final reasonName = _readOptionalStringProperty(
          ctx,
          val,
          'interruptReason',
        );
        JsInterruptReason? reason;
        if (reasonName != null) {
          for (final candidate in JsInterruptReason.values) {
            if (candidate.name == reasonName) {
              reason = candidate;
              break;
            }
          }
        }
        return JsError(err, stack, code, category, reason);
      } else if (kind == QjsObjKind.promise) {
        final jsPromiseThen = _jsGetPropertyValue(ctx, val, 'then');
        final dynamic thenObj;
        try {
          thenObj = _jsToDart(ctx, jsPromiseThen, cache: cache);
        } finally {
          jsFreeValue(ctx, jsPromiseThen);
        }
        if (thenObj is! _JSFunction) {
          JsRef.freeRecursive(thenObj);
          throw JsError('TypeError: Promise.then is not a function');
        }
        final promiseThen = thenObj;
        final completer = Completer();
        completer.future.catchError((e) {});
        final jsPromise = _JSObject(ctx, val);
        final Pointer<JSValue> jsRet;
        try {
          jsRet = promiseThen._invoke([
            (v) {
              if (!completer.isCompleted) {
                JsRef.dupRecursive(v);
                completer.complete(v);
              }
            },
            (e) {
              if (!completer.isCompleted) {
                JsRef.dupRecursive(e);
                completer.completeError(
                  e ?? JsError('Promise rejected with null/undefined'),
                );
              }
            },
          ], jsPromise);
        } finally {
          jsPromise.free();
          promiseThen.free();
        }
        final isException = jsIsException(jsRet) != 0;
        jsFreeValue(ctx, jsRet);
        if (isException) throw _parseJSException(ctx);
        return completer.future;
      } else if (kind == QjsObjKind.array) {
        final int length;
        if (isFastArray) {
          length = fastArrayLen;
        } else {
          final jslength = _jsGetPropertyValue(ctx, val, 'length');
          try {
            if (jsIsException(jslength) != 0) throw _parseJSException(ctx);
            length = jsToInt64(ctx, jslength);
          } finally {
            jsFreeValue(ctx, jslength);
          }
        }
        final ret = List<dynamic>.filled(length, null, growable: true);
        cache[valptr] = ret;
        for (var i = 0; i < length; ++i) {
          final jsProp = jsGetPropertyUint32(ctx, val, i);
          try {
            ret[i] = _jsToDart(ctx, jsProp, cache: cache, depth: depth + 1);
          } finally {
            jsFreeValue(ctx, jsProp);
          }
        }
        return ret;
      } else {
        final ptab = malloc<Pointer<JSPropertyEnum>>();
        final plen = malloc<Uint32>();
        // String keys only, like Object.keys: symbol keys have no Dart
        // counterpart and would all collapse onto a single null key.
        const flags = JSGPN.STRING_MASK | JSGPN.ENUM_ONLY;
        if (jsGetOwnPropertyNames(ctx, ptab, plen, val, flags) != 0) {
          malloc.free(plen);
          malloc.free(ptab);
          throw _parseJSException(ctx);
        }
        final len = plen.value;
        malloc.free(plen);
        final ret = Map();
        cache[valptr] = ret;
        var i = 0;
        try {
          for (; i < len; ++i) {
            final jsAtom = jsPropertyEnumGetAtom(ptab.value, i);
            Pointer<JSValue>? jsAtomValue;
            Pointer<JSValue>? jsProp;
            try {
              jsAtomValue = jsAtomToValue(ctx, jsAtom);
              jsProp = jsGetProperty(ctx, val, jsAtom);
              final key = jsReadRawString(ctx, jsAtomValue);
              ret[key] = _jsToDart(ctx, jsProp, cache: cache, depth: depth + 1);
            } finally {
              if (jsAtomValue != null) jsFreeValue(ctx, jsAtomValue);
              if (jsProp != null) jsFreeValue(ctx, jsProp);
              jsFreeAtom(ctx, jsAtom);
            }
          }
        } finally {
          // On early exit, release the atoms that were not visited.
          for (var j = i + 1; j < len; ++j) {
            jsFreeAtom(ctx, jsPropertyEnumGetAtom(ptab.value, j));
          }
          jsFree(ctx, ptab.value);
          malloc.free(ptab);
        }
        return ret;
      }
    default:
  }
  return null;
}

/// Host-callback argument kinds aligned with `HostArgKind` in `cxx/ffi.cpp`.
abstract final class _HostArgKind {
  static const int nullish = 0;
  static const int boolean = 1;
  static const int int32 = 2;
  static const int float64 = 3;
  static const int str8 = 4;
  static const int str16 = 5;
  static const int dartObject = 6;
  static const int wire = 8;
  static const int typedArrayRaw = 9;
  static const int arrayBufferRaw = 10;
  static const int typedArrayExt = 11;
  static const int arrayBufferExt = 12;
}

_DartObject? _dartObjectById(RuntimeOpaque opaque, int id) {
  final ref = opaque.refById(id);
  return ref is _DartObject ? ref : null;
}

/// Decodes host-callback argument [i] from the native pre-classified record
/// table [recs] (3 x int64 per argument), falling back to the generic
/// [_jsToDart] conversion of `argv[i]` for objects and other slow kinds.
dynamic _readHostArg(
  Pointer<JSContext> ctx,
  RuntimeOpaque? opaque,
  Pointer<Int64> recs,
  int i,
  int argvBase,
) {
  if (recs.address != 0) {
    final base = i * 3;
    switch (recs[base]) {
      case _HostArgKind.nullish:
        return null;
      case _HostArgKind.boolean:
        return recs[base + 1] != 0;
      case _HostArgKind.int32:
        return recs[base + 1];
      case _HostArgKind.float64:
        return recs.cast<Double>()[base + 1];
      case _HostArgKind.str8:
        final len = recs[base + 2];
        return len == 0
            ? ''
            : String.fromCharCodes(
                Pointer<Uint8>.fromAddress(recs[base + 1]).asTypedList(len),
              );
      case _HostArgKind.str16:
        final len = recs[base + 2];
        return len == 0
            ? ''
            : String.fromCharCodes(
                Pointer<Uint16>.fromAddress(recs[base + 1]).asTypedList(len),
              );
      case _HostArgKind.dartObject:
        if (opaque != null) {
          final obj = _dartObjectById(opaque, recs[base + 1]);
          if (obj != null) return obj._obj;
        }
      case _HostArgKind.wire:
        // Native-owned wire stream (valid for the duration of the host
        // call); every value is copied into Dart objects while decoding.
        final len = recs[base + 2];
        final bytes = Pointer<Uint8>.fromAddress(
          recs[base + 1],
        ).asTypedList(len);
        return _decodeWireStream(
          bytes,
          ByteData.sublistView(bytes),
          len,
          opaque,
          null,
        );
      case _HostArgKind.typedArrayRaw:
        final packed = recs[base + 2];
        final byteLen = packed >> 8;
        final taType = packed & 0xFF;
        final copy = Uint8List(byteLen);
        if (byteLen > 0) {
          copy.setRange(
            0,
            byteLen,
            Pointer<Uint8>.fromAddress(recs[base + 1]).asTypedList(byteLen),
          );
        }
        return _wrapCopiedBytesAsTypedData(copy, taType);
      case _HostArgKind.arrayBufferRaw:
        final byteLen = recs[base + 2];
        final copy = Uint8List(byteLen);
        if (byteLen > 0) {
          copy.setRange(
            0,
            byteLen,
            Pointer<Uint8>.fromAddress(recs[base + 1]).asTypedList(byteLen),
          );
        }
        return copy;
      case _HostArgKind.typedArrayExt:
      case _HostArgKind.arrayBufferExt:
        final ext = Pointer<Int64>.fromAddress(recs[base + 1]);
        final dataPtr = Pointer<Uint8>.fromAddress(ext[0]);
        final tokenPtr = Pointer<Void>.fromAddress(ext[1]);
        final byteLen = ext[2];
        final taType = ext[3];
        final finalizerKind = ext[4];
        // Transfer ownership to Dart before attaching so C cleanup does not
        // double-free; _attachExternal* releases tokenPtr if attach throws.
        ext[1] = 0;
        return recs[base] == _HostArgKind.typedArrayExt
            ? _attachExternalTypedData(
                dataPtr,
                byteLen,
                tokenPtr,
                finalizerKind,
                taType,
              )
            : _attachExternalBytes(dataPtr, byteLen, tokenPtr, finalizerKind);
    }
  }
  return _jsToDart(
    ctx,
    Pointer<JSValue>.fromAddress(argvBase + sizeOfJSValue * i),
  );
}

/// Host return values encodable as a single FastArgTag leaf without creating
/// temporary JS handles or native buffers (so nothing needs releasing after
/// the native side decodes them).
bool _isFastHostReturn(dynamic v) =>
    v == null ||
    v is bool ||
    v is int ||
    v is double ||
    (v is String && v.length <= 65536) ||
    (v is BigInt && v.bitLength <= 63);

/// Encodes [result] into a scratch [FastBridgeFrame] and publishes it through
/// the native `HostRet` slot, returning the slot address as the sentinel the
/// native `js_channel` recognizes. The frame is released before returning
/// without shrinking or trimming: native decodes it immediately, with no Dart
/// code running in between.
Pointer<JSValue> _writeFastHostReturn(
  Pointer<JSContext> ctx,
  Pointer<JSValue> retSlot,
  dynamic result,
) {
  final frame = acquireFastBridgeFrame();
  final int len;
  try {
    len = _encodeFastArg(ctx, frame, 0, result);
  } finally {
    releaseFastBridgeFrame(shrink: false);
  }
  final slot = retSlot.cast<Uint64>();
  slot[0] = frame.argPtr.address;
  slot[1] = len;
  return retSlot;
}

final Map<Object, int> _reusableArgContainerIds = Map<Object, int>.identity();
bool _reusableArgContainerIdsInUse = false;

int _encodeFastStringPayload(FastBridgeFrame frame, int offset, String val) {
  final len = val.length;
  frame.ensureArgCapacity(offset + 5 + len, offset);
  final bytes = frame.argBytes;
  var wide = false;
  final payloadStart = offset + 5;
  for (var i = 0; i < len; i++) {
    final c = val.codeUnitAt(i);
    if (c > 0xFF) {
      wide = true;
      break;
    }
    bytes[payloadStart + i] = c;
  }
  if (!wide) {
    bytes[offset] = FastArgTag.str8;
    frame.argData.setUint32(offset + 1, len, Endian.host);
    return payloadStart + len;
  }
  final byteLen = len * 2;
  frame.ensureArgCapacity(payloadStart + byteLen, offset);
  frame.argBytes[offset] = FastArgTag.str16;
  final data = frame.argData;
  data.setUint32(offset + 1, len, Endian.host);
  for (var i = 0; i < len; i++) {
    data.setUint16(payloadStart + i * 2, val.codeUnitAt(i), Endian.host);
  }
  return payloadStart + byteLen;
}

/// Byte ceiling below which Dart → JS TypedData/ByteBuffer payloads are inlined
/// directly into [FastBridgeFrame.argBytes] to avoid an extra FFI call and
/// native buffer allocation.
const int _kFastArgInlineBinaryThreshold = 2048;

/// Upper bound matching `kExtPoolLargeMaxBytes` in `cxx/ffi.cpp`.
const int _kFastArgPoolMaxBytes = 16 * 1024 * 1024;

/// Encodes one Dart argument into [frame]'s native argument buffer for
/// [jsCallFast]. Lists and Maps are encoded directly as binary wire graphs
/// (supporting shared & cyclic references); other complex values fall back to
/// [_dartToJs].
int _encodeFastArg(
  Pointer<JSContext> ctx,
  FastBridgeFrame frame,
  int offset,
  dynamic val,
) {
  if (val == null) {
    frame.ensureArgCapacity(offset + 1, offset);
    frame.argBytes[offset] = FastArgTag.undefined;
    return offset + 1;
  }
  if (val is int) {
    frame.ensureArgCapacity(offset + 9, offset);
    frame.argBytes[offset] = FastArgTag.int64;
    frame.argData.setInt64(offset + 1, val, Endian.host);
    return offset + 9;
  }
  if (val is String) {
    return _encodeFastStringPayload(frame, offset, val);
  }
  if (val is double) {
    frame.ensureArgCapacity(offset + 9, offset);
    frame.argBytes[offset] = FastArgTag.float64;
    frame.argData.setFloat64(offset + 1, val, Endian.host);
    return offset + 9;
  }
  if (val is bool) {
    frame.ensureArgCapacity(offset + 1, offset);
    frame.argBytes[offset] = val ? FastArgTag.boolTrue : FastArgTag.boolFalse;
    return offset + 1;
  }
  if (val is _JSObject) {
    final handle = val._val;
    if (handle == null) throw JsError('InternalError: JSValue released');
    if (val._ctx != ctx) {
      throw JsError('TypeError: JsRef belongs to a different QuickJsRuntime');
    }
    frame.ensureArgCapacity(offset + 9, offset);
    frame.argBytes[offset] = FastArgTag.jsValueHandle;
    frame.argData.setUint64(offset + 1, handle.address, Endian.host);
    return offset + 9;
  }
  // Check TypedData BEFORE List because TypedData lists implement List<num>.
  if (val is TypedData) {
    final kind = _typedDataKind(val);
    if (kind != null) {
      final byteLength = val.lengthInBytes;
      _checkBridgeBufferLimit(ctx, byteLength);
      if (byteLength <= _kFastArgInlineBinaryThreshold) {
        frame.ensureArgCapacity(offset + 9 + byteLength, offset);
        final argBytes = frame.argBytes;
        argBytes[offset] = FastArgTag.typedArrayInline;
        final data = frame.argData;
        data.setInt32(
          offset + 1,
          jsTypedArrayKindNativeValue(kind),
          Endian.host,
        );
        data.setUint32(offset + 5, byteLength, Endian.host);
        if (byteLength > 0) {
          final Uint8List bytes = val is Uint8List
              ? val
              : val.buffer.asUint8List(val.offsetInBytes, byteLength);
          argBytes.setRange(offset + 9, offset + 9 + byteLength, bytes);
        }
        return offset + 9 + byteLength;
      }
      final usePool = byteLength <= _kFastArgPoolMaxBytes;
      final ptr = usePool
          ? jsAllocPooledBuffer(byteLength)
          : jsAllocBuffer(byteLength);
      if (ptr.address == 0) throw JsError('Out of memory');
      if (usePool) {
        frame.pooledBuffers.add(ptr);
      } else {
        frame.ownedBuffers.add(ptr);
      }
      if (byteLength > 0) {
        final Uint8List bytes = val is Uint8List
            ? val
            : val.buffer.asUint8List(val.offsetInBytes, byteLength);
        ptr.asTypedList(byteLength).setRange(0, byteLength, bytes);
      }
      frame.ensureArgCapacity(offset + 21, offset);
      frame.argBytes[offset] = usePool
          ? FastArgTag.typedArrayPooled
          : FastArgTag.typedArrayOwned;
      final data = frame.argData;
      data.setInt32(offset + 1, jsTypedArrayKindNativeValue(kind), Endian.host);
      data.setUint64(offset + 5, byteLength, Endian.host);
      data.setUint64(offset + 13, ptr.address, Endian.host);
      return offset + 21;
    }
  }
  if (val is JsTypedArrayTransfer) {
    _checkBridgeBufferLimit(ctx, val.byteLength);
    final ptr = val.takeOwnership();
    frame.ownedBuffers.add(ptr);
    frame.ensureArgCapacity(offset + 21, offset);
    frame.argBytes[offset] = FastArgTag.typedArrayTransfer;
    final data = frame.argData;
    data.setInt32(offset + 1, jsTypedArrayTransferNativeType(val), Endian.host);
    data.setUint64(offset + 5, val.byteLength, Endian.host);
    data.setUint64(offset + 13, ptr.address, Endian.host);
    return offset + 21;
  }
  if (val is ByteBuffer) {
    final bytes = val.asUint8List();
    final byteLength = bytes.length;
    _checkBridgeBufferLimit(ctx, byteLength);
    if (byteLength <= _kFastArgInlineBinaryThreshold) {
      frame.ensureArgCapacity(offset + 5 + byteLength, offset);
      final argBytes = frame.argBytes;
      argBytes[offset] = FastArgTag.arrayBufferInline;
      frame.argData.setUint32(offset + 1, byteLength, Endian.host);
      if (byteLength > 0) {
        argBytes.setRange(offset + 5, offset + 5 + byteLength, bytes);
      }
      return offset + 5 + byteLength;
    }
    final usePool = byteLength <= _kFastArgPoolMaxBytes;
    final ptr = usePool
        ? jsAllocPooledBuffer(byteLength)
        : jsAllocBuffer(byteLength);
    if (ptr.address == 0) throw JsError('Out of memory');
    if (usePool) {
      frame.pooledBuffers.add(ptr);
    } else {
      frame.ownedBuffers.add(ptr);
    }
    if (byteLength > 0) {
      ptr.asTypedList(byteLength).setRange(0, byteLength, bytes);
    }
    frame.ensureArgCapacity(offset + 17, offset);
    frame.argBytes[offset] = usePool
        ? FastArgTag.arrayBufferPooled
        : FastArgTag.arrayBufferOwned;
    final data = frame.argData;
    data.setUint64(offset + 1, byteLength, Endian.host);
    data.setUint64(offset + 9, ptr.address, Endian.host);
    return offset + 17;
  }
  if (val is BigInt && val.bitLength <= 63) {
    frame.ensureArgCapacity(offset + 9, offset);
    frame.argBytes[offset] = FastArgTag.bigInt64;
    frame.argData.setInt64(offset + 1, val.toInt(), Endian.host);
    return offset + 9;
  }
  if (val is List || val is Map) {
    final useReusable = !_reusableArgContainerIdsInUse;
    final Map<Object, int> seen;
    if (useReusable) {
      _reusableArgContainerIdsInUse = true;
      seen = _reusableArgContainerIds;
    } else {
      seen = Map<Object, int>.identity();
    }
    try {
      return _encodeFastGraph(ctx, frame, offset, val, seen, 0);
    } finally {
      if (useReusable) {
        _reusableArgContainerIds.clear();
        _reusableArgContainerIdsInUse = false;
      }
    }
  }
  final jsVal = _dartToJs(ctx, val);
  frame.tempHandles.add(jsVal);
  frame.ensureArgCapacity(offset + 9, offset);
  frame.argBytes[offset] = FastArgTag.jsValueHandle;
  frame.argData.setUint64(offset + 1, jsVal.address, Endian.host);
  return offset + 9;
}

const int _kFastEncodeRecLimit = 64;

int _encodeFastGraph(
  Pointer<JSContext> ctx,
  FastBridgeFrame frame,
  int offset,
  dynamic val,
  Map<Object, int> seen,
  int depth,
) {
  if (val == null ||
      val is int ||
      val is String ||
      val is double ||
      val is bool ||
      val is _JSObject ||
      (val is TypedData && _typedDataKind(val) != null) ||
      val is JsTypedArrayTransfer ||
      val is ByteBuffer ||
      (val is BigInt && val.bitLength <= 63)) {
    return _encodeFastArg(ctx, frame, offset, val);
  }
  if (val is List) {
    final existing = seen[val];
    if (existing != null) {
      frame.ensureArgCapacity(offset + 5, offset);
      frame.argBytes[offset] = FastArgTag.backref;
      frame.argData.setUint32(offset + 1, existing, Endian.host);
      return offset + 5;
    }
    if (depth >= _kFastEncodeRecLimit) {
      return _encodeFastGraphIterative(ctx, frame, offset, val, seen);
    }
    seen[val] = seen.length;
    final len = val.length;
    frame.ensureArgCapacity(offset + 5, offset);
    frame.argBytes[offset] = FastArgTag.list;
    frame.argData.setUint32(offset + 1, len, Endian.host);
    offset += 5;
    for (var i = 0; i < len; i++) {
      offset = _encodeFastGraph(ctx, frame, offset, val[i], seen, depth + 1);
    }
    return offset;
  }
  if (val is Map) {
    final existing = seen[val];
    if (existing != null) {
      frame.ensureArgCapacity(offset + 5, offset);
      frame.argBytes[offset] = FastArgTag.backref;
      frame.argData.setUint32(offset + 1, existing, Endian.host);
      return offset + 5;
    }
    if (depth >= _kFastEncodeRecLimit) {
      return _encodeFastGraphIterative(ctx, frame, offset, val, seen);
    }
    seen[val] = seen.length;
    final len = val.length;
    frame.ensureArgCapacity(offset + 5, offset);
    frame.argBytes[offset] = FastArgTag.map;
    frame.argData.setUint32(offset + 1, len, Endian.host);
    offset += 5;
    val.forEach((k, v) {
      if (k is String) {
        offset = _encodeFastStringPayload(frame, offset, k);
      } else {
        offset = _encodeFastGraph(ctx, frame, offset, k, seen, depth + 1);
      }
      offset = _encodeFastGraph(ctx, frame, offset, v, seen, depth + 1);
    });
    return offset;
  }
  final jsVal = _dartToJs(ctx, val);
  frame.tempHandles.add(jsVal);
  frame.ensureArgCapacity(offset + 9, offset);
  frame.argBytes[offset] = FastArgTag.jsValueHandle;
  frame.argData.setUint64(offset + 1, jsVal.address, Endian.host);
  return offset + 9;
}

/// Iterative fallback when Dart List/Map nesting exceeds [_kFastEncodeRecLimit].
int _encodeFastGraphIterative(
  Pointer<JSContext> ctx,
  FastBridgeFrame frame,
  int offset,
  Object root,
  Map<Object, int> seen,
) {
  final work = <dynamic>[root];
  while (work.isNotEmpty) {
    final val = work.removeLast();
    if ((val is TypedData && _typedDataKind(val) != null) ||
        val == null ||
        val is int ||
        val is String ||
        val is double ||
        val is bool ||
        val is _JSObject ||
        val is JsTypedArrayTransfer ||
        val is ByteBuffer ||
        (val is BigInt && val.bitLength <= 63)) {
      offset = _encodeFastArg(ctx, frame, offset, val);
    } else if (val is List) {
      final existing = seen[val];
      if (existing != null) {
        frame.ensureArgCapacity(offset + 5, offset);
        frame.argBytes[offset] = FastArgTag.backref;
        frame.argData.setUint32(offset + 1, existing, Endian.host);
        offset += 5;
      } else {
        seen[val] = seen.length;
        final len = val.length;
        frame.ensureArgCapacity(offset + 5, offset);
        frame.argBytes[offset] = FastArgTag.list;
        frame.argData.setUint32(offset + 1, len, Endian.host);
        offset += 5;
        for (var i = len - 1; i >= 0; i--) {
          work.add(val[i]);
        }
      }
    } else if (val is Map) {
      final existing = seen[val];
      if (existing != null) {
        frame.ensureArgCapacity(offset + 5, offset);
        frame.argBytes[offset] = FastArgTag.backref;
        frame.argData.setUint32(offset + 1, existing, Endian.host);
        offset += 5;
      } else {
        seen[val] = seen.length;
        final entries = val.entries.toList(growable: false);
        frame.ensureArgCapacity(offset + 5, offset);
        frame.argBytes[offset] = FastArgTag.map;
        frame.argData.setUint32(offset + 1, entries.length, Endian.host);
        offset += 5;
        for (var i = entries.length - 1; i >= 0; i--) {
          work.add(entries[i].value);
          work.add(entries[i].key);
        }
      }
    } else {
      final jsVal = _dartToJs(ctx, val);
      frame.tempHandles.add(jsVal);
      frame.ensureArgCapacity(offset + 9, offset);
      frame.argBytes[offset] = FastArgTag.jsValueHandle;
      frame.argData.setUint64(offset + 1, jsVal.address, Endian.host);
      offset += 9;
    }
  }
  return offset;
}

final class _DeferredWireHandle {
  final Object? container; // List or Map (null if root itself)
  final Object? keyOrIndex; // int index for List, String key for Map
  final int handleIndex;
  const _DeferredWireHandle(this.container, this.keyOrIndex, this.handleIndex);
}

// Reusable non-reentrant scratch stacks for [_decodeWireStream] (zero
// per-call list/closure allocations; cleared in `finally`).
final List<Object> _wireObjs = <Object>[];
final List<String> _wireKeys = <String>[];
final List<Object> _wireStackObj = <Object>[];
final List<int> _wireStackKind = <int>[];
final List<int> _wireStackIdx = <int>[];
final List<int> _wireStackCount = <int>[];

String _readWireUtf16(ByteData data, int pos, int charLen) {
  if (charLen == 0) return '';
  final units = Uint16List(charLen);
  for (var i = 0; i < charLen; i++) {
    units[i] = data.getUint16(pos + (i << 1), Endian.host);
  }
  return String.fromCharCodes(units);
}

Pointer<NativeFinalizerFunction> _externalFinalizerForKind(int finalizerKind) =>
    switch (finalizerKind) {
      1 => jsFreeBufferFinalizer,
      2 => jsReleaseExternalBufferFinalizer,
      3 => jsFreePooledBufferFinalizer,
      4 => jsReleaseRawBufferFinalizer,
      _ => jsLibcFreeFinalizer,
    };

void _releaseExternalToken(Pointer<Void> tokenPtr, int finalizerKind) {
  if (tokenPtr.address == 0) return;
  if (finalizerKind == 1) {
    jsFreeBuffer(tokenPtr.cast<Uint8>());
  } else if (finalizerKind == 2) {
    jsReleaseExternalBuffer(tokenPtr);
  } else if (finalizerKind == 3) {
    jsFreePooledBuffer(tokenPtr.cast<Uint8>());
  } else if (finalizerKind == 4) {
    jsReleaseRawBuffer(tokenPtr);
  } else {
    jsLibcFree(tokenPtr);
  }
}

Uint8List _attachExternalBytes(
  Pointer<Uint8> dataPtr,
  int byteLen,
  Pointer<Void> tokenPtr,
  int finalizerKind,
) {
  final finalizer = _externalFinalizerForKind(finalizerKind);
  try {
    return dataPtr.asTypedList(byteLen, finalizer: finalizer, token: tokenPtr);
  } catch (_) {
    _releaseExternalToken(tokenPtr, finalizerKind);
    rethrow;
  }
}

/// Attaches a native external backing buffer directly as the matching
/// [TypedData] type when pointer & length alignment permit, avoiding the extra
/// `_ByteBuffer` + typed-view wrapper allocations of
/// `_attachExternalBytes(...).buffer.asXxxList()`.
TypedData _attachExternalTypedData(
  Pointer<Uint8> dataPtr,
  int byteLen,
  Pointer<Void> tokenPtr,
  int finalizerKind,
  int taType,
) {
  final kind = jsTypedArrayKindFromNative(taType);
  if (kind == JsTypedArrayKind.uint8 ||
      kind == JsTypedArrayKind.float16 ||
      kind == null) {
    return _attachExternalBytes(dataPtr, byteLen, tokenPtr, finalizerKind);
  }
  final finalizer = _externalFinalizerForKind(finalizerKind);
  final addr = dataPtr.address;
  final Uint8List attachedBytes;
  try {
    switch (kind) {
      case JsTypedArrayKind.int8:
        return dataPtr.cast<Int8>().asTypedList(
          byteLen,
          finalizer: finalizer,
          token: tokenPtr,
        );
      case JsTypedArrayKind.int16:
        if ((addr & 1) == 0 && (byteLen & 1) == 0) {
          return dataPtr.cast<Int16>().asTypedList(
            byteLen >> 1,
            finalizer: finalizer,
            token: tokenPtr,
          );
        }
      case JsTypedArrayKind.uint16:
        if ((addr & 1) == 0 && (byteLen & 1) == 0) {
          return dataPtr.cast<Uint16>().asTypedList(
            byteLen >> 1,
            finalizer: finalizer,
            token: tokenPtr,
          );
        }
      case JsTypedArrayKind.int32:
        if ((addr & 3) == 0 && (byteLen & 3) == 0) {
          return dataPtr.cast<Int32>().asTypedList(
            byteLen >> 2,
            finalizer: finalizer,
            token: tokenPtr,
          );
        }
      case JsTypedArrayKind.uint32:
        if ((addr & 3) == 0 && (byteLen & 3) == 0) {
          return dataPtr.cast<Uint32>().asTypedList(
            byteLen >> 2,
            finalizer: finalizer,
            token: tokenPtr,
          );
        }
      case JsTypedArrayKind.bigInt64:
        if ((addr & 7) == 0 && (byteLen & 7) == 0) {
          return dataPtr.cast<Int64>().asTypedList(
            byteLen >> 3,
            finalizer: finalizer,
            token: tokenPtr,
          );
        }
      case JsTypedArrayKind.bigUint64:
        if ((addr & 7) == 0 && (byteLen & 7) == 0) {
          return dataPtr.cast<Uint64>().asTypedList(
            byteLen >> 3,
            finalizer: finalizer,
            token: tokenPtr,
          );
        }
      case JsTypedArrayKind.float32:
        if ((addr & 3) == 0 && (byteLen & 3) == 0) {
          return dataPtr.cast<Float>().asTypedList(
            byteLen >> 2,
            finalizer: finalizer,
            token: tokenPtr,
          );
        }
      case JsTypedArrayKind.float64:
        if ((addr & 7) == 0 && (byteLen & 7) == 0) {
          return dataPtr.cast<Double>().asTypedList(
            byteLen >> 3,
            finalizer: finalizer,
            token: tokenPtr,
          );
        }
      case JsTypedArrayKind.uint8Clamped:
      case JsTypedArrayKind.uint8:
      case JsTypedArrayKind.float16:
        break;
    }
    attachedBytes = dataPtr.asTypedList(
      byteLen,
      finalizer: finalizer,
      token: tokenPtr,
    );
  } catch (_) {
    _releaseExternalToken(tokenPtr, finalizerKind);
    rethrow;
  }
  // Ownership of [tokenPtr] has already been transferred to Dart GC via
  // `asTypedList`; never release it again if wrapping throws.
  return _wrapCopiedBytesAsTypedData(attachedBytes, taType);
}

/// Scans remaining unread wire tokens starting at [startPos] and releases any
/// native external buffer tokens (`typedArrayExternal` / `arrayBufferExternal`)
/// so a partial wire decode failure cannot leak native memory.
void _releaseUnreadWireExternalTokens(
  Uint8List buf,
  ByteData data,
  int startPos,
  int wireLen,
) {
  var p = startPos;
  while (p < wireLen) {
    final tag = buf[p++];
    switch (tag) {
      case QjsWireTag.nullVal:
      case QjsWireTag.boolFalse:
      case QjsWireTag.boolTrue:
        break;
      case QjsWireTag.int32:
      case QjsWireTag.backref:
      case QjsWireTag.array:
      case QjsWireTag.object:
      case QjsWireTag.handle:
      case QjsWireTag.keyRefU32:
        if (wireLen - p < 4) return;
        p += 4;
        break;
      case QjsWireTag.float64:
      case QjsWireTag.bigInt64:
      case QjsWireTag.dartObject:
        if (wireLen - p < 8) return;
        p += 8;
        break;
      case QjsWireTag.keyRefU8:
        if (wireLen - p < 1) return;
        p += 1;
        break;
      case QjsWireTag.str8Tiny:
      case QjsWireTag.keyDef8Tiny:
        if (wireLen - p < 1) return;
        final len = buf[p++];
        if (wireLen - p < len) return;
        p += len;
        break;
      case QjsWireTag.str8:
      case QjsWireTag.keyDef8:
      case QjsWireTag.arrayBufferInline:
        if (wireLen - p < 4) return;
        final len = data.getUint32(p, Endian.host);
        p += 4;
        if (wireLen - p < len) return;
        p += len;
        break;
      case QjsWireTag.str16:
      case QjsWireTag.keyDef16:
        if (wireLen - p < 4) return;
        final len = data.getUint32(p, Endian.host);
        p += 4;
        if (len > ((wireLen - p) >> 1)) return;
        p += len << 1;
        break;
      case QjsWireTag.int32Array:
        if (wireLen - p < 4) return;
        final len = data.getUint32(p, Endian.host);
        p += 4;
        if (len > ((wireLen - p) >> 2)) return;
        p += len << 2;
        break;
      case QjsWireTag.float64Array:
        if (wireLen - p < 4) return;
        final len = data.getUint32(p, Endian.host);
        p += 4;
        if (len > ((wireLen - p) >> 3)) return;
        p += len << 3;
        break;
      case QjsWireTag.typedArrayInline:
        if (wireLen - p < 8) return;
        final byteLen = data.getUint32(p + 4, Endian.host);
        p += 8;
        if (wireLen - p < byteLen) return;
        p += byteLen;
        break;
      case QjsWireTag.typedArrayExternal:
        if (wireLen - p < 29) return;
        final tokenPtr = Pointer<Void>.fromAddress(
          data.getUint64(p + 20, Endian.host),
        );
        final finalizerKind = buf[p + 28];
        p += 29;
        _releaseExternalToken(tokenPtr, finalizerKind);
        break;
      case QjsWireTag.arrayBufferExternal:
        if (wireLen - p < 25) return;
        final tokenPtr = Pointer<Void>.fromAddress(
          data.getUint64(p + 16, Endian.host),
        );
        final finalizerKind = buf[p + 24];
        p += 25;
        _releaseExternalToken(tokenPtr, finalizerKind);
        break;
      default:
        return;
    }
  }
}

/// Test-only entry point for exercising [_decodeWireStream] bounds checks and
/// partial-failure external token cleanup directly.
@visibleForTesting
dynamic debugDecodeWireStreamForTest(Uint8List bytes) => _decodeWireStream(
  bytes,
  ByteData.sublistView(bytes),
  bytes.length,
  null,
  null,
);

/// Decodes a binary wire payload produced by `qjs_encode_wire` iteratively
/// (zero Dart recursion, zero per-call list/closure allocations, zero FFI).
dynamic _decodeWireStream(
  Uint8List buf,
  ByteData data,
  int wireLen,
  RuntimeOpaque? opaque,
  List<_DeferredWireHandle>? deferredHandles,
) {
  if (wireLen == 0) return null;
  if (wireLen < 0 || wireLen > buf.length) {
    throw JsError('InternalError: invalid wire stream length');
  }
  var pos = 0;

  // Fast path for top-level homogeneous numeric arrays.
  final rootTag = buf[0];
  if (rootTag == QjsWireTag.int32Array) {
    if (wireLen < 5) throw JsError('InternalError: truncated wire stream');
    final len = data.getUint32(1, Endian.host);
    if (len > ((wireLen - 5) >> 2)) {
      throw JsError('InternalError: truncated wire stream');
    }
    final list = List<dynamic>.filled(len, null, growable: true);
    pos = 5;
    for (var i = 0; i < len; i++) {
      list[i] = data.getInt32(pos, Endian.host);
      pos += 4;
    }
    return list;
  }
  if (rootTag == QjsWireTag.float64Array) {
    if (wireLen < 5) throw JsError('InternalError: truncated wire stream');
    final len = data.getUint32(1, Endian.host);
    if (len > ((wireLen - 5) >> 3)) {
      throw JsError('InternalError: truncated wire stream');
    }
    final list = List<dynamic>.filled(len, null, growable: true);
    pos = 5;
    for (var i = 0; i < len; i++) {
      list[i] = data.getFloat64(pos, Endian.host);
      pos += 8;
    }
    return list;
  }

  final objs = _wireObjs;
  final keys = _wireKeys;
  final stackObj = _wireStackObj;
  final stackKind = _wireStackKind;
  final stackIdx = _wireStackIdx;
  final stackCount = _wireStackCount;
  // Tracks whether `pos` is currently aligned on a wire tag boundary.
  // Only aligned failures (invalid backref/keyRef, attach/alloc failure) may
  // scan forward for unread external tokens; truncated records and unknown
  // tags leave `pos` inside unaligned payload bytes and must not be scanned.
  var posAligned = false;
  try {
    dynamic rootResult;
    Object? parent;
    Object? keyOrIndex;
    var isListParent = false;
    var listIdx = 0;

    while (true) {
      posAligned = false;
      if (pos >= wireLen) {
        throw JsError('InternalError: truncated wire stream');
      }
      final tag = buf[pos++];
      dynamic val;
      var opened = false;
      switch (tag) {
        case QjsWireTag.int32:
          if (wireLen - pos < 4) {
            throw JsError('InternalError: truncated wire stream');
          }
          val = data.getInt32(pos, Endian.host);
          pos += 4;
          posAligned = true;
          break;
        case QjsWireTag.str8Tiny:
          if (pos >= wireLen) {
            throw JsError('InternalError: truncated wire stream');
          }
          final len = buf[pos++];
          if (wireLen - pos < len) {
            throw JsError('InternalError: truncated wire stream');
          }
          final start = pos;
          pos += len;
          posAligned = true;
          if (len == 0) {
            val = '';
          } else if (len == 1) {
            val = String.fromCharCode(buf[start]);
          } else {
            val = String.fromCharCodes(buf, start, start + len);
          }
          break;
        case QjsWireTag.object:
          if (wireLen - pos < 4) {
            throw JsError('InternalError: truncated wire stream');
          }
          final count = data.getUint32(pos, Endian.host);
          pos += 4;
          if (count > ((wireLen - pos) >> 1)) {
            throw JsError('InternalError: truncated wire stream');
          }
          posAligned = true;
          final map = <dynamic, dynamic>{};
          objs.add(map);
          val = map;
          if (count > 0) {
            opened = true;
            if (parent != null) {
              if (isListParent) {
                (parent as List)[listIdx] = map;
              } else {
                (parent as Map)[keyOrIndex] = map;
              }
            } else {
              rootResult = map;
            }
            stackObj.add(map);
            stackKind.add(1);
            stackIdx.add(0);
            stackCount.add(count);
          }
          break;
        case QjsWireTag.array:
          if (wireLen - pos < 4) {
            throw JsError('InternalError: truncated wire stream');
          }
          final len = data.getUint32(pos, Endian.host);
          pos += 4;
          if (len > wireLen - pos) {
            throw JsError('InternalError: truncated wire stream');
          }
          posAligned = true;
          final list = List<dynamic>.filled(len, null, growable: true);
          objs.add(list);
          val = list;
          if (len > 0) {
            opened = true;
            if (parent != null) {
              if (isListParent) {
                (parent as List)[listIdx] = list;
              } else {
                (parent as Map)[keyOrIndex] = list;
              }
            } else {
              rootResult = list;
            }
            stackObj.add(list);
            stackKind.add(0);
            stackIdx.add(0);
            stackCount.add(len);
          }
          break;
        case QjsWireTag.float64:
          if (wireLen - pos < 8) {
            throw JsError('InternalError: truncated wire stream');
          }
          val = data.getFloat64(pos, Endian.host);
          pos += 8;
          posAligned = true;
          break;
        case QjsWireTag.nullVal:
          posAligned = true;
          val = null;
          break;
        case QjsWireTag.boolFalse:
          posAligned = true;
          val = false;
          break;
        case QjsWireTag.boolTrue:
          posAligned = true;
          val = true;
          break;
        case QjsWireTag.str8:
          if (wireLen - pos < 4) {
            throw JsError('InternalError: truncated wire stream');
          }
          final len = data.getUint32(pos, Endian.host);
          pos += 4;
          if (wireLen - pos < len) {
            throw JsError('InternalError: truncated wire stream');
          }
          final start = pos;
          pos += len;
          posAligned = true;
          val = len == 0 ? '' : String.fromCharCodes(buf, start, start + len);
          break;
        case QjsWireTag.str16:
          if (wireLen - pos < 4) {
            throw JsError('InternalError: truncated wire stream');
          }
          final len = data.getUint32(pos, Endian.host);
          pos += 4;
          if (len > ((wireLen - pos) >> 1)) {
            throw JsError('InternalError: truncated wire stream');
          }
          final start = pos;
          pos += len << 1;
          posAligned = true;
          val = _readWireUtf16(data, start, len);
          break;
        case QjsWireTag.int32Array:
          if (wireLen - pos < 4) {
            throw JsError('InternalError: truncated wire stream');
          }
          final len = data.getUint32(pos, Endian.host);
          pos += 4;
          if (len > ((wireLen - pos) >> 2)) {
            throw JsError('InternalError: truncated wire stream');
          }
          final start = pos;
          pos += len << 2;
          posAligned = true;
          final list = List<dynamic>.filled(len, null, growable: true);
          objs.add(list);
          var p = start;
          for (var i = 0; i < len; i++) {
            list[i] = data.getInt32(p, Endian.host);
            p += 4;
          }
          val = list;
          break;
        case QjsWireTag.float64Array:
          if (wireLen - pos < 4) {
            throw JsError('InternalError: truncated wire stream');
          }
          final len = data.getUint32(pos, Endian.host);
          pos += 4;
          if (len > ((wireLen - pos) >> 3)) {
            throw JsError('InternalError: truncated wire stream');
          }
          final start = pos;
          pos += len << 3;
          posAligned = true;
          final list = List<dynamic>.filled(len, null, growable: true);
          objs.add(list);
          var p = start;
          for (var i = 0; i < len; i++) {
            list[i] = data.getFloat64(p, Endian.host);
            p += 8;
          }
          val = list;
          break;
        case QjsWireTag.backref:
          if (wireLen - pos < 4) {
            throw JsError('InternalError: truncated wire stream');
          }
          final id = data.getUint32(pos, Endian.host);
          pos += 4;
          posAligned = true;
          if (id >= objs.length) {
            throw JsError('InternalError: invalid wire backref $id');
          }
          val = objs[id];
          break;
        case QjsWireTag.bigInt64:
          if (wireLen - pos < 8) {
            throw JsError('InternalError: truncated wire stream');
          }
          final raw = data.getInt64(pos, Endian.host);
          pos += 8;
          posAligned = true;
          val = BigInt.from(raw);
          break;
        case QjsWireTag.dartObject:
          if (wireLen - pos < 8) {
            throw JsError('InternalError: truncated wire stream');
          }
          final opaqueId = data.getUint64(pos, Endian.host);
          pos += 8;
          posAligned = true;
          final ref = opaque?.refById(opaqueId);
          val = ref is _DartObject ? ref._obj : null;
          break;
        case QjsWireTag.typedArrayInline:
          if (wireLen - pos < 8) {
            throw JsError('InternalError: truncated wire stream');
          }
          final taType = data.getInt32(pos, Endian.host);
          final byteLen = data.getUint32(pos + 4, Endian.host);
          pos += 8;
          if (wireLen - pos < byteLen) {
            throw JsError('InternalError: truncated wire stream');
          }
          final start = pos;
          pos += byteLen;
          posAligned = true;
          final copy = Uint8List(byteLen);
          if (byteLen > 0) {
            copy.setRange(0, byteLen, buf, start);
          }
          val = _wrapCopiedBytesAsTypedData(copy, taType);
          break;
        case QjsWireTag.arrayBufferInline:
          if (wireLen - pos < 4) {
            throw JsError('InternalError: truncated wire stream');
          }
          final byteLen = data.getUint32(pos, Endian.host);
          pos += 4;
          if (wireLen - pos < byteLen) {
            throw JsError('InternalError: truncated wire stream');
          }
          final start = pos;
          pos += byteLen;
          posAligned = true;
          final copy = Uint8List(byteLen);
          if (byteLen > 0) {
            copy.setRange(0, byteLen, buf, start);
          }
          val = copy;
          break;
        case QjsWireTag.typedArrayExternal:
          if (wireLen - pos < 29) {
            throw JsError('InternalError: truncated wire stream');
          }
          final taType = data.getInt32(pos, Endian.host);
          final byteLen = data.getUint64(pos + 4, Endian.host);
          final dataPtr = Pointer<Uint8>.fromAddress(
            data.getUint64(pos + 12, Endian.host),
          );
          final tokenPtr = Pointer<Void>.fromAddress(
            data.getUint64(pos + 20, Endian.host),
          );
          final finalizerKind = buf[pos + 28];
          pos += 29;
          posAligned = true;
          val = _attachExternalTypedData(
            dataPtr,
            byteLen,
            tokenPtr,
            finalizerKind,
            taType,
          );
          break;
        case QjsWireTag.arrayBufferExternal:
          if (wireLen - pos < 25) {
            throw JsError('InternalError: truncated wire stream');
          }
          final byteLen = data.getUint64(pos, Endian.host);
          final dataPtr = Pointer<Uint8>.fromAddress(
            data.getUint64(pos + 8, Endian.host),
          );
          final tokenPtr = Pointer<Void>.fromAddress(
            data.getUint64(pos + 16, Endian.host),
          );
          final finalizerKind = buf[pos + 24];
          pos += 25;
          posAligned = true;
          val = _attachExternalBytes(dataPtr, byteLen, tokenPtr, finalizerKind);
          break;
        case QjsWireTag.handle:
          if (wireLen - pos < 4) {
            throw JsError('InternalError: truncated wire stream');
          }
          final hidx = data.getUint32(pos, Endian.host);
          pos += 4;
          posAligned = true;
          deferredHandles?.add(
            _DeferredWireHandle(
              parent,
              isListParent ? listIdx : keyOrIndex,
              hidx,
            ),
          );
          val = null;
          break;
        default:
          throw JsError('InternalError: unknown wire tag $tag');
      }

      if (!opened) {
        if (parent == null) {
          return val;
        }
        if (isListParent) {
          (parent as List)[listIdx] = val;
        } else {
          (parent as Map)[keyOrIndex] = val;
        }
      }

      if (stackObj.isEmpty) {
        return rootResult;
      }

      final top = stackObj.length - 1;
      parent = stackObj[top];
      final idx = stackIdx[top];
      final count = stackCount[top];
      final kind = stackKind[top];
      final nextIdx = idx + 1;
      if (nextIdx == count) {
        stackObj.removeLast();
        stackKind.removeLast();
        stackIdx.removeLast();
        stackCount.removeLast();
      } else {
        stackIdx[top] = nextIdx;
      }
      if (kind == 0) {
        isListParent = true;
        listIdx = idx;
      } else {
        isListParent = false;
        posAligned = false;
        if (pos >= wireLen) {
          throw JsError('InternalError: truncated wire stream');
        }
        final ktag = buf[pos++];
        switch (ktag) {
          case QjsWireTag.keyRefU8:
            if (pos >= wireLen) {
              throw JsError('InternalError: truncated wire stream');
            }
            final id = buf[pos++];
            posAligned = true;
            if (id >= keys.length) {
              throw JsError('InternalError: invalid wire key ref $id');
            }
            keyOrIndex = keys[id];
            break;
          case QjsWireTag.keyDef8Tiny:
            if (pos >= wireLen) {
              throw JsError('InternalError: truncated wire stream');
            }
            final len = buf[pos++];
            if (wireLen - pos < len) {
              throw JsError('InternalError: truncated wire stream');
            }
            final start = pos;
            pos += len;
            posAligned = true;
            final String s;
            if (len == 0) {
              s = '';
            } else if (len == 1) {
              s = String.fromCharCode(buf[start]);
            } else {
              s = String.fromCharCodes(buf, start, start + len);
            }
            keys.add(s);
            keyOrIndex = s;
            break;
          case QjsWireTag.keyDef8:
            if (wireLen - pos < 4) {
              throw JsError('InternalError: truncated wire stream');
            }
            final len = data.getUint32(pos, Endian.host);
            pos += 4;
            if (wireLen - pos < len) {
              throw JsError('InternalError: truncated wire stream');
            }
            final start = pos;
            pos += len;
            posAligned = true;
            final s = len == 0
                ? ''
                : String.fromCharCodes(buf, start, start + len);
            keys.add(s);
            keyOrIndex = s;
            break;
          case QjsWireTag.keyDef16:
            if (wireLen - pos < 4) {
              throw JsError('InternalError: truncated wire stream');
            }
            final len = data.getUint32(pos, Endian.host);
            pos += 4;
            if (len > ((wireLen - pos) >> 1)) {
              throw JsError('InternalError: truncated wire stream');
            }
            final start = pos;
            pos += len << 1;
            posAligned = true;
            final s = _readWireUtf16(data, start, len);
            keys.add(s);
            keyOrIndex = s;
            break;
          case QjsWireTag.keyRefU32:
            if (wireLen - pos < 4) {
              throw JsError('InternalError: truncated wire stream');
            }
            final id = data.getUint32(pos, Endian.host);
            pos += 4;
            posAligned = true;
            if (id >= keys.length) {
              throw JsError('InternalError: invalid wire key ref $id');
            }
            keyOrIndex = keys[id];
            break;
          default:
            throw JsError('InternalError: unknown wire key tag $ktag');
        }
      }
    }
  } catch (_) {
    if (posAligned) {
      _releaseUnreadWireExternalTokens(buf, data, pos, wireLen);
    }
    rethrow;
  } finally {
    objs.clear();
    keys.clear();
    stackObj.clear();
    stackKind.clear();
    stackIdx.clear();
    stackCount.clear();
  }
}

/// Resolves deferred `QJS_WIRE_HANDLE` slots AFTER the wire stream has finished
/// and `FastBridgeFrame` has been released. Always frees every native handle
/// and the handle array itself, even on error.
dynamic _resolveDeferredWireHandles(
  Pointer<JSContext> ctx,
  dynamic root,
  int handleCount,
  int handlesAddr,
  List<_DeferredWireHandle> deferred,
) {
  final handlesBase = handlesAddr;
  final resolved = <dynamic>[];
  try {
    final cache = <int, dynamic>{};
    final op = runtimeOpaqueForContext(ctx);
    if (op != null) op.activeCallDepth++;
    jsBeginCall(ctx);
    try {
      for (final slot in deferred) {
        final hPtr = Pointer<JSValue>.fromAddress(
          handlesBase + slot.handleIndex * sizeOfJSValue,
        );
        final v = _jsToDart(ctx, hPtr, cache: cache);
        resolved.add(v);
        final c = slot.container;
        if (c == null) {
          root = v;
        } else if (c is List) {
          c[slot.keyOrIndex as int] = v;
        } else {
          (c as Map)[slot.keyOrIndex] = v;
        }
      }
    } finally {
      jsEndCall(ctx);
      if (op != null) op.activeCallDepth--;
    }
    return root;
  } catch (e) {
    for (final v in resolved) {
      JsRef.freeRecursive(v);
    }
    throw e is JsError ? e : JsError(e);
  } finally {
    for (var i = 0; i < handleCount; i++) {
      jsFreeValue(
        ctx,
        Pointer<JSValue>.fromAddress(handlesBase + i * sizeOfJSValue),
        free: false,
      );
    }
    if (handlesBase != 0) {
      jsLibcFree(Pointer<Void>.fromAddress(handlesBase));
    }
  }
}

/// Unpacks the packed result from [frame] produced by [jsEvalFast] or
/// [jsCallFast] and ALWAYS releases [frame] before returning or throwing.
dynamic _unpackFastResult(
  Pointer<JSContext> ctx,
  Pointer<JSRuntime> rt,
  RuntimeOpaque? opaque,
  FastBridgeFrame frame,
  int flags,
) {
  final hdr = frame.resHeader;
  final kind = hdr[0];
  var frameReleased = false;

  try {
    switch (kind) {
      case FastResKind.nullOrUndef:
        frameReleased = true;
        releaseFastBridgeFrame();
        if ((flags & 2) != 0) drainFreedDartObjects(rt, opaque);
        return null;
      case FastResKind.boolean:
        final b = hdr[1] != 0;
        frameReleased = true;
        releaseFastBridgeFrame();
        if ((flags & 2) != 0) drainFreedDartObjects(rt, opaque);
        return b;
      case FastResKind.int64:
        final i = hdr[1];
        frameReleased = true;
        releaseFastBridgeFrame();
        if ((flags & 2) != 0) drainFreedDartObjects(rt, opaque);
        return i;
      case FastResKind.float64:
        final d = frame.resFloat64[1];
        frameReleased = true;
        releaseFastBridgeFrame();
        if ((flags & 2) != 0) drainFreedDartObjects(rt, opaque);
        return d;
      case FastResKind.bigInt64:
        final b = BigInt.from(hdr[1]);
        frameReleased = true;
        releaseFastBridgeFrame();
        if ((flags & 2) != 0) drainFreedDartObjects(rt, opaque);
        return b;
      case FastResKind.str8Inline:
        final len = hdr[1];
        final s = len == 0
            ? ''
            : String.fromCharCodes(frame.resPayloadBytes, 0, len);
        frameReleased = true;
        releaseFastBridgeFrame();
        if ((flags & 2) != 0) drainFreedDartObjects(rt, opaque);
        return s;
      case FastResKind.str16Inline:
        final len = hdr[1];
        final s = len == 0
            ? ''
            : String.fromCharCodes(frame.resPayloadU16, 0, len);
        frameReleased = true;
        releaseFastBridgeFrame();
        if ((flags & 2) != 0) drainFreedDartObjects(rt, opaque);
        return s;
      case FastResKind.strLong:
        final len = hdr[1];
        final isWide = hdr[2] != 0;
        final sptrAddr = hdr[3];
        final ownedPtr = Pointer<JSValue>.fromAddress(hdr[4]);
        frameReleased = true;
        releaseFastBridgeFrame();
        try {
          if (len == 0) return '';
          return isWide
              ? String.fromCharCodes(
                  Pointer<Uint16>.fromAddress(sptrAddr).asTypedList(len),
                )
              : String.fromCharCodes(
                  Pointer<Uint8>.fromAddress(sptrAddr).asTypedList(len),
                );
        } finally {
          jsFreeValue(ctx, ownedPtr);
          if ((flags & 2) != 0) drainFreedDartObjects(rt, opaque);
        }
      case FastResKind.typedArrayInline:
      case FastResKind.arrayBufferInline:
        final taType = hdr[1];
        final byteLen = hdr[2];
        final copy = Uint8List(byteLen);
        if (byteLen > 0) {
          copy.setRange(0, byteLen, frame.resPayloadBytes);
        }
        frameReleased = true;
        releaseFastBridgeFrame();
        if ((flags & 2) != 0) drainFreedDartObjects(rt, opaque);
        return kind == FastResKind.typedArrayInline
            ? _wrapCopiedBytesAsTypedData(copy, taType)
            : copy;
      case FastResKind.typedArrayExternal:
      case FastResKind.arrayBufferExternal:
        final taType = hdr[1];
        final byteLen = hdr[2];
        final dataPtr = Pointer<Uint8>.fromAddress(hdr[3]);
        final tokenPtr = Pointer<Void>.fromAddress(hdr[4]);
        final finalizerKind = hdr[5];
        frameReleased = true;
        releaseFastBridgeFrame();
        if ((flags & 2) != 0) drainFreedDartObjects(rt, opaque);
        return kind == FastResKind.typedArrayExternal
            ? _attachExternalTypedData(
                dataPtr,
                byteLen,
                tokenPtr,
                finalizerKind,
                taType,
              )
            : _attachExternalBytes(dataPtr, byteLen, tokenPtr, finalizerKind);
      case FastResKind.dartObject:
        final opaqueId = hdr[1];
        // Read before draining deferred destructors in case JS just released
        // the wrapper's last reference.
        final ref = opaque?.refById(opaqueId);
        final obj = ref is _DartObject ? ref._obj : null;
        frameReleased = true;
        releaseFastBridgeFrame();
        if ((flags & 2) != 0) drainFreedDartObjects(rt, opaque);
        return obj;
      case FastResKind.wireInline:
        final wireLen = hdr[1];
        final handleCount = hdr[2];
        final handlesAddr = hdr[3];
        final deferred = handleCount > 0 ? <_DeferredWireHandle>[] : null;
        dynamic root;
        try {
          root = _decodeWireStream(
            frame.resPayloadBytes,
            frame.resPayloadData,
            wireLen,
            opaque,
            deferred,
          );
        } catch (_) {
          frameReleased = true;
          releaseFastBridgeFrame();
          if (handleCount > 0) {
            for (var i = 0; i < handleCount; i++) {
              jsFreeValue(
                ctx,
                Pointer<JSValue>.fromAddress(handlesAddr + i * sizeOfJSValue),
                free: false,
              );
            }
            jsLibcFree(Pointer<Void>.fromAddress(handlesAddr));
          }
          if ((flags & 2) != 0 || handleCount > 0) {
            drainFreedDartObjects(rt, opaque);
          }
          rethrow;
        }
        frameReleased = true;
        releaseFastBridgeFrame();
        if (handleCount > 0) {
          root = _resolveDeferredWireHandles(
            ctx,
            root,
            handleCount,
            handlesAddr,
            deferred!,
          );
        }
        if ((flags & 2) != 0 || handleCount > 0) {
          drainFreedDartObjects(rt, opaque);
        }
        return root;
      case FastResKind.wireAlloc:
        final wireLen = hdr[1];
        final handleCount = hdr[2];
        final handlesAddr = hdr[3];
        final wirePtr = Pointer<Uint8>.fromAddress(hdr[4]);
        frameReleased = true;
        releaseFastBridgeFrame();
        final deferred = handleCount > 0 ? <_DeferredWireHandle>[] : null;
        dynamic root;
        try {
          final wireBytes = wirePtr.asTypedList(wireLen);
          root = _decodeWireStream(
            wireBytes,
            ByteData.sublistView(wireBytes),
            wireLen,
            opaque,
            deferred,
          );
        } catch (_) {
          if (handleCount > 0) {
            for (var i = 0; i < handleCount; i++) {
              jsFreeValue(
                ctx,
                Pointer<JSValue>.fromAddress(handlesAddr + i * sizeOfJSValue),
                free: false,
              );
            }
            jsLibcFree(Pointer<Void>.fromAddress(handlesAddr));
          }
          if ((flags & 2) != 0 || handleCount > 0) {
            drainFreedDartObjects(rt, opaque);
          }
          rethrow;
        } finally {
          jsLibcFree(wirePtr.cast<Void>());
        }
        if (handleCount > 0) {
          root = _resolveDeferredWireHandles(
            ctx,
            root,
            handleCount,
            handlesAddr,
            deferred!,
          );
        }
        if ((flags & 2) != 0 || handleCount > 0) {
          drainFreedDartObjects(rt, opaque);
        }
        return root;
      case FastResKind.exception:
        frameReleased = true;
        releaseFastBridgeFrame();
        if ((flags & 2) != 0) drainFreedDartObjects(rt, opaque);
        throw _parseJSException(ctx);
      case FastResKind.handle:
        final handlePtr = Pointer<JSValue>.fromAddress(hdr[1]);
        frameReleased = true;
        releaseFastBridgeFrame();
        try {
          return _jsToDart(ctx, handlePtr);
        } catch (e) {
          throw e is JsError ? e : JsError(e);
        } finally {
          jsFreeValue(ctx, handlePtr);
          drainFreedDartObjects(rt, opaque);
        }
      default:
        frameReleased = true;
        releaseFastBridgeFrame();
        if ((flags & 2) != 0) drainFreedDartObjects(rt, opaque);
        return null;
    }
  } finally {
    if (!frameReleased) releaseFastBridgeFrame();
  }
}
