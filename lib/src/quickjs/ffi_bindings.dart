part of 'ffi.dart';

/// DLLEXPORT JSValue *jsThrow(JSContext *ctx, JSValue *obj)
final Pointer<JSValue> Function(Pointer<JSContext> ctx, Pointer<JSValue> obj)
jsThrow = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(Pointer<JSContext>, Pointer<JSValue>)
      >
    >('jsThrow')
    .asFunction(isLeaf: true);

/// JSValue *jsEXCEPTION()
final Pointer<JSValue> Function() jsEXCEPTION = _qjsLib
    .lookup<NativeFunction<Pointer<JSValue> Function()>>('jsEXCEPTION')
    .asFunction(isLeaf: true);

/// JSValue *jsUNDEFINED()
final Pointer<JSValue> Function() jsUNDEFINED = _qjsLib
    .lookup<NativeFunction<Pointer<JSValue> Function()>>('jsUNDEFINED')
    .asFunction(isLeaf: true);

late final compileFn = _compile
    .asFunction<
      Pointer<Uint8> Function(
        Pointer<JSContext>,
        Pointer<Char>,
        Pointer<Char>,
        Pointer<IntPtr>,
      )
    >();
late final _compile = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<Uint8> Function(
          Pointer<JSContext>,
          Pointer<Char>,
          Pointer<Char>,
          Pointer<IntPtr>,
        )
      >
    >('CompileScript');

/// DLLEXPORT uint8_t *jsCompile(JSContext *, const char *script,
///     const char *fileName, int32_t eval_flags, size_t *lengthPtr)
late final compileWithFlagsFn = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<Uint8> Function(
          Pointer<JSContext>,
          Pointer<Char>,
          Pointer<Char>,
          Int32,
          Pointer<IntPtr>,
        )
      >
    >('jsCompile')
    .asFunction<
      Pointer<Uint8> Function(
        Pointer<JSContext>,
        Pointer<Char>,
        Pointer<Char>,
        int,
        Pointer<IntPtr>,
      )
    >();

/// DLLEXPORT uint8_t *jsCompileLen(JSContext *, const char *script,
///     size_t script_len, const char *fileName, int32_t eval_flags,
///     size_t *lengthPtr)
late final compileWithFlagsLenFn = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<Uint8> Function(
          Pointer<JSContext>,
          Pointer<Uint8>,
          Size,
          Pointer<Char>,
          Int32,
          Pointer<IntPtr>,
        )
      >
    >('jsCompileLen')
    .asFunction<
      Pointer<Uint8> Function(
        Pointer<JSContext>,
        Pointer<Uint8>,
        int,
        Pointer<Char>,
        int,
        Pointer<IntPtr>,
      )
    >();

/// DLLEXPORT int32_t jsReadModuleBytecode(JSContext *, size_t, uint8_t *, int32_t)
late final readModuleBytecodeFn = _qjsLib
    .lookup<
      NativeFunction<
        Int32 Function(Pointer<JSContext>, Size, Pointer<Uint8>, Int32)
      >
    >('jsReadModuleBytecode')
    .asFunction<int Function(Pointer<JSContext>, int, Pointer<Uint8>, int)>();

late final evaluateBytecodeFn = _evaluateBytecode
    .asFunction<
      Pointer<JSValue> Function(Pointer<JSContext>, int, Pointer<Uint8>)
    >();
late final _evaluateBytecode = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(Pointer<JSContext>, Size, Pointer<Uint8>)
      >
    >('EvaluateBytecode');

/// DLLEXPORT void jsSetMaxStackSize(JSRuntime *rt, size_t stack_size)
final void Function(Pointer<JSRuntime>, int) jsSetMaxStackSize = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<JSRuntime>, IntPtr)>>(
      'jsSetMaxStackSize',
    )
    .asFunction(isLeaf: true);

/// DLLEXPORT void jsSetMemoryLimit(JSRuntime *rt, size_t limit);
final void Function(Pointer<JSRuntime>, int) jsSetMemoryLimit = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<JSRuntime>, IntPtr)>>(
      'jsSetMemoryLimit',
    )
    .asFunction(isLeaf: true);

/// DLLEXPORT int32_t jsIsJobPending(JSRuntime *rt)
final int Function(Pointer<JSRuntime>) jsIsJobPending = _qjsLib
    .lookup<NativeFunction<Int32 Function(Pointer<JSRuntime>)>>(
      'jsIsJobPending',
    )
    .asFunction(isLeaf: true);

/// DLLEXPORT void jsRunGC(JSRuntime *rt)
final void Function(Pointer<JSRuntime>) jsRunGC = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<JSRuntime>)>>('jsRunGC')
    .asFunction(isLeaf: true);

/// JSValue *jsNewCFunction(JSContext *ctx, JSValue *funcData)
final Pointer<JSValue> Function(
  Pointer<JSContext> ctx,
  Pointer<JSValue> funcData,
)
jsNewCFunction = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(Pointer<JSContext>, Pointer<JSValue>)
      >
    >('jsNewCFunction')
    .asFunction(isLeaf: true);

