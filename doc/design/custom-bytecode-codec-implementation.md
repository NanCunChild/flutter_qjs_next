# Custom bytecode codec 分步落地计划

起始日期：2026-11-25；更新：2026-11-26。设计依据：[custom-bytecode-codec-hook.md](custom-bytecode-codec-hook.md)。

本轮从仓库 `e436cc3`（1.5.2，QuickJS 2026-06-04）开始。设计文档中的 `>= 1.6.0` 是目标版本，不是当前基线。未签发新版本，提交使用 `git -c commit.gpgsign=false commit --no-gpg-sign`。

当前进度：阶段 1、2 已实现并完成下述本机验证；阶段 3–5 待实施。Windows/Apple 编译与运行仍待对应 CI/平台验收。阶段 2 的确切接口和所有权规则见[原生契约](custom-bytecode-codec-native-contract.md)。

## 文档检查结论

- 最新待办是编译期 codec 扩展；现有 `compile`、`registerModuleBytecode`、`JsModuleBundle` 和 Isolate 本地模块图可复用。
- 原计划遗漏 Apple 的主路径 Swift Package Manager；两个 `Package.swift` 必须和 CocoaPods 一起接入。Apple 原生文件仍只改 `cxx/`，通过 `scripts/sync-native.sh` 同步。
- 第一阶段只能验收构建配置和符号；`hasCustomCodec`、模块注册及实际头文件包含属于第二阶段，不能提前宣称支持运行 codec。
- 默认构建的解释器路径应保持不变，但“机器码、大小完全一致”不能作为整个变更的承诺：符号隐藏本身就会改变链接产物。需分别验证默认解释器无 codec 分支、现有测试和性能。
- 注册时使用的临时缓冲区必须在失败路径也擦除。自定义函数字段必须覆盖编译、反序列化、失败清理和 async/generator 恢复的初始化路径；不能只在普通调用入口添加判断。
- 擦除分配器需明确 realloc、对齐、大小记账和外部 ArrayBuffer 所有权；仅擦除运行时拥有的内存，不能宣称擦除 Dart 堆、外部缓冲区或操作系统副本。
- 第三阶段的 toy 编码和自定义 dispatch 要分别证明其覆盖范围；仅解码回标准字节码，不能证明自定义调度及暂停恢复契约成立。
- 历史审查中的 T1–T7、Apple 源文件转发（S1-3）、跨平台独立测试库（S3-1）和深层对象转换（S3-2）仍是后续治理项。本轮优先实施新设计的构建前置条件；worker 初始化失败传播纳入第 3 步，已有源码同步约束继续保留。

## 1. 构建与符号边界（已实现）

改动：

- CMake 的 `FLUTTER_QJS_CUSTOM_CODEC_HEADER` 为可选 FILEPATH 缓存项，初值取同名环境变量；显式缓存值优先，空值禁用。非空值在 configure 时检查为现有文件。
- `quickjs` 以 PUBLIC 编译定义传递 `QJS_CUSTOM_CODEC_HEADER`，使 Android/Linux/Windows 插件通过链接依赖继承同一值，无需在 Windows 再写一套路径处理。
- Android 的 `flutterQjsCustomCodecHeader` Gradle 属性优先于环境变量；始终传参，包括空字符串，避免 Gradle 重新配置时保留旧缓存值。
- SPM 和 CocoaPods 从环境变量读取、检查头文件并同时配置 C/C++。
- CMake 静态库启用隐藏可见性；Android/Linux 链接器排除静态库符号。全部 `ffi.h` 的显式导出必须保留。
- 加入独立 C/C++ 构建检查和 ELF 符号检查，并接入 CI。

路径约定：推荐使用绝对路径。CMake 相对路径基于 `CMAKE_SOURCE_DIR`，Gradle 基于插件项目目录，SPM/CocoaPods 基于各自 manifest/podspec 目录。支持空格；拒绝双引号、分号、换行。切换 codec 后应重新配置并重建原生库；CMake 已有缓存值会覆盖环境变量，Apple 需要重新解析 package / 执行 pod install。该配置只传递编译定义，第一阶段不会包含或执行自定义头文件。

验收：

- 独立脚本验证默认 Debug、自定义头 Debug、缓存覆盖 Release、显式禁用、空格路径、C/C++ 宏一致、缺失文件和目录拒绝，并执行 `42` 求值与销毁。
- 现有 Linux Debug/Release 构建及测试通过；ELF 无 `JS_*` / `__JS_*` 导出，`ffi.h` 全部 FFI 符号保留。
- Android 本机构建和 ELF 检查；Apple/Windows 编译结果由对应 CI 验收。本机无法执行的平台必须明确记为待验收。

## 2. 原生 hook 契约与 FFI（已实现）

