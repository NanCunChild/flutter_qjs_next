part of 'ffi.dart';

final Pointer<Uint8> Function(int len) _jsAllocBuffer = _qjsLib
    .lookup<NativeFunction<Pointer<Uint8> Function(Size)>>('jsAllocBuffer')
    .asFunction(isLeaf: true);

final void Function(Pointer<Uint8> buf) _jsFreeBuffer = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<Uint8>)>>('jsFreeBuffer')
    .asFunction(isLeaf: true);

final Pointer<Uint8> Function(int len) jsAllocPooledBuffer = _qjsLib
    .lookup<NativeFunction<Pointer<Uint8> Function(Size)>>(
      'jsAllocPooledBuffer',
    )
    .asFunction(isLeaf: true);

final void Function(Pointer<Uint8> buf) jsFreePooledBuffer = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<Uint8>)>>('jsFreePooledBuffer')
    .asFunction(isLeaf: true);

final void Function(Pointer<Void> ptr, int len) jsSecureZero = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<Void>, Size)>>('jsSecureZero')
    .asFunction(isLeaf: true);

final Pointer<NativeFinalizerFunction> jsFreeBufferFinalizer = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<Void>)>>('jsFreeBuffer');

final Pointer<NativeFinalizerFunction> jsFreePooledBufferFinalizer = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<Void>)>>('jsFreePooledBuffer');

final Pointer<NativeFinalizerFunction> jsReleaseExternalBufferFinalizer =
    _qjsLib.lookup<NativeFunction<Void Function(Pointer<Void>)>>(
      'jsReleaseExternalBuffer',
    );

final void Function(Pointer<Void> token) jsReleaseExternalBuffer = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<Void>)>>(
      'jsReleaseExternalBuffer',
    )
    .asFunction(isLeaf: true);

final Pointer<NativeFinalizerFunction> jsReleaseRawBufferFinalizer = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<Void>)>>('jsReleaseRawBuffer');

final void Function(Pointer<Void> ptr) jsReleaseRawBuffer = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<Void>)>>('jsReleaseRawBuffer')
    .asFunction(isLeaf: true);

final void Function(Pointer<Uint8>, Pointer<Uint8>, int) _jsMemcpy = _qjsLib
    .lookup<
      NativeFunction<Void Function(Pointer<Uint8>, Pointer<Uint8>, Size)>
    >('jsMemcpy')
    .asFunction(isLeaf: true);

/// Allocates [byteLength] bytes on the native C heap tracked by bridge stats.
///
/// Release with [jsFreeBuffer] unless ownership is transferred to QuickJS.
Pointer<Uint8> jsAllocBuffer(int byteLength) => _jsAllocBuffer(byteLength);

/// Frees a native [buffer] previously allocated by [jsAllocBuffer].
void jsFreeBuffer(Pointer<Uint8> buffer) => _jsFreeBuffer(buffer);

/// Copies [byteLength] bytes from [source] to [destination] on the native heap
/// (recorded in `readBridgeStatsReport()`).
void jsMemcpy(
  Pointer<Uint8> destination,
  Pointer<Uint8> source,
  int byteLength,
) => _jsMemcpy(destination, source, byteLength);

enum JsTypedArrayKind {
  uint8Clamped(0, 1),
  int8(1, 1),
  uint8(2, 1),
  int16(3, 2),
  uint16(4, 2),
  int32(5, 4),
  uint32(6, 4),
  bigInt64(7, 8),
  bigUint64(8, 8),
  float16(9, 2),
  float32(10, 4),
  float64(11, 8);

  const JsTypedArrayKind(this._nativeType, this.bytesPerElement);

  final int _nativeType;

  /// Byte width of a single element of this TypedArray kind.
  final int bytesPerElement;
}

/// Package-internal conversion helpers for [JsTypedArrayKind].
int jsTypedArrayKindNativeValue(JsTypedArrayKind kind) => kind._nativeType;

JsTypedArrayKind? jsTypedArrayKindFromNative(int value) {
  if (value < 0 || value >= JsTypedArrayKind.values.length) return null;
  final candidate = JsTypedArrayKind.values[value];
  return candidate._nativeType == value ? candidate : null;
}

/// A native buffer whose ownership can be transferred to a QuickJS TypedArray.
///
/// The buffer is allocated outside the Dart heap. Call [dispose] when it is
/// no longer needed, unless it has been passed to `QuickJsRuntime`, in which
/// case QuickJS owns it and will release it during garbage collection.
final class JsTypedArrayTransfer {
  final Pointer<Uint8> pointer;
  final int byteLength;

  /// Strongly typed element kind for this transfer buffer.
  final JsTypedArrayKind kind;
  bool _transferred = false;

  JsTypedArrayTransfer(this.pointer, this.byteLength, this.kind) {
    if (byteLength < 0) {
      throw ArgumentError.value(byteLength, 'byteLength', 'must be >= 0');
    }
    if (pointer.address == 0) {
      throw ArgumentError.value(pointer, 'pointer', 'must not be nullptr');
    }
    if (byteLength % kind.bytesPerElement != 0) {
      throw ArgumentError.value(
        byteLength,
        'byteLength',
        'must be a multiple of ${kind.bytesPerElement} for $kind',
      );
    }
    if ((pointer.address & (kind.bytesPerElement - 1)) != 0) {
      throw ArgumentError.value(
        pointer,
        'pointer',
        'must be ${kind.bytesPerElement}-byte aligned for $kind',
      );
    }
  }

  /// Allocate a buffer for [elementCount] elements of [kind] for a zero-copy
  /// Dart-to-native handoff.
  factory JsTypedArrayTransfer.of(JsTypedArrayKind kind, int elementCount) {
    if (elementCount < 0) {
      throw ArgumentError.value(elementCount, 'elementCount');
    }
    // Guard against integer overflow and 32-bit `size_t` truncation when
    // multiplying `elementCount * kind.bytesPerElement`.
    final maxNativeBytes = sizeOf<IntPtr>() >= 8
        ? 0x7fffffffffffffff
        : 0x7fffffff;
    final maxElements = maxNativeBytes ~/ kind.bytesPerElement;
    if (elementCount > maxElements) {
      throw ArgumentError.value(
        elementCount,
        'elementCount',
        'byteLength overflow',
      );
    }
    final byteLength = elementCount * kind.bytesPerElement;
    final pointer = jsAllocBuffer(byteLength);
    if (pointer.address == 0) throw StateError('Out of memory');
    return JsTypedArrayTransfer(pointer, byteLength, kind);
  }

  /// The native-owned bytes. Writes are visible to the eventual JS view.
  Uint8List get bytes {
    if (_transferred) {
      throw StateError('TypedArray buffer was already transferred or disposed');
    }
    return pointer.asTypedList(byteLength);
  }

  /// Whether ownership of this native buffer has been transferred to QuickJS
  /// or released via [dispose].
  bool get isTransferred => _transferred;

  /// Release the buffer if ownership has not been transferred.
  void dispose() {
    if (_transferred) return;
    _transferred = true;
    jsFreeBuffer(pointer);
  }

  Pointer<Uint8> takeOwnership() {
    if (_transferred) {
      throw StateError('TypedArray buffer was already transferred or disposed');
    }
    _transferred = true;
    return pointer;
  }
}

/// Package-internal accessor for the native QuickJS TypedArray kind tag.
int jsTypedArrayTransferNativeType(JsTypedArrayTransfer transfer) =>
    transfer.kind._nativeType;
