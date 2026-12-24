# 安全策略

[English](SECURITY.md) · **简体中文**

本策略说明 **`flutter_qjs_next`** 的版本支持周期、漏洞与一般缺陷的修复方式、安全边界范围，以及负责任地报告安全漏洞的流程。

关于运行期加固实践（资源限制、多租户隔离、能力控制与 `fetch` 访问约束），请参阅[安全指南](doc/wiki/guides/security.zh-CN.md)与[生产集成检查清单](doc/wiki/guides/production-checklist.zh-CN.md)。

---

## 支持的版本与生命周期

| 版本 | 状态 | 安全更新与缺陷修复策略 |
|---|---|---|
| **最新 `2.x`（`2.2.x`）** | **受支持** | 活跃维护；提供安全修复与常规缺陷修复。 |
| **旧版 `2.x`（`2.0.x` – `2.1.x`）** | **建议升级** | **可能无法获得及时的更新。** 常规修复与加固将通过最新 `2.x` 版本迭代交付，默认不向旧次版本回溯移植（backport）。 |
| **`1.x`（`<= 1.7.x`）** | **生命周期末尾（EOL）** | **已进入生命支持末尾。** 不再新增功能、不再提供一般缺陷修复，亦不保证提供及时的安全更新；请尽快迁移至 `2.x`。 |
| **`< 1.0.0`** | **不再支持** | 不再提供任何更新或安全修复。 |

### 更新与修复策略

- **向前滚动迭代模式（Roll-Forward）：** 一般的缺陷修复、稳定性改进与常规安全加固，均会在当前活跃发布线（`main` / 最新 `2.x`）上通过**新版本迭代**处理，而不长期维护多个历史分支的向后移植。
- **旧版本可能无法获得及时的更新：** 受限于开源维护精力，研发与安全响应优先保障当前最新版本；旧版 `2.x` 次版本不保证获得及时的安全补丁。仅在极少数严重/高危漏洞且升级确有重大阻碍的情况下，维护者会视情况尽力评估是否向旧 `2.x` 次版本回溯移植。
- **`v1.x` 进入生命支持末尾（EOL）：** `1.x` 版本线已进入生命支持末尾阶段，不再承接常规修复，也无法保证及时响应安全更新。强烈建议仍在使用 `1.x` 的项目参考 [1.x 升级至 2.0.0 迁移指南](doc/wiki/guides/migration-1-x-to-2-0.zh-CN.md)（支持 `dart fix --apply` 自动迁移规则）尽快升级至最新 `2.x`。

---

## 报告安全漏洞

**请勿通过公开的 GitHub Issue、Pull Request 或 Discussion 披露未修复的安全漏洞。** 在补丁发布前公开细节会使下游 Flutter / Dart 应用面临直接风险。

### 推荐报告渠道

1. **GitHub 私密漏洞报告（首选）：**  
   通过 GitHub Security Advisories 提交保密报告：  
   <https://github.com/NanCunChild/flutter_qjs_next/security/advisories/new>
2. **维护者直联邮箱（备选）：**  
   若 GitHub 私密漏洞报告不可用，请发送邮件至 **`NanCunChild@hotmail.com`**，邮件标题请使用统一前缀：  
   `[SECURITY] flutter_qjs_next: <简要描述>`

### 报告建议包含的信息

为便于快速复现与定位，请尽量提供以下信息：

- **受影响的版本号与提交哈希**（以及是否能在最新 `2.x` 版本上复现）
- **运行环境：** 目标平台（`Android`、`iOS`、`macOS`、`Linux`、`Windows`）、CPU 架构、Flutter 与 Dart SDK 版本、构建模式（`Debug` / `Release`）
- **运行时配置：** 相关参数如 `memoryLimit`、`stackSize`、`callTimeout`、`JsIsolateRuntime`（`wallDeadline` / `executionBudget`）、`JsRuntimePool`（`resetMode`）、`webApis` / `JsFetchOptions`、`scrub_memory_on_free` 或 `FLUTTER_QJS_CUSTOM_CODEC_HEADER`
- **最小复现用例（PoC）：** 可稳定复现问题的最小 JS 脚本和/或 Dart 测试代码
- **安全影响与利用前提：** 攻击者可达成的结果（如内存破坏、崩溃、资源限制绕过、跨租户数据泄漏）及前置条件
- **可选信息：** 修复建议/补丁、上游 QuickJS 提交或 CVE 编号，以及是否希望在安全通告与 `CHANGELOG.md` 中公开致谢

---

## 响应时间线与协调披露流程

作为社区维护的开源项目，我们遵循**协调漏洞披露（Coordinated Vulnerability Disclosure, CVD）**，并按尽力原则执行以下目标时间线：