/// JSRuntime *jsGetRuntime(JSContext *ctx)
final Pointer<JSRuntime> Function(Pointer<JSContext>) jsGetRuntime = _qjsLib
    .lookup<NativeFunction<Pointer<JSRuntime> Function(Pointer<JSContext>)>>(
      'jsGetRuntime',
    )
    .asFunction(isLeaf: true);

/// void jsBeginCall(JSContext *ctx)
final void Function(Pointer<JSContext>) jsBeginCall = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<JSContext>)>>('jsBeginCall')
    .asFunction(isLeaf: true);

/// void jsEndCall(JSContext *ctx)
final void Function(Pointer<JSContext>) jsEndCall = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<JSContext>)>>('jsEndCall')
    .asFunction(isLeaf: true);

/// JSValue *jsEval(JSContext *ctx, const char *input, size_t input_len, const char *filename, int eval_flags)
final Pointer<JSValue> Function(
  Pointer<JSContext> ctx,
  Pointer<Utf8> input,
  int inputLen,
  Pointer<Utf8> filename,
  int evalFlags,
)
_jsEval = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(
          Pointer<JSContext>,
          Pointer<Utf8>,
          IntPtr,
          Pointer<Utf8>,
          Int32,
        )
      >
    >('jsEval')
    .asFunction();

/// JSValue *jsEvalJson(JSContext *ctx, const char *input, size_t input_len, const char *filename)
final Pointer<JSValue> Function(
  Pointer<JSContext> ctx,
  Pointer<Utf8> input,
  int inputLen,
  Pointer<Utf8> filename,
)
_jsEvalJson = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(
          Pointer<JSContext>,
          Pointer<Utf8>,
          IntPtr,
          Pointer<Utf8>,
        )
      >
    >('jsEvalJson')
    .asFunction();

/// int32_t jsSetGlobalProperty(JSContext *ctx, const char *name, JSValue *val)
final int Function(Pointer<JSContext>, Pointer<Utf8>, Pointer<JSValue>)
_jsSetGlobalProperty = _qjsLib
    .lookup<
      NativeFunction<
        Int32 Function(Pointer<JSContext>, Pointer<Utf8>, Pointer<JSValue>)
      >
    >('jsSetGlobalProperty')
    .asFunction();

int jsSetGlobalProperty(
  Pointer<JSContext> ctx,
  String name,
  Pointer<JSValue> val,
) {
  final (namePtr, _, mustFree) = _encodeUtf8ToNative(name);
  try {
    return _jsSetGlobalProperty(ctx, namePtr.cast<Utf8>(), val);
  } finally {
    releaseNativeScratch(namePtr, mustFree);
  }
}

Pointer<JSValue> jsEval(
  Pointer<JSContext> ctx,
  String input,
  String? filename,
  int evalFlags,
) {
  final (inputPtr, inputLen, freeInput) = _encodeUtf8ToNative(input);
  Pointer<Utf8> utf8filename = nullptr;
  final Pointer<JSValue> val;
  try {
    if (filename != null && filename != '<eval>') {
      utf8filename = filename.toNativeUtf8();
    }
    val = _jsEval(
      ctx,
      inputPtr.cast<Utf8>(),
      inputLen,
      utf8filename,
      evalFlags,
    );
  } finally {
    releaseNativeScratch(inputPtr, freeInput);
    if (utf8filename.address != 0) malloc.free(utf8filename);
  }
  final rt = jsGetRuntime(ctx);
  final opaque = runtimeOpaques[rt];
  wakeEventLoop(opaque, hasNativeWork(rt, opaque));
  return val;
}

Pointer<JSValue> jsEvalJson(
  Pointer<JSContext> ctx,
  String input,
  String? filename,
) {
  final (inputPtr, inputLen, freeInput) = _encodeUtf8ToNative(input);
  Pointer<Utf8> utf8filename = nullptr;
  final Pointer<JSValue> val;
  try {
    if (filename != null && filename != '<eval>') {
      utf8filename = filename.toNativeUtf8();
    }
    val = _jsEvalJson(ctx, inputPtr.cast<Utf8>(), inputLen, utf8filename);
  } finally {
    releaseNativeScratch(inputPtr, freeInput);
    if (utf8filename.address != 0) malloc.free(utf8filename);
  }
  final rt = jsGetRuntime(ctx);
  final opaque = runtimeOpaques[rt];
  wakeEventLoop(opaque, hasNativeWork(rt, opaque));
  return val;
}

/// Object classification kinds aligned with `QJS_OBJ_*` in `quickjs.h`.
abstract final class QjsObjKind {
  static const int plain = 0;
  static const int arrayBuffer = 1;
  static const int typedArray = 2;
  static const int function = 3;
  static const int error = 4;
  static const int promise = 5;
  static const int array = 6;
  static const int dartObject = 7;
}

/// int32_t jsInspectObject(JSContext *ctx, JSValueConst *val, uint32_t dart_class_id, int64_t *out_info)
final int Function(
  Pointer<JSContext> ctx,
  Pointer<JSValue> val,
  int dartClassId,
  Pointer<Int64> outInfo,
)
jsInspectObject = _qjsLib
    .lookup<
      NativeFunction<
        Int32 Function(
          Pointer<JSContext>,
          Pointer<JSValue>,
          Uint32,
          Pointer<Int64>,
        )
      >
    >('jsInspectObject')
    .asFunction(isLeaf: true);

