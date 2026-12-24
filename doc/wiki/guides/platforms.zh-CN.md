# 平台

[English](platforms.md) · **简体中文**

## 支持的平台

| 平台 | 插件目录树 |
|------|------------|
| Android | `android/` |
| iOS | `ios/` |
| macOS | `macos/` |
| Linux | `linux/` |
| Windows | `windows/` |

原生代码：C/C++ FFI 桥接位于 `cxx/` 下，内嵌的 QuickJS 位于 `cxx/quickjs/` 下。`cxx/` 是唯一可以编辑原生代码的地方。Android、Linux 和 Windows 直接通过 `cxx/quickjs.cmake` 构建它；平台差异存在于 `ffi.cpp` 的 `#if` 块以及各自平台的构建文件中，绝不会存在于单独的源码副本里。

## Windows：MSVC 兼容层

上游 QuickJS 是为 GCC 和 Clang 编写的，而 Flutter 使用 MSVC 构建 Windows 插件。将两者衔接起来的一切都位于 **`cxx/quickjs/msvc-compat.h`**，该文件被 `cutils.h` 包含，且在非 MSVC 环境下展开为空：GCC 内建函数（`__builtin_expect`、`__builtin_clz*`、`__builtin_ctz*`、`__builtin_frame_address`）、作为空操作处理的 `__attribute__`、`gettimeofday` / `clock_gettime`、`Atomics.wait` 和 `JS_NewClassID` 所使用的 `pthread_mutex_t` / `pthread_cond_t` 子集（SRW 锁和条件变量），以及 `alloca`——quickjs.c 会调用它，但只在 Linux 和 BSD 上声明了它。

上游文件本身只做了少量有标记的改动。`grep -n '_MSC_VER\|JS_VALUE_UNCONST\|JS_VALUE_CONST\|JS_FLOAT64_INF' cxx/quickjs/*.c cxx/quickjs/*.h` 可以列出所有改动：

| 位置 | 原因 |
|------|------|
| `quickjs.c`、`dtoa.c` | `<sys/time.h>` 和 `<pthread.h>` 在 MSVC 上不存在；由 `msvc-compat.h` 提供它们所提供的内容 |
| `quickjs.c` `DIRECT_DISPATCH` | MSVC 没有 computed goto，因此解释器使用 `switch` 分派 |
| `quickjs.c` `JS_FLOAT64_INF` | MSVC 将常量 `1.0 / 0.0` 视为除以零而拒绝 |
| `quickjs.h` `JS_VALUE_UNCONST` / `JS_VALUE_CONST` | MSVC 的 C 编译器拒绝两种结构体类型之间的强制转换，即使它们是同一类型 |
| `cutils.h` `#pragma pack` | `__attribute__((packed))` 随 `__attribute__` 一起消失；这三个结构体从字节缓冲区中读取未对齐的整数 |
| `quickjs.c` `JSClosureVar.closure_type` | **不是风格修复。** MSVC 给枚举位域一个有符号的底层类型，因此这个 3 位字段把 `JS_CLOSURE_GLOBAL`（5）读回为 `-3`，`js_closure2()` 中的 switch 没有任何分支匹配，于是任何脚本中第一次引用全局变量就会让进程崩溃。该文件中其他枚举位域都是 8 位宽，因此仍能容纳其枚举定义的所有值。 |

中断轮询与桥接辅助补丁（所有平台）：`quickjs.c` / `quickjs.h` 在上游 QuickJS 之上带以下针对性补丁——重新应用上游更新时请保留全部补丁：

