# 故障排除

[English](troubleshooting.md) · **简体中文**

## 构建 / 加载

| 症状 | 可能原因 | 修复 |
|---------|--------------|-----|
| Web 编译失败 / 没有 `dart:ffi` | 不支持 Web | 使用 Android/iOS/桌面端 |
| 找不到原生库 | 未使用 Flutter 插件构建 | 在带有该依赖的应用中运行 `flutter run` / `flutter test` |
| `dart run` **使编译器崩溃** | 已知的 FFI `fromFunction` 工具链崩溃 | 改用 `flutter test` / `flutter run` |
| 插件未注册 | 包错误或 pub get 不完整 | `flutter pub get`，干净重建 `flutter clean && flutter pub get` |
| macOS/iOS：`BOOL` 的 `typedef redefinition`（`int` vs `_Bool`） | QuickJS `cutils.h` 与 Apple ObjC 冲突 | 确保 `cutils.h` 使用 `#if !defined(__OBJC__)`；`flutter clean` + 重建，使 CocoaPods 重新运行 `prebuild.sh` |
| SPM：缺少 Flutter / Swift+C 同一 target | 旧的 `Package.swift` 或 Swift 插件源码 | 保留纯 ObjC 插件 + `FlutterFramework` 依赖；参见[平台](guides/platforms.zh-CN.md) |
| Flutter 警告插件缺少 SPM | 缺少/无效的 `ios\|macos/<pkg>/Package.swift` | 恢复包布局；不要长期删除 `Package.swift`（Flutter 3.44+ 必需） |
| macOS：`quickjs/version: expected unqualified-id` + `ptrdiff_t` 损坏 | 大小写不敏感的 APFS：文件 `VERSION` 遮蔽了 C++ `<version>` | 仅使用 `VERSION.txt`；在 `Package.swift` 中排除它；绝不要在 Apple 上发布 `quickjs/VERSION` |

## 运行时

| 症状 | 修复 |
|---------|-----|
| 释放（dispose）后求值（eval） | 创建新的运行时；`dispose()` 是最终操作 |
| 来自池的 `TimeoutException` | 增大 `maxSize`、缩短工作时间，或延长 `acquire` 超时 |
| 跨租户污染 | 设置 `resetMode: JsResetMode.soft` 或 `JsResetMode.hard`（默认是热复用）；重置后重新注册桥接 |
| 通道“already exists” | 如果名称已被占用，`onMessage` 返回 `false`；用 `hasChannel` / `registeredChannels` 检查、重置，或选择新名称 |
| `JsIsolateRuntime(webApis: ...)` 出现 `ArgumentError` | 自定义 `JsFetchOptions.handler` 回调不能跨 isolate；省略 `handler`（使用 `allowUrl`），或在 isolate 内使用 `QuickJsRuntime` |
| 升级到 2.0 后缺少 `flutter_qjs.dart` / `getJavascriptRuntime` / `evaluate` | 已在 `2.0.0` 中移除；切换到 `package:flutter_qjs_next/flutter_qjs_next.dart`，并参见[迁移指南：1.x 到 2.0.0](guides/migration-1-x-to-2-0.zh-CN.md) |

## Promise / 定时器

| 症状 | 修复 |
|---------|-----|
| Promise 永不完成 | 调用 `executePendingJob` / 保持自动排空开启；`await js.awaitPromise(...)`；确保 Dart 事件循环在运行 |
| `setTimeout` 永不触发 | Flutter isolate 必须处理定时器（普通 UI isolate）；不要让 isolate 永久阻塞 |
| 未处理的拒绝日志 | 提供 `hostPromiseRejectionHandler` 或修复 JS |

## 内存 / 性能

| 症状 | 修复 |
|---------|-----|
| OOM / 分配失败 | 降低 JS/载荷大小；谨慎提高每个运行时的 `memoryLimit`；运行 `runGC`；减少引擎数量 |
| 大型对象 / 二进制变慢 | 二进制使用 `TypedArray`；`QuickJsRuntime` 上直接使用 `eval()`（二进制线缆编解码）；`JsIsolateRuntime` 纯 JSON 树使用 `evalJson` |
| RSS 随时间增长 | 在 1.5.0 之前，长时间存活的引擎上每次调用进入 JS 至少泄漏 32 B（请升级）。否则：`memoryLimit` 不会限制 RSS；检查 `dispose()`、池 `maxSize`、桥接载荷以及原生/Dart 分配；`readNativeHeapUsage()`（`diagnostics.dart`）可区分 C 堆与 Dart 堆；使用泄漏测试 |

## 模块

| 症状 | 修复 |
|---------|-----|
| `No ModuleHandler` | 向 `QuickJsRuntime` 传入 `moduleHandler`，或用 `JsModuleBundle` / `JsIsolateRuntime(moduleSources: ...)` 预编译 |
| 找不到模块（`JsErrorCode.moduleNotFound`） | 处理程序 / `moduleSources` 必须包含该说明符的源码 |

## 仍然卡住

1. 用 `createJsRuntime` + 一次 `eval` 做最小复现。  
2. 运行 `example/test/typed_array_test.dart`。  
3. 提交 issue，附上平台、Flutter 版本和代码片段。  

参见 [FAQ](faq.zh-CN.md)。
