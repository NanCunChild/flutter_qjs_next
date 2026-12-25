import 'dart:ffi';
import 'dart:io' show Platform;
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_qjs_next/diagnostics.dart'
    show jsAllocBuffer, jsFreeBuffer, jsMemcpy;
import 'package:flutter_qjs_next/flutter_qjs_next.dart';

/// Micro-benchmarks for evaluate / marshalling / TypedArray paths.
/// Run via [example/test/benchmark_test.dart] or the example app UI — not `dart run`.
class BenchmarkResult {
  BenchmarkResult(this.name, this.avgUsPerOp, this.iterations, {this.bytes});

  final String name;
  final double avgUsPerOp;
  final int iterations;
  final int? bytes;

  double? get mbPerSec {
    if (bytes == null || avgUsPerOp <= 0) return null;
    return bytes! / (avgUsPerOp * 1e-6) / (1024 * 1024);
  }

  @override
  String toString() {
    final thr = mbPerSec;
    final thrStr = thr == null ? '' : '  ${thr.toStringAsFixed(1)} MiB/s';
    return '$name: ${avgUsPerOp.toStringAsFixed(1)} us/op '
        '($iterations iters)$thrStr';
  }
}

/// Mean, σ, median, p95, min, and max over [BenchmarkSuite.runs] suites.
class AggregatedBenchmarkResult {
  AggregatedBenchmarkResult({
    required this.name,
    required this.meanUsPerOp,
    required this.stdevUsPerOp,
    required this.medianUsPerOp,
    required this.p95UsPerOp,
    required this.minUsPerOp,
    required this.maxUsPerOp,
    required this.runs,
    required this.iterationsPerRun,
    this.bytes,
  });

  final String name;
  final double meanUsPerOp;
  final double stdevUsPerOp;
  final double medianUsPerOp;
  final double p95UsPerOp;
  final double minUsPerOp;
  final double maxUsPerOp;
  final int runs;
  final int iterationsPerRun;
  final int? bytes;

  double? get mbPerSec {
    if (bytes == null || meanUsPerOp <= 0) return null;
    return bytes! / (meanUsPerOp * 1e-6) / (1024 * 1024);
  }

  double? get medianMbPerSec {
    if (bytes == null || medianUsPerOp <= 0) return null;
    return bytes! / (medianUsPerOp * 1e-6) / (1024 * 1024);
  }

  @override
  String toString() {
    final thr = mbPerSec;
    final medThr = medianMbPerSec;
    final thrStr = thr == null
        ? ''
        : '  ${thr.toStringAsFixed(1)} MiB/s (med ${medThr!.toStringAsFixed(1)})';
    final dist = runs > 1
        ? ' σ=${stdevUsPerOp.toStringAsFixed(1)} '
            'med=${medianUsPerOp.toStringAsFixed(1)} '
            'p95=${p95UsPerOp.toStringAsFixed(1)}'
        : '';
    return '$name: ${meanUsPerOp.toStringAsFixed(1)} us/op '
        '(n=$runs$dist, $iterationsPerRun iters/run)$thrStr';
  }
}

/// Multi-run suite: mean ± σ across distinct RNG seeds.
class BenchmarkSuite {
  BenchmarkSuite({
    required this.results,
    required this.runs,
    required this.seeds,
    required this.length,
    required this.iterations,
  });

  final List<AggregatedBenchmarkResult> results;
  final int runs;
  final List<int> seeds;
  final int length;
  final int iterations;

  @override
  String toString() {
    final buf = StringBuffer()
      ..writeln(
        'benchmark suite: runs=$runs seeds=$seeds '
        'length=$length iterations=$iterations',
      );
    for (final r in results) {
      buf.writeln(r);
    }
    return buf.toString().trimRight();
  }
}

/// Fixed RNG seed so multi-size buffer payloads are comparable across commits.
const int kBenchmarkSeed = 0x714A5;

/// Default multi-seed set (8) used for mean/σ when [runs] > 1.
const List<int> kBenchmarkDefaultSeeds = <int>[
  464037,
  1118481,
  2236962,
  3355443,
  11259375,
  5613141,
  14593470,
  12648430,
];

