/*
 * @Description: wrapper
 * @Author: ekibun
 * @Date: 2020-09-19 22:07:47
 * @LastEditors: ekibun
 * @LastEditTime: 2020-12-02 11:14:03
 */
part of 'quickjs_runtime.dart';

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
  if (err is! JsError) {
    err = JsError(err);
  }
  if (err.interruptReason == null) {
    final reason = jsTakeRuntimeInterruptReason(jsGetRuntime(ctx));
    if (reason != JsInterruptReason.none) {
      err = err.copyWith(interruptReason: reason);
    }
  }
  return err;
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
  final Uint8List bytes = val is Uint8List
      ? val
      : val.buffer.asUint8List(val.offsetInBytes, byteLength);
  jsBridgeStatsRecordCopy(byteLength);
  ptr.asTypedList(byteLength).setAll(0, bytes);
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

void _checkBridgeBufferLimit(Pointer<JSContext> ctx, int byteLength) {
  final limit = runtimeOpaques[jsGetRuntime(ctx)]?.memoryLimit;
  if (limit != null && limit > 0 && byteLength > limit) {
    throw JsError('Bridge buffer exceeds the runtime memory limit');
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
  if (val is _JSObject) return jsDupValue(ctx, val._val!);
  if (val is Future) {
    final resolvingFunc = calloc<Uint8>(sizeOfJSValue * 2).cast<JSValue>();
    final resolvingFunc2 = Pointer<JSValue>.fromAddress(
      resolvingFunc.address + sizeOfJSValue,
    );
    final Pointer<JSValue> ret;
    final _JSFunction res;
    final _JSFunction rej;
    try {
      ret = jsNewPromiseCapability(ctx, resolvingFunc);
      if (jsIsException(ret) != 0) {
        return ret;
      }
      try {
        res = _jsToDart(ctx, resolvingFunc);
        rej = _jsToDart(ctx, resolvingFunc2);
      } finally {
        jsFreeValue(ctx, resolvingFunc, free: false);
        jsFreeValue(ctx, resolvingFunc2, free: false);
      }
    } finally {
      calloc.free(resolvingFunc);
    }
    final refRes = _DartObject(ctx, res);
    final refRej = _DartObject(ctx, rej);
    res.free();
    rej.free();
    val
        .then(
          (value) {
            // Engine may already be disposed (JSValue released).
            try {
              res.invoke([value]);
            } catch (_) {}
          },
          onError: (e) {
            try {
              rej.invoke([e]);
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
    ptr.asTypedList(bytes.length).setAll(0, bytes);
    return jsNewArrayBufferOwned(ctx, ptr, bytes.length);
  }
  if (cache == null) {
    // The top-level call owns the cache. Entries hold their own duplicated
    // handles: jsDefinePropertyValue* deletes the value pointer it consumes.
    final ownedCache = <dynamic, Pointer<JSValue>>{};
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
      runtimeOpaques[jsGetRuntime(ctx)]?.dartObjectClassId ?? 0;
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
        // top-level conversion inside one timeout window.
        jsBeginCall(ctx);
        try {
          return _jsToDart(ctx, val, cache: {}, depth: depth);
        } finally {
          jsEndCall(ctx);
        }
      }
      final rt = jsGetRuntime(ctx);
      final dartObjectClassId = runtimeOpaques[rt]?.dartObjectClassId ?? 0;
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
        final dartObject = _DartObject.fromAddress(rt, opaqueId);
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
                completer.completeError(e);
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

/// Encodes one Dart argument into [frame]'s native argument buffer for
/// [jsCallFast]. Complex values fall back to [_dartToJs] and record their
/// temporary native handle in [addTempHandle]. Owned byte buffers allocated
/// before [jsCallFast] are recorded via [addOwnedBuffer] so pre-call errors
/// never leak native memory.
int _encodeFastArg(
  Pointer<JSContext> ctx,
  FastBridgeFrame frame,
  int offset,
  dynamic val,
  void Function(Pointer<JSValue>) addTempHandle,
  void Function(Pointer<Uint8>) addOwnedBuffer,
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
    frame.ensureArgCapacity(offset + 9, offset);
    frame.argBytes[offset] = FastArgTag.jsValueHandle;
    frame.argData.setUint64(offset + 1, handle.address, Endian.host);
    return offset + 9;
  }
  if (val is TypedData) {
    final kind = _typedDataKind(val);
    if (kind != null) {
      final byteLength = val.lengthInBytes;
      _checkBridgeBufferLimit(ctx, byteLength);
      final ptr = jsAllocBuffer(byteLength);
      if (ptr.address == 0) throw JsError('Out of memory');
      addOwnedBuffer(ptr);
      if (byteLength > 0) {
        final Uint8List bytes = val is Uint8List
            ? val
            : val.buffer.asUint8List(val.offsetInBytes, byteLength);
        ptr.asTypedList(byteLength).setAll(0, bytes);
      }
      frame.ensureArgCapacity(offset + 21, offset);
      frame.argBytes[offset] = FastArgTag.typedArrayOwned;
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
    addOwnedBuffer(ptr);
    frame.ensureArgCapacity(offset + 21, offset);
    frame.argBytes[offset] = FastArgTag.typedArrayTransfer;
    final data = frame.argData;
    data.setInt32(
      offset + 1,
      jsTypedArrayTransferNativeType(val),
      Endian.host,
    );
    data.setUint64(offset + 5, val.byteLength, Endian.host);
    data.setUint64(offset + 13, ptr.address, Endian.host);
    return offset + 21;
  }
  if (val is ByteBuffer) {
    final bytes = val.asUint8List();
    _checkBridgeBufferLimit(ctx, bytes.length);
    final ptr = jsAllocBuffer(bytes.length);
    if (ptr.address == 0) throw JsError('Out of memory');
    addOwnedBuffer(ptr);
    if (bytes.isNotEmpty) {
      ptr.asTypedList(bytes.length).setAll(0, bytes);
    }
    frame.ensureArgCapacity(offset + 17, offset);
    frame.argBytes[offset] = FastArgTag.arrayBufferOwned;
    final data = frame.argData;
    data.setUint64(offset + 1, bytes.length, Endian.host);
    data.setUint64(offset + 9, ptr.address, Endian.host);
    return offset + 17;
  }
  if (val is BigInt && val.bitLength <= 63) {
    frame.ensureArgCapacity(offset + 9, offset);
    frame.argBytes[offset] = FastArgTag.bigInt64;
    frame.argData.setInt64(offset + 1, val.toInt(), Endian.host);
    return offset + 9;
  }
  final jsVal = _dartToJs(ctx, val);
  addTempHandle(jsVal);
  frame.ensureArgCapacity(offset + 9, offset);
  frame.argBytes[offset] = FastArgTag.jsValueHandle;
  frame.argData.setUint64(offset + 1, jsVal.address, Endian.host);
  return offset + 9;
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
  void releaseOnce() {
    if (!frameReleased) {
      frameReleased = true;
      releaseFastBridgeFrame();
    }
  }

  try {
    switch (kind) {
      case FastResKind.nullOrUndef:
        releaseOnce();
        if ((flags & 2) != 0) drainFreedDartObjects(rt, opaque);
        return null;
      case FastResKind.boolean:
        final b = hdr[1] != 0;
        releaseOnce();
        if ((flags & 2) != 0) drainFreedDartObjects(rt, opaque);
        return b;
      case FastResKind.int64:
        final i = hdr[1];
        releaseOnce();
        if ((flags & 2) != 0) drainFreedDartObjects(rt, opaque);
        return i;
      case FastResKind.float64:
        final d = frame.resFloat64[1];
        releaseOnce();
        if ((flags & 2) != 0) drainFreedDartObjects(rt, opaque);
        return d;
      case FastResKind.bigInt64:
        final b = BigInt.from(hdr[1]);
        releaseOnce();
        if ((flags & 2) != 0) drainFreedDartObjects(rt, opaque);
        return b;
      case FastResKind.str8Inline:
        final len = hdr[1];
        final s = len == 0
            ? ''
            : String.fromCharCodes(frame.resPayloadBytes, 0, len);
        releaseOnce();
        if ((flags & 2) != 0) drainFreedDartObjects(rt, opaque);
        return s;
      case FastResKind.str16Inline:
        final len = hdr[1];
        final s = len == 0
            ? ''
            : String.fromCharCodes(frame.resPayloadU16, 0, len);
        releaseOnce();
        if ((flags & 2) != 0) drainFreedDartObjects(rt, opaque);
        return s;
      case FastResKind.strLong:
        final len = hdr[1];
        final isWide = hdr[2] != 0;
        final sptrAddr = hdr[3];
        final ownedPtr = Pointer<JSValue>.fromAddress(hdr[4]);
        releaseOnce();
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
        releaseOnce();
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
        releaseOnce();
        if ((flags & 2) != 0) drainFreedDartObjects(rt, opaque);
        final Uint8List bytes;
        try {
          bytes = dataPtr.asTypedList(
            byteLen,
            finalizer: malloc.nativeFree,
            token: tokenPtr,
          );
        } catch (_) {
          malloc.free(tokenPtr);
          rethrow;
        }
        return kind == FastResKind.typedArrayExternal
            ? _wrapCopiedBytesAsTypedData(bytes, taType)
            : bytes;
      case FastResKind.dartObject:
        final opaqueId = hdr[1];
        // Read before draining deferred destructors in case JS just released
        // the wrapper's last reference.
        final ref = opaque?.refById(opaqueId);
        final obj = ref is _DartObject ? ref._obj : null;
        releaseOnce();
        if ((flags & 2) != 0) drainFreedDartObjects(rt, opaque);
        return obj;
      case FastResKind.exception:
        releaseOnce();
        if ((flags & 2) != 0) drainFreedDartObjects(rt, opaque);
        throw _parseJSException(ctx);
      case FastResKind.handle:
        final handlePtr = Pointer<JSValue>.fromAddress(hdr[1]);
        releaseOnce();
        try {
          return _jsToDart(ctx, handlePtr);
        } catch (e) {
          throw e is JsError ? e : JsError(e);
        } finally {
          jsFreeValue(ctx, handlePtr);
          drainFreedDartObjects(rt, opaque);
        }
      default:
        releaseOnce();
        if ((flags & 2) != 0) drainFreedDartObjects(rt, opaque);
        return null;
    }
  } finally {
    releaseOnce();
  }
}