/// Isolate-local out-buffer for [jsInspectObject] (8 Int64 slots).
Pointer<Int64> get jsObjectInfoOut => _scratch.jsObjectInfoOut;
Int64List get jsObjectInfoView => _scratch.jsObjectInfoView;

/// DLLEXPORT int32_t jsValueGetTag(JSValue *val)
final int Function(Pointer<JSValue> val) jsValueGetTag = _qjsLib
    .lookup<NativeFunction<Int32 Function(Pointer<JSValue>)>>('jsValueGetTag')
    .asFunction(isLeaf: true);

/// void *jsValueGetPtr(JSValue *val)
final int Function(Pointer<JSValue> val) jsValueGetPtr = _qjsLib
    .lookup<NativeFunction<IntPtr Function(Pointer<JSValue>)>>('jsValueGetPtr')
    .asFunction(isLeaf: true);

/// Whether [tag] represents a QuickJS float64 (pure Dart, zero FFI).
final bool _isNanBoxing = sizeOfJSValue == 8;
bool jsTagIsFloat64(int tag) => _isNanBoxing
    ? ((tag - JSTag.FIRST) & 0xffffffff) >= (JSTag.FLOAT64 - JSTag.FIRST)
    : tag == JSTag.FLOAT64;

/// JSValue *jsNewBool(JSContext *ctx, int val)
final Pointer<JSValue> Function(Pointer<JSContext> ctx, int val) jsNewBool =
    _qjsLib
        .lookup<
          NativeFunction<Pointer<JSValue> Function(Pointer<JSContext>, Int32)>
        >('jsNewBool')
        .asFunction(isLeaf: true);

/// JSValue *jsNewInt64(JSContext *ctx, int64_t val)
final Pointer<JSValue> Function(Pointer<JSContext> ctx, int val) jsNewInt64 =
    _qjsLib
        .lookup<
          NativeFunction<Pointer<JSValue> Function(Pointer<JSContext>, Int64)>
        >('jsNewInt64')
        .asFunction(isLeaf: true);

/// JSValue *jsNewBigInt64(JSContext *ctx, int64_t v)
final Pointer<JSValue> Function(Pointer<JSContext> ctx, int val) jsNewBigInt64 =
    _qjsLib
        .lookup<
          NativeFunction<Pointer<JSValue> Function(Pointer<JSContext>, Int64)>
        >('jsNewBigInt64')
        .asFunction(isLeaf: true);

/// JSValue *jsNewFloat64(JSContext *ctx, double val)
final Pointer<JSValue> Function(Pointer<JSContext> ctx, double val)
jsNewFloat64 = _qjsLib
    .lookup<
      NativeFunction<Pointer<JSValue> Function(Pointer<JSContext>, Double)>
    >('jsNewFloat64')
    .asFunction(isLeaf: true);

/// JSValue *jsNewStringLatin1(JSContext *ctx, const uint8_t *buf, uint32_t len)
final Pointer<JSValue> Function(
  Pointer<JSContext> ctx,
  Pointer<Uint8> buf,
  int len,
)
_jsNewStringLatin1 = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(Pointer<JSContext>, Pointer<Uint8>, Uint32)
      >
    >('jsNewStringLatin1')
    .asFunction(isLeaf: true);

/// JSValue *jsNewStringUtf16(JSContext *ctx, const uint16_t *buf, uint32_t len)
final Pointer<JSValue> Function(
  Pointer<JSContext> ctx,
  Pointer<Uint16> buf,
  int len,
)
_jsNewStringUtf16 = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(Pointer<JSContext>, Pointer<Uint16>, Uint32)
      >
    >('jsNewStringUtf16')
    .asFunction(isLeaf: true);

/// const void *jsGetStringRaw(JSContext *ctx, JSValueConst *val,
///     uint32_t *out_len, int32_t *out_is_wide, JSValue **out_owned_val)
final Pointer<Void> Function(
  Pointer<JSContext> ctx,
  Pointer<JSValue> val,
  Pointer<Uint32> outLen,
  Pointer<Int32> outIsWide,
  Pointer<Pointer<JSValue>> outOwnedVal,
)
_jsGetStringRaw = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<Void> Function(
          Pointer<JSContext>,
          Pointer<JSValue>,
          Pointer<Uint32>,
          Pointer<Int32>,
          Pointer<Pointer<JSValue>>,
        )
      >
    >('jsGetStringRaw')
    .asFunction(isLeaf: true);

/// Reads a QuickJS string (or rope) directly into a Dart [String] from its
/// internal Latin-1 (`str8`) or UTF-16 (`str16`) buffer, avoiding UTF-8
/// transcoding.
String jsReadRawString(Pointer<JSContext> ctx, Pointer<JSValue> val) {
  final scratch = _scratch;
  final ptr = _jsGetStringRaw(
    ctx,
    val,
    scratch.rawStrLenOut,
    scratch.rawStrIsWideOut,
    scratch.rawStrOwnedOut,
  );
  if (ptr.address == 0) {
    return jsToCString(ctx, val);
  }
  final len = scratch.rawStrLenOut.value;
  final isWide = scratch.rawStrIsWideOut.value != 0;
  final owned = scratch.rawStrOwnedOut.value;
  try {
    if (len == 0) return '';
    return isWide
        ? String.fromCharCodes(ptr.cast<Uint16>().asTypedList(len))
        : String.fromCharCodes(ptr.cast<Uint8>().asTypedList(len));
  } finally {
    if (owned.address != 0) jsFreeValue(ctx, owned);
  }
}

