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
    if (jsIsException(prop) != 0) {
      final exc = jsGetException(ctx);
      if (exc.address != 0) jsFreeValue(ctx, exc);
      return null;
    }
    final tag = jsValueGetTag(prop);
    if (tag == JSTag.undefined || tag == JSTag.nullTag) return null;
    if (tag != JSTag.string && tag != JSTag.stringRope) return null;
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
  int depth = 0,
}) {
  final jsAtomVal = _dartToJs(ctx, key, cache: cache, depth: depth);
  var jsAtom = 0;
  try {
    jsAtom = jsValueToAtom(ctx, jsAtomVal);
    if (jsAtom == 0) throw _parseJSException(ctx);
    final jsVal = _dartToJs(ctx, val, cache: cache, depth: depth);
    if (jsDefinePropertyValue(ctx, obj, jsAtom, jsVal, JSProp.cWE) < 0) {
      throw _parseJSException(ctx);
    }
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
  if (jsAtom == 0) {
    jsFreeValue(ctx, jsAtomVal);
    return jsEXCEPTION();
  }
  final jsProp = jsGetProperty(ctx, obj, jsAtom);
  jsFreeAtom(ctx, jsAtom);
  jsFreeValue(ctx, jsAtomVal);
  return jsProp;
}

/// Maximum recursion depth for fallback Dart-side [_dartToJs] traversal so
/// deeply nested graphs fail cleanly with [JsError] before overflowing Dart's
/// native call stack.
const int _kMaxDartToJsDepth = 512;

Pointer<JSValue> _dartToJs(
  Pointer<JSContext> ctx,
  dynamic val, {
  Map<dynamic, Pointer<JSValue>>? cache,
  int depth = 0,
}) {
  if (depth > _kMaxDartToJsDepth) {
    throw JsError('RangeError: Maximum object conversion depth exceeded');
  }
  if (val == null) return jsUNDEFINED();
  // Check JsError before Error/Exception: JsError implements Exception and
  // would otherwise recurse infinitely.
  if (val is JsError) {
    final ret = jsNewError(ctx);
    final errorName = (val.category != null && val.category!.isNotEmpty)
        ? val.category!
        : "Error";
    var jsMessage = val.message;
    final prefix = '$errorName: ';
    if (jsMessage.startsWith(prefix)) {
      jsMessage = jsMessage.substring(prefix.length);
    } else if (jsMessage == errorName) {
      jsMessage = '';
    }
    _definePropertyValue(ctx, ret, "name", errorName);
    _definePropertyValue(ctx, ret, "message", jsMessage);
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
    final bigIntCtor = runtimeOpaqueForContext(ctx)?.intrinsicBigInt;
    if (bigIntCtor == null) {
      throw JsError('Failed to create BigInt from Dart value');
    }
    final strVal = jsNewString(ctx, val.toString());
    if (jsIsException(strVal) != 0) {
      jsFreeValue(ctx, strVal);
      throw _parseJSException(ctx);
    }
    final undef = jsUNDEFINED();
    final Pointer<JSValue> jsVal;
    try {
      jsVal = jsCall(ctx, bigIntCtor, undef, [strVal]);
    } finally {
      jsFreeValue(ctx, strVal);
      jsFreeValue(ctx, undef);
    }
    if (jsIsException(jsVal) != 0) {
      jsFreeValue(ctx, jsVal);
      throw _parseJSException(ctx);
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
      return _dartToJs(ctx, val, cache: ownedCache, depth: depth);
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
    if (ret.address == 0 || jsIsException(ret) != 0) {
      if (ret.address != 0) jsFreeValue(ctx, ret);
      throw _parseJSException(ctx);
    }
    final dup = jsDupValue(ctx, ret);
    if (dup.address == 0) {
      jsFreeValue(ctx, ret);
      throw _parseJSException(ctx);
    }
    cache[val] = dup;
    try {
      for (int i = 0; i < val.length; ++i) {
        final jsItem = _dartToJs(ctx, val[i], cache: cache, depth: depth + 1);
        if (jsDefinePropertyValueUint32(ctx, ret, i, jsItem, JSProp.cWE) < 0) {
          throw _parseJSException(ctx);
        }
      }
      return ret;
    } catch (_) {
      jsFreeValue(ctx, ret);
      rethrow;
    }
  }
  if (val is Map) {
    final ret = jsNewObject(ctx);
    if (ret.address == 0 || jsIsException(ret) != 0) {
      if (ret.address != 0) jsFreeValue(ctx, ret);
      throw _parseJSException(ctx);
    }
    final dup = jsDupValue(ctx, ret);
    if (dup.address == 0) {
      jsFreeValue(ctx, ret);
      throw _parseJSException(ctx);
    }
    cache[val] = dup;
    try {
      for (MapEntry<dynamic, dynamic> entry in val.entries) {
        _definePropertyValue(
          ctx,
          ret,
          entry.key,
          entry.value,
          cache: cache,
          depth: depth + 1,
        );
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
  if (dartObject.address == 0 || jsIsException(dartObject) != 0) {
    if (dartObject.address != 0) jsFreeValue(ctx, dartObject);
    dartObjectRef.free();
    throw _parseJSException(ctx);
  }
  if (valWrap is JsInvokable) {
    final ret = jsNewCFunction(ctx, dartObject);
    jsFreeValue(ctx, dartObject);
    if (ret.address == 0 || jsIsException(ret) != 0) {
      if (ret.address != 0) jsFreeValue(ctx, ret);
      throw _parseJSException(ctx);
    }
    return ret;
  }
  return dartObject;
}

/// Maximum recursion depth for fallback Dart-side [_jsToDart] traversal so
/// deeply nested exotic objects/Proxies fail cleanly with [JsError] well before
/// Dart's native call stack overflows inside a `finally { jsFreeValue(...); }`
/// cleanup block.
const int _kMaxJsToDartDepth = 512;

Object? _unwrapDartObject(_DartObject dartObject) {
  final obj = dartObject._obj;
  if (obj is JsRef) obj.dup();
  return obj;
}

dynamic _jsToDart(
  Pointer<JSContext> ctx,
  Pointer<JSValue> val, {
  Map<int, dynamic>? cache,
  List<Pointer<JSValue>>? pinned,
  List<JsRef>? createdRefs,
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
    case JSTag.boolTag:
      return jsToBool(ctx, val) != 0;
    case JSTag.intTag:
      return jsToInt64(ctx, val);
    case JSTag.shortBigInt:
    case JSTag.bigInt:
      final bigIntStr = jsToCString(ctx, val);
      return BigInt.parse(bigIntStr);
    case JSTag.string:
    // Concatenation with a right operand over 512 chars yields a rope;
    // jsReadRawString flattens it without UTF-8 transcoding.
    case JSTag.stringRope:
      return jsReadRawString(ctx, val);
    case JSTag.exception:
      throw _parseJSException(ctx);
    case JSTag.object:
      if (cache == null) {
        // Getters and Proxy traps run JS during conversion: keep the whole
        // top-level conversion inside one timeout window and active call guard,
        // and pin every cached JSObject* handle until the walk finishes so
        // getters returning fresh objects cannot trigger LIFO ABA reuse.
        final op = runtimeOpaqueForContext(ctx);
        final topPinned = <Pointer<JSValue>>[];
        final ownedCreatedRefs = createdRefs ?? <JsRef>[];
        if (op != null) op.activeCallDepth++;
        jsBeginCall(ctx);
        try {
          return _jsToDart(
            ctx,
            val,
            cache: {},
            pinned: topPinned,
            createdRefs: ownedCreatedRefs,
            depth: depth,
          );
        } catch (_) {
          if (createdRefs == null) {
            for (var i = ownedCreatedRefs.length - 1; i >= 0; i--) {
              ownedCreatedRefs[i].free();
            }
          }
          rethrow;
        } finally {
          for (final handle in topPinned) {
            jsFreeValue(ctx, handle);
          }
          jsEndCall(ctx);
          if (op != null) op.activeCallDepth--;
        }
      }
      if (pinned == null) {
        final localPinned = <Pointer<JSValue>>[];
        final ownedCreatedRefs = createdRefs ?? <JsRef>[];
        try {
          return _jsToDart(
            ctx,
            val,
            cache: cache,
            pinned: localPinned,
            createdRefs: ownedCreatedRefs,
            depth: depth,
          );
        } catch (_) {
          if (createdRefs == null) {
            for (var i = ownedCreatedRefs.length - 1; i >= 0; i--) {
              ownedCreatedRefs[i].free();
            }
          }
          rethrow;
        } finally {
          for (final handle in localPinned) {
            jsFreeValue(ctx, handle);
          }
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
        if (dartObject != null) {
          final unwrapped = _unwrapDartObject(dartObject);
          if (unwrapped is JsRef) createdRefs?.add(unwrapped);
          return unwrapped;
        }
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
        final fn = _JSFunction(ctx, val);
        createdRefs?.add(fn);
        return fn;
      } else if (kind == QjsObjKind.error) {
        String err;
        try {
          err = jsToCString(ctx, val);
        } catch (_) {
          err = 'Error';
        }
        final pstack = _jsGetPropertyValue(ctx, val, 'stack');
        String? stack;
        try {
          if (jsIsException(pstack) != 0) {
            final exc = jsGetException(ctx);
            if (exc.address != 0) jsFreeValue(ctx, exc);
          } else {
            final truthy = jsToBool(ctx, pstack);
            if (truthy < 0) {
              final exc = jsGetException(ctx);
              if (exc.address != 0) jsFreeValue(ctx, exc);
            } else if (truthy != 0) {
              try {
                stack = jsToCString(ctx, pstack);
              } catch (_) {
                stack = null;
              }
            }
          }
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
        final thenCreatedRefs = <JsRef>[];
        final dynamic thenObj;
        try {
          thenObj = _jsToDart(
            ctx,
            jsPromiseThen,
            cache: cache,
            pinned: pinned,
            createdRefs: thenCreatedRefs,
            depth: depth + 1,
          );
        } catch (_) {
          for (var i = thenCreatedRefs.length - 1; i >= 0; i--) {
            thenCreatedRefs[i].free();
          }
          rethrow;
        } finally {
          jsFreeValue(ctx, jsPromiseThen);
        }
        if (thenObj is! _JSFunction) {
          for (var i = thenCreatedRefs.length - 1; i >= 0; i--) {
            thenCreatedRefs[i].free();
          }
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
            final lenTag = jsValueGetTag(jslength);
            if (lenTag == JSTag.symbol ||
                lenTag == JSTag.bigInt ||
                lenTag == JSTag.shortBigInt) {
              throw JsError('TypeError: Array length is not a valid number');
            }
            length = jsToInt64(ctx, jslength);
            if (lenTag == JSTag.object) {
              final pending = jsGetException(ctx);
              if (pending.address != 0) {
                try {
                  if (jsValueGetTag(pending) != JSTag.undefined) {
                    throw _parseJSException(ctx, pending);
                  }
                } finally {
                  jsFreeValue(ctx, pending);
                }
              }
            }
            if (length < 0) {
              throw JsError('RangeError: Invalid array length: $length');
            }
          } finally {
            jsFreeValue(ctx, jslength);
          }
        }
        final ret = List<dynamic>.filled(length, null, growable: true);
        cache[valptr] = ret;
        final dup = jsDupValue(ctx, val);
        if (dup.address != 0) pinned.add(dup);
        for (var i = 0; i < length; ++i) {
          final jsProp = jsGetPropertyUint32(ctx, val, i);
          try {
            ret[i] = _jsToDart(
              ctx,
              jsProp,
              cache: cache,
              pinned: pinned,
              createdRefs: createdRefs,
              depth: depth + 1,
            );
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
        const flags = JSGPN.stringMask | JSGPN.enumOnly;
        if (jsGetOwnPropertyNames(ctx, ptab, plen, val, flags) != 0) {
          malloc.free(plen);
          malloc.free(ptab);
          throw _parseJSException(ctx);
        }
        final len = plen.value;
        malloc.free(plen);
        final ret = <dynamic, dynamic>{};
        cache[valptr] = ret;
        final dup = jsDupValue(ctx, val);
        if (dup.address != 0) pinned.add(dup);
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
              ret[key] = _jsToDart(
                ctx,
                jsProp,
                cache: cache,
                pinned: pinned,
                createdRefs: createdRefs,
                depth: depth + 1,
              );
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
    case JSTag.nullTag:
    case JSTag.undefined:
    case JSTag.uninitialized:
    case JSTag.symbol:
      return null;
    default:
      assert(false, 'Unhandled QuickJS value tag: $tag');
      JsLogger.warning('Unhandled QuickJS value tag: $tag');
      return null;
  }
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
          if (obj != null) return _unwrapDartObject(obj);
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
