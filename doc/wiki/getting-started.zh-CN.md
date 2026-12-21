# 入门

[English](getting-started.md) · **简体中文**

将 **flutter_qjs_next** 集成到 Flutter 应用中，运行一行求值，然后通过最小测试进行验证。

**要求**

- Dart SDK `^3.10.0`
- Flutter `>=3.44.0`（iOS/macOS 的 Swift Package Manager 路径设定了下限；CocoaPods 也可用，参见[平台](guides/platforms.zh-CN.md#cocoapods-secondary-path)）
- **原生**目标：Android、iOS、macOS、Linux 或 Windows（不是 Web）

---

## 1. 添加依赖

### 从 pub.dev

```bash
flutter pub add flutter_qjs_next
```

### 从本地路径（开发）

```yaml
dependencies:
  flutter_qjs_next:
    path: ../flutter_qjs_next   # path to this repo
```

### 从 Git

```yaml
dependencies:
  flutter_qjs_next:
    git:
      url: https://github.com/NanCunChild/flutter_qjs_next.git
      ref: main
```

获取依赖包：

```bash
flutter pub get
```

---

## 2. 导入

```dart
import 'package:flutter_qjs_next/flutter_qjs_next.dart';
```

该主入口点为你提供完整、无 FFI 的公共 API：

- `createJsRuntime` / `JsRuntime` / `QuickJsRuntime` / `JsIsolateRuntime`
- `JsEvalMode`, `JsInvokable`, `JsRef`, `JsError`, `JsErrorCode`, `JsInterruptHandle`, `JsInterruptReason`
- `JsRuntimePool`, `JsRuntimePoolConfig`, `JsResetMode`
- `JsLogger`, `JsLogLevel`, `JsLogHandler`
- `JsWebApis` / `JsWebModule` / `JsFetchOptions` / `JsFetchRequest` / `JsFetchResponse` / `JsFetchHandler`（参见[选择 Web API](recipes/choosing-web-apis.zh-CN.md)）
- `JsModuleBundle`, `JsMemoryUsage`, `JsResourceUsage`

对于底层遥测、原生堆工具、零拷贝传输缓冲区或运行时调试探针，请添加：

```dart
import 'package:flutter_qjs_next/diagnostics.dart';
```

> 从 `1.x` 升级？所有旧的 `flutter_qjs.dart` 桶文件和已弃用的 shim 均已在 `2.0.0` 中移除。参见[迁移指南：1.x 到 2.0.0](guides/migration-1-x-to-2-0.zh-CN.md)。

---

## 3. 最小集成（同步求值）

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

### 限制（默认值）

| 参数 | 含义 | 默认值 |
|-----------|---------|---------|
| `stackSize` | JS 栈大小（字节）（`kDefaultJsStackSize`：Windows 上 256 KiB，其他平台 1 MiB） | 平台默认值 |
| `callTimeout` | 在此 `Duration` 的实际耗时 JS 工作后中断（`null` / `<= Duration.zero` = 关闭） | 关闭 |
| `memoryLimit` | 每个运行时的 QuickJS 堆限制；`0` = 无限制；null/负数使用默认值 | **64 MiB** |

每次调用 `createJsRuntime()` 都会创建一个**独立的** QuickJS 引擎（拥有自己的堆和通道；事件循环 `ReceivePort` 仅在使用 `dispatch()` 时惰性创建）。相比每次调用都创建，更推荐使用一个长期存活的运行时或一个[池](api/engine-pool.zh-CN.md)。

堆限制并不是 Flutter 进程或其 RSS 的上限。Dart、Flutter、
插件/原生分配以及所有运行时开销都仍在其之外。对于
不可信输入，还应使用正的 `callTimeout`、校验桥接负载大小，
并限制存活引擎的数量。

---

## 4. 接入 Flutter widget（草图）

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

**经验法则**

1. 只创建一次运行时（例如在 `initState` 或服务中），而不是在每次按钮点击时创建。  
2. 当所有者被销毁时调用 `dispose()`。  
3. 对于 Promise / `setTimeout`，参见 [Promise 与事件循环](api/promises-and-event-loop.zh-CN.md)。  
4. 对于 Dart ↔ JS 消息，参见[桥接](api/bridge.zh-CN.md)。

完整演示：`example/lib/main.dart`（异步桥接、AJV 界面、基准测试按钮）。

---

## 5. 你将用到的 Flutter 命令

假设**插件仓库**根目录为 `flutter_qjs_next/`，示例应用为 `example/`。

### 检查环境

```bash
flutter doctor
flutter --version
```

### 获取依赖（插件和示例）

```bash
# plugin package
flutter pub get

# example app (has its own pubspec that depends on the plugin via path)
cd example
flutter pub get
```

### 运行示例应用

```bash
cd example

# list devices
flutter devices

# desktop (Linux example)
flutter run -d linux

# or pick interactively
flutter run
```

其他目标（当已安装相应 SDK 时）：

```bash
flutter run -d windows
flutter run -d macos
flutter run -d chrome   # Web is NOT supported by this plugin — expect build/runtime failure
flutter run -d <android-device-id>
flutter run -d <ios-simulator-or-device>
```

### 热重载 / 重启

当 `flutter run` 连接时：

- `r` — 热重载  
- `R` — 热重启  
- `q` — 退出  

原生 FFI / 插件注册更改通常需要**完全重启**或重新运行，仅热重载不够。

### 分析 / 格式化

```bash
# from example/ or package root
flutter analyze
dart format .
```

---

## 6. 最小测试（推荐路径）

原生 QuickJS 库通过 **Flutter 插件**加载。优先在 `example/` 下（或任何依赖该插件的 Flutter 应用下）使用 **`flutter test`**。

### 为什么不用裸 `dart run`？

在较新的 Dart SDK 上，编译使用 `dart:ffi` 回调（`Pointer.fromFunction` / 类似）的独立程序可能会在任何代码运行前**使编译器崩溃**。请使用 Flutter 测试框架，以便正确链接插件的原生库。

### 选项 A — 运行包的 TypedArray 测试（冒烟测试）

在 **example** 目录下：

```bash
cd example
flutter test test/typed_array_test.dart
```

你应该会看到 `Uint8Array` → `Uint8List` 及相关路径的测试通过。这确认了：

- 原生库加载  
- `eval` 工作正常  
- 封送工作正常  

其他有用的测试：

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

### 选项 B — 在*你的*应用中添加最小测试

在你的应用的 `pubspec.yaml` 中：

```yaml
dev_dependencies:
  flutter_test:
    sdk: flutter
```

创建 `test/qjs_smoke_test.dart`：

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

运行：

```bash
flutter test test/qjs_smoke_test.dart
```

使用 **Flutter** 项目（而不是没有 Flutter 插件工具的纯 Dart 包），以便执行原生构建。

---

## 7. 接下来可以尝试

| 目标 | 文档 |
|------|-----|
| 理解引擎 / 任务 / 隔离 | [概念](concepts.zh-CN.md) |
| 通道 `sendMessage` / Dart 处理函数 | [桥接](api/bridge.zh-CN.md) |
| Promise、`setTimeout`、`awaitPromise` | [Promise 与事件循环](api/promises-and-event-loop.zh-CN.md) |
| 不可信脚本 | [安全](guides/security.zh-CN.md) |
| 多租户 / 高频变动生产配置 | [生产检查清单](guides/production-checklist.zh-CN.md) · [多租户池](recipes/multi-tenant-pool.zh-CN.md) |
| 可复制粘贴的代码片段 | [配方](recipes/hello-evaluate.zh-CN.md) |
| 示例 UI | `cd example && flutter run` |

---

## 8. 首次运行常见问题

| 症状 | 处理方式 |
|---------|------------|
| Web 构建 / 缺少 `dart:ffi` | 使用移动/桌面设备；不支持 Web |
| 测试加载原生库失败 | 在 `example/` 下使用 `flutter test` 运行，而不是在没有 Flutter 的情况下单独在插件根目录用 `dart test` |
| 使用 `dart run …` 时编译器崩溃 | 改用 `flutter test` / `flutter run` |
| 忘记 `dispose()` | 原生堆和通道映射条目泄漏——始终要释放 |
| Promise 永不结束 | 参见[故障排查](troubleshooting.zh-CN.md) 和 [Promise](api/promises-and-event-loop.zh-CN.md) |

更多：[故障排查](troubleshooting.zh-CN.md)、[FAQ](faq.zh-CN.md)。