/// Converts a Dart [String] directly into a QuickJS Latin-1 or UTF-16 string
/// without UTF-8 transcoding (preserves embedded U+0000 and lone surrogates).
Pointer<JSValue> jsNewString(Pointer<JSContext> ctx, String str) {
  final len = str.length;
  final scratch = _scratch;
  if (len == 0) {
    return _jsNewStringLatin1(ctx, scratch.strScratchPtr, 0);
  }
  if (len <= _kStrScratchBytes) {
    final u8 = scratch.strScratchU8;
    var wideIdx = -1;
    for (var i = 0; i < len; i++) {
      final c = str.codeUnitAt(i);
      if (c > 0xFF) {
        wideIdx = i;
        break;
      }
      u8[i] = c;
    }
    if (wideIdx < 0) {
      return _jsNewStringLatin1(ctx, scratch.strScratchPtr, len);
    }
    if (len * 2 <= _kStrScratchBytes) {
      final u16 = scratch.strScratchU16;
      // Fill backwards up to wideIdx so overwriting strScratchPtr in-place
      // never clobbers unread Latin-1 bytes.
      for (var i = len - 1; i >= wideIdx; i--) {
        u16[i] = str.codeUnitAt(i);
      }
      for (var i = wideIdx - 1; i >= 0; i--) {
        u16[i] = u8[i];
      }
      return _jsNewStringUtf16(ctx, scratch.strScratchPtr.cast<Uint16>(), len);
    }
    final buf = malloc<Uint16>(len);
    try {
      final view = buf.asTypedList(len);
      for (var i = 0; i < len; i++) {
        view[i] = str.codeUnitAt(i);
      }
      return _jsNewStringUtf16(ctx, buf, len);
    } finally {
      malloc.free(buf);
    }
  }
  // Long string (> _kStrScratchBytes): check whether any code unit > 0xFF.
  var isWide = false;
  for (var i = 0; i < len; i++) {
    if (str.codeUnitAt(i) > 0xFF) {
      isWide = true;
      break;
    }
  }
  if (!isWide) {
    final buf = malloc<Uint8>(len);
    try {
      final view = buf.asTypedList(len);
      for (var i = 0; i < len; i++) {
        view[i] = str.codeUnitAt(i);
      }
      return _jsNewStringLatin1(ctx, buf, len);
    } finally {
      malloc.free(buf);
    }
  }
  final buf = malloc<Uint16>(len);
  try {
    final view = buf.asTypedList(len);
    for (var i = 0; i < len; i++) {
      view[i] = str.codeUnitAt(i);
    }
    return _jsNewStringUtf16(ctx, buf, len);
  } finally {
    malloc.free(buf);
  }
}

/// JSValue *jsNewArrayBufferCopy(JSContext *ctx, const uint8_t *buf, size_t len)
final Pointer<JSValue> Function(
  Pointer<JSContext> ctx,
  Pointer<Uint8> buf,
  int len,
)
jsNewArrayBufferCopy = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(Pointer<JSContext>, Pointer<Uint8>, IntPtr)
      >
    >('jsNewArrayBufferCopy')
    .asFunction(isLeaf: true);

/// JSValue *jsNewArrayBufferOwned(JSContext *ctx, uint8_t *buf, size_t len)
final Pointer<JSValue> Function(
  Pointer<JSContext> ctx,
  Pointer<Uint8> buf,
  int len,
)
jsNewArrayBufferOwned = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(Pointer<JSContext>, Pointer<Uint8>, IntPtr)
      >
    >('jsNewArrayBufferOwned')
    .asFunction(isLeaf: true);

/// JSValue *jsNewArray(JSContext *ctx)
final Pointer<JSValue> Function(Pointer<JSContext> ctx) jsNewArray = _qjsLib
    .lookup<NativeFunction<Pointer<JSValue> Function(Pointer<JSContext>)>>(
      'jsNewArray',
    )
    .asFunction(isLeaf: true);

/// JSValue *jsNewObject(JSContext *ctx)
final Pointer<JSValue> Function(Pointer<JSContext> ctx) jsNewObject = _qjsLib
    .lookup<NativeFunction<Pointer<JSValue> Function(Pointer<JSContext>)>>(
      'jsNewObject',
    )
    .asFunction(isLeaf: true);

/// void jsFreeValue(JSContext *ctx, JSValue *val, int32_t free)
final void Function(Pointer<JSContext> ctx, Pointer<JSValue> val, int free)
_jsFreeValue = _qjsLib
    .lookup<
      NativeFunction<Void Function(Pointer<JSContext>, Pointer<JSValue>, Int32)>
    >('jsFreeValue')
    .asFunction(isLeaf: true);

void jsFreeValue(
  Pointer<JSContext> ctx,
  Pointer<JSValue> val, {
  bool free = true,
}) {
  _jsFreeValue(ctx, val, free ? 1 : 0);
}

