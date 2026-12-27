part of 'ffi.dart';

final DynamicLibrary _qjsLib = _openQuickJsLibrary();

/// Exports that only exist in native builds matching this Dart code. Flutter
/// tests load a prebuilt plugin and never rebuild it, so a stale library would
/// otherwise only surface as a masked `JsError` deep inside value conversion.
const List<String> _requiredNativeSymbols = [
  'jsBeginCall',
  'jsEndCall',
  'jsNewWebNatives',
  'jsSetStripInfo',
  'jsGetStripInfo',
  'jsCompile',
  'jsCompileLen',
  'jsReadModuleBytecode',
  'jsTrimNativeHeap',
  'jsNativeHeapUsage',
  'jsNewRuntimeEx',
  'jsSecureZero',
  'jsHasCustomCodec',
  'jsRegisterCustomModule',
  'jsNewInterruptHandle',
  'jsFreeInterruptHandle',
  'jsSetInterruptHandle',
  'jsInterruptHandleCancel',
  'jsInterruptHandleExpireDeadline',
  'jsInterruptHandleSetDeadlineIn',
  'jsInterruptHandleResetBudget',
  'jsInterruptHandleReason',
  'jsRuntimeTakeInterruptReason',
  'jsInterruptHandleResourceUsage',
  'jsRuntimeResourceUsage',
  'jsNewModuleSlot',
  'jsModuleSlotResolve',
  'jsModuleSlotReject',
  'jsModuleSlotWait',
  'jsFreeModuleSource',
  'jsLibcAlloc',
  'jsLibcFree',
  'jsFreeBuffer',
  'jsAllocPooledBuffer',
  'jsFreePooledBuffer',
  'jsReleaseExternalBuffer',
  'jsReleaseRawBuffer',
  'jsEvalJson',
  'jsEvalJsonFast',
  'jsSetGlobalProperty',
  'jsInspectObject',
  'jsRuntimeFreedCountPtr',
  'jsDrainFreedDartObjects',
  'jsNewStringLatin1',
  'jsNewStringUtf16',
  'jsGetStringRaw',
  'jsEvalFast',
  'jsCallFast',
  'jsExecutePendingJobs',
];

DynamicLibrary _checkNativeAbi(DynamicLibrary library, String origin) {
  for (final symbol in _requiredNativeSymbols) {
    try {
      library.lookup<NativeFunction<Void Function()>>(symbol);
    } on ArgumentError {
      throw StateError(
        'flutter_qjs_next native library is stale ($origin): missing '
        '$symbol. Rebuild it (from example/: flutter build linux --debug) or '
        'point FLUTTER_QJS_NEXT_LIBRARY at a matching build.',
      );
    }
  }
  return library;
}