List<int> _resolveSeeds({
  required int runs,
  required int baseSeed,
  List<int>? seeds,
}) {
  if (runs < 1) {
    throw ArgumentError.value(runs, 'runs', 'must be >= 1');
  }
  if (seeds != null) {
    if (seeds.length < runs) {
      throw ArgumentError(
        'seeds.length (${seeds.length}) must be >= runs ($runs)',
      );
    }
    return seeds.take(runs).toList(growable: false);
  }
  if (runs == 1) {
    return <int>[baseSeed];
  }
  if (runs <= kBenchmarkDefaultSeeds.length) {
    return kBenchmarkDefaultSeeds.take(runs).toList(growable: false);
  }
  final out = List<int>.from(kBenchmarkDefaultSeeds);
  var s = baseSeed ^ 0x9E3779B9;
  while (out.length < runs) {
    s = (s * 1103515245 + 12345) & 0x7fffffff;
    out.add(s);
  }
  return out;
}

double _mean(List<double> xs) {
  var sum = 0.0;
  for (final x in xs) {
    sum += x;
  }
  return sum / xs.length;
}

/// Sample standard deviation (n−1); 0 when n < 2.
double _stdev(List<double> xs, double mean) {
  if (xs.length < 2) return 0;
  var acc = 0.0;
  for (final x in xs) {
    final d = x - mean;
    acc += d * d;
  }
  return sqrt(acc / (xs.length - 1));
}

/// Linearly interpolated quantile in `[0.0, 1.0]` over a sorted non-empty list.
double _quantileSorted(List<double> sorted, double q) {
  if (sorted.length == 1) return sorted.first;
  final idx = (sorted.length - 1) * q;
  final lo = idx.floor();
  final hi = (lo + 1).clamp(0, sorted.length - 1);
  return sorted[lo] + (sorted[hi] - sorted[lo]) * (idx - lo);
}

/// Run the suite [runs] times (default **8**), each with a different seed,
/// and return per-metric mean ± σ plus median/p95/min/max.
///
/// ```dart
/// // default: 8 seeds
/// final suite = runFlutterQjsBenchmarkSuite(log: print);
///
/// // fewer / more repeats
/// runFlutterQjsBenchmarkSuite(runs: 3, log: print);
/// runFlutterQjsBenchmarkSuite(runs: 1, seed: kBenchmarkSeed, log: print);
/// ```
///
/// CLI (via `example/test/benchmark_test.dart`):
/// `--dart-define=BENCH_RUNS=8` · `--dart-define=BENCH_SEED=464037`
BenchmarkSuite runFlutterQjsBenchmarkSuite({
  int runs = 8,
  int length = 10000,
  int iterations = 40,
  int seed = kBenchmarkSeed,
  List<int>? seeds,
  void Function(String line)? log,
}) {
  void emit(String line) {
    log?.call(line);
    JsLogger.info(line);
  }

  final resolved = _resolveSeeds(runs: runs, baseSeed: seed, seeds: seeds);
  emit(
    'benchmark suite: runs=${resolved.length} seeds=$resolved '
    'length=$length iterations=$iterations',
  );

  final byName = <String, List<double>>{};
  final meta = <String, ({int iterations, int? bytes})>{};

  for (var i = 0; i < resolved.length; i++) {
    final s = resolved[i];
    emit('--- run ${i + 1}/${resolved.length} seed=$s ---');
    final one = runFlutterQjsBenchmarks(
      length: length,
      iterations: iterations,
      seed: s,
      log: log,
    );
    for (final r in one) {
      byName.putIfAbsent(r.name, () => <double>[]).add(r.avgUsPerOp);
      meta.putIfAbsent(
        r.name,
        () => (iterations: r.iterations, bytes: r.bytes),
      );
    }
  }

  final aggregated = <AggregatedBenchmarkResult>[];
  for (final name in byName.keys) {
    final samples = byName[name]!;
    final sorted = List<double>.from(samples)..sort();
    final m = _mean(samples);
    final sd = _stdev(samples, m);
    final med = _quantileSorted(sorted, 0.50);
    final p95 = _quantileSorted(sorted, 0.95);
    final info = meta[name]!;
    final ar = AggregatedBenchmarkResult(
      name: name,
      meanUsPerOp: m,
      stdevUsPerOp: sd,
      medianUsPerOp: med,
      p95UsPerOp: p95,
      minUsPerOp: sorted.first,
      maxUsPerOp: sorted.last,
      runs: samples.length,
      iterationsPerRun: info.iterations,
      bytes: info.bytes,
    );
    emit(ar.toString());
    aggregated.add(ar);
  }

  return BenchmarkSuite(
    results: aggregated,
    runs: resolved.length,
    seeds: resolved,
    length: length,
    iterations: iterations,
  );
}

