part of 'ffi.dart';

final void Function(Pointer<JSInterruptHandleOpaque>, Pointer<Int64>, int)
_jsInterruptHandleResourceUsage = _qjsLib
    .lookup<
      NativeFunction<
        Void Function(Pointer<JSInterruptHandleOpaque>, Pointer<Int64>, Int32)
      >
    >('jsInterruptHandleResourceUsage')
    .asFunction(isLeaf: true);
final void Function(Pointer<JSRuntime>, Pointer<Int64>, int)
_jsRuntimeResourceUsage = _qjsLib
    .lookup<
      NativeFunction<Void Function(Pointer<JSRuntime>, Pointer<Int64>, Int32)>
    >('jsRuntimeResourceUsage')
    .asFunction(isLeaf: true);

/// Live, per-container memory and CPU resource snapshot for one QuickJS runtime.
///
/// Unlike [JsMemoryUsage] (which walks the full QuickJS heap on the engine
/// thread), this snapshot reads O(1) counters updated directly by the runtime's
/// allocator and execution windows. For `JsIsolateRuntime`, calling
/// `getResourceUsage()` does not queue behind running JS or pending awaits.
final class JsResourceUsage {
  /// Current bytes held by QuickJS's runtime allocator (checked against
  /// [mallocLimit]).
  final int mallocBytes;

  /// Configured QuickJS heap limit in bytes (`0` means unlimited).
  final int mallocLimit;

  /// High-water mark of [mallocBytes] observed for this runtime.
  final int peakMallocBytes;

  /// Current number of live allocations in QuickJS's runtime allocator.
  final int mallocCount;

  /// Live bytes held by externally owned `ArrayBuffer` / `TypedArray` buffers
  /// transferred into this runtime (`jsNewArrayBufferOwned` /
  /// `jsNewTypedArrayOwned`).
  final int externalOwnedBytes;

  /// High-water mark of [externalOwnedBytes] observed for this runtime.
  final int peakExternalOwnedBytes;

  /// Cumulative OS thread CPU time consumed during active JS calls on this
  /// runtime (`CLOCK_THREAD_CPUTIME_ID` on POSIX, `GetThreadTimes` on Windows).
  ///
  /// Sleeping or waiting on host Futures does not accumulate CPU time. During
  /// tight loops, QuickJS interrupt polls flush incremental CPU time so the
  /// host can observe live CPU growth even before the call returns.
  final Duration cpuTime;

  /// Cumulative monotonic wall-clock time spent inside active JS calls
  /// (including the currently executing call if [isExecuting] is true).
  final Duration activeWallTime;

  /// Whether the runtime is currently inside an active JS execution window.
  final bool isExecuting;

  /// Total number of outermost JS execution windows entered.
  final int evalCount;

  /// Total number of QuickJS interrupt polls executed on this runtime.
  final int interruptPollCount;

  const JsResourceUsage({
    required this.mallocBytes,
    required this.mallocLimit,
    required this.peakMallocBytes,
    required this.mallocCount,
    required this.externalOwnedBytes,
    required this.peakExternalOwnedBytes,
    required this.cpuTime,
    required this.activeWallTime,
    required this.isExecuting,
    required this.evalCount,
    required this.interruptPollCount,
  });

  /// Combined live native bytes tracked for this container
  /// ([mallocBytes] + [externalOwnedBytes]).
  int get totalTrackedBytes => mallocBytes + externalOwnedBytes;

  Map<String, Object> toMap() => {
    'mallocBytes': mallocBytes,
    'mallocLimit': mallocLimit,
    'peakMallocBytes': peakMallocBytes,
    'mallocCount': mallocCount,
    'externalOwnedBytes': externalOwnedBytes,
    'peakExternalOwnedBytes': peakExternalOwnedBytes,
    'totalTrackedBytes': totalTrackedBytes,
    'cpuTimeMicros': cpuTime.inMicroseconds,
    'activeWallTimeMicros': activeWallTime.inMicroseconds,
    'isExecuting': isExecuting,
    'evalCount': evalCount,
    'interruptPollCount': interruptPollCount,
  };