先确定编译期接口：头文件包含点、前置声明、C 链接桥接函数签名、flags 所有权、模块注册返回值和异常契约。

再加入条件字段及清理 hook、自定义调用分派、`jsHasCustomCodec`、`jsRegisterCustomModule`；注册全程使用现有 timeout 窗口。单独实现可选擦除分配器，保持原 `jsNewRuntime` ABI，扩展构造入口使用新符号。

验收：无 codec 时能力查询为 false、注册返回明确 TypeError；启用后的最小夹具可注册模块；默认字段初始化及失败清理完整；原生副本一致，Debug leak 检查、现有测试和前后基准通过。

## 3. Dart 与 Isolate

加入 `QuickJsRuntime2.hasCustomCodec`、`registerCustomModule`、`scrubMemoryOnFree`，明确 disposed 状态行为。复制到原生 scratch 后，在 finally 中调用不可优化掉的原生擦除函数；`zeroInput` 在成功和失败时都按契约处理。

为 Isolate worker 加入可发送的模块预注册数据、查询/注册消息和初始化错误传播。worker 先注册全部模块，再解析依赖、执行入口；不得借助 UI isolate 模块回调隐藏顺序问题。

验收：混合 ESM 导入、批量依赖顺序、worker 初始化失败退出、软重置/重建/销毁隔离、输入擦除及默认 API 兼容性。

## 4. 公开 toy codec 与平台矩阵

夹具仅用于测试，不提供生产加密策略。分别覆盖容器格式解析和自定义 dispatch，明确支持的 opcode/语言子集；畸形或不支持的输入应抛出异常。

验收：闭包/递归/BigInt/TypedArray/Map，async/await 与定时器恢复，try/catch/finally 及跨普通 ESM 边界抛错，剥离调试信息，超时/中断，截断/校验失败/非法索引/未解析依赖；Debug DUMP_LEAKS 和 Release 均通过。补齐 32/64 位、GCC/Clang 与 MSVC switch 路径，记录每项真实执行平台。

## 5. 文档与发布准备

前四步及对应 CI 通过后，更新 Wiki bytecode/security 页面、CHANGELOG、版本与 Podspec；执行 Wiki dry-run、元数据/源码同步检查和发布预检查。发布版本标签和上传包作为独立发布操作处理，不把当前构建基础工作视为完成整个 codec 功能。

## 阶段 1 验证记录（2026-11-25）

第一阶段代码已落地，Windows/Apple 平台编译待 CI 验收；第二至第五阶段尚未实施。

额外修复：符号检查发现 `ffi.h` 已声明的 `jsGetGlobalObject` 没有实现（历史审查也曾记录）。补齐与其他 JSValue 接口相同所有权的封装，并同步 iOS/macOS 副本。独立检查实际获取并释放全局对象。

| 检查 | 结果 |
| --- | --- |
| `python3 scripts/check-codec-build.py` | 通过，4 组实际原生构建及求值/销毁；相对路径配置通过，缺失文件/目录/不支持字符拒绝 |
| `flutter analyze` | 通过，无问题 |
| example：`flutter build linux --debug` / `--release` | 均通过 |
| example：`flutter test --reporter expanded` | 243 通过、1 默认跳过；8 轮基准及 30 秒压力测试也执行，85,968 次操作、0 错误 |
| Linux Debug/Release ELF 检查 | 均保留 `ffi.h` 全部 92 个导出，无 `JS_*` / `__JS_*` 导出 |
| Android Debug：默认及配置头文件构建 | 使用 JDK 17 的 `./gradlew assembleDebug` 均通过；配置构建额外验证 Gradle 属性覆盖无效的环境变量、含空格路径和 C/C++ 宏一致 |
| Android ELF 检查 | 默认/配置构建的插件 4 个 ABI（arm64-v8a / armeabi-v7a / x86 / x86_64）均保留 92 个 FFI 导出且无 QuickJS 内部导出；两次 APK 实际打包的 3 个 ABI（不含 x86）也通过检查 |
| `sh scripts/check-native-sync.sh` | 通过，原生副本一致 |
| `sh scripts/check-package-metadata.sh` | 通过 |
| `git diff --check`、Python 语法及 CI YAML 解析 | 通过 |

本机环境：Linux x64，Flutter 3.44.1 / Dart 3.12.1。首次 Android `flutter build apk --debug` 使用 Android Studio 的 JDK 25.0.3，在 Gradle 阶段报错；改为单命令 `JAVA_HOME=/usr/lib/jvm/java-17-openjdk ./gradlew assembleDebug` 验证，不改变全局配置。