List<BenchmarkResult> runFlutterQjsBenchmarks({
  int length = 10000,
  int iterations = 40,
  int seed = kBenchmarkSeed,
  void Function(String line)? log,
}) {
  void emit(String line) {
    log?.call(line);
    JsLogger.info(line);
  }

  emit(_machineBanner(seed: seed, length: length, iterations: iterations));

  final runtime = QuickJsRuntime();
  final results = <BenchmarkResult>[];
  final rng = Random(seed);

  BenchmarkResult bench(
    String name,
    void Function() body, {
    int? bytes,
    int? iters,
  }) {
    final n = iters ?? iterations;
    body(); // warmup
    final watch = Stopwatch()..start();
    for (var i = 0; i < n; i++) {
      body();
    }
    watch.stop();
    final avgUs = watch.elapsedMicroseconds / n;
    final r = BenchmarkResult(name, avgUs, n, bytes: bytes);
    emit(r.toString());
    results.add(r);
    return r;
  }

  BenchmarkResult benchFirst(
    String name,
    void Function() body, {
    int? bytes,
  }) {
    final watch = Stopwatch()..start();
    body();
    watch.stop();
    final r = BenchmarkResult(name, watch.elapsedMicroseconds.toDouble(), 1,
        bytes: bytes);
    emit(r.toString());
    results.add(r);
    return r;
  }

  try {
    // --- 1) Eval and automatic job-drain controls ---
    bench('eval tiny (auto jobs on)', () {
      runtime.eval('1+1');
    }, iters: iterations * 5);
    runtime.autoExecutePendingJobs = false;
    bench('eval tiny (auto jobs off)', () {
      runtime.eval('1+1');
    }, iters: iterations * 5);
    var uniqueSeq = 0;
    bench('eval unique tiny (uncached compile+run)', () {
      runtime.eval('1+${uniqueSeq++}');
    }, iters: iterations * 5);
    runtime.autoExecutePendingJobs = true;
    bench('evalJson small ({a:1,b:"x"})', () {
      runtime.evalJson('({a:1,b:"x"})');
    }, iters: iterations * 5);

    final addFn = runtime.eval('(a,b)=>a+b') as JsInvokable;
    try {
      bench('invoke host (a,b)=>a+b', () {
        addFn.invoke([1, 2]);
      }, iters: iterations * 5);
    } finally {
      addFn.dispose();
    }

    final idFn = runtime.eval('(x)=>x') as JsInvokable;
    final lenFn = runtime.eval('(v)=>v.length') as JsInvokable;
    try {
      // --- 2) String / small Map marshalling ---
      const s = 'hello-flutter-qjs-next-benchmark-string-payload-0123456789';
      bench('string Dart→JS→Dart (identity)', () {
        idFn.invoke([s]);
      });

      final smallMap = <String, dynamic>{
        'a': 1,
        'b': 'two',
        'c': true,
        'd': [1, 2, 3],
      };
      bench('small Map Dart→JS→Dart (identity)', () {
        idFn.invoke([smallMap]);
      });

      // --- 3) Buffer size ladder: Dart→JS owned path (JS only reads .length) ---
      for (final size in const [
        1024,
        64 * 1024,
        1024 * 1024,
        16 * 1024 * 1024
      ]) {
        final bytes = _seededUint8(size, rng);
        benchFirst(
          'Dart Uint8List→JS length first ($size B)',
          () => lenFn.invoke([bytes]),
          bytes: size,
        );
        bench(
          'Dart Uint8List→JS length steady ($size B)',
          () {
            lenFn.invoke([bytes]);
          },
          bytes: size,
          iters: size >= 1024 * 1024 ? (iterations ~/ 4).clamp(2, 10) : null,
        );
      }

      final typedPayloads = <String, TypedData>{
        'Int16': Int16List.fromList(List<int>.generate(32 * 1024, (i) => i)),
        'Uint8Clamped': Uint8ClampedList.fromList(
          List<int>.generate(32 * 1024, (i) => i & 0xff),
        ),
        'Float32': Float32List.fromList(
          List<double>.generate(32 * 1024, (i) => i / 10),
        ),
        'Float64': Float64List.fromList(
          List<double>.generate(16 * 1024, (i) => i / 10),
        ),
        'Uint8 offset': Uint8List.fromList(
          List<int>.generate(32 * 1024 + 7, (i) => i & 0xff),
        ).buffer.asUint8List(7, 32 * 1024),
      };
      for (final entry in typedPayloads.entries) {
        bench(
          'Dart ${entry.key}→JS length',
          () => lenFn.invoke([entry.value]),
          bytes: entry.value.lengthInBytes,
        );
      }

      final f64 = Float64List.fromList(
        List<double>.generate(length, (i) => i.toDouble()),
      );
      bench('Dart Float64List→JS length ($length)', () {
        lenFn.invoke([f64]);
      }, bytes: f64.lengthInBytes);
    } finally {
      idFn.dispose();
      lenFn.dispose();
    }

    // --- 4) evalJson vs direct eval (jsToDart without .toString() overhead) ---
    final arraySrc = 'Array.from({length: $length}, (_, i) => i)';
    bench('eval large array (direct jsToDart)', () {
      runtime.eval(arraySrc);
    });
    bench('evalJson large array', () {
      runtime.evalJson(arraySrc);
    });

    // Object-shaped payload: JSON path vs direct jsToDart walk.
    final objectSrc =
        '({n:$length, items: Array.from({length: ${length ~/ 10}}, '
        '(_, i) => ({i, s: "x"+i}))})';
    bench('eval large object (direct jsToDart)', () {
      runtime.eval(objectSrc);
    });
    bench('evalJson large object', () {
      runtime.evalJson(objectSrc);
    });

    // --- 5) JS allocation + JS → Dart conversion ---
    for (final size in const [1024, 64 * 1024, 1024 * 1024, 16 * 1024 * 1024]) {
      final allocateAndReturn =
          runtime.eval('(n) => new Uint8Array(n)') as JsInvokable;
      benchFirst(
        'JS allocate Uint8Array→Dart first ($size B)',
        () => allocateAndReturn.invoke([size]),
        bytes: size,
      );
      bench(
        'JS allocate Uint8Array→Dart steady ($size B)',
        () {
          allocateAndReturn.invoke([size]);
        },
        bytes: size,
        iters: size >= 1024 * 1024 ? (iterations ~/ 4).clamp(2, 10) : null,
      );
      allocateAndReturn.dispose();

      // The same JS TypedArray is returned repeatedly, so this excludes JS
      // allocation and measures the bridge conversion plus its Dart copy.
      final fixed = runtime.eval('''
        (() => {
          const value = new Uint8Array($size);
          return () => value;
        })()
      ''') as JsInvokable;
      bench(
        'fixed JS Uint8Array→Dart ($size B)',
        () => fixed.invoke(const []),
        bytes: size,
        iters: size >= 1024 * 1024 ? (iterations ~/ 2).clamp(4, 20) : null,
      );
      fixed.dispose();
    }
    bench('JS Float64Array→Dart ($length)', () {
      runtime.eval('new Float64Array($length)');
    }, bytes: length * 8);

    final jsTypedArrays = <String, String>{
      'Int16': 'new Int16Array(new ArrayBuffer(2 * 16384), 2, 16383)',
      'Uint8Clamped': 'new Uint8ClampedArray(new ArrayBuffer(32769), 1, 32768)',
      'Float32': 'new Float32Array(new ArrayBuffer(4 * 16384 + 4), 4, 16384)',
      'Float64': 'new Float64Array(new ArrayBuffer(8 * 8192 + 8), 8, 8192)',
      'Uint8 offset': 'new Uint8Array(new ArrayBuffer(32771), 3, 32768)',
    };
    for (final entry in jsTypedArrays.entries) {
      final fixed = runtime.eval('''
          (() => {
            const value = ${entry.value};
            return () => value;
          })()
        ''') as JsInvokable;
      try {
        final bytes = entry.key == 'Float64'
            ? 8192 * 8
            : entry.key == 'Float32'
                ? 16384 * 4
                : entry.key == 'Int16'
                    ? 16383 * 2
                    : 32768;
        bench(
          'fixed JS ${entry.key}→Dart (nonzero offset)',
          () => fixed.invoke(const []),
          bytes: bytes,
        );
      } finally {
        fixed.dispose();
      }
    }

    // --- 5b) Nested TypedArray inside JS objects (steal vs retained pool) ---
    const nestedSize = 1024 * 1024;
    final nestedEphemeral = runtime
        .eval('() => ({ data: new Uint8Array($nestedSize) })') as JsInvokable;
    final nestedRetained = runtime.eval('''
      (() => {
        const value = { data: new Uint8Array($nestedSize) };
        return () => value;
      })()
    ''') as JsInvokable;
    try {
      bench(
        'nested {data: Uint8Array}→Dart ($nestedSize B)',
        () => nestedEphemeral.invoke(const []),
        bytes: nestedSize,
        iters: (iterations ~/ 4).clamp(2, 10),
      );
      bench(
        'nested retained {data: Uint8Array}→Dart ($nestedSize B)',
        () => nestedRetained.invoke(const []),
        bytes: nestedSize,
        iters: (iterations ~/ 2).clamp(4, 20),
      );
    } finally {
      nestedEphemeral.dispose();
      nestedRetained.dispose();
    }

    // --- 5c) QuickJS VM Tier 1 & Tier 2 hot loops ---
    final taLoop = runtime.eval('''
      (() => {
        const buf = new Uint8Array(65536);
        for (let i = 0; i < buf.length; i++) buf[i] = i & 0xFF;
        return () => {
          let sum = 0;
          for (let i = 0; i < buf.length; i++) {
            const v = buf[i];
            sum += v;
            buf[i] = (v + 1) & 0xFF;
          }
          return sum;
        };
      })()
    ''') as JsInvokable;
    final arrMethodLoop = runtime.eval('''
      () => {
        const out = [];
        for (let i = 0; i < $length; i++) out.push(i);
        return out.length;
      }
    ''') as JsInvokable;
    final dictHistLoop = runtime.eval('''
      (() => {
        const hist = {a:0,b:0,c:0,d:0,e:0,f:0,g:0,h:0};
        const keys = Object.keys(hist);
        return () => {
          for (let i = 0; i < $length; i++) hist[keys[i & 7]]++;
          return hist.a;
        };
      })()
    ''') as JsInvokable;
    final builtinMathStrLoop = runtime.eval('''
      (() => {
        const str = 'abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ__';
        const mp = new Map();
        for (let i = 0; i < 64; i++) mp.set(i, i * 3);
        return () => {
          let s = 0;
          for (let i = 0; i < $length; i++) {
            s += str.charCodeAt(i & 63) + Math.min(i, 5000) + mp.get(i & 63);
          }
          return s;
        };
      })()
    ''') as JsInvokable;
    try {
      bench('QJS VM: TypedArray sum+write (65536 B)', () {
        taLoop.invoke(const []);
      }, bytes: 65536);
      bench('QJS VM: Array.push + method loop ($length)', () {
        arrMethodLoop.invoke(const []);
      });
      bench('QJS VM: dict[key]++ histogram ($length)', () {
        dictHistLoop.invoke(const []);
      });
      bench('QJS VM: charCodeAt+Math+Map.get ($length)', () {
        builtinMathStrLoop.invoke(const []);
      });
    } finally {
      taLoop.dispose();
      arrMethodLoop.dispose();
      dictHistLoop.dispose();
      builtinMathStrLoop.dispose();
    }

    // --- 6) Native memcpy only ---
    for (final size in const [1024, 64 * 1024, 1024 * 1024, 16 * 1024 * 1024]) {
      final src = jsAllocBuffer(size);
      final dst = jsAllocBuffer(size);
      if (src.address == 0 || dst.address == 0) {
        if (src.address != 0) jsFreeBuffer(src);
        if (dst.address != 0) jsFreeBuffer(dst);
        throw StateError('Unable to allocate memcpy benchmark buffers');
      }
      src.asTypedList(size).fillRange(0, size, 0xA5);
      try {
        bench(
          'native memcpy ($size B)',
          () => jsMemcpy(dst, src, size),
          bytes: size,
          iters: size >= 1024 * 1024
              ? (iterations ~/ 2).clamp(4, 20)
              : iterations * 20,
        );
      } finally {
        jsFreeBuffer(src);
        jsFreeBuffer(dst);
      }
    }
  } finally {
    runtime.dispose();
  }

  // --- 7) 2.2.1 bridge hot paths: JS→Dart host callbacks, batched jobs, Web UTF-8 ---
  final encRt = QuickJsRuntime(
    webApis: const JsWebApis(modules: {JsWebModule.encoding}),
  );
  try {
    final setHost = encRt.eval('''
      (add, objFn, echoFn, taFn) => {
        globalThis.__bHostAdd = add;
        globalThis.__bHostObj = objFn;
        globalThis.__bHostEcho = echoFn;
        globalThis.__bHostTa = taFn;
      }
    ''') as JsInvokable;
    try {
      setHost.invoke([
        (int a, int b) => a + b,
        (Map<dynamic, dynamic> m) => m['id'],
        (String s) => s,
        (Uint8List b) => b.length,
      ]);
    } finally {
      setHost.dispose();
    }
    final jsHostAddLoop = encRt.eval('''
      () => {
        let s = 0;
        for (let i = 0; i < 200; i++) s += globalThis.__bHostAdd(i, 1);
        return s;
      }
    ''') as JsInvokable;
    final jsHostObjLoop = encRt.eval('''
      () => {
        let s = 0;
        for (let i = 0; i < 200; i++) {
          s += globalThis.__bHostObj({id: i, ok: true, tag: 'item'});
        }
        return s;
      }
    ''') as JsInvokable;
    final jsHostEchoLoop = encRt.eval('''
      () => {
        let s = 0;
        for (let i = 0; i < 200; i++) {
          s += globalThis.__bHostEcho('hello-host-callback-0123456789').length;
        }
        return s;
      }
    ''') as JsInvokable;
    final jsHostTaLoop = encRt.eval('''
      (() => {
        const buf = new Uint8Array(4096);
        for (let i = 0; i < buf.length; i++) buf[i] = i & 0xFF;
        return () => {
          let s = 0;
          for (let i = 0; i < 50; i++) s += globalThis.__bHostTa(buf);
          return s;
        };
      })()
    ''') as JsInvokable;
    final queueJobs = encRt.eval('''
      () => {
        const p = Promise.resolve(1);
        for (let i = 0; i < 1000; i++) p.then((v) => v + 1);
      }
    ''') as JsInvokable;
    final encFn = encRt.eval('''
      (() => {
        const enc = new TextEncoder();
        const str = 'abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ__'.repeat(64);
        return () => enc.encode(str).length;
      })()
    ''') as JsInvokable;
    final decFn = encRt.eval('''
      (() => {
        const enc = new TextEncoder();
        const dec = new TextDecoder();
        const bytes = enc.encode('abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ__'.repeat(64));
        return () => dec.decode(bytes).length;
      })()
    ''') as JsInvokable;
    try {
      bench('JS→Dart host call ×200 (2 ints)', () {
        jsHostAddLoop.invoke(const []);
      });
      bench(
        'JS→Dart host call ×200 (object arg)',
        () {
          jsHostObjLoop.invoke(const []);
        },
        iters: (iterations ~/ 4).clamp(4, 10),
      );
      bench(
        'JS→Dart host echo ×200 (string)',
        () {
          jsHostEchoLoop.invoke(const []);
        },
        iters: (iterations ~/ 4).clamp(4, 10),
      );
      bench(
        'JS→Dart host call ×50 (Uint8Array 4096 B)',
        () {
          jsHostTaLoop.invoke(const []);
        },
        bytes: 50 * 4096,
        iters: (iterations ~/ 4).clamp(4, 10),
      );
      encRt.autoExecutePendingJobs = false;
      bench(
        'Promise drain (1000 jobs)',
        () {
          queueJobs.invoke(const []);
          encRt.executePendingJobs(maxJobs: 2000);
        },
        iters: (iterations ~/ 4).clamp(4, 10),
      );
      encRt.autoExecutePendingJobs = true;
      bench(
        'TextEncoder.encode ASCII (4096 B)',
        () {
          encFn.invoke(const []);
        },
        bytes: 4096,
        iters: iterations * 5,
      );
      bench(
        'TextDecoder.decode ASCII (4096 B)',
        () {
          decFn.invoke(const []);
        },
        bytes: 4096,
        iters: iterations * 5,
      );
    } finally {
      jsHostAddLoop.dispose();
      jsHostObjLoop.dispose();
      jsHostEchoLoop.dispose();
      jsHostTaLoop.dispose();
      queueJobs.dispose();
      encFn.dispose();
      decFn.dispose();
    }
  } finally {
    encRt.dispose();
  }
  return results;
}

String _machineBanner({
  required int seed,
  required int length,
  required int iterations,
}) {
  final os = Platform.operatingSystem;
  final ver = Platform.operatingSystemVersion;
  final processors = Platform.numberOfProcessors;
  final exe = Platform.resolvedExecutable;
  return 'benchmark env: os=$os processors=$processors seed=$seed '
      'length=$length iterations=$iterations\n'
      '  osVersion=$ver\n'
      '  executable=$exe';
}

Uint8List _seededUint8(int length, Random rng) {
  final out = Uint8List(length);
  for (var i = 0; i < length; i++) {
    out[i] = rng.nextInt(256);
  }
  return out;
}