  factory JsResourceUsage.fromMap(Map<dynamic, dynamic> map) {
    int readInt(String key) => (map[key] as num?)?.toInt() ?? 0;
    return JsResourceUsage(
      mallocBytes: readInt('mallocBytes'),
      mallocLimit: readInt('mallocLimit'),
      peakMallocBytes: readInt('peakMallocBytes'),
      mallocCount: readInt('mallocCount'),
      externalOwnedBytes: readInt('externalOwnedBytes'),
      peakExternalOwnedBytes: readInt('peakExternalOwnedBytes'),
      cpuTime: Duration(microseconds: readInt('cpuTimeMicros')),
      activeWallTime: Duration(microseconds: readInt('activeWallTimeMicros')),
      isExecuting: map['isExecuting'] == true,
      evalCount: readInt('evalCount'),
      interruptPollCount: readInt('interruptPollCount'),
    );
  }

  static JsResourceUsage _fromNativeBuffer(Pointer<Int64> out) =>
      JsResourceUsage(
        mallocBytes: out[0],
        mallocLimit: out[1],
        peakMallocBytes: out[2],
        mallocCount: out[3],
        externalOwnedBytes: out[4],
        peakExternalOwnedBytes: out[5],
        cpuTime: Duration(microseconds: out[6]),
        activeWallTime: Duration(microseconds: out[7]),
        isExecuting: out[8] != 0,
        evalCount: out[9],
        interruptPollCount: out[10],
      );

  @override
  String toString() =>
      'JsResourceUsage(malloc=$mallocBytes, peak=$peakMallocBytes, '
      'external=$externalOwnedBytes, cpu=${cpuTime.inMicroseconds}us, '
      'wall=${activeWallTime.inMicroseconds}us, executing=$isExecuting)';
}

JsResourceUsage jsRuntimeResourceUsage(Pointer<JSRuntime> rt) {
  final out = calloc<Int64>(11);
  try {
    _jsRuntimeResourceUsage(rt, out, 11);
    return JsResourceUsage._fromNativeBuffer(out);
  } finally {
    calloc.free(out);
  }
}

/// Fast, allocation-free read of `mallocBytes + externalOwnedBytes` for [rt].
/// Leaf-only and non-reentrant.
int jsRuntimeTrackedBytes(Pointer<JSRuntime> rt) {
  final out = _scratch.resourceUsageOut;
  _jsRuntimeResourceUsage(rt, out, 11);
  return out[0] + out[4];
}

final int Function() _jsTrimNativeHeap = _qjsLib
    .lookup<NativeFunction<Int32 Function()>>('jsTrimNativeHeap')
    .asFunction(isLeaf: true);

/// Ask the C allocator to return free pages to the OS, and report whether it
/// released anything. Unsupported allocators return `false`.
///
/// Churning QuickJS engines (`dispose`, `JsRuntime.hardReset`) frees
/// thousands of small blocks whose pages the allocator keeps for reuse, so
/// process RSS stays high while the live heap is tiny. This is the lever for
/// giving those pages back; see `doc/wiki/guides/soak-rss-analysis.md`.
bool trimNativeHeap() => _jsTrimNativeHeap() != 0;

final void Function(Pointer<Int64>, int) _jsNativeHeapUsage = _qjsLib
    .lookup<NativeFunction<Void Function(Pointer<Int64>, Int32)>>(
      'jsNativeHeapUsage',
    )
    .asFunction(isLeaf: true);

/// C heap accounting: what the allocator holds vs what is actually live.
///
/// A growing [arenaBytes] with a flat [inUseBytes] is allocator residency or
/// fragmentation, not a leak. All fields are 0 where the platform allocator has
/// no equivalent (currently: everything but glibc ≥ 2.33).
final class JsNativeHeapUsage {
  const JsNativeHeapUsage({
    required this.arenaBytes,
    required this.inUseBytes,
    required this.freeBytes,
    required this.mmappedBytes,
  });

  /// Total bytes the allocator obtained from the OS for its main arena.
  final int arenaBytes;

  /// Bytes handed out and not yet freed.
  final int inUseBytes;

  /// Bytes free inside the arena — held by the process, unused by the program.
  final int freeBytes;

  /// Bytes in blocks the allocator mapped separately (returned to the OS on
  /// free, so they do not accumulate).
  final int mmappedBytes;

  bool get isSupported => arenaBytes != 0 || mmappedBytes != 0;