1. **确认收到：** 力争在 **3–5 个工作日**内确认收到您的报告。
2. **分析与定级：** 力争在 **7–14 天**内完成复现验证、范围界定与严重程度评估（参考 CVSS v3.1 及在嵌入式 Flutter 应用中的实际影响），并确认根因位于 `flutter_qjs_next` 还是上游 QuickJS。
3. **修复与发版：** 对受支持版本中确认的漏洞，通过下一版发布至 [pub.dev](https://pub.dev/packages/flutter_qjs_next) 的 `flutter_qjs_next` 版本迭代交付修复（同步更新 CMake、Gradle、CocoaPods 与 SwiftPM 原生源码）。
4. **协调公开：** 我们遵循行业标准的 **90 天**保密披露窗口（或在修复版本发布并给予用户合理升级窗口后提前公开）。修复发布后，我们将通过 GitHub Security Advisory 与 `CHANGELOG.md` 公开通告，并按报告者意愿署名致谢（支持匿名）。

---

## 安全范围与边界

`flutter_qjs_next` 通过 `dart:ffi` 内嵌 QuickJS 引擎（`cxx/quickjs/`，当前为 `2026-06-04`）。**它是一个进程内的完整 JavaScript 引擎，而非完整的操作系统级沙箱。**

### 属于安全范围（In Scope）

- **原生内存安全漏洞：** C/C++ FFI 桥接层（`cxx/ffi.cpp`、`cxx/ffi.h`）、两层原生外部缓冲池、零拷贝 TypedArray 所有权移交、迭代式二进制线缆编解码器，以及 `flutter_qjs_next` 专属 QuickJS 优化补丁（`cxx/quickjs/qjs_opt_vm.h` 及 Tier 1 VM 补丁）中可导致越界读写、释放后使用（UAF）、重复释放（double-free）、类型混淆或任意代码执行的缺陷。
- **已文档化安全控制的绕过：**
  - `callTimeout`、`executionBudget`、`wallDeadline` 或 `JsInterruptHandle` 的中断逃逸
  - `JsFetchOptions.allowUrl` 校验绕过（含重定向跳转或 `JsIsolateRuntime` 跨 isolate 桥接场景）或 `maxResponseBytes` 限制失效
  - `scrub_memory_on_free` 未能正确擦除已释放的 QuickJS / 自有缓冲区内存
  - `JsResetMode.soft` 或 `JsResetMode.hard` 复位后的跨租户 JS 全局状态 / 通道 / 定时器泄漏
- **内嵌 QuickJS 引擎漏洞：** 通过 `flutter_qjs_next` 可触发的上游 QuickJS 漏洞（参见下方[上游 QuickJS](#上游-quickjs)）。
- **构建系统与自定义字节码编解码钩子（`FLUTTER_QJS_CUSTOM_CODEC_HEADER`）：** CMake、Gradle、Podspec 或 SwiftPM 集成中的命令注入或预处理器注入缺陷。

### 不属于安全范围（Out of Scope）

- **操作系统或进程级强隔离：** QuickJS 与宿主运行在同一进程内；强内存/凭据边界需由宿主在外部使用独立的操作系统隔离进程实现。
- **宿主应用配置不当：**
  - 运行不可信脚本时关闭 `callTimeout`（`null` / `Duration.zero`）、设置 `memoryLimit: 0`（无上限），或在多租户场景下沿用 `JsResetMode.none`
  - 向 JS 暴露未做鉴权与入参校验的特权 Dart `onMessage` 或宿主回调
  - 经由应用自身 `allowUrl` 放行的主机实施的 SSRF、DNS 重绑定或内网服务滥用
- **进程 RSS 统计边界：** `memoryLimit` 仅限制单个运行时的 QuickJS 堆分配，不限制 Dart 堆、Flutter 引擎内存或进程总 RSS。
- **向 `evalBytecode()` 传入不可信字节码：** QuickJS 字节码**不是**安全边界；将未校验或攻击者可控的字节码传入 `evalBytecode()` 可能导致崩溃或代码执行，调用方必须仅加载受信任或经密码学签验的字节码。
- **UI isolate 阻塞：** 在 Flutter UI isolate 上同步执行耗时 `QuickJsRuntime.eval()` 导致的界面卡顿或 ANR（应改用 `JsIsolateRuntime` 配合超时/预算控制）。
- **已停止支持或过时版本：** 仅在已进入生命支持末尾的 `1.x` 或旧版 `2.x` 上复现、且已在最新版本中修复的问题。

---

## 上游 QuickJS

`flutter_qjs_next` 内嵌上游 [bellard/quickjs](https://github.com/bellard/quickjs)（具体版本记录于 `cxx/quickjs/VERSION.txt`）。

- 若漏洞完全源于上游 QuickJS 而非 `flutter_qjs_next` 桥接层或补丁，建议同时向上游 [bellard/quickjs](https://github.com/bellard/quickjs) 协调报告。
- 上游发布安全修复后，`flutter_qjs_next` 会在后续的 `2.x` 新版本迭代中通过 cherry-pick 或引擎升级合入修复。

---

## 安全加固与相关文档

- [安全指南](doc/wiki/guides/security.zh-CN.md) — 威胁模型、能力控制与不可信脚本推荐默认配置
- [生产集成检查清单](doc/wiki/guides/production-checklist.zh-CN.md) — 多租户池、生命周期规范与资源预算
- [1.x 升级至 2.0.0 迁移指南](doc/wiki/guides/migration-1-x-to-2-0.zh-CN.md) — 从生命支持末尾的 `1.x` 迁移至受支持的 `2.x`