- `__js_poll_interrupts`：当 `rt->interrupt_handler` 返回非零时，保持 `ctx->interrupt_counter = 1`（而不是重置为 `10000`），防止 `try/catch` 或后续 JS 入口获得 10,000 条免费指令。
- `qjs_force_interrupt_poll_rt`（`quickjs.h` / `quickjs.c`，隐藏可见性）：在进入 JS 或附加一个已经触发的句柄时，将 `rt->context_list` 中所有上下文的 `ctx->interrupt_counter` 设为 1。
- `JS_CallInternal`：在两个 JS 字节码入口路径（`JS_CALL_FLAG_GENERATOR` 和 `JS_CLASS_BYTECODE_FUNCTION`，位于非字节码 C 函数分派*之后*，以便异常字符串化和 Promise 拒绝回调在中断后仍能工作）轮询 `js_poll_interrupts(caller_ctx)`。
- 额外的 `js_poll_interrupts` 位置：源码分词器（`next_token`）、字符串/模板字面量扫描器（`js_parse_string`，以及在 `js_parse_template` 中的 `JS_HasException` 检查）、JSON 分词器/解析器/字符串扫描器（`json_next_token`、`json_parse_value`、`json_parse_string`）、JSON 字符串化器（`JS_ToQuotedString`、`js_json_to_str`）以及 BigInt（`js_bigint_pow`、`js_bigint_to_string1`），此外还有上游解释器和 regexp 的轮询。
- `qjs_get_typed_array_type`（`quickjs.h` / `quickjs.c`，隐藏可见性）：对 TypedArray（包括子类）进行 O(1) 的内部 `class_id` 查询，避免读取 JS 的 `.constructor.name`。
- `qjs_encode_wire` / `qjs_steal_array_buffer` 与 Latin-1/UTF-16 辅助函数（`quickjs.h` / `quickjs.c`，隐藏可见性）：供 `cxx/ffi.cpp` 使用的迭代式二进制线缆编解码、零拷贝 TypedArray 移交辅助（`QJS_STEAL_LIBC` 经 `jsReleaseRawBuffer` / finalizer kind `4` 归还统一原生大块池）以及支持非对齐 `const void *` 的 UTF-16 字符串/atom 构造函数（`qjs_new_string_utf16` / `qjs_new_atom_utf16`）。
- Tier 1 VM 内联快路径（`quickjs.c` `JS_CallInternal`）：TypedArray 元素读写内联（`GET_ARRAY_EL_INLINE`、`OP_get_array_el3`、`OP_put_array_el`），以及 `GET_FIELD_INLINE` 中的快数组/TypedArray 非数字属性跳过与 TypedArray/String `.length` 快路径。
- Tier 2 独立 VM 快路径（**`cxx/quickjs/qjs_opt_vm.h`**）：全部 C 函数直连分发（`Math.*`、`Array.push/pop`、`String.charCodeAt`、`Map.get/has`、`Set.has` 及通用 `JS_CLASS_C_FUNCTION`）、原始字符串原型查询与驻留 atom `dict[key]`/`str[i]` 快路径全部隔离在 `qjs_opt_vm.h` 中，仅在 `JS_CallInternal` 留有 **6 处宏钩子**（零结构体/GC/序列化修改，可用 `-DQJS_OPT_VM=0` 一键关闭），完整钩子清单见 `qjs_opt_vm.h` 文件头注释。

构建标志（`cxx/quickjs.cmake`、`windows/CMakeLists.txt`）：QuickJS C 库需要 `/std:c11 /experimental:c11atomics` 以支持 `Atomics.*` 背后的 `<stdatomic.h>`，而插件需要 C++20，因为 `quickjs.h` 使用复合字面量构建 JSValue，MSVC 的 C++ 前端只有从 C++20 起才接受这种写法。

升级 QuickJS 会覆盖这些文件。请重新应用有标记的改动，并检查 `flutter build windows --debug` 仍能运行脚本，而不仅仅检查它能否链接——能编译通过的 Windows 构建仍可能在 JavaScript 的第一行失败，之前正是因此没被发现（参见 `doc/review/2026-09-22-code-review.md`，S3）。

Windows 线程获得 1 MiB 栈，而 Linux 和 Apple 上是 8 MiB，因此 [`kDefaultJsStackSize`](../../../lib/src/runtime_base.dart) 在那里是 256 KiB：QuickJS 必须在其*自身*的限制处停止，而仍留有真实栈空间，否则深度嵌套的值会让进程崩溃，而不是抛出 `InternalError: stack overflow`。将值转换为 Dart 时，`_jsToDart` 每层递归一次，而该递归没有这样的保护——大约 20 000 层就会耗尽 Windows 测试 isolate 的栈。

## Apple（iOS / macOS）源码布局