  Map<String, int> toJson() => <String, int>{
    'arena': arenaBytes,
    'inUse': inUseBytes,
    'free': freeBytes,
    'mmapped': mmappedBytes,
  };

  @override
  String toString() =>
      'JsNativeHeapUsage(arena=$arenaBytes, inUse=$inUseBytes, '
      'free=$freeBytes, mmapped=$mmappedBytes)';
}

/// Snapshot of [JsNativeHeapUsage] for the whole process.
JsNativeHeapUsage readNativeHeapUsage() {
  final out = calloc<Int64>(4);
  try {
    _jsNativeHeapUsage(out, 4);
    return JsNativeHeapUsage(
      arenaBytes: out[0],
      inUseBytes: out[1],
      freeBytes: out[2],
      mmappedBytes: out[3],
    );
  } finally {
    calloc.free(out);
  }
}

/// DLLEXPORT void jsComputeMemoryUsage(JSRuntime *rt, int64_t *out, int32_t n)
final void Function(Pointer<JSRuntime>, Pointer<Int64>, int)
_jsComputeMemoryUsage = _qjsLib
    .lookup<
      NativeFunction<Void Function(Pointer<JSRuntime>, Pointer<Int64>, Int32)>
    >('jsComputeMemoryUsage')
    .asFunction(isLeaf: true);

/// Snapshot of QuickJS `JSMemoryUsage` fields used for monitoring.
final class JsMemoryUsage {
  final int mallocSize;
  final int mallocLimit;
  final int memoryUsedSize;
  final int mallocCount;
  final int memoryUsedCount;
  final int atomCount;
  final int atomSize;
  final int strCount;
  final int strSize;
  final int objCount;
  final int objSize;
  final int propCount;
  final int propSize;
  final int shapeCount;
  final int shapeSize;
  final int jsFuncCount;
  final int jsFuncSize;
  final int jsFuncCodeSize;
  final int jsFuncPc2lineCount;
  final int jsFuncPc2lineSize;
  final int cFuncCount;
  final int arrayCount;
  final int fastArrayCount;
  final int fastArrayElements;
  final int binaryObjectCount;
  final int binaryObjectSize;

  const JsMemoryUsage({
    required this.mallocSize,
    required this.mallocLimit,
    required this.memoryUsedSize,
    required this.mallocCount,
    required this.memoryUsedCount,
    required this.atomCount,
    required this.atomSize,
    required this.strCount,
    required this.strSize,
    required this.objCount,
    required this.objSize,
    required this.propCount,
    required this.propSize,
    this.shapeCount = 0,
    this.shapeSize = 0,
    this.jsFuncCount = 0,
    this.jsFuncSize = 0,
    this.jsFuncCodeSize = 0,
    this.jsFuncPc2lineCount = 0,
    this.jsFuncPc2lineSize = 0,
    this.cFuncCount = 0,
    this.arrayCount = 0,
    this.fastArrayCount = 0,
    this.fastArrayElements = 0,
    this.binaryObjectCount = 0,
    this.binaryObjectSize = 0,
  });

  /// Plain-map form for crossing an isolate boundary.
  Map<String, int> toMap() => {
    'mallocSize': mallocSize,
    'mallocLimit': mallocLimit,
    'memoryUsedSize': memoryUsedSize,
    'mallocCount': mallocCount,
    'memoryUsedCount': memoryUsedCount,
    'atomCount': atomCount,
    'atomSize': atomSize,
    'strCount': strCount,
    'strSize': strSize,
    'objCount': objCount,
    'objSize': objSize,
    'propCount': propCount,
    'propSize': propSize,
    'shapeCount': shapeCount,
    'shapeSize': shapeSize,
    'jsFuncCount': jsFuncCount,
    'jsFuncSize': jsFuncSize,
    'jsFuncCodeSize': jsFuncCodeSize,
    'jsFuncPc2lineCount': jsFuncPc2lineCount,
    'jsFuncPc2lineSize': jsFuncPc2lineSize,
    'cFuncCount': cFuncCount,
    'arrayCount': arrayCount,
    'fastArrayCount': fastArrayCount,
    'fastArrayElements': fastArrayElements,
    'binaryObjectCount': binaryObjectCount,
    'binaryObjectSize': binaryObjectSize,
  };