/// void jsFreeValue(JSRuntime *rt, JSValue *val, int32_t free)
final void Function(Pointer<JSRuntime> rt, Pointer<JSValue> val, int free)
_jsFreeValueRT = _qjsLib
    .lookup<
      NativeFunction<Void Function(Pointer<JSRuntime>, Pointer<JSValue>, Int32)>
    >('jsFreeValueRT')
    .asFunction(isLeaf: true);

void jsFreeValueRT(
  Pointer<JSRuntime> rt,
  Pointer<JSValue> val, {
  bool free = true,
}) {
  _jsFreeValueRT(rt, val, free ? 1 : 0);
}

/// JSValue *jsDupValue(JSContext *ctx, JSValueConst *v)
final Pointer<JSValue> Function(Pointer<JSContext> ctx, Pointer<JSValue> val)
jsDupValue = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(Pointer<JSContext>, Pointer<JSValue>)
      >
    >('jsDupValue')
    .asFunction(isLeaf: true);

/// JSValue *jsDupValueRT(JSRuntime *rt, JSValue *v)
final Pointer<JSValue> Function(Pointer<JSRuntime> rt, Pointer<JSValue> val)
jsDupValueRT = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(Pointer<JSRuntime>, Pointer<JSValue>)
      >
    >('jsDupValueRT')
    .asFunction(isLeaf: true);

/// int32_t jsToBool(JSContext *ctx, JSValueConst *val)
final int Function(Pointer<JSContext> ctx, Pointer<JSValue> val) jsToBool =
    _qjsLib
        .lookup<
          NativeFunction<Int32 Function(Pointer<JSContext>, Pointer<JSValue>)>
        >('jsToBool')
        .asFunction(isLeaf: true);

/// int64_t jsToFloat64(JSContext *ctx, JSValueConst *val)
final int Function(Pointer<JSContext> ctx, Pointer<JSValue> val) jsToInt64 =
    _qjsLib
        .lookup<
          NativeFunction<Int64 Function(Pointer<JSContext>, Pointer<JSValue>)>
        >('jsToInt64')
        .asFunction();

/// double jsToFloat64(JSContext *ctx, JSValueConst *val)
final double Function(Pointer<JSContext> ctx, Pointer<JSValue> val)
jsToFloat64 = _qjsLib
    .lookup<
      NativeFunction<Double Function(Pointer<JSContext>, Pointer<JSValue>)>
    >('jsToFloat64')
    .asFunction(isLeaf: true);

/// const char *jsToCString(JSContext *ctx, JSValue *val, size_t *plen)
final Pointer<Utf8> Function(
  Pointer<JSContext> ctx,
  Pointer<JSValue> val,
  Pointer<IntPtr> plen,
)
_jsToCString = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<Utf8> Function(
          Pointer<JSContext>,
          Pointer<JSValue>,
          Pointer<IntPtr>,
        )
      >
    >('jsToCString')
    .asFunction();

/// void jsFreeCString(JSContext *ctx, const char *ptr)
final void Function(Pointer<JSContext> ctx, Pointer<Utf8> val)
jsFreeCString = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<JSContext>, Pointer<Utf8>)>>(
      'jsFreeCString',
    )
    .asFunction(isLeaf: true);

String jsToCString(Pointer<JSContext> ctx, Pointer<JSValue> val) {
  final lenPtr = _scratch.cStringLength;
  final ptr = _jsToCString(ctx, val, lenPtr);
  if (ptr.address == 0) {
    final exc = jsGetException(ctx);
    if (exc.address != 0) jsFreeValue(ctx, exc);
    throw Exception('JSValue cannot convert to string');
  }
  try {
    final length = lenPtr.value;
    if (length == 0) return '';
    final bytes = ptr.cast<Uint8>().asTypedList(length);
    // Utf8Decoder silently drops a leading BOM: decode past it and restore it.
    if (length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      return '\uFEFF${utf8.decode(Uint8List.sublistView(bytes, 3), allowMalformed: true)}';
    }
    return utf8.decode(bytes, allowMalformed: true);
  } finally {
    jsFreeCString(ctx, ptr);
  }
}

/// DLLEXPORT uint32_t jsNewClass(JSContext *ctx, const char *name)
final int Function(Pointer<JSContext> ctx, Pointer<Utf8> name)
_jsNewClass = _qjsLib
    .lookup<NativeFunction<Uint32 Function(Pointer<JSContext>, Pointer<Utf8>)>>(
      'jsNewClass',
    )
    .asFunction();

int jsNewClass(Pointer<JSContext> ctx, String name) {
  final utf8name = name.toNativeUtf8();
  try {
    return _jsNewClass(ctx, utf8name);
  } finally {
    malloc.free(utf8name);
  }
}

/// DLLEXPORT JSValue *jsNewObjectClass(JSContext *ctx, uint32_t QJSClassId, void *opaque)
final Pointer<JSValue> Function(Pointer<JSContext> ctx, int classId, int opaque)
jsNewObjectClass = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(Pointer<JSContext>, Uint32, IntPtr)
      >
    >('jsNewObjectClass')
    .asFunction(isLeaf: true);

/// DLLEXPORT void *jsGetObjectOpaque(JSValue *obj, uint32_t classid)
final int Function(Pointer<JSValue> obj, int classid) jsGetObjectOpaque =
    _qjsLib
        .lookup<NativeFunction<IntPtr Function(Pointer<JSValue>, Uint32)>>(
          'jsGetObjectOpaque',
        )
        .asFunction(isLeaf: true);

