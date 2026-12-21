# flutter_qjs_next 文档

[English](README.md) · **简体中文**

通过 `dart:ffi` 为 [QuickJS](https://github.com/bellard/quickjs) 提供 Flutter / Dart 绑定。

| | |
|--|--|
| **引擎** | QuickJS **2026-06-04**（内嵌） |
| **平台** | Android、iOS、macOS、Linux、Windows |
| **不支持** | Web（仅原生 FFI） |
| **公共入口点** | `package:flutter_qjs_next/flutter_qjs_next.dart`（28 个符号，无 FFI）+ `package:flutter_qjs_next/diagnostics.dart`（12 个符号，互不重叠） |
| **从 1.x 升级** | 参见[迁移指南：1.x 到 2.0.0](guides/migration-1-x-to-2-0.zh-CN.md) |
| **包** | `flutter_qjs_next` |

`doc/wiki/` 下的这棵目录树是项目 wiki 的**事实来源**。  
推送到 `main`/`master`（`doc/wiki/**` 下的路径）时，CI 会运行 `scripts/sync-wiki.sh` 并将页面镜像到 [GitHub Wiki](https://github.com/NanCunChild/flutter_qjs_next/wiki)（`README.md` → `Home.md`，`README.zh-CN.md` → `Home-zh-CN.md`）。

**一次性设置：** 在仓库设置中启用 **Wikis**，在 Wiki UI 中创建任意第一个页面（会创建 `*.wiki.git`），并允许 Actions 对 contents 拥有**读/写**权限。本地试运行：`WIKI_DRY_RUN=1 bash scripts/sync-wiki.sh`。

## 从这里开始

1. **[入门](getting-started.zh-CN.md)** — 安装、集成、Flutter 命令、最小测试  
2. **[概念](concepts.zh-CN.md)** — 单个运行时、任务、桥接、隔离  
3. **[安全](guides/security.zh-CN.md)** — 不可信脚本的默认设置  
4. **[生产检查清单](guides/production-checklist.zh-CN.md)** — 多租户池、求值路径、RSS  

## 文档地图

### API

- [概览](api/overview.zh-CN.md)
- [运行时](api/runtime.zh-CN.md)
- [Dart ↔ JS 桥接](api/bridge.zh-CN.md)
- [类型与封送](api/types-and-marshalling.zh-CN.md)
- [Promise 与事件循环](api/promises-and-event-loop.zh-CN.md)
- [字节码](api/bytecode.zh-CN.md)
- [引擎池](api/engine-pool.zh-CN.md)
- [日志](api/logging.zh-CN.md)
- [Web API（WinterTC 子集）](api/web-apis.zh-CN.md)

### 指南

- [安全](guides/security.zh-CN.md)
- [性能](guides/performance.zh-CN.md)
- [**生产集成检查清单**](guides/production-checklist.zh-CN.md) — 池 / 软重置 / evalJson / TypedArray / RSS
- [内存与生命周期](guides/memory-and-lifecycle.zh-CN.md)
- [浸泡测试 RSS 分析](guides/soak-rss-analysis.zh-CN.md)
- [ES 模块](guides/modules.zh-CN.md)
- [**迁移指南：1.x 到 2.0.0**](guides/migration-1-x-to-2-0.zh-CN.md) — 移除的入口点、重命名的 API、破坏性变更、前后对比配方
- [从 `flutter_js` / 旧版 `flutter_qjs` 迁移](guides/migration-from-flutter-js.zh-CN.md)
- [平台](guides/platforms.zh-CN.md)

### 配方

- [Hello eval](recipes/hello-evaluate.zh-CN.md)
- [异步桥接 + Promise](recipes/async-bridge.zh-CN.md)
- [TypedArray](recipes/typed-arrays.zh-CN.md)
- [evalJson](recipes/evaluate-json.zh-CN.md)
- [多租户池](recipes/multi-tenant-pool.zh-CN.md)
- [AJV 校验](recipes/ajv-validation.zh-CN.md)
- [选择 Web API](recipes/choosing-web-apis.zh-CN.md)

### 其他

- [架构](architecture/overview.zh-CN.md)
- [测试与基准测试](testing-and-benchmarks.zh-CN.md)
- [故障排查](troubleshooting.zh-CN.md)
- [FAQ](faq.zh-CN.md)
- [变更日志](../../CHANGELOG.md)（仓库根目录）

## 本包不是什么

- 不是浏览器，也不是完整的 Web API 表面（没有 DOM、没有 `WebAssembly`、没有 XHR）  
- 不是符合 WinterTC 的运行时——有关已安装的子集，参见 [Web API](api/web-apis.zh-CN.md)  
- Android 上不是 JavaScriptCore（始终是 QuickJS）  
- 默认不联网：仅当你传入 `JsFetchOptions` 时才存在 `fetch`  
- 本身不是安全沙箱——你必须设置限制并控制桥接  

## 链接

- 仓库：https://github.com/NanCunChild/flutter_qjs_next  
- 问题：https://github.com/NanCunChild/flutter_qjs_next/issues  
- 示例应用：`example/`  
