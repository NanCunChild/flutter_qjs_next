# Security Policy

**English** · [简体中文](SECURITY.zh-CN.md)

This policy explains which versions of **`flutter_qjs_next`** receive security updates, how we handle fixes across release lines, what falls within our security boundary, and how to report a vulnerability responsibly.

For runtime hardening guidance (resource limits, multi-tenant isolation, capability control, and `fetch` restrictions), see the [Security Guide](doc/wiki/guides/security.md) and the [Production Integration Checklist](doc/wiki/guides/production-checklist.md).

---

## Supported Versions & Release Lifecycle

| Version | Status | Security & Bug Fix Policy |
|---|---|---|
| **Latest `2.x` (`2.2.x`)** | **Supported** | Active maintenance; receives security fixes and general bug fixes. |
| **Older `2.x` (`2.0.x` – `2.1.x`)** | **Upgrade recommended** | **Not guaranteed to receive timely updates.** Fixes are rolled forward into the latest `2.x` release rather than backported by default. |
| **`1.x` (`<= 1.7.x`)** | **End-of-Life (EOL)** | **Entering end of support.** No new features, no general bug fixes, and no guaranteed security updates. Please migrate to `2.x`. |
| **`< 1.0.0`** | **Unsupported** | No updates or security fixes. |

### Update & Fix Policy

- **Rolling-forward release model:** General bug fixes, stability improvements, and routine security hardening are delivered through **new version iterations** on the active release line (`main` / latest `2.x`), rather than maintained as long-lived backport branches.
- **Older versions may not receive timely updates:** Because `flutter_qjs_next` is maintained with focused resources on the current release line, older `2.x` minor releases are not guaranteed to receive timely patches. Backporting a fix to an older `2.x` minor is strictly exceptional and handled on a best-effort basis at maintainer discretion (for example, critical vulnerabilities where upgrading is demonstrably infeasible).
- **`v1.x` End-of-Life (EOL):** The `1.x` release line is entering end of support and will not receive general fixes or timely security updates. Users on `1.x` are strongly encouraged to upgrade to `2.x` using the [Migration Guide: 1.x to 2.0.0](doc/wiki/guides/migration-1-x-to-2-0.md) (which includes automated `dart fix --apply` rules).

---

## Reporting a Vulnerability

**Please do not report security vulnerabilities through public GitHub Issues, Pull Requests, or Discussions.** Public disclosure before a fix is available puts downstream Flutter/Dart applications at risk.

### Preferred Reporting Channels

1. **GitHub Private Vulnerability Reporting (Preferred):**  
   Submit a confidential report via GitHub Security Advisories:  
   <https://github.com/NanCunChild/flutter_qjs_next/security/advisories/new>
2. **Direct Maintainer Email (Fallback):**  
   If GitHub Private Vulnerability Reporting is unavailable, email **`NanCunChild@hotmail.com`** with the subject prefix:  
   `[SECURITY] flutter_qjs_next: <short summary>`

### What to Include

To help us triage and reproduce the issue quickly, please include as much of the following as possible:

- **Affected version(s) & commit SHA** of `flutter_qjs_next` (and whether the issue reproduces on the latest `2.x` release)
- **Target environment:** OS / platform (`Android`, `iOS`, `macOS`, `Linux`, `Windows`), CPU architecture, Flutter & Dart SDK versions, and build mode (`Debug` vs `Release`)
- **Runtime configuration:** relevant options such as `memoryLimit`, `stackSize`, `callTimeout`, `JsIsolateRuntime` (`wallDeadline` / `executionBudget`), `JsRuntimePool` (`resetMode`), `webApis` / `JsFetchOptions`, `scrub_memory_on_free`, or `FLUTTER_QJS_CUSTOM_CODEC_HEADER`
- **Minimal proof of concept (PoC):** smallest JS snippet and/or Dart test case that reproduces the issue
- **Impact & attack scenario:** what an attacker can achieve (e.g., memory corruption, crash, sandbox/limit bypass, cross-tenant data leak) and any prerequisites
- **Optional:** suggested mitigation/patch, upstream QuickJS commit/CVE reference, and whether you would like public credit in the advisory/CHANGELOG

---

## Response & Disclosure Process

We follow **Coordinated Vulnerability Disclosure (CVD)** on a best-effort open-source maintenance schedule:

