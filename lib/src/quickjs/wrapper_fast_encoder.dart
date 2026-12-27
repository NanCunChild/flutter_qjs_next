part of 'quickjs_runtime.dart';

final Map<Object, int> _reusableArgContainerIds = Map<Object, int>.identity();
bool _reusableArgContainerIdsInUse = false;

int _encodeFastStringPayload(
  FastBridgeFrame frame,
  int offset,
  String val, {
  bool scrub = false,
}) {
  final len = val.length;
  frame.ensureArgCapacity(offset + 5 + len, offset, scrub: scrub);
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
  frame.ensureArgCapacity(payloadStart + byteLen, offset, scrub: scrub);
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
  final scrub = runtimeOpaqueForContext(ctx)?.scrubMemoryOnFree ?? false;
  if (val == null) {
    frame.ensureArgCapacity(offset + 1, offset, scrub: scrub);
    frame.argBytes[offset] = FastArgTag.undefined;
    return offset + 1;
  }
  if (val is int) {
    frame.ensureArgCapacity(offset + 9, offset, scrub: scrub);
    frame.argBytes[offset] = FastArgTag.int64;
    frame.argData.setInt64(offset + 1, val, Endian.host);
    return offset + 9;
  }
  if (val is String) {
    return _encodeFastStringPayload(frame, offset, val, scrub: scrub);
  }
  if (val is double) {
    frame.ensureArgCapacity(offset + 9, offset, scrub: scrub);
    frame.argBytes[offset] = FastArgTag.float64;
    frame.argData.setFloat64(offset + 1, val, Endian.host);
    return offset + 9;
  }
  if (val is bool) {
    frame.ensureArgCapacity(offset + 1, offset, scrub: scrub);
    frame.argBytes[offset] = val ? FastArgTag.boolTrue : FastArgTag.boolFalse;
    return offset + 1;
  }
  if (val is _JSObject) {
    final handle = val._val;
    if (handle == null) throw JsError('InternalError: JSValue released');
    if (val._ctx != ctx) {
      throw JsError('TypeError: JsRef belongs to a different QuickJsRuntime');
    }
    // Pin via jsDupValue into tempHandles so a preceding Map key's toString()
    // running in jsCallFast cannot UAF this handle by calling dispose().
    final dupHandle = jsDupValue(ctx, handle);
    if (dupHandle.address == 0) throw JsError('Out of memory');
    frame.tempHandles.add(dupHandle);
    frame.ensureArgCapacity(offset + 9, offset, scrub: scrub);
    frame.argBytes[offset] = FastArgTag.jsValueHandle;
    frame.argData.setUint64(offset + 1, dupHandle.address, Endian.host);
    return offset + 9;
  }
  // Check TypedData BEFORE List because TypedData lists implement List<num>.
  if (val is TypedData) {
    final kind = _typedDataKind(val);
    if (kind != null) {
      final byteLength = val.lengthInBytes;
      _checkBridgeBufferLimit(
        ctx,
        byteLength,
        pendingBytes: frame.encodedBinaryBytes,
      );
      if (byteLength <= _kFastArgInlineBinaryThreshold) {
        frame.ensureArgCapacity(offset + 9 + byteLength, offset, scrub: scrub);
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
        frame.encodedBinaryBytes += byteLength;
        return offset + 9 + byteLength;
      }
      final usePool = !scrub && byteLength <= _kFastArgPoolMaxBytes;
      final ptr = usePool
          ? jsAllocPooledBuffer(byteLength)
          : jsAllocBuffer(byteLength);
      if (ptr.address == 0) throw JsError('Out of memory');
      if (usePool) {
        frame.pooledBuffers.add(ptr);
      } else {
        frame.ownedBuffers.add(ptr);
        frame.ownedBufferLengths.add(byteLength);
      }
      if (byteLength > 0) {
        final Uint8List bytes = val is Uint8List
            ? val
            : val.buffer.asUint8List(val.offsetInBytes, byteLength);
        ptr.asTypedList(byteLength).setRange(0, byteLength, bytes);
      }
      frame.ensureArgCapacity(offset + 21, offset, scrub: scrub);
      frame.argBytes[offset] = usePool
          ? FastArgTag.typedArrayPooled
          : FastArgTag.typedArrayOwned;
      final data = frame.argData;
      data.setInt32(offset + 1, jsTypedArrayKindNativeValue(kind), Endian.host);
      data.setUint64(offset + 5, byteLength, Endian.host);
      data.setUint64(offset + 13, ptr.address, Endian.host);
      frame.encodedBinaryBytes += byteLength;
      return offset + 21;
    }
  }
  if (val is JsTypedArrayTransfer) {
    _checkBridgeBufferLimit(
      ctx,
      val.byteLength,
      pendingBytes: frame.encodedBinaryBytes,
    );
    final ptr = val.takeOwnership();
    frame.ownedBuffers.add(ptr);
    frame.ownedBufferLengths.add(val.byteLength);
    frame.ensureArgCapacity(offset + 21, offset, scrub: scrub);
    frame.argBytes[offset] = FastArgTag.typedArrayTransfer;
    final data = frame.argData;
    data.setInt32(offset + 1, jsTypedArrayTransferNativeType(val), Endian.host);
    data.setUint64(offset + 5, val.byteLength, Endian.host);
    data.setUint64(offset + 13, ptr.address, Endian.host);
    frame.encodedBinaryBytes += val.byteLength;
    return offset + 21;
  }
  if (val is ByteBuffer) {
    final bytes = val.asUint8List();
    final byteLength = bytes.length;
    _checkBridgeBufferLimit(
      ctx,
      byteLength,
      pendingBytes: frame.encodedBinaryBytes,
    );
    if (byteLength <= _kFastArgInlineBinaryThreshold) {
      frame.ensureArgCapacity(offset + 5 + byteLength, offset, scrub: scrub);
      final argBytes = frame.argBytes;
      argBytes[offset] = FastArgTag.arrayBufferInline;
      frame.argData.setUint32(offset + 1, byteLength, Endian.host);
      if (byteLength > 0) {
        argBytes.setRange(offset + 5, offset + 5 + byteLength, bytes);
      }
      frame.encodedBinaryBytes += byteLength;
      return offset + 5 + byteLength;
    }
    final usePool = !scrub && byteLength <= _kFastArgPoolMaxBytes;
    final ptr = usePool
        ? jsAllocPooledBuffer(byteLength)
        : jsAllocBuffer(byteLength);
    if (ptr.address == 0) throw JsError('Out of memory');
    if (usePool) {
      frame.pooledBuffers.add(ptr);
    } else {
      frame.ownedBuffers.add(ptr);
      frame.ownedBufferLengths.add(byteLength);
    }
    if (byteLength > 0) {
      ptr.asTypedList(byteLength).setRange(0, byteLength, bytes);
    }
    frame.ensureArgCapacity(offset + 17, offset, scrub: scrub);
    frame.argBytes[offset] = usePool
        ? FastArgTag.arrayBufferPooled
        : FastArgTag.arrayBufferOwned;
    final data = frame.argData;
    data.setUint64(offset + 1, byteLength, Endian.host);
    data.setUint64(offset + 9, ptr.address, Endian.host);
    frame.encodedBinaryBytes += byteLength;
    return offset + 17;
  }
  if (val is BigInt && val.bitLength <= 63) {
    frame.ensureArgCapacity(offset + 9, offset, scrub: scrub);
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
  frame.ensureArgCapacity(offset + 9, offset, scrub: scrub);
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
    final scrub = runtimeOpaqueForContext(ctx)?.scrubMemoryOnFree ?? false;
    final existing = seen[val];
    if (existing != null) {
      frame.ensureArgCapacity(offset + 5, offset, scrub: scrub);
      frame.argBytes[offset] = FastArgTag.backref;
      frame.argData.setUint32(offset + 1, existing, Endian.host);
      return offset + 5;
    }
    if (depth >= _kFastEncodeRecLimit) {
      return _encodeFastGraphIterative(ctx, frame, offset, val, seen);
    }
    seen[val] = seen.length;
    final len = val.length;
    frame.ensureArgCapacity(offset + 5, offset, scrub: scrub);
    frame.argBytes[offset] = FastArgTag.list;
    frame.argData.setUint32(offset + 1, len, Endian.host);
    offset += 5;
    for (var i = 0; i < len; i++) {
      offset = _encodeFastGraph(ctx, frame, offset, val[i], seen, depth + 1);
    }
    return offset;
  }
  if (val is Map) {
    final scrub = runtimeOpaqueForContext(ctx)?.scrubMemoryOnFree ?? false;
    final existing = seen[val];
    if (existing != null) {
      frame.ensureArgCapacity(offset + 5, offset, scrub: scrub);
      frame.argBytes[offset] = FastArgTag.backref;
      frame.argData.setUint32(offset + 1, existing, Endian.host);
      return offset + 5;
    }
    if (depth >= _kFastEncodeRecLimit) {
      return _encodeFastGraphIterative(ctx, frame, offset, val, seen);
    }
    seen[val] = seen.length;
    final len = val.length;
    frame.ensureArgCapacity(offset + 5, offset, scrub: scrub);
    frame.argBytes[offset] = FastArgTag.map;
    frame.argData.setUint32(offset + 1, len, Endian.host);
    offset += 5;
    val.forEach((k, v) {
      if (k is String) {
        offset = _encodeFastStringPayload(frame, offset, k, scrub: scrub);
      } else {
        offset = _encodeFastGraph(ctx, frame, offset, k, seen, depth + 1);
      }
      offset = _encodeFastGraph(ctx, frame, offset, v, seen, depth + 1);
    });
    return offset;
  }
  final scrub = runtimeOpaqueForContext(ctx)?.scrubMemoryOnFree ?? false;
  final jsVal = _dartToJs(ctx, val);
  frame.tempHandles.add(jsVal);
  frame.ensureArgCapacity(offset + 9, offset, scrub: scrub);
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
  final scrub = runtimeOpaqueForContext(ctx)?.scrubMemoryOnFree ?? false;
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
        frame.ensureArgCapacity(offset + 5, offset, scrub: scrub);
        frame.argBytes[offset] = FastArgTag.backref;
        frame.argData.setUint32(offset + 1, existing, Endian.host);
        offset += 5;
      } else {
        seen[val] = seen.length;
        final len = val.length;
        frame.ensureArgCapacity(offset + 5, offset, scrub: scrub);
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
        frame.ensureArgCapacity(offset + 5, offset, scrub: scrub);
        frame.argBytes[offset] = FastArgTag.backref;
        frame.argData.setUint32(offset + 1, existing, Endian.host);
        offset += 5;
      } else {
        seen[val] = seen.length;
        final entries = val.entries.toList(growable: false);
        frame.ensureArgCapacity(offset + 5, offset, scrub: scrub);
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
      frame.ensureArgCapacity(offset + 9, offset, scrub: scrub);
      frame.argBytes[offset] = FastArgTag.jsValueHandle;
      frame.argData.setUint64(offset + 1, jsVal.address, Endian.host);
      offset += 9;
    }
  }
  return offset;
}
