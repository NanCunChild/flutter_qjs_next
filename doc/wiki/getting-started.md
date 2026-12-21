# Getting Started

**English** · [简体中文](getting-started.zh-CN.md)

Integrate **flutter_qjs_next** into a Flutter app, run a one-liner eval, then verify with a minimal test.

**Requirements**

- Dart SDK `^3.10.0`
- Flutter `>=3.44.0` (the Swift Package Manager path for iOS/macOS sets the floor; CocoaPods also works, see [platforms](guides/platforms.md#cocoapods-secondary-path))
- A **native** target: Android, iOS, macOS, Linux, or Windows (not Web)

---

## 1. Add the dependency

### From pub.dev

```bash
flutter pub add flutter_qjs_next
```

### From a local path (development)

```yaml
dependencies:
  flutter_qjs_next:
    path: ../flutter_qjs_next   # path to this repo
```

### From Git

```yaml
dependencies:
  flutter_qjs_next:
    git:
      url: https://github.com/NanCunChild/flutter_qjs_next.git
      ref: main
```

Fetch packages:

```bash
flutter pub get
```

---

## 2. Import

```dart
import 'package:flutter_qjs_next/flutter_qjs_next.dart';
```

That main entrypoint gives you the complete, FFI-free public API:

- `createJsRuntime` / `JsRuntime` / `QuickJsRuntime` / `JsIsolateRuntime`
- `JsEvalMode`, `JsInvokable`, `JsRef`, `JsError`, `JsErrorCode`, `JsInterruptHandle`, `JsInterruptReason`
- `JsRuntimePool`, `JsRuntimePoolConfig`, `JsResetMode`
- `JsLogger`, `JsLogLevel`, `JsLogHandler`
- `JsWebApis` / `JsWebModule` / `JsFetchOptions` / `JsFetchRequest` / `JsFetchResponse` / `JsFetchHandler` (see [Choosing Web APIs](recipes/choosing-web-apis.md))
- `JsModuleBundle`, `JsMemoryUsage`, `JsResourceUsage`

For low-level telemetry, native heap tools, zero-copy transfer buffers, or runtime debug probes, add:

```dart
import 'package:flutter_qjs_next/diagnostics.dart';
```

> Upgrading from `1.x`? All legacy `flutter_qjs.dart` barrels and deprecated shims were removed in `2.0.0`. See [Migration Guide: 1.x to 2.0.0](guides/migration-1-x-to-2-0.md).

---

## 3. Minimal integration (sync eval)

```dart
import 'package:flutter_qjs_next/flutter_qjs_next.dart';

void runOnce() {
  final js = createJsRuntime(
    callTimeout: const Duration(seconds: 5), // recommended for untrusted scripts; null/Duration.zero = off
    // per-runtime QuickJS heap limit; null/negative -> 64 MiB, 0 -> unlimited
  );

  try {
    final value = js.eval('Math.trunc(Math.random() * 100)');
    print(value); // e.g. 42
  } on JsError catch (e) {
    print('JS error: ${e.message}');
  } finally {
    js.dispose(); // always dispose — frees native heap + channel maps
  }
}
```

### Limits (defaults)

| Parameter | Meaning | Default |
|-----------|---------|---------|
| `stackSize` | JS stack size (bytes) (`kDefaultJsStackSize`: 256 KiB on Windows, 1 MiB elsewhere) | platform default |
| `callTimeout` | Interrupt after this `Duration` of wall-clock JS work (`null` / `<= Duration.zero` = off) | off |
| `memoryLimit` | Per-runtime QuickJS heap limit; `0` = unlimited; null/negative use default | **64 MiB** |

Each call to `createJsRuntime()` creates a **separate** QuickJS engine (own heap and channels; event-loop `ReceivePort` is created lazily only when `dispatch()` is used). Prefer one long-lived runtime or a [pool](api/engine-pool.md) over create-per-call.

The heap limit is not a cap on the Flutter process or its RSS. Dart, Flutter,
plugin/native allocations and all runtime overhead remain outside it. For
untrusted inputs, also use a positive `callTimeout`, validate bridge payload sizes,
and limit the number of live engines.

---

## 4. Wire into a Flutter widget (sketch)

```dart
class _HomeState extends State<Home> {
  late final JsRuntime _js;

  @override
  void initState() {
    super.initState();
    _js = createJsRuntime(callTimeout: const Duration(seconds: 5));
  }

  @override
  void dispose() {
    _js.dispose();
    super.dispose();
  }

  void _onPressed() {
    final value = _js.eval('1 + 1');
    setState(() { /* use value */ });
  }

  // ...
}
```

**Rules of thumb**

1. Create the runtime once (e.g. in `initState` or a service), not on every button press.  
2. Call `dispose()` when the owner is disposed.  
3. For Promises / `setTimeout`, see [Promises & event loop](api/promises-and-event-loop.md).  
4. For Dart ↔ JS messages, see [Bridge](api/bridge.md).

Full demo: `example/lib/main.dart` (async bridge, AJV screen, benchmarks button).

---

## 5. Flutter commands you’ll use

Assume the **plugin repo** root is `flutter_qjs_next/` and the sample app is `example/`.

### Check environment

```bash
flutter doctor
flutter --version
```

### Get dependencies (plugin and example)

```bash
# plugin package
flutter pub get

# example app (has its own pubspec that depends on the plugin via path)
cd example
flutter pub get
```

### Run the example app

```bash
cd example

# list devices
flutter devices

# desktop (Linux example)
flutter run -d linux

# or pick interactively
flutter run
```

Other targets (when SDKs are installed):

```bash
flutter run -d windows
flutter run -d macos
flutter run -d chrome   # Web is NOT supported by this plugin — expect build/runtime failure
flutter run -d <android-device-id>
flutter run -d <ios-simulator-or-device>
```

### Hot reload / restart

While `flutter run` is attached:

- `r` — hot reload  
- `R` — hot restart  
- `q` — quit  

Native FFI / plugin registration changes usually need a **full restart** or re-run, not hot reload alone.

### Analyze / format

```bash
# from example/ or package root
flutter analyze
dart format .
```

---

## 6. Minimal test (recommended path)

The native QuickJS library is loaded through the **Flutter plugin**. Prefer **`flutter test`** under `example/` (or any Flutter app that depends on the plugin).

### Why not bare `dart run`?

On recent Dart SDKs, compiling standalone programs that use `dart:ffi` callbacks (`Pointer.fromFunction` / similar) can **crash the compiler** before any code runs. Use the Flutter test harness so the plugin’s native library is linked correctly.

### Option A — run the package’s TypedArray tests (smoke)

From the **example** directory:

```bash
cd example
flutter test test/typed_array_test.dart
```

You should see tests pass for `Uint8Array` → `Uint8List` and related paths. That confirms:

- native library loads  
- `eval` works  
- marshalling works  

Other useful tests:

```bash
cd example

# Promise job queue / pool / dispose stress
flutter test test/leak_and_stress_test.dart

# micro-benchmarks (slower; default 8 seeds)
flutter test test/benchmark_test.dart
flutter test test/benchmark_test.dart --dart-define=BENCH_RUNS=1

# short soak smoke (~30s)
flutter test test/soak_stress_test.dart
```

### Option B — add a minimal test in *your* app

In your app’s `pubspec.yaml`:

```yaml
dev_dependencies:
  flutter_test:
    sdk: flutter
```

Create `test/qjs_smoke_test.dart`:

```dart
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_qjs_next/flutter_qjs_next.dart';

void main() {
  test('eval 1+1', () {
    final js = createJsRuntime(callTimeout: const Duration(seconds: 3));
    addTearDown(js.dispose);

    expect(js.eval('1 + 1'), 2);
  });
}
```

Run:

```bash
flutter test test/qjs_smoke_test.dart
```

Use a **Flutter** project (not a pure Dart package without the Flutter plugin tooling) so the native build runs.

---

## 7. What to try next

| Goal | Doc |
|------|-----|
| Understand engine / jobs / isolation | [Concepts](concepts.md) |
| Channel `sendMessage` / Dart handlers | [Bridge](api/bridge.md) |
| Promises, `setTimeout`, `awaitPromise` | [Promises & event loop](api/promises-and-event-loop.md) |
| Untrusted scripts | [Security](guides/security.md) |
| Multi-tenant / high-churn production posture | [Production checklist](guides/production-checklist.md) · [Multi-tenant pool](recipes/multi-tenant-pool.md) |
| Copy-paste snippets | [Recipes](recipes/hello-evaluate.md) |
| Example UI | `cd example && flutter run` |

---

## 8. Common first-run issues

| Symptom | What to do |
|---------|------------|
| Web build / `dart:ffi` missing | Use a mobile/desktop device; Web is unsupported |
| Tests fail to load native library | Run under `example/` with `flutter test`, not `dart test` alone on the plugin root without Flutter |
| Compiler crash with `dart run …` | Switch to `flutter test` / `flutter run` |
| Forgot `dispose()` | Leak of native heap and channel map entries — always dispose |
| Promise never finishes | See [Troubleshooting](troubleshooting.md) and [Promises](api/promises-and-event-loop.md) |

More: [Troubleshooting](troubleshooting.md), [FAQ](faq.md).