/// uint8_t *jsGetArrayBuffer(JSContext *ctx, size_t *psize, JSValueConst *obj)
final Pointer<Uint8> Function(
  Pointer<JSContext> ctx,
  Pointer<IntPtr> psize,
  Pointer<JSValue> val,
)
jsGetArrayBuffer = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<Uint8> Function(
          Pointer<JSContext>,
          Pointer<IntPtr>,
          Pointer<JSValue>,
        )
      >
    >('jsGetArrayBuffer')
    .asFunction(isLeaf: true);

/// TypedArray element kinds aligned strictly with QuickJS `JSTypedArrayEnum`.
/// JSValue *jsNewTypedArray(JSContext *ctx, const uint8_t *buf, size_t len, int32_t type)
final Pointer<JSValue> Function(
  Pointer<JSContext> ctx,
  Pointer<Uint8> buf,
  int len,
  int type,
)
jsNewTypedArray = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(
          Pointer<JSContext>,
          Pointer<Uint8>,
          IntPtr,
          Int32,
        )
      >
    >('jsNewTypedArray')
    .asFunction(isLeaf: true);

/// JSValue *jsNewTypedArrayOwned(JSContext *ctx, uint8_t *buf, size_t len, int32_t type)
final Pointer<JSValue> Function(
  Pointer<JSContext> ctx,
  Pointer<Uint8> buf,
  int len,
  int type,
)
jsNewTypedArrayOwned = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(
          Pointer<JSContext>,
          Pointer<Uint8>,
          IntPtr,
          Int32,
        )
      >
    >('jsNewTypedArrayOwned')
    .asFunction(isLeaf: true);

/// uint8_t *jsGetTypedArrayData(JSContext *ctx, JSValueConst *val, size_t *plength, int32_t *ptype)
final Pointer<Uint8> Function(
  Pointer<JSContext> ctx,
  Pointer<JSValue> val,
  Pointer<IntPtr> plength,
  Pointer<Int32> ptype,
)
jsGetTypedArrayData = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<Uint8> Function(
          Pointer<JSContext>,
          Pointer<JSValue>,
          Pointer<IntPtr>,
          Pointer<Int32>,
        )
      >
    >('jsGetTypedArrayData')
    .asFunction(isLeaf: true);

/// int32_t jsIsFunction(JSContext *ctx, JSValueConst *val)
final int Function(Pointer<JSContext> ctx, Pointer<JSValue> val) jsIsFunction =
    _qjsLib
        .lookup<
          NativeFunction<Int32 Function(Pointer<JSContext>, Pointer<JSValue>)>
        >('jsIsFunction')
        .asFunction(isLeaf: true);

/// int32_t jsIsPromise(JSContext *ctx, JSValueConst *val)
final int Function(Pointer<JSContext> ctx, Pointer<JSValue> val) jsIsPromise =
    _qjsLib
        .lookup<
          NativeFunction<Int32 Function(Pointer<JSContext>, Pointer<JSValue>)>
        >('jsIsPromise')
        .asFunction(isLeaf: true);

/// int32_t jsIsArray(JSContext *ctx, JSValueConst *val)
final int Function(Pointer<JSContext> ctx, Pointer<JSValue> val) jsIsArray =
    _qjsLib
        .lookup<
          NativeFunction<Int32 Function(Pointer<JSContext>, Pointer<JSValue>)>
        >('jsIsArray')
        .asFunction(isLeaf: true);

/// DLLEXPORT int32_t jsIsError(JSContext *ctx, JSValueConst *val);
final int Function(Pointer<JSContext> ctx, Pointer<JSValue> val) jsIsError =
    _qjsLib
        .lookup<
          NativeFunction<Int32 Function(Pointer<JSContext>, Pointer<JSValue>)>
        >('jsIsError')
        .asFunction(isLeaf: true);

/// DLLEXPORT JSValue *jsNewError(JSContext *ctx);
final Pointer<JSValue> Function(Pointer<JSContext> ctx) jsNewError = _qjsLib
    .lookup<NativeFunction<Pointer<JSValue> Function(Pointer<JSContext>)>>(
      'jsNewError',
    )
    .asFunction(isLeaf: true);

/// JSValue *jsGetProperty(JSContext *ctx, JSValueConst *this_obj,
///                           JSAtom prop)
final Pointer<JSValue> Function(
  Pointer<JSContext> ctx,
  Pointer<JSValue> thisObj,
  int prop,
)
jsGetProperty = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(Pointer<JSContext>, Pointer<JSValue>, Uint32)
      >
    >('jsGetProperty')
    .asFunction();

/// int jsDefinePropertyValue(JSContext *ctx, JSValueConst *this_obj,
///                           JSAtom prop, JSValue *val, int flags)
final int Function(
  Pointer<JSContext> ctx,
  Pointer<JSValue> thisObj,
  int prop,
  Pointer<JSValue> val,
  int flag,
)
jsDefinePropertyValue = _qjsLib
    .lookup<
      NativeFunction<
        Int32 Function(
          Pointer<JSContext>,
          Pointer<JSValue>,
          Uint32,
          Pointer<JSValue>,
          Int32,
        )
      >
    >('jsDefinePropertyValue')
    .asFunction(isLeaf: true);