1. **Acknowledgement:** We aim to acknowledge receipt of your report within **3–5 business days**.
2. **Triage & Assessment:** Within **7–14 days**, we will verify reproduction, determine whether the issue is in scope, assess severity (using CVSS v3.1 / practical impact in embedded Flutter apps), and confirm whether it originates in `flutter_qjs_next` or upstream QuickJS.
3. **Remediation:** Confirmed vulnerabilities in supported versions are fixed in the next `flutter_qjs_next` release published to [pub.dev](https://pub.dev/packages/flutter_qjs_next) (with synced native sources for CMake, Gradle, CocoaPods, and SwiftPM).
4. **Coordinated Disclosure:** We request a standard **90-day** disclosure embargo (or earlier once a patched release is published and users have a reasonable window to upgrade). After release, we publish a GitHub Security Advisory and document the fix in `CHANGELOG.md`, crediting the reporter unless anonymity is requested.

---

## Scope & Security Boundaries

`flutter_qjs_next` embeds QuickJS (`cxx/quickjs/`, currently `2026-06-04`) via `dart:ffi`. **It is a full in-process JavaScript engine, not a complete OS-level sandbox.**

### In Scope

- **Native memory safety vulnerabilities** in the C/C++ FFI bridge (`cxx/ffi.cpp`, `cxx/ffi.h`), tiered native external buffer pool, zero-copy TypedArray ownership steal, iterative binary wire codec, or `flutter_qjs_next`-specific QuickJS patches (`cxx/quickjs/qjs_opt_vm.h` and Tier 1 VM patches) causing out-of-bounds read/write, use-after-free, double-free, type confusion, or arbitrary code execution.
- **Enforcement bypasses** in documented safety controls:
  - `callTimeout`, `executionBudget`, `wallDeadline`, or `JsInterruptHandle` interrupt escapes
  - `JsFetchOptions.allowUrl` validation bypasses (including redirect hops or `JsIsolateRuntime` bridging) or `maxResponseBytes` enforcement failures
  - `scrub_memory_on_free` failing to zero freed QuickJS / owned-buffer allocations
  - Cross-tenant JS global / channel / timer leakage across `JsResetMode.soft` or `JsResetMode.hard`
- **Bundled QuickJS engine vulnerabilities** reachable through `flutter_qjs_next` (see [Upstream QuickJS](#upstream-quickjs) below).
- **Build-system / custom bytecode codec hook (`FLUTTER_QJS_CUSTOM_CODEC_HEADER`)** command or preprocessor injection flaws in CMake, Gradle, Podspec, or SwiftPM integration.

### Out of Scope / Non-Goals

- **OS- or process-level sandboxing:** QuickJS runs inside the host process; hard process/OS memory or credential isolation requires a separate OS-isolated helper process outside this package.
- **Host application misconfiguration:**
  - Running untrusted JS with `callTimeout` disabled (`null` / `Duration.zero`), `memoryLimit: 0` (unlimited), or `JsResetMode.none` across tenants
  - Exposing privileged Dart `onMessage` / host functions without host-side authentication and payload validation
  - SSRF, DNS rebinding, or abuse of internal services reachable through hosts explicitly permitted by the application's `allowUrl` predicate
- **Process RSS accounting:** `memoryLimit` caps per-runtime QuickJS heap allocations only; it does not cap Dart heap, Flutter engine memory, or total process RSS.
- **Untrusted bytecode passed to `evalBytecode()`:** QuickJS bytecode is **not** a security boundary. Loading unverified or attacker-controlled bytecode into `evalBytecode()` can crash or compromise the process; applications must only load trusted or cryptographically verified bytecode.
- **UI isolate blocking:** Running synchronous `QuickJsRuntime.eval()` on the Flutter UI isolate causing UI jank/ANR (use `JsIsolateRuntime` off-UI with deadlines/budgets).
- **End-of-life / outdated versions:** Vulnerabilities that only affect EOL (`1.x`) or older `2.x` releases and are already resolved in the latest release.

---

## Upstream QuickJS

`flutter_qjs_next` bundles upstream [bellard/quickjs](https://github.com/bellard/quickjs) (version recorded in `cxx/quickjs/VERSION.txt`).

- If a vulnerability resides solely in upstream QuickJS rather than the `flutter_qjs_next` bridge or patches, we encourage coordinating with upstream [bellard/quickjs](https://github.com/bellard/quickjs) as well.
- When upstream publishes security fixes, `flutter_qjs_next` integrates them (via cherry-pick or engine upgrade) into the next `2.x` release iteration.

---

## Security Best Practices & Related Documentation

- [Security Guide](doc/wiki/guides/security.md) — threat model, capability control, and recommended defaults for untrusted scripts
- [Production Integration Checklist](doc/wiki/guides/production-checklist.md) — multi-tenant pooling, lifecycle hygiene, and resource budgets
- [Migration Guide: 1.x to 2.0.0](doc/wiki/guides/migration-1-x-to-2-0.md) — upgrading from EOL `1.x` to supported `2.x`
