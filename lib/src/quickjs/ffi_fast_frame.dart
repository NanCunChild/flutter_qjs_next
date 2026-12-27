part of 'ffi.dart';

/* ---- Fused single-FFI fast bridge (jsEvalFast / jsCallFast) ---- */

/// Argument tags aligned with `FastArgTag` in `cxx/ffi.cpp`.
abstract final class FastArgTag {
  static const int undefined = 0;
  static const int boolFalse = 1;
  static const int boolTrue = 2;
  static const int int64 = 3;
  static const int float64 = 4;
  static const int str8 = 5;
  static const int str16 = 6;
  static const int typedArrayOwned = 7;
  static const int arrayBufferOwned = 8;
  static const int jsValueHandle = 9;
  static const int bigInt64 = 10;
  static const int typedArrayTransfer = 11;
  static const int list = 12;
  static const int map = 13;
  static const int backref = 14;
  static const int typedArrayInline = 15;
  static const int arrayBufferInline = 16;
  static const int typedArrayPooled = 17;
  static const int arrayBufferPooled = 18;
}

/// Result kinds aligned with `FastResKind` in `cxx/ffi.cpp`.
abstract final class FastResKind {
  static const int nullOrUndef = 0;
  static const int boolean = 1;
  static const int int64 = 2;
  static const int float64 = 3;
  static const int str8Inline = 4;
  static const int str16Inline = 5;
  static const int strLong = 6;
  static const int typedArrayInline = 7;
  static const int typedArrayExternal = 8;
  static const int arrayBufferInline = 9;
  static const int arrayBufferExternal = 10;
  static const int exception = 11;
  static const int handle = 12;
  static const int bigInt64 = 13;
  static const int dartObject = 14;
  static const int wireInline = 15;
  static const int wireAlloc = 16;
}

/// Wire opcodes aligned with `QJS_WIRE_*` in `cxx/quickjs/quickjs.h`.
abstract final class QjsWireTag {
  static const int nullVal = 0;
  static const int boolFalse = 1;
  static const int boolTrue = 2;
  static const int int32 = 3;
  static const int float64 = 4;
  static const int str8Tiny = 5;
  static const int str8 = 6;
  static const int str16 = 7;
  static const int bigInt64 = 8;
  static const int backref = 9;
  static const int array = 10;
  static const int int32Array = 11;
  static const int float64Array = 12;
  static const int object = 13;
  static const int keyDef8Tiny = 14;
  static const int keyDef8 = 15;
  static const int keyDef16 = 16;
  static const int keyRefU8 = 17;
  static const int keyRefU32 = 18;
  static const int dartObject = 19;
  static const int typedArrayInline = 20;
  static const int typedArrayExternal = 21;
  static const int arrayBufferInline = 22;
  static const int arrayBufferExternal = 23;
  static const int handle = 24;
}

const int kFastResHeaderBytes = 64;
const int kFastResPayloadBytes = 65536;
const int kFastResBufBytes = kFastResHeaderBytes + kFastResPayloadBytes;
const int _kFastArgInitialCap = 16384;
const int _kFastArgMaxRetainedCap = 256 * 1024;
const int _kMaxRetainedFastFrames = 4;

/// Re-entrant native scratch frame for fused `jsEvalFast` / `jsCallFast` calls.
final class FastBridgeFrame {
  _ManagedNativeBuf _argBuf;
  Pointer<Uint8> argPtr;
  int argCap;
  Uint8List argBytes;
  ByteData argData;

  final _ManagedNativeBuf _resBuf;
  final Pointer<Uint8> resPtr;
  final Int64List resHeader;
  final Float64List resFloat64;
  final Uint8List resPayloadBytes;
  final ByteData resPayloadData;
  final Uint16List resPayloadU16;
  final List<Pointer<JSValue>> tempHandles = <Pointer<JSValue>>[];
  final List<Pointer<Uint8>> ownedBuffers = <Pointer<Uint8>>[];
  final List<int> ownedBufferLengths = <int>[];
  final List<Pointer<Uint8>> pooledBuffers = <Pointer<Uint8>>[];
  int encodedBinaryBytes = 0;

  FastBridgeFrame._(
    this._argBuf,
    this.argPtr,
    this.argCap,
    this.argBytes,
    this.argData,
    this._resBuf,
    this.resPtr,
    this.resHeader,
    this.resFloat64,
    this.resPayloadBytes,
    this.resPayloadData,
    this.resPayloadU16,
  );

  factory FastBridgeFrame() {
    final argBuf = _ManagedNativeBuf(_kFastArgInitialCap);
    final _ManagedNativeBuf resBuf;
    try {
      resBuf = _ManagedNativeBuf(kFastResBufBytes);
    } catch (_) {
      argBuf.dispose();
      rethrow;
    }
    final argPtr = argBuf.ptr.cast<Uint8>();
    final argBytes = argPtr.asTypedList(_kFastArgInitialCap);
    final resPtr = resBuf.ptr.cast<Uint8>();
    final payloadPtr = resPtr + kFastResHeaderBytes;
    final payloadBytes = payloadPtr.asTypedList(kFastResPayloadBytes);
    return FastBridgeFrame._(
      argBuf,
      argPtr,
      _kFastArgInitialCap,
      argBytes,
      ByteData.sublistView(argBytes),
      resBuf,
      resPtr,
      resPtr.cast<Int64>().asTypedList(8),
      resPtr.cast<Double>().asTypedList(8),
      payloadBytes,
      ByteData.sublistView(payloadBytes),
      payloadPtr.cast<Uint16>().asTypedList(kFastResPayloadBytes ~/ 2),
    );
  }