  factory JsMemoryUsage.fromMap(Map<dynamic, dynamic> map) {
    int read(String key) => (map[key] as num?)?.toInt() ?? 0;
    return JsMemoryUsage(
      mallocSize: read('mallocSize'),
      mallocLimit: read('mallocLimit'),
      memoryUsedSize: read('memoryUsedSize'),
      mallocCount: read('mallocCount'),
      memoryUsedCount: read('memoryUsedCount'),
      atomCount: read('atomCount'),
      atomSize: read('atomSize'),
      strCount: read('strCount'),
      strSize: read('strSize'),
      objCount: read('objCount'),
      objSize: read('objSize'),
      propCount: read('propCount'),
      propSize: read('propSize'),
      shapeCount: read('shapeCount'),
      shapeSize: read('shapeSize'),
      jsFuncCount: read('jsFuncCount'),
      jsFuncSize: read('jsFuncSize'),
      jsFuncCodeSize: read('jsFuncCodeSize'),
      jsFuncPc2lineCount: read('jsFuncPc2lineCount'),
      jsFuncPc2lineSize: read('jsFuncPc2lineSize'),
      cFuncCount: read('cFuncCount'),
      arrayCount: read('arrayCount'),
      fastArrayCount: read('fastArrayCount'),
      fastArrayElements: read('fastArrayElements'),
      binaryObjectCount: read('binaryObjectCount'),
      binaryObjectSize: read('binaryObjectSize'),
    );
  }

  @override
  String toString() =>
      'JsMemoryUsage(malloc=$mallocSize, used=$memoryUsedSize, objs=$objCount)';
}

JsMemoryUsage jsComputeMemoryUsage(Pointer<JSRuntime> rt) {
  final out = calloc<Int64>(26);
  try {
    _jsComputeMemoryUsage(rt, out, 26);
    return JsMemoryUsage(
      mallocSize: out[0],
      mallocLimit: out[1],
      memoryUsedSize: out[2],
      mallocCount: out[3],
      memoryUsedCount: out[4],
      atomCount: out[5],
      atomSize: out[6],
      strCount: out[7],
      strSize: out[8],
      objCount: out[9],
      objSize: out[10],
      propCount: out[11],
      propSize: out[12],
      shapeCount: out[13],
      shapeSize: out[14],
      jsFuncCount: out[15],
      jsFuncSize: out[16],
      jsFuncCodeSize: out[17],
      jsFuncPc2lineCount: out[18],
      jsFuncPc2lineSize: out[19],
      cFuncCount: out[20],
      arrayCount: out[21],
      fastArrayCount: out[22],
      fastArrayElements: out[23],
      binaryObjectCount: out[24],
      binaryObjectSize: out[25],
    );
  } finally {
    calloc.free(out);
  }
}

/// Native bridge operation counters used by diagnostic tests and profiling.
final void Function() jsBridgeStatsReset = _qjsLib
    .lookup<NativeFunction<Void Function()>>('jsBridgeStatsReset')
    .asFunction(isLeaf: true);

final int Function() jsBridgeStatsAllocCalls = _qjsLib
    .lookup<NativeFunction<Uint64 Function()>>('jsBridgeStatsAllocCalls')
    .asFunction(isLeaf: true);

final int Function() jsBridgeStatsAllocBytes = _qjsLib
    .lookup<NativeFunction<Uint64 Function()>>('jsBridgeStatsAllocBytes')
    .asFunction(isLeaf: true);

final int Function() jsBridgeStatsFreeCalls = _qjsLib
    .lookup<NativeFunction<Uint64 Function()>>('jsBridgeStatsFreeCalls')
    .asFunction(isLeaf: true);

final int Function() jsBridgeStatsMemcpyCalls = _qjsLib
    .lookup<NativeFunction<Uint64 Function()>>('jsBridgeStatsMemcpyCalls')
    .asFunction(isLeaf: true);

final int Function() jsBridgeStatsMemcpyBytes = _qjsLib
    .lookup<NativeFunction<Uint64 Function()>>('jsBridgeStatsMemcpyBytes')
    .asFunction(isLeaf: true);

final void Function(int) jsBridgeStatsRecordCopy = _qjsLib
    .lookup<NativeFunction<Void Function(IntPtr)>>('jsBridgeStatsRecordCopy')
    .asFunction(isLeaf: true);