| 路径 | 作用 |
|------|------|
| `cxx/` | `ffi.*` + `quickjs/` 的**真实来源** |
| `cxx/prebuild.sh` | CocoaPods 的 `prepare_command`：将 `cxx/` 复制到 `ios/cxx` 或 `macos/cxx`（扁平化头文件）。参见 [CocoaPods](#cocoapods-secondary-path) |
| `ios/Classes`、`macos/Classes` | CocoaPods 插件入口（仅 ObjC） |
| `ios/flutter_qjs_next/`、`macos/flutter_qjs_next/` | Swift Package Manager 目录树（`Package.swift` + `Sources/…`） |
| `ios/.../Sources/.../{ffi.*,quickjs/}`、`macos/...` | 由 `cxx/` 生成的 SPM 副本：不要手动编辑它们 |

插件注册是纯 **Objective-C**，以便 SPM 能在同一 target 中混用 ObjC + C/C++（同一 SPM target 中混用 Swift + C/C++ 会被拒绝）。

`Package.swift` 依赖 Flutter 生成的 `FlutterFramework` 包（Flutter 3.44+ 的 SPM 路径）。

在 `cxx/` 下做任何改动之后（包括升级 QuickJS），请重新生成 SPM 目录树并检查：

```bash
sh scripts/sync-native.sh      # copies cxx/ffi.* and cxx/quickjs/, sets CONFIG_VERSION in both Package.swift
sh scripts/check-native-sync.sh
```

CI（`.github/workflows/ci.yml`）会运行该检查，当目录树与 `cxx/` 不一致时失败。计划把副本替换为 `#include` `cxx/` 中文件的小型转发源文件。这必须先在 Mac 上验证，因为 SwiftPM 只编译包目录内的源文件。

在 Apple 上，QuickJS 的 `cutils.h` 不得在 Objective-C 下重新定义 `BOOL`（`#if !defined(__OBJC__)`）。

QuickJS 版本字符串位于 `VERSION.txt`（而不是 `VERSION`）：macOS/iOS 的 APFS 通常**不区分大小写**，因此名为 `VERSION` 的文件会被当作 C++ 标准头文件 `<version>`，从而破坏 libc++（引发 `ptrdiff_t` 级联错误）。

## <a id="cocoapods-secondary-path"></a>CocoaPods（次要路径）

**状态（2026-09-26）：支持，尽力而为。** Swift Package Manager（Flutter 3.44+）是主要的 Apple 构建路径，`pubspec.yaml` 要求 Flutter 3.44.0 以与之匹配。对于禁用 SPM 的使用者，CocoaPods 仍然可用：两个 podspec 随包提供，其 `s.version` 跟踪 `pubspec.yaml`（由 `scripts/check-package-metadata.sh` 检查）。

该构建已在 macOS 14.8.9（Xcode 16.2、Flutter 3.47.5、CocoaPods 1.17.0、x86_64）上验证：使用 `flutter config --no-enable-swift-package-manager`，`flutter build macos --debug` 成功构建了示例（`✓ Built …/flutter_qjs_example.app`），包括在删除 `example/macos/Pods` 和 `Podfile.lock` 之后。`pod install` 运行了 podspec 的 `prepare_command`（`sh ../cxx/prebuild.sh`）：出现了 `macos/cxx/`，其中 `quickjs.c` 以 `CONFIG_VERSION "2026-06-04"` / `DUMP_LEAKS` 开头且没有 `VERSION.txt`，并且 Xcode 编译了这些源文件。此前关于 `prepare_command` 不会对 Flutter 的 `:path` pod 运行的说法在 CocoaPods 1.17.0 上未能复现（`PodSourcePreparer#run_prepare_command` 没有这样的分支）。

两点实际提示：`pod` 必须在 `PATH` 上（这台 Mac 上的非登录 SSH shell 需要 `/opt/local/bin`），并且 Flutter 3.47 在首次构建时会执行一次性的项目升级（分析排除项、`Podfile` 和 `project.pbxproj` 中的 macOS 部署目标 12.0），验证时将这些改动保留为未提交状态。非阻塞的 `apple-cocoapods` CI 任务会持续记录 CocoaPods 的结果。尚未完成：将 `source_files` 指向 SPM 的 `Sources/` 目录树——在计划中的转发源文件出现之前，podspec 仍保留 `prepare_command`（S1-3）。

## 不支持的平台

- **Web** — 需要 `dart:ffi` 和原生共享库。  
- 没有 Flutter 插件注册路径的纯 Dart VM 可能无法定位库；请使用 Flutter 应用 / `flutter test`。

## 工具要求

- Dart `^3.10.0`，Flutter `>=3.44.0`  
- 目标平台所需的 Flutter 平台 SDK  
- iOS/macOS：Xcode；Swift Package Manager（Flutter 3.44+）是主要路径，[CocoaPods](#cocoapods-secondary-path) 作为次要路径受支持

## 构建说明

- 示例和测试通过 Flutter 的构建系统加载插件。  
- 优先使用：

```bash
cd example
flutter run -d <device>
flutter test
```

而不是直接 `dart run`，用于任何涉及 FFI 回调的场景。

## 桌面端

当启用相应的 Flutter 桌面嵌入时，Linux/Windows/macOS 在开发和 CI 风格测试中都是一等公民：

```bash
flutter config --enable-linux-desktop   # if needed
flutter devices
```