  /// Ensures [argPtr] has at least [needed] bytes, preserving `[0, preserve)`.
  void ensureArgCapacity(int needed, int preserve, {bool scrub = false}) {
    if (needed <= argCap) return;
    var nextCap = argCap * 2;
    while (nextCap < needed) {
      nextCap *= 2;
    }
    final nextBuf = _ManagedNativeBuf(nextCap);
    final nextPtr = nextBuf.ptr.cast<Uint8>();
    final nextBytes = nextPtr.asTypedList(nextCap);
    if (preserve > 0) {
      nextBytes.setRange(0, preserve, argBytes);
      if (scrub) {
        jsSecureZero(argPtr.cast<Void>(), preserve);
      }
    }
    _argBuf.dispose();
    _argBuf = nextBuf;
    argPtr = nextPtr;
    argCap = nextCap;
    argBytes = nextBytes;
    argData = ByteData.sublistView(nextBytes);
  }

  void scrubArgPrefix(int byteLen) {
    if (byteLen <= 0) return;
    final len = byteLen > argCap ? argCap : byteLen;
    jsSecureZero(argPtr.cast<Void>(), len);
  }

  void scrubResPayloadPrefix(int byteLen) {
    if (byteLen <= 0) return;
    final len = byteLen > kFastResPayloadBytes ? kFastResPayloadBytes : byteLen;
    jsSecureZero((resPtr + kFastResHeaderBytes).cast<Void>(), len);
  }

  void _shrinkArgIfOversized() {
    if (argCap <= _kFastArgMaxRetainedCap) return;
    final nextBuf = _ManagedNativeBuf(_kFastArgInitialCap);
    final nextPtr = nextBuf.ptr.cast<Uint8>();
    final nextBytes = nextPtr.asTypedList(_kFastArgInitialCap);
    _argBuf.dispose();
    _argBuf = nextBuf;
    argPtr = nextPtr;
    argCap = _kFastArgInitialCap;
    argBytes = nextBytes;
    argData = ByteData.sublistView(nextBytes);
  }

  void _dispose() {
    _argBuf.dispose();
    _resBuf.dispose();
  }
}

final List<FastBridgeFrame> _fastFrames = <FastBridgeFrame>[];
int _fastFrameDepth = 0;

FastBridgeFrame acquireFastBridgeFrame() {
  final idx = _fastFrameDepth;
  if (idx < _fastFrames.length) {
    _fastFrameDepth = idx + 1;
    return _fastFrames[idx];
  }
  final frame = FastBridgeFrame();
  _fastFrames.add(frame);
  _fastFrameDepth = idx + 1;
  return frame;
}

void releaseFastBridgeFrame({bool shrink = true}) {
  final idx = --_fastFrameDepth;
  if (!shrink) return;
  if (idx >= 0 && idx < _fastFrames.length) {
    _fastFrames[idx]._shrinkArgIfOversized();
  }
  if (idx == 0 && _fastFrames.length > _kMaxRetainedFastFrames) {
    for (var i = _fastFrames.length - 1; i >= _kMaxRetainedFastFrames; i--) {
      _fastFrames[i]._dispose();
      _fastFrames.removeLast();
    }
  }
}

int get debugFastBridgeFrameCount => _fastFrames.length;
int get debugFastBridgeFrame0ArgCap =>
    _fastFrames.isEmpty ? 0 : _fastFrames[0].argCap;

/// void jsEvalFast(JSContext *ctx, const char *input, size_t input_len,
///     const char *filename, int32_t eval_flags, uint32_t dart_class_id,
///     uint8_t *res_buf, size_t res_cap)
final void Function(
  Pointer<JSContext> ctx,
  Pointer<Utf8> input,
  int inputLen,
  Pointer<Utf8> filename,
  int evalFlags,
  int dartClassId,
  Pointer<Uint8> resBuf,
  int resCap,
)
jsEvalFast = _qjsLib
    .lookup<
      NativeFunction<
        Void Function(
          Pointer<JSContext>,
          Pointer<Utf8>,
          Size,
          Pointer<Utf8>,
          Int32,
          Uint32,
          Pointer<Uint8>,
          Size,
        )
      >
    >('jsEvalFast')
    .asFunction();

/// void jsEvalJsonFast(JSContext *ctx, const char *input, size_t input_len,
///     const char *filename, uint8_t *res_buf, size_t res_cap)
final void Function(
  Pointer<JSContext> ctx,
  Pointer<Utf8> input,
  int inputLen,
  Pointer<Utf8> filename,
  Pointer<Uint8> resBuf,
  int resCap,
)
jsEvalJsonFast = _qjsLib
    .lookup<
      NativeFunction<
        Void Function(
          Pointer<JSContext>,
          Pointer<Utf8>,
          Size,
          Pointer<Utf8>,
          Pointer<Uint8>,
          Size,
        )
      >
    >('jsEvalJsonFast')
    .asFunction();

/// void jsCallFast(JSContext *ctx, JSValueConst *func_obj,
///     JSValueConst *this_obj, const uint8_t *arg_buf, size_t arg_bytes,
///     int32_t argc, uint32_t dart_class_id, uint8_t *res_buf, size_t res_cap)
final void Function(
  Pointer<JSContext> ctx,
  Pointer<JSValue> funcObj,
  Pointer<JSValue> thisObj,
  Pointer<Uint8> argBuf,
  int argBytes,
  int argc,
  int dartClassId,
  Pointer<Uint8> resBuf,
  int resCap,
)
jsCallFast = _qjsLib
    .lookup<
      NativeFunction<
        Void Function(
          Pointer<JSContext>,
          Pointer<JSValue>,
          Pointer<JSValue>,
          Pointer<Uint8>,
          Size,
          Int32,
          Uint32,
          Pointer<Uint8>,
          Size,
        )
      >
    >('jsCallFast')
    .asFunction();