/// void jsFreeAtom(JSContext *ctx, JSAtom v)
final void Function(Pointer<JSContext> ctx, int v) jsFreeAtom = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<JSContext>, Uint32)>>(
      'jsFreeAtom',
    )
    .asFunction(isLeaf: true);

/// JSValue *jsGetPropertyUint32(JSContext *ctx, JSValueConst *this_obj, uint32_t idx)
final Pointer<JSValue> Function(
  Pointer<JSContext> ctx,
  Pointer<JSValue> thisObj,
  int idx,
)
jsGetPropertyUint32 = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(Pointer<JSContext>, Pointer<JSValue>, Uint32)
      >
    >('jsGetPropertyUint32')
    .asFunction();

/// int jsDefinePropertyValueUint32(JSContext *ctx, JSValueConst *this_obj,
///                                 uint32_t idx, JSValue *val, int flags)
final int Function(
  Pointer<JSContext> ctx,
  Pointer<JSValue> thisObj,
  int idx,
  Pointer<JSValue> val,
  int flag,
)
jsDefinePropertyValueUint32 = _qjsLib
    .lookup<
      NativeFunction<
        Int32 Function(
          Pointer<JSContext>,
          Pointer<JSValue>,
          Uint32,
          Pointer<JSValue>,
          Int32,
        )
      >
    >('jsDefinePropertyValueUint32')
    .asFunction(isLeaf: true);

/// JSAtom jsValueToAtom(JSContext *ctx, JSValueConst *val)
final int Function(Pointer<JSContext> ctx, Pointer<JSValue> val) jsValueToAtom =
    _qjsLib
        .lookup<
          NativeFunction<Uint32 Function(Pointer<JSContext>, Pointer<JSValue>)>
        >('jsValueToAtom')
        .asFunction();

/// JSValue *jsAtomToValue(JSContext *ctx, JSAtom val)
final Pointer<JSValue> Function(Pointer<JSContext> ctx, int val) jsAtomToValue =
    _qjsLib
        .lookup<
          NativeFunction<Pointer<JSValue> Function(Pointer<JSContext>, Uint32)>
        >('jsAtomToValue')
        .asFunction(isLeaf: true);

/// int jsGetOwnPropertyNames(JSContext *ctx, JSPropertyEnum **ptab,
///                           uint32_t *plen, JSValueConst *obj, int flags)
final int Function(
  Pointer<JSContext> ctx,
  Pointer<Pointer<JSPropertyEnum>> ptab,
  Pointer<Uint32> plen,
  Pointer<JSValue> obj,
  int flags,
)
jsGetOwnPropertyNames = _qjsLib
    .lookup<
      NativeFunction<
        Int32 Function(
          Pointer<JSContext>,
          Pointer<Pointer<JSPropertyEnum>>,
          Pointer<Uint32>,
          Pointer<JSValue>,
          Int32,
        )
      >
    >('jsGetOwnPropertyNames')
    .asFunction();

/// JSAtom jsPropertyEnumGetAtom(JSPropertyEnum *ptab, int i)
final int Function(Pointer<JSPropertyEnum> ptab, int i)
jsPropertyEnumGetAtom = _qjsLib
    .lookup<NativeFunction<Uint32 Function(Pointer<JSPropertyEnum>, Int32)>>(
      'jsPropertyEnumGetAtom',
    )
    .asFunction(isLeaf: true);

/// uint32_t sizeOfJSValue()
final int Function() _sizeOfJSValue = _qjsLib
    .lookup<NativeFunction<Uint32 Function()>>('sizeOfJSValue')
    .asFunction(isLeaf: true);

final sizeOfJSValue = _sizeOfJSValue();

/// void setJSValueList(JSValue *list, int i, JSValue *val)
final void Function(Pointer<JSValue> list, int i, Pointer<JSValue> val)
setJSValueList = _qjsLib
    .lookup<
      NativeFunction<Void Function(Pointer<JSValue>, Uint32, Pointer<JSValue>)>
    >('setJSValueList')
    .asFunction(isLeaf: true);

/// JSValue *jsCall(JSContext *ctx, JSValueConst *func_obj, JSValueConst *this_obj,
///                 int argc, JSValueConst *argv)
final Pointer<JSValue> Function(
  Pointer<JSContext> ctx,
  Pointer<JSValue> funcObj,
  Pointer<JSValue> thisObj,
  int argc,
  Pointer<JSValue> argv,
)
_jsCall = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(
          Pointer<JSContext>,
          Pointer<JSValue>,
          Pointer<JSValue>,
          Int32,
          Pointer<JSValue>,
        )
      >
    >('jsCall')
    .asFunction();