DynamicLibrary? _tryOpenLibraryCandidates(List<String> candidates) {
  StateError? staleError;
  for (final path in candidates) {
    final isBareName = !path.contains('/') && !path.contains(r'\');
    if (!isBareName && !File(path).existsSync()) continue;
    final DynamicLibrary library;
    try {
      library = DynamicLibrary.open(path);
    } catch (_) {
      continue;
    }
    try {
      return _checkNativeAbi(library, path);
    } on StateError catch (error) {
      staleError ??= error;
    }
  }
  if (staleError != null) throw staleError;
  return null;
}

String? _nonEmptyEnv(String name) {
  final value = Platform.environment[name]?.trim();
  return (value == null || value.isEmpty) ? null : value;
}

bool _processHasQuickJsSymbols() {
  try {
    DynamicLibrary.process().lookup<NativeFunction<Void Function()>>(
      'jsNewRuntime',
    );
    return true;
  } on ArgumentError {
    return false;
  }
}

DynamicLibrary _openQuickJsLibrary() {
  // Prefer FLUTTER_QJS_NEXT_TEST_LIB / FLUTTER_QJS_NEXT_LIBRARY; legacy
  // FLUTTER_QJS_ES2023_LIBRARY is still accepted. Ignore empty/whitespace values
  // so an unset-style env var does not shadow fallback variables.
  final explicitPath =
      _nonEmptyEnv('FLUTTER_QJS_NEXT_TEST_LIB') ??
      _nonEmptyEnv('FLUTTER_QJS_NEXT_LIBRARY') ??
      _nonEmptyEnv('FLUTTER_QJS_ES2023_LIBRARY');
  if (explicitPath != null) {
    return _checkNativeAbi(DynamicLibrary.open(explicitPath), explicitPath);
  }
  const isFlutterTestEnv = bool.fromEnvironment('FLUTTER_TEST');
  final isTestMode =
      isFlutterTestEnv || Platform.environment['FLUTTER_TEST'] == 'true';
  if (Platform.isWindows) {
    if (!isTestMode) {
      try {
        return _checkNativeAbi(
          DynamicLibrary.open('flutter_qjs_next_plugin.dll'),
          'flutter_qjs_next_plugin.dll',
        );
      } on ArgumentError {
        // Fall through to test / build-tree candidate paths when running
        // standalone `dart test`.
      }
    }
    final found = _tryOpenLibraryCandidates(const <String>[
      '../build/test-lib/flutter_qjs_next_plugin.dll',
      'build/test-lib/flutter_qjs_next_plugin.dll',
      'flutter_qjs_next_plugin.dll',
      'build/windows/x64/runner/Debug/flutter_qjs_next_plugin.dll',
      'build/windows/x64/runner/Release/flutter_qjs_next_plugin.dll',
      '../example/build/windows/x64/runner/Debug/flutter_qjs_next_plugin.dll',
      '../example/build/windows/x64/runner/Release/flutter_qjs_next_plugin.dll',
      'example/build/windows/x64/runner/Debug/flutter_qjs_next_plugin.dll',
      'example/build/windows/x64/runner/Release/flutter_qjs_next_plugin.dll',
      'build/windows/arm64/runner/Debug/flutter_qjs_next_plugin.dll',
      'build/windows/arm64/runner/Release/flutter_qjs_next_plugin.dll',
    ]);
    if (found != null) return found;
    throw StateError(
      'Unable to load flutter_qjs_next_plugin.dll for Windows tests. '
      'Run `python3 scripts/build-test-lib.py` or set '
      'FLUTTER_QJS_NEXT_TEST_LIB to the built DLL path.',
    );
  }
  if (Platform.isAndroid) {
    return _checkNativeAbi(
      DynamicLibrary.open('libflutter_qjs_next.so'),
      'libflutter_qjs_next.so',
    );
  }
  if (Platform.isLinux) {
    if (!isTestMode && _processHasQuickJsSymbols()) {
      return DynamicLibrary.process();
    }
    final archs = Abi.current() == Abi.linuxArm64
        ? const <String>['arm64', 'x64']
        : const <String>['x64', 'arm64'];
    final candidates = <String>[
      '../build/test-lib/libflutter_qjs_next_plugin.so',
      'build/test-lib/libflutter_qjs_next_plugin.so',
      'libflutter_qjs_next_plugin.so',
      for (final arch in archs) ...<String>[
        'build/linux/$arch/debug/bundle/lib/libflutter_qjs_next_plugin.so',
        'build/linux/$arch/release/bundle/lib/libflutter_qjs_next_plugin.so',
        '../example/build/linux/$arch/debug/bundle/lib/libflutter_qjs_next_plugin.so',
        '../example/build/linux/$arch/release/bundle/lib/libflutter_qjs_next_plugin.so',
        'example/build/linux/$arch/debug/bundle/lib/libflutter_qjs_next_plugin.so',
        'example/build/linux/$arch/release/bundle/lib/libflutter_qjs_next_plugin.so',
        'example/build/linux/$arch/debug/plugins/flutter_qjs_next/libflutter_qjs_next_plugin.so',
        'example/build/linux/$arch/release/plugins/flutter_qjs_next/libflutter_qjs_next_plugin.so',
        '../example/build/linux/$arch/debug/plugins/flutter_qjs_next/libflutter_qjs_next_plugin.so',
        '../example/build/linux/$arch/release/plugins/flutter_qjs_next/libflutter_qjs_next_plugin.so',
      ],
    ];
    final found = _tryOpenLibraryCandidates(candidates);
    if (found != null) return found;
    if (isTestMode) {
      throw StateError(
        'Unable to load flutter_qjs_next native library for Flutter tests. '
        'Run `python3 scripts/build-test-lib.py`, build the Linux example, or '
        'set FLUTTER_QJS_NEXT_TEST_LIB to libflutter_qjs_next_plugin.so.',
      );
    }
  }
  if (Platform.isMacOS) {
    if (!isTestMode && _processHasQuickJsSymbols()) {
      return DynamicLibrary.process();
    }
    final found = _tryOpenLibraryCandidates(const <String>[
      '../build/test-lib/libflutter_qjs_next_plugin.dylib',
      'build/test-lib/libflutter_qjs_next_plugin.dylib',
      'libflutter_qjs_next_plugin.dylib',
      'build/macos/Build/Products/Debug/flutter_qjs_next/flutter_qjs_next.framework/flutter_qjs_next',
      '../example/build/macos/Build/Products/Debug/flutter_qjs_next/flutter_qjs_next.framework/flutter_qjs_next',
      'example/build/macos/Build/Products/Debug/flutter_qjs_next/flutter_qjs_next.framework/flutter_qjs_next',
    ]);
    if (found != null) return found;
    if (isTestMode) {
      throw StateError(
        'Unable to load flutter_qjs_next native library for macOS tests. '
        'Run `python3 scripts/build-test-lib.py` or set '
        'FLUTTER_QJS_NEXT_TEST_LIB to libflutter_qjs_next_plugin.dylib.',
      );
    }
  }
  return DynamicLibrary.process();
}

/// void *jsLibcAlloc(size_t size) — plugin CRT malloc for cross-DLL handoffs.
final Pointer<Void> Function(int size) jsLibcAlloc = _qjsLib
    .lookup<NativeFunction<Pointer<Void> Function(Size)>>('jsLibcAlloc')
    .asFunction(isLeaf: true);

/// void jsLibcFree(void *ptr) — plugin CRT free for cross-DLL handoffs.
final void Function(Pointer<Void> ptr) jsLibcFree = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<Void>)>>('jsLibcFree')
    .asFunction(isLeaf: true);

