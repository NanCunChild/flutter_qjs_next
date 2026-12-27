part of 'quickjs_runtime.dart';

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
  int byteLength, {
  RuntimeOpaque? opaque,
  int pendingBytes = 0,
}) {
  final limit = (opaque ?? runtimeOpaqueForContext(ctx))?.memoryLimit;
  if (limit == null || limit <= 0) return;
  final totalRequested = pendingBytes + byteLength;
  if (totalRequested > limit) {
    throw JsError(
      'Bridge buffer exceeds the runtime memory limit',
      null,
      null,
      'InternalError',
      JsInterruptReason.memoryLimit,
    );
  }
  if (totalRequested > 0) {
    final rt = jsGetRuntime(ctx);
    if (jsRuntimeTrackedBytes(rt) + totalRequested > limit) {
      jsRunGC(rt);
      if (jsRuntimeTrackedBytes(rt) + totalRequested > limit) {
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