CI 新增独立构建检查、Linux/Android ELF 检查和 Android job，并为 Windows、Apple SPM、CocoaPods、Android 增加默认/配置头文件构建矩阵；Android CI 固定 JDK 17。CocoaPods 沿用非阻塞策略。配置模式使用仅供构建验证的头文件，不代表运行期 codec 已实现。当前没有执行 Android 设备运行测试、推送、执行远程 CI、创建版本标签或发布；本轮基准随套件运行，不构成前后对照的性能结论。

## 阶段 2 实现与验证（2026-11-26）

基线 `1ff078e`。本轮完成原生部分，Dart/Isolate API 留在阶段 3。

- 为宿主定义 static read/call/free 三个 hook，核心提供私有隐藏的 C 链接注册桥接；`JS_CallInternal` 的普通/恢复入口分别分派，主体调度保持上游实现。
- 字段置于 debug 之前，沿用编译/反序列化的清零路径；free hook 先于上游指令 atom 扫描执行。
- 新增 `jsHasCustomCodec`、`jsRegisterCustomModule`、`jsNewRuntimeEx`、`jsSecureZero`；旧构造 ABI 保留，新增构造处理分配失败。未启用时注册返回明确 TypeError；启用时拒绝空输入、非模块及无异常的失败返回，resolve 和注册全程应用 timeout。
- 可选擦除表处理对齐、长度/记账溢出、内存上限和 realloc 失败语义；free 和 realloc 在系统释放前擦除。owned ArrayBuffer/TypedArray 对正常释放、封装失败、transfer、销毁分别保持擦除所有权。QuickJS arena 内部尚未归还的小块不保证即时覆盖，外部副本也不在此保证内。
- `build_codec_header.h` 升级为 hook 契约夹具，源码容器编译后标记函数并委托标准解释器。它验证入口契约，**没有实现自定义 opcode 或 dispatch**。独立脚本接入两个原生可执行测试；导出检查同时拒绝泄漏私有 codec 桥接符号。

| 检查 | 结果 |
| --- | --- |
| 独立 GCC 构建矩阵 | 4 组默认/启用、Debug/Release 均通过；每组执行模块 hook 和擦除 allocator 测试，Debug 启用 DUMP_LEAKS |
| Clang Debug / AddressSanitizer | 两个原生测试均通过；包括恢复偏移、剥离调试信息、闭包/递归、混合 ESM、finally、unhandled rejection、注册超时及失败清理 |
| 擦除观察与失败注入 | 在真实 free 之前检查字节；覆盖 realloc 扩缩容/归零/溢出/分配失败、运行时初始化失败、memoryLimit、owned-buffer 封装失败和转移；不读取已释放内存 |
| 默认 Flutter 全量套件 | 243 通过、1 默认跳过；30 秒压力 89,912 次操作、0 错误 |
| 启用 hook 的 Flutter 全量套件 | 通过 `FLUTTER_QJS_NEXT_LIBRARY` 加载启用夹具的 Clang 库；243 通过、1 默认跳过；30 秒压力 100,696 次操作、0 错误 |
| Linux Debug/Release 构建 | 均通过；默认两种产物和启用库的 96 个 FFI 导出完整，无 engine/codec bridge 符号泄漏 |
| Android 默认/启用 AAR | JDK 17 的 `:flutter_qjs_next:assembleDebug` 均通过；两种 AAR 的 4 个 ABI 均保留 96 个 FFI 导出且无 engine/codec bridge 泄漏；未执行设备运行 |
| `flutter analyze` | 仓库与 example 均通过 |
| 原生副本与包元数据 | 检查通过；Apple 副本由 sync-native 生成 |
| 前后基准 | 修改前/后各独立执行默认 8 轮，均通过；下表列出热路径均值和标准差，变化在本轮波动范围内 |

基准单位为 µs/op（均值 ± σ，Debug）。这是一组本机前后抽样，不证明所有平台或所有负载都没有性能变化。

| 热路径 | 修改前 | 修改后 |
| --- | --- | --- |
| evaluate tiny，auto jobs on | 4.9 ± 1.6 | 4.8 ± 1.6 |
| evaluate tiny，auto jobs off | 4.6 ± 1.5 | 4.4 ± 1.4 |
| invoke host `(a,b)=>a+b` | 1.3 ± 1.0 | 1.1 ± 0.9 |

原生测试还确认：极低内存上限下，QuickJS 可能来不及分配 OOM Error 而抛出 null，这是上游异常回退语义，测试同时接受明确 OOM Error 与该哨兵。

本轮原始日志和保留的测试构建位于 `/tmp/flutter-qjs-codec-phase2/`（本机临时验证产物，不随包发布）。本轮没有远程 CI、Windows/Apple 实机测试、版本发布或下游应用集成。下一阶段接入 Dart ABI 检查、可选构造参数与 NULL 创建失败处理、scratch finally 擦除、模块注册及 Isolate 初始化错误传播。