/// NativeFinalizerFunction pointer to plugin CRT `free`.
final Pointer<NativeFinalizerFunction> jsLibcFreeFinalizer = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<Void>)>>('jsLibcFree');

final NativeFinalizer _libcBufFinalizer = NativeFinalizer(jsLibcFreeFinalizer);

/// Native buffer allocated via [jsLibcAlloc] and freed either deterministically
/// via [dispose] or automatically by Dart GC / isolate shutdown via
/// [NativeFinalizer].
final class _ManagedNativeBuf implements Finalizable {
  Pointer<Void> _ptr;
  final int byteLength;

  _ManagedNativeBuf(this.byteLength) : _ptr = jsLibcAlloc(byteLength) {
    if (_ptr.address == 0) {
      throw StateError(
        'Out of memory allocating native scratch ($byteLength bytes)',
      );
    }
    _libcBufFinalizer.attach(
      this,
      _ptr,
      detach: this,
      externalSize: byteLength,
    );
  }

  Pointer<Void> get ptr => _ptr;

  void dispose() {
    final p = _ptr;
    if (p.address == 0) return;
    _ptr = nullptr;
    _libcBufFinalizer.detach(this);
    jsLibcFree(p);
  }
}

const int _kFreedDrainCap = 64;
const int _kEvalScratchBytes = 8192;
const int _kStrScratchBytes = 4096;

/// Consolidated isolate-local native scratch buffers backed by one managed
/// CRT allocation so worker isolates release all scratch deterministically on
/// exit (and via [NativeFinalizer] if terminated abruptly).
final class _IsolateNativeScratch {
  static const int _freedDrainOff = 0; // 64 * 8 = 512
  static const int _objectInfoOff = 512; // 8 * 8 = 64
  static const int _resourceUsageOff = 576; // 11 * 8 = 88
  static const int _rawStrLenOff = 664; // 8
  static const int _rawStrIsWideOff = 672; // 8
  static const int _rawStrOwnedOff = 680; // 8
  static const int _cStringLenOff = 688; // 8
  static const int _pendingJobsErrOff = 696; // 8
  static const int _zeroedPrefixBytes = 704;
  static const int _strScratchOff = 704; // 4096
  static const int _evalScratchOff = 4800; // 8192
  static const int _totalBytes = _evalScratchOff + _kEvalScratchBytes;

  final _ManagedNativeBuf _buf;
  late final Pointer<UintPtr> freedDrainBuf;
  late final Pointer<Int64> jsObjectInfoOut;
  late final Int64List jsObjectInfoView;
  late final Pointer<Int64> resourceUsageOut;
  late final Pointer<Uint32> rawStrLenOut;
  late final Pointer<Int32> rawStrIsWideOut;
  late final Pointer<Pointer<JSValue>> rawStrOwnedOut;
  late final Pointer<IntPtr> cStringLength;
  late final Pointer<Int32> pendingJobsErrorOut;
  late final Pointer<Uint8> strScratchPtr;
  late final Uint8List strScratchU8;
  late final Uint16List strScratchU16;
  late final Pointer<Uint8> evalScratchPtr;
  late final Uint8List evalScratchView;