Pointer<JSValue> jsCall(
  Pointer<JSContext> ctx,
  Pointer<JSValue> funcObj,
  Pointer<JSValue> thisObj,
  List<Pointer<JSValue>> argv,
) {
  final jsArgs = calloc<Uint8>(
    argv.isNotEmpty ? sizeOfJSValue * argv.length : 1,
  ).cast<JSValue>();
  final Pointer<JSValue> jsRet;
  try {
    for (int i = 0; i < argv.length; ++i) {
      Pointer<JSValue> jsArg = argv[i];
      setJSValueList(jsArgs, i, jsArg);
    }
    // Native jsCall dups the callee for the duration of the call, so no extra
    // Dart-side dup/free round trip (2 FFI + 1 heap cell) is needed.
    jsRet = _jsCall(ctx, funcObj, thisObj, argv.length, jsArgs);
  } finally {
    calloc.free(jsArgs);
  }
  // Only wake a running [dispatch] loop, and only when there is work for it.
  // Without the guard the message queues on a ReceivePort nobody listens to
  // and the engine's port buffer grows for the life of the runtime.
  final rt = jsGetRuntime(ctx);
  final opaque = runtimeOpaques[rt];
  wakeEventLoop(opaque, hasNativeWork(rt, opaque));
  return jsRet;
}

/// int jsIsException(JSValueConst *val)
final int Function(Pointer<JSValue> val) jsIsException = _qjsLib
    .lookup<NativeFunction<Int32 Function(Pointer<JSValue>)>>('jsIsException')
    .asFunction(isLeaf: true);

/// JSValue *jsGetException(JSContext *ctx)
final Pointer<JSValue> Function(Pointer<JSContext> ctx) jsGetException = _qjsLib
    .lookup<NativeFunction<Pointer<JSValue> Function(Pointer<JSContext>)>>(
      'jsGetException',
    )
    .asFunction(isLeaf: true);

/// int jsExecutePendingJob(JSRuntime *rt)
final int Function(Pointer<JSRuntime> ctx) jsExecutePendingJob = _qjsLib
    .lookup<NativeFunction<Int32 Function(Pointer<JSRuntime>)>>(
      'jsExecutePendingJob',
    )
    .asFunction();

/// int32_t jsExecutePendingJobs(JSRuntime *rt, int32_t max_jobs,
///     int32_t *out_error)
final int Function(Pointer<JSRuntime>, int, Pointer<Int32>)
_jsExecutePendingJobs = _qjsLib
    .lookup<
      NativeFunction<Int32 Function(Pointer<JSRuntime>, Int32, Pointer<Int32>)>
    >('jsExecutePendingJobs')
    .asFunction();

bool _pendingJobsErrorOutInUse = false;

/// Runs up to [maxJobs] pending jobs in one FFI transition / accounting
/// window. Returns `(completed, failed)`; when `failed` is true the failing
/// job's exception is pending on the context.
(int, bool) jsExecutePendingJobsBatch(Pointer<JSRuntime> rt, int maxJobs) {
  if (maxJobs <= 0) return (0, false);
  final clamped = maxJobs > 0x7fffffff ? 0x7fffffff : maxJobs;
  if (!_pendingJobsErrorOutInUse) {
    _pendingJobsErrorOutInUse = true;
    final out = _scratch.pendingJobsErrorOut;
    out.value = 0;
    try {
      final n = _jsExecutePendingJobs(rt, clamped, out);
      return (n, out.value != 0);
    } finally {
      _pendingJobsErrorOutInUse = false;
    }
  }
  final tempOut = calloc<Int32>();
  try {
    final n = _jsExecutePendingJobs(rt, clamped, tempOut);
    return (n, tempOut.value != 0);
  } finally {
    calloc.free(tempOut);
  }
}

/// JSValue *jsNewPromiseCapability(JSContext *ctx, JSValue *resolving_funcs)
final Pointer<JSValue> Function(
  Pointer<JSContext> ctx,
  Pointer<JSValue> resolvingFuncs,
)
jsNewPromiseCapability = _qjsLib
    .lookup<
      NativeFunction<
        Pointer<JSValue> Function(Pointer<JSContext>, Pointer<JSValue>)
      >
    >('jsNewPromiseCapability')
    .asFunction();

/// void jsFree(JSContext *ctx, void *ptab)
final void Function(Pointer<JSContext> ctx, Pointer<JSPropertyEnum> ptab)
jsFree = _qjsLib
    .lookup<
      NativeFunction<Void Function(Pointer<JSContext>, Pointer<JSPropertyEnum>)>
    >('jsFree')
    .asFunction(isLeaf: true);

/// JS_STRIP_SOURCE: drop function source text from compiled code.
const int jsStripSource = 1 << 0;

/// void jsSetStripInfo(JSRuntime *rt, int32_t flags)
final void Function(Pointer<JSRuntime> rt, int flags) jsSetStripInfo = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<JSRuntime>, Int32)>>(
      'jsSetStripInfo',
    )
    .asFunction(isLeaf: true);

/// int32_t jsGetStripInfo(JSRuntime *rt)
final int Function(Pointer<JSRuntime> rt) jsGetStripInfo = _qjsLib
    .lookup<NativeFunction<Int32 Function(Pointer<JSRuntime>)>>(
      'jsGetStripInfo',
    )
    .asFunction(isLeaf: true);

/// JSValue *jsNewWebNatives(JSContext *ctx)
final Pointer<JSValue> Function(Pointer<JSContext> ctx) jsNewWebNatives =
    _qjsLib
        .lookup<NativeFunction<Pointer<JSValue> Function(Pointer<JSContext>)>>(
          'jsNewWebNatives',
        )
        .asFunction();
