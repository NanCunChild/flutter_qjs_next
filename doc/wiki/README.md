# flutter_qjs_next documentation

Flutter / Dart bindings for [QuickJS](https://github.com/bellard/quickjs) via `dart:ffi`.

| | |
|--|--|
| **Engine** | QuickJS **2026-06-04** (embedded) |
| **Platforms** | Android, iOS, macOS, Linux, Windows |
| **Not supported** | Web (native FFI only) |
| **Public entrypoint** | `package:flutter_qjs_next/flutter_qjs_next.dart` (`createJsRuntime`, `QuickJsRuntime`, `JsIsolateRuntime`, `JsRuntimePool`) + optional `diagnostics.dart` |
| **Legacy shim** | `package:flutter_qjs_next/flutter_qjs.dart` (deprecated 1.6.x / [flutter_js](https://github.com/abner/flutter_js) compatibility layer, removed in 2.0.0) |
| **Package** | `flutter_qjs_next` |

This tree under `doc/wiki/` is the **source of truth** for the project wiki.  
On push to `main`/`master` (paths under `doc/wiki/**`), CI runs `scripts/sync-wiki.sh` and mirrors pages to the [GitHub Wiki](https://github.com/NanCunChild/flutter_qjs_next/wiki) (`README.md` → `Home.md`).

**One-time setup:** enable **Wikis** in repo settings, create any first page in the Wiki UI (creates `*.wiki.git`), and allow Actions **read/write** contents. Local dry-run: `WIKI_DRY_RUN=1 bash scripts/sync-wiki.sh`.

## Start here

1. **[Getting Started](getting-started.md)** — install, integrate, Flutter commands, minimal test  
2. **[Concepts](concepts.md)** — one runtime, jobs, bridges, isolation  
3. **[Security](guides/security.md)** — defaults for untrusted scripts  
4. **[Production checklist](guides/production-checklist.md)** — multi-tenant pool, eval paths, RSS  

## Documentation map

### API

- [Overview](api/overview.md)
- [Runtime](api/runtime.md)
- [Dart ↔ JS bridge](api/bridge.md)
- [Types & marshalling](api/types-and-marshalling.md)
- [Promises & event loop](api/promises-and-event-loop.md)
- [Bytecode](api/bytecode.md)
- [Engine pool](api/engine-pool.md)
- [Logging](api/logging.md)
- [Web APIs (WinterTC subset)](api/web-apis.md)

### Guides

- [Security](guides/security.md)
- [Performance](guides/performance.md)
- [**Production integration checklist**](guides/production-checklist.md) — pool / soft / evalJson / TypedArray / RSS
- [Memory & lifecycle](guides/memory-and-lifecycle.md)
- [Soak RSS analysis](guides/soak-rss-analysis.md)
- [ES modules](guides/modules.md)
- [Migration (1.6.x → 1.7.0 / flutter_js)](guides/migration-from-flutter-js.md)
- [Platforms](guides/platforms.md)

### Recipes

- [Hello eval](recipes/hello-evaluate.md)
- [Async bridge + Promise](recipes/async-bridge.md)
- [TypedArrays](recipes/typed-arrays.md)
- [evalJson](recipes/evaluate-json.md)
- [Multi-tenant pool](recipes/multi-tenant-pool.md)
- [AJV validation](recipes/ajv-validation.md)
- [Choosing Web APIs](recipes/choosing-web-apis.md)

### Other

- [Architecture](architecture/overview.md)
- [Testing & benchmarks](testing-and-benchmarks.md)
- [Troubleshooting](troubleshooting.md)
- [FAQ](faq.md)
- [Changelog](../../CHANGELOG.md) (repo root)

## What this package is not

- A browser or a complete Web API surface (no DOM, no `WebAssembly`, no XHR)  
- A WinterTC-conformant runtime — see [Web APIs](api/web-apis.md) for the subset that is installed  
- JavaScriptCore on Android (always QuickJS)  
- Networked by default: `fetch` exists only when you pass `JsFetchOptions`  
- A security sandbox by itself — you must set limits and control bridges  

## Links

- Repository: https://github.com/NanCunChild/flutter_qjs_next  
- Issues: https://github.com/NanCunChild/flutter_qjs_next/issues  
- Example app: `example/`  