final int Function() jsBridgeStatsCopyCalls = _qjsLib
    .lookup<NativeFunction<Uint64 Function()>>('jsBridgeStatsCopyCalls')
    .asFunction(isLeaf: true);

final int Function() jsBridgeStatsCopyBytes = _qjsLib
    .lookup<NativeFunction<Uint64 Function()>>('jsBridgeStatsCopyBytes')
    .asFunction(isLeaf: true);

final int Function() jsBridgeStatsOwnedTypedArrayCalls = _qjsLib
    .lookup<NativeFunction<Uint64 Function()>>(
      'jsBridgeStatsOwnedTypedArrayCalls',
    )
    .asFunction(isLeaf: true);

final int Function() jsBridgeStatsTypedArrayDataCalls = _qjsLib
    .lookup<NativeFunction<Uint64 Function()>>(
      'jsBridgeStatsTypedArrayDataCalls',
    )
    .asFunction(isLeaf: true);

/// Strongly typed snapshot of native bridge allocation and transfer counters.
final class JsBridgeStats {
  const JsBridgeStats({
    required this.allocCalls,
    required this.allocBytes,
    required this.freeCalls,
    required this.memcpyCalls,
    required this.memcpyBytes,
    required this.copyCalls,
    required this.copyBytes,
    required this.ownedTypedArrayCalls,
    required this.typedArrayDataCalls,
  });

  final int allocCalls;
  final int allocBytes;
  final int freeCalls;
  final int memcpyCalls;
  final int memcpyBytes;
  final int copyCalls;
  final int copyBytes;
  final int ownedTypedArrayCalls;
  final int typedArrayDataCalls;

  Map<String, int> toMap() => <String, int>{
    'allocCalls': allocCalls,
    'allocBytes': allocBytes,
    'freeCalls': freeCalls,
    'memcpyCalls': memcpyCalls,
    'memcpyBytes': memcpyBytes,
    'copyCalls': copyCalls,
    'copyBytes': copyBytes,
    'ownedTypedArrayCalls': ownedTypedArrayCalls,
    'typedArrayDataCalls': typedArrayDataCalls,
  };

  Map<String, int> toJson() => toMap();

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is JsBridgeStats &&
          allocCalls == other.allocCalls &&
          allocBytes == other.allocBytes &&
          freeCalls == other.freeCalls &&
          memcpyCalls == other.memcpyCalls &&
          memcpyBytes == other.memcpyBytes &&
          copyCalls == other.copyCalls &&
          copyBytes == other.copyBytes &&
          ownedTypedArrayCalls == other.ownedTypedArrayCalls &&
          typedArrayDataCalls == other.typedArrayDataCalls;

  @override
  int get hashCode => Object.hash(
    allocCalls,
    allocBytes,
    freeCalls,
    memcpyCalls,
    memcpyBytes,
    copyCalls,
    copyBytes,
    ownedTypedArrayCalls,
    typedArrayDataCalls,
  );

  @override
  String toString() =>
      'JsBridgeStats(allocCalls=$allocCalls, allocBytes=$allocBytes, '
      'freeCalls=$freeCalls, memcpyCalls=$memcpyCalls, '
      'memcpyBytes=$memcpyBytes, copyCalls=$copyCalls, copyBytes=$copyBytes, '
      'ownedTypedArrayCalls=$ownedTypedArrayCalls, '
      'typedArrayDataCalls=$typedArrayDataCalls)';
}

/// Reads the current native bridge counters as a typed [JsBridgeStats] report.
JsBridgeStats readBridgeStatsReport() => JsBridgeStats(
  allocCalls: jsBridgeStatsAllocCalls(),
  allocBytes: jsBridgeStatsAllocBytes(),
  freeCalls: jsBridgeStatsFreeCalls(),
  memcpyCalls: jsBridgeStatsMemcpyCalls(),
  memcpyBytes: jsBridgeStatsMemcpyBytes(),
  copyCalls: jsBridgeStatsCopyCalls(),
  copyBytes: jsBridgeStatsCopyBytes(),
  ownedTypedArrayCalls: jsBridgeStatsOwnedTypedArrayCalls(),
  typedArrayDataCalls: jsBridgeStatsTypedArrayDataCalls(),
);

/// Resets the process-wide native bridge counters to zero.
void resetBridgeStats() => jsBridgeStatsReset();