  _IsolateNativeScratch() : _buf = _ManagedNativeBuf(_totalBytes) {
    final base = _buf.ptr.cast<Uint8>();
    base.asTypedList(_zeroedPrefixBytes).fillRange(0, _zeroedPrefixBytes, 0);
    freedDrainBuf = (base + _freedDrainOff).cast<UintPtr>();
    jsObjectInfoOut = (base + _objectInfoOff).cast<Int64>();
    jsObjectInfoView = jsObjectInfoOut.asTypedList(8);
    resourceUsageOut = (base + _resourceUsageOff).cast<Int64>();
    rawStrLenOut = (base + _rawStrLenOff).cast<Uint32>();
    rawStrIsWideOut = (base + _rawStrIsWideOff).cast<Int32>();
    rawStrOwnedOut = (base + _rawStrOwnedOff).cast<Pointer<JSValue>>();
    cStringLength = (base + _cStringLenOff).cast<IntPtr>();
    pendingJobsErrorOut = (base + _pendingJobsErrOff).cast<Int32>();
    strScratchPtr = base + _strScratchOff;
    strScratchU8 = strScratchPtr.asTypedList(_kStrScratchBytes);
    strScratchU16 = strScratchPtr.cast<Uint16>().asTypedList(
      _kStrScratchBytes ~/ 2,
    );
    evalScratchPtr = base + _evalScratchOff;
    evalScratchView = evalScratchPtr.asTypedList(_kEvalScratchBytes);
  }

  void dispose() => _buf.dispose();
}

_IsolateNativeScratch? _isolateScratch;
_IsolateNativeScratch get _scratch =>
    _isolateScratch ??= _IsolateNativeScratch();

/// Releases all isolate-local native scratch buffers (including [FastBridgeFrame]
/// pools) when not currently borrowed. Safe to call on worker isolate teardown;
/// subsequent calls lazily re-allocate if needed.
void releaseIsolateNativeScratch() {
  if (!_evalScratchInUse &&
      !_freedDrainBufInUse &&
      !_pendingJobsErrorOutInUse) {
    _isolateScratch?.dispose();
    _isolateScratch = null;
  }
  if (_fastFrameDepth == 0 && _fastFrames.isNotEmpty) {
    for (final frame in _fastFrames) {
      frame._dispose();
    }
    _fastFrames.clear();
  }
}

/// Guard for isolate-local eval scratch buffer in [_IsolateNativeScratch].
bool _evalScratchInUse = false;

/// Encodes [input] into UTF-8 (NUL-terminated) in [_scratch.evalScratchPtr]
/// when free and large enough, otherwise allocates with `malloc`. Returns
/// `(ptr, byteLen, mustFree)`.
(Pointer<Uint8>, int, bool) _encodeUtf8ToNative(String input) {
  final strLen = input.length;
  // Fast ASCII path directly into scratch buffer without allocating a Dart
  // Uint8List via utf8.encode().
  if (!_evalScratchInUse && strLen < _kEvalScratchBytes) {
    final scratch = _scratch;
    final view = scratch.evalScratchView;
    var allAscii = true;
    for (var i = 0; i < strLen; i++) {
      final c = input.codeUnitAt(i);
      if (c >= 0x80) {
        allAscii = false;
        break;
      }
      view[i] = c;
    }
    if (allAscii) {
      view[strLen] = 0;
      _evalScratchInUse = true;
      return (scratch.evalScratchPtr, strLen, false);
    }
  }
  final bytes = utf8.encode(input);
  final len = bytes.length;
  if (!_evalScratchInUse && len < _kEvalScratchBytes) {
    final scratch = _scratch;
    final view = scratch.evalScratchView;
    if (len > 0) view.setRange(0, len, bytes);
    view[len] = 0;
    _evalScratchInUse = true;
    return (scratch.evalScratchPtr, len, false);
  }
  final ptr = malloc<Uint8>(len + 1);
  if (len > 0) ptr.asTypedList(len).setRange(0, len, bytes);
  ptr[len] = 0;
  return (ptr, len, true);
}

/// Copies [bytes] into [_scratch.evalScratchPtr] when free and large enough,
/// else allocates with `malloc` (no zero-fill). Returns `(ptr, mustFree)`.
(Pointer<Uint8>, bool) copyBytesToNativeScratch(Uint8List bytes) {
  final len = bytes.length;
  if (!_evalScratchInUse && len <= _kEvalScratchBytes) {
    final scratch = _scratch;
    if (len > 0) scratch.evalScratchView.setRange(0, len, bytes);
    _evalScratchInUse = true;
    return (scratch.evalScratchPtr, false);
  }
  final ptr = malloc<Uint8>(len == 0 ? 1 : len);
  if (len > 0) ptr.asTypedList(len).setRange(0, len, bytes);
  return (ptr, true);
}

void releaseNativeScratch(Pointer<Uint8> ptr, bool mustFree) {
  if (mustFree) {
    malloc.free(ptr);
  } else {
    _evalScratchInUse = false;
  }
}
