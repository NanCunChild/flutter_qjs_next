part of 'quickjs_runtime.dart';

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

void _releaseUnreadWireExternalTokens(
  Uint8List buf,
  ByteData data,
  int startPos,
  int wireLen, {
  bool scrub = false,
}) {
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
        final byteLen = data.getUint64(p + 4, Endian.host);
        final tokenPtr = Pointer<Void>.fromAddress(
          data.getUint64(p + 20, Endian.host),
        );
        final finalizerKind = buf[p + 28];
        p += 29;
        if (scrub &&
            finalizerKind == 0 &&
            tokenPtr.address != 0 &&
            byteLen > 0) {
          jsSecureZero(tokenPtr, byteLen);
        }
        _releaseExternalToken(tokenPtr, finalizerKind);
        break;
      case QjsWireTag.arrayBufferExternal:
        if (wireLen - p < 25) return;
        final byteLen = data.getUint64(p, Endian.host);
        final tokenPtr = Pointer<Void>.fromAddress(
          data.getUint64(p + 16, Endian.host),
        );
        final finalizerKind = buf[p + 24];
        p += 25;
        if (scrub &&
            finalizerKind == 0 &&
            tokenPtr.address != 0 &&
            byteLen > 0) {
          jsSecureZero(tokenPtr, byteLen);
        }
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
  List<_DeferredWireHandle>? deferredHandles, {
  List<JsRef>? retainedRefs,
}) {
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
  final localRetained = retainedRefs ?? <JsRef>[];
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
          if (ref is _DartObject) {
            val = _unwrapDartObject(ref);
            if (val is JsRef) localRetained.add(val);
          } else {
            val = null;
          }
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
    if (retainedRefs == null) {
      for (var i = localRetained.length - 1; i >= 0; i--) {
        localRetained[i].free();
      }
    }
    if (posAligned) {
      _releaseUnreadWireExternalTokens(
        buf,
        data,
        pos,
        wireLen,
        scrub: opaque?.scrubMemoryOnFree ?? false,
      );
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
  List<_DeferredWireHandle> deferred, {
  List<JsRef>? preRetainedRefs,
}) {
  final handlesBase = handlesAddr;
  final createdRefs = preRetainedRefs ?? <JsRef>[];
  try {
    final cache = <int, dynamic>{};
    // Share one `pinned` list across ALL deferred slots so handles cached in
    // earlier slots remain pinned while later slots invoke getters (preventing
    // LIFO ABA pointer reuse across slots).
    final sharedPinned = <Pointer<JSValue>>[];
    final op = runtimeOpaqueForContext(ctx);
    if (op != null) op.activeCallDepth++;
    jsBeginCall(ctx);
    try {
      for (final slot in deferred) {
        final hPtr = Pointer<JSValue>.fromAddress(
          handlesBase + slot.handleIndex * sizeOfJSValue,
        );
        final v = _jsToDart(
          ctx,
          hPtr,
          cache: cache,
          pinned: sharedPinned,
          createdRefs: createdRefs,
        );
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
      for (final handle in sharedPinned) {
        jsFreeValue(ctx, handle);
      }
      jsEndCall(ctx);
      if (op != null) op.activeCallDepth--;
    }
    return root;
  } catch (e) {
    for (var i = createdRefs.length - 1; i >= 0; i--) {
      createdRefs[i].free();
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
        if ((opaque?.scrubMemoryOnFree ?? false) && len > 0) {
          frame.scrubResPayloadPrefix(len);
        }
        frameReleased = true;
        releaseFastBridgeFrame();
        if ((flags & 2) != 0) drainFreedDartObjects(rt, opaque);
        return s;
      case FastResKind.str16Inline:
        final len = hdr[1];
        final s = len == 0
            ? ''
            : String.fromCharCodes(frame.resPayloadU16, 0, len);
        if ((opaque?.scrubMemoryOnFree ?? false) && len > 0) {
          frame.scrubResPayloadPrefix(len * 2);
        }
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
          if (opaque?.scrubMemoryOnFree ?? false) {
            frame.scrubResPayloadPrefix(byteLen);
          }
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
        final obj = ref is _DartObject ? _unwrapDartObject(ref) : null;
        frameReleased = true;
        releaseFastBridgeFrame();
        if ((flags & 2) != 0) drainFreedDartObjects(rt, opaque);
        return obj;
      case FastResKind.wireInline:
        final wireLen = hdr[1];
        final handleCount = hdr[2];
        final handlesAddr = hdr[3];
        final scrub = opaque?.scrubMemoryOnFree ?? false;
        final deferred = handleCount > 0 ? <_DeferredWireHandle>[] : null;
        final wireRefs = handleCount > 0 ? <JsRef>[] : null;
        dynamic root;
        try {
          root = _decodeWireStream(
            frame.resPayloadBytes,
            frame.resPayloadData,
            wireLen,
            opaque,
            deferred,
            retainedRefs: wireRefs,
          );
        } catch (_) {
          if (wireRefs != null) {
            for (var i = wireRefs.length - 1; i >= 0; i--) {
              wireRefs[i].free();
            }
          }
          if (scrub && wireLen > 0) frame.scrubResPayloadPrefix(wireLen);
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
        if (scrub && wireLen > 0) frame.scrubResPayloadPrefix(wireLen);
        frameReleased = true;
        releaseFastBridgeFrame();
        if (handleCount > 0) {
          root = _resolveDeferredWireHandles(
            ctx,
            root,
            handleCount,
            handlesAddr,
            deferred!,
            preRetainedRefs: wireRefs,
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
        final scrub = opaque?.scrubMemoryOnFree ?? false;
        frameReleased = true;
        releaseFastBridgeFrame();
        final deferred = handleCount > 0 ? <_DeferredWireHandle>[] : null;
        final wireRefs = handleCount > 0 ? <JsRef>[] : null;
        dynamic root;
        try {
          final wireBytes = wirePtr.asTypedList(wireLen);
          root = _decodeWireStream(
            wireBytes,
            ByteData.sublistView(wireBytes),
            wireLen,
            opaque,
            deferred,
            retainedRefs: wireRefs,
          );
        } catch (_) {
          if (wireRefs != null) {
            for (var i = wireRefs.length - 1; i >= 0; i--) {
              wireRefs[i].free();
            }
          }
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
          if (scrub && wireLen > 0) {
            jsSecureZero(wirePtr.cast<Void>(), wireLen);
          }
          jsLibcFree(wirePtr.cast<Void>());
        }
        if (handleCount > 0) {
          root = _resolveDeferredWireHandles(
            ctx,
            root,
            handleCount,
            handlesAddr,
            deferred!,
            preRetainedRefs: wireRefs,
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
        assert(false, 'Unknown FastResKind: $kind');
        JsLogger.warning('Unknown FastResKind: $kind');
        return null;
    }
  } finally {
    if (!frameReleased) releaseFastBridgeFrame();
  }
}
