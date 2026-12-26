# Soak RSS analysis (2026-07, updated 2026-12)

**English** · [简体中文](soak-rss-analysis.zh-CN.md)

Long-haul stress results for process RSS vs QuickJS heap / bridge counters.
This page records **what we measured**, **how to interpret it**, and **how to re-run**.

Related: [Testing & benchmarks](../testing-and-benchmarks.md) · [Memory & lifecycle](memory-and-lifecycle.md)

## Artifacts (local)

| Path | Content |
|------|---------|
| `soak_profiles/` | Full **1 h** matrix: `tiny`, `no_typed_array`, `dart_to_js` × reset on/off + HTML `report/` |
| `20260722T114650Z/` | Full **1 h** `js_to_dart` A/B + HTML `report/` |
| `20260722T080602Z/` | Earlier 1 h `dart_to_js` A/B (same conclusion as matrix) |
| `soak_profiles_postfix/` | Intermediate multi-profile runs (shorter / mixed) |

Each case stores `soak_metrics.jsonl` (5 s samples), logs, and optional HTML under `report/`.

Harness knobs (`config.txt` / `run-soak-ab.sh`):

```text
pool_size=32  workers=32  ops_per_burst=8  metrics_sec=5  rss_factor=128  duration_sec=3600
started_utc ≈ 2026-07-22T11:46–11:48Z  (all cases exit_status=0)
```

Open charts: `soak_profiles/report/index.html`, `20260722T114650Z/report/index.html`.

---

## Executive summary

> **Superseded in part (2026-09-19).** The non-fetch climb below was mostly a
> real Dart-side leak: `jsCall` posted a wake-up message to an event-loop port
> nobody listened to. Fixed in `9634345`; see
> [Update 2026-09-19](#update-2026-09-19--the-non-fetch-climb-was-the-event-loop-port).
> Read the table as the pre-fix state; the profiles were re-run on 1.5.0 in
> [Re-run 2026-09-19](#re-run-2026-09-19-150).

| Question | Answer |
|----------|--------|
| Is the old `JSValue*` / defineProperty box leak back? | **No** — bridge `allocCalls == freeCalls`; QJS heap flat or **down** |
| Can process RSS still climb under stress? | **Yes** — path-dependent |
| Healthiest path | **`tiny` + `resetOnRelease=false`**: warm-up then **plateau** (~+18 MiB, slope ~0 after 15 min) |
| Also healthy | **`js_to_dart` + reset_off**: ~+30 MiB then **plateau** |
| Worst path | **`dart_to_js`**: ~**+1.1–1.4 GiB/h**, QJS flat, bridge balanced |
| Surprising | **`no_typed_array` + reset_off**: ~**+1.1 GiB/h** linear (no bridge alloc) — not TypedArray-only |
| Does `resetOnRelease` help RSS? | **No** as a general cure: worse on `tiny`/`js_to_dart`; slightly lower absolute end RSS on heavy paths but still climbs hard |
| True logical leak? | **No** for engine/bridge bookkeeping; RSS = **Dart/native residency + fragmentation / pages not returned to OS**, sometimes with GC sawtooth |

**Bottom line for app authors:** process RSS ≠ QuickJS `mallocSize`. Prefer **engine reuse without per-op reset**. Budget RSS carefully for high-rate large Dart→JS buffers and for mixed “no_typed_array” churn (evaluate/string/map/array/createDispose). JS→Dart TypedArray alone looks much safer on these runs.

---

## How to read metrics

| Field | Use |
|-------|-----|
| `rss` / `procMemory.Private_Dirty` / `Pss` | Process residency |
| `nativeHeap.arena` / `inUse` / `free` / `mmapped` | Native C allocator (`mallinfo2`) residency vs Dart heap |
| `fds` / `web.fetchOps` / `web.fetchBytes` | Open file descriptors and HTTP fetch throughput |
| `engines[].qjs.mallocSize` / `memoryUsedSize` | Live QuickJS heap (sum across pool) |
| `engines[].dartRefs` | Dart-side refs for engines |
| `bridge.allocCalls` / `freeCalls` / `allocBytes` | Native bridge buffer accounting |
| `pool.resetCount` / `resetMode` | Pool reset count and mode (`none`, `soft`, `hard`) |
| `opCounts` | Per-op-kind totals |
| `errors` | Must stay 0 |

### Leak vs “false” RSS growth

| Signal | True retained leak | Allocator / GC / fragmentation |
|--------|--------------------|--------------------------------|
| Σ QJS `mallocSize` | Tracks ops upward | Flat or decreases |
| `allocCalls − freeCalls` | Stays ≫ 0 | ~0 |
| `dartRefs` | Unbounded climb | Stable (or 0 after reset) |
| RSS curve | Monotone, little reclaim | Sawtooth and/or rising floor |
| `tiny` + no reset | Also linear forever | **Plateaus** after warm-up |

---

## Results matrix (1 h, all exit 0 / errors 0)

### Summary table

| Profile | reset | ops | ops/s | ΔRSS | peak RSS | Σ QJS malloc | bridge bal | overall slope | last 20% slope | drops >5 MiB |
|---------|-------|-----|-------|------|----------|--------------|------------|---------------|----------------|--------------|
| **tiny** | **off** | 326 M | 90 600 | **+17.8 MiB** | 188 | **Δ0** (5.47) | n/a | **~0.9 MiB/h** | **~0** | 0 |
| tiny | on | 70 M | 19 462 | +269 MiB | 456 | **−16.5** | n/a | ~267 MiB/h | ~269 | 1 |
| **no_typed_array** | **off** | 52 M | 14 431 | **+1108 MiB** | 1278 | **Δ0** | 0 | ~1116 MiB/h | ~1099 | **0** |
| no_typed_array | on | 33 M | 9076 | +720 MiB | 906 | **−14.3** | 0 | ~703 MiB/h | ~761 | 1 |
| **dart_to_js** | **off** | 24 M | 6728 | **+1412 MiB** | 1629 | **Δ0** | **0** | ~1200 MiB/h | ~1245 | **337** |
| dart_to_js | on | 19 M | 5357 | +1100 MiB | 1437 | **−8.0** | **0** | ~1002 MiB/h | ~891 | 324 |
| **js_to_dart** | **off** | 4.5 M | 1239 | **+30 MiB** | 198 | **Δ0** | 0 | **~0.3 MiB/h** | **~4** | 0 |
| js_to_dart | on | 4.4 M | 1217 | +79 MiB | 330 | **−1.4** | 0 | ~0.9 MiB/h* | ~21 | 1 |

\* `js_to_dart` + reset_on: early spike then low slope; end still ~247 MiB vs ~195 MiB off.

Approx. net process bytes per op (ΔRSS / Δops, whole hour):

| Case | B/op |
|------|------|
| tiny / off | ~0.1 |
| tiny / on | ~4.0 |
| no_typed_array / off | ~22 |
| no_typed_array / on | ~23 |
| dart_to_js / off | ~61 |
| dart_to_js / on | ~60 |
| js_to_dart / off | ~7 |
| js_to_dart / on | ~19 |

### `tiny` — healthy baseline (reset_off)

- 326 M `evaluateTiny` ops; QJS sum **constant** 5.47 MiB; dartRefs **32**.
- RSS: 167 → 185 MiB; floor after ~5 min stuck at **~185 MiB**.
- Windows 15–60 min slope ≈ **0**. This is the pass criterion for “engine reuse is fine”.

`reset_on` (8.8 M resets): QJS shrinks after warm-up, but RSS **linear +269 MiB/h** — reinit churn is not free.

### `js_to_dart` — healthy for TypedArray out (reset_off)

- 100% `jsUint8ToDart` (sizes from runner: 1 KiB / 64 KiB).
- QJS flat; bridge alloc/free **0** (path may not use the counted native alloc API the same way as dart→js).
- RSS +30 MiB then **plateau** (~194 MiB quarters flat).  
  → **JS → Dart TypedArray is not the same problem as Dart → JS.**

`reset_on`: mild climb of floor (~167 → 247); still far better than dart_to_js.

### `dart_to_js` — high churn Dart → JS

- 100% `dartUint8ToJs` (1 KiB / 64 KiB / 256 KiB; ~110 KiB avg `allocBytes/call`).
- Bridge: **allocCalls == freeCalls** (tens of millions); QJS **Δ0**.
- RSS: sawtooth (**300+** drops >5 MiB) + **rising floor** (~179 → 1073+ MiB mins per 5 min).
- reset_on does **not** fix residency (~1 GiB/h still); lower throughput.

### `no_typed_array` — linear climb without TypedArray

Even mix (~equal counts): `evaluateTiny`, `invokeCached`, `stringRoundTrip`, `mapRoundTrip`, `evaluateJsonArray`, `evaluateFullArray`, `promiseMicrotask`, `createDisposeEngine`, `runGcSample`.

- **reset_off**: RSS almost **perfectly linear** (+1108 MiB), **zero** large drops, QJS flat, bridge unused.
- **reset_on**: still linear (~+720 MiB), fewer ops.

So the problem is **not only** large TypedArray bridges. Mixed object/string/array/evaluate/createDispose churn also leaves process residency climbing while QuickJS accounting stays flat — strong signal for **Dart heap / FFI / allocator fragmentation**, not “forgot free JSValue*”.

---

## Interpretation

```text
                    ┌─────────────────────────────────────┐
                    │  Process RSS / Private_Dirty        │
                    │  (what soak plots show climbing)    │
                    └─────────────────────────────────────┘
                         ▲                ▲
           Dart + Flutter heap    glibc / arena / pages
           temporary objects      not returned to OS
                         ▲
              ┌──────────┴──────────┐
              │  Bridge copies      │  QJS live heap
              │  (alloc==free OK)   │  (flat on healthy
              │                     │   engines)
              └─────────────────────┘
```

1. **Engine bookkeeping looks sound** on this build for all 1 h cases above.
2. **Two failure modes for RSS** (not exclusive):
   - **Sawtooth + rising floor** (`dart_to_js`): GC reclaims large blobs; floor still climbs.
   - **Smooth linear** (`no_typed_array` reset_off): little visible reclaim; ~22 B/op process-level.
3. **Hard `reinitialize` / `resetOnRelease: true`** clears QJS state (malloc down) but **does not** give a free RSS win; on `tiny` it **creates** a climb.
4. Prefer **`JsResetMode.soft` for isolation** under churn; use **hard** only when you need a full native rebuild — not as a memory strategy.
5. Production risk depends on traffic shape:
   - mostly tiny evaluate / JS→Dart bytes → closer to **plateau**;
   - sustained Dart→JS large buffers or heavy mixed marshalling → plan multi‑hundred‑MiB to multi‑GiB RSS over hours.

### Optional follow-ups

- Fixed-size `dart_to_js` (1 KiB only vs 256 KiB only).
- Disable individual `no_typed_array` ops (bisect createDispose vs string vs array).
- Periodic `runGC()` + diagnostic `malloc_trim` after idle.
- Sample `/proc/self/smaps` when QJS flat but Private_Dirty rises.

---

## Update 2026-09-17 — where the growth actually lives

The earlier reading on this page (and in `doc/design/2026-09-16-web-apis-soak.md`)
was that the climb "looks like glibc allocator fragmentation". **It is not.**
`jsNativeHeapUsage` (glibc `mallinfo2`, exported as `readNativeHeapUsage()` and
now sampled into `soak_metrics.jsonl` as `nativeHeap`) settles the question:

| | start | after 150 s of `web_fetch` |
|---|---|---|
| process RSS | 151 MB | 691 MB |
| C heap arena | 4 MB | **41 MB** |
| C heap in use | 3 MB | **5 MB** |
| `malloc_trim(0)` recovered | — | **24 MB** |

The C heap is flat. Everything that grows is outside `malloc`, i.e. the **Dart
heap**. `getAllocationProfile` over the same run shows the growth is generic
async machinery plus body bytes — `_Closure`, `Context`, `_List`, `_Future`,
`_DelayedData`, `_Uint8List` — all linear in ops, none of it QuickJS.

### Which workload

Slope over the second half of a 90–150 s run, pool 32 / workers 32,
`resetOnRelease=true`:

| Profile | MB/s | B/op |
|---|---|---|
| `tiny`, `all`, `web_url`, `web_encoding`, `web_blob`, `web_streams` | ≤ 0.05 | plateau |
| `web_core` | 0.23 | 154 |
| `web_crypto` | 0.19 | 254 |
| `mixed_all` | 0.76 | 919 |
| **`web_fetch`** | **3.04** | **6655** |

`mixed_all` is ~16 % fetch ops, which accounts for almost all of its slope: the
8 h remote run that hit `RSS growth exceeded: rss=16649916416 … factor=128.0`
was a fetch problem, not an engine-lifecycle problem. Its own counters agree —
QuickJS heap byte-for-byte constant (`mallocSize` 665 KB, `objCount` 840), bridge
`allocCalls == freeCalls`, `dartRefs` 18, fds flat.

### Which part of fetch

One operation at a time (`SOAK_PROFILE=op:<opName>`, 90 s each):

| Operation | MB/s | B/op |
|---|---|---|
| **`fetchAbort`** | **5.12** | **6654** |
| `fetchStream` | 0.26 | 546 |
| `fetchJson` | 0.18 | 269 |
| `fetchGet` | 0.13 | 186 |
| `fetchAbandoned` | 0.13 | 106 |
| `fetchUpload` | 0.12 | 214 |
| `fetchRedirect` | 0.04 | 117 |

Everything except `fetchAbort` sits in the same band as a plateauing non-web
profile. **Aborting an in-flight request is the whole leak.**

Two more controls, both with no QuickJS in the process at all
(`example/test/http_control_test.dart`, same client/server shapes, an
`HttpClient` per 8 requests force-closed like an engine lease):

| Control | ops | RSS |
|---|---|---|
| read short bodies to the end (`CONTROL_MODE=read`) | 278 k | flat ~205 MB |
| stop reading a slow response, cancel the subscription (`CONTROL_MODE=cancel`) | 43 k | flat ~228 MB |
| same, but paused between chunks like the fetch host (`CONTROL_MODE=cancelpaused`) | 13 k | flat ~223 MB |
| **`HttpClientRequest.abort()` on a slow response (`CONTROL_MODE=abort`)** | **30 k** | **150 → 1206 MB** |

The three non-abort shapes plateau; the abort shape grows linearly at roughly
40 KB per request, with no QuickJS in the process. So the retention belongs to
`dart:io`'s aborted-request path on this SDK (Flutter 3.44.1 / Dart 3.10), not
to the fetch bridge and not to QuickJS. Cancelling the response body is the
cheap way to stop reading; `abort()` is not — but `abort()` is also the only way
to stop a request whose response has not arrived yet, so `AbortSignal` support
cannot simply drop it.

The harness had a second, independent bug in the same operation: the in-process
`/slow` endpoint kept writing to a peer that had gone away. A write to an
aborted socket neither fails nor completes, so the handler parked forever and
every aborted request retained its response graph — 6682 live handlers after
10 k requests. `_startSoakServer` now watches `response.done` and bounds
`flush()`/`close()`, which keeps live handlers bounded.

**Implication for callers (pre-2.2.1+):** On 1.5.0, `AbortController` on `fetch`
triggered `HttpClientRequest.abort()` even after response headers had arrived,
retaining ~40 KB per aborted request in `dart:io`.
> **Resolved in 2.2.1+ (`caa8656`).** `_HttpClientFetchHandler` now tracks
> `headersReceived` after `await httpRequest.close()` and cancels the response
> body `StreamSubscription` instead of calling `httpRequest.abort()` once
> response headers have arrived; see
> [Update 2026-12 (2.2.1+)](#update-2026-12-221--fetchabort-rss-leak-eliminated--v221-hot-path-verification).

### Re-running the attribution

```bash
cd example
# one operation at a time (SOAK_PROFILE=op:<opName>)
flutter test test/soak_stress_test.dart --timeout none \
  --dart-define=SOAK_PROFILE=op:fetchStream --dart-define=SOAK_DURATION_SEC=150 \
  --dart-define=SOAK_POOL_SIZE=32 --dart-define=SOAK_WORKERS=32

# Dart heap by class: start the run paused, then attach
flutter test test/soak_stress_test.dart --timeout none --start-paused ... &
dart run tool/heap_profile.dart <printed VM service URI> 8
dart run tool/heap_histogram.dart <printed VM service URI> 120
```

Read `nativeHeap.arena` / `nativeHeap.inUse` in `soak_metrics.jsonl` first: if
they are flat while `rss` climbs, do not go looking in QuickJS or in the
allocator.

## Update 2026-09-19 — the non-fetch climb was the event-loop port

`profile=all` (no Web APIs, so no fetch) still grew linearly at ~28 B/op on
`75f5289`: 172 → 947 MB in 1 h, with the QuickJS heap, C heap, bridge, fds and
`dartRefs` all flat.

**Cause.** `jsCall` posted `#call` to the runtime's `ReceivePort` on every call,
without the `eventLoopActive` check `jsEval` already had. Only `dispatch()`
listens to that port, and pooled engines never run it. An unlistened
`ReceivePort` buffers each message as a `_DelayedData` (32 B) in its
`_PendingEvents` queue. The port is created once per engine and closed only in
`dispose()` (resets do not recreate it), so the queue grows for the life of the
engine, which for a pool is the life of the process. `JSInvokable.invoke`,
`evaluateJson` (it calls `JSON.stringify` through `jsCall`) and `callFunction`
all go through `jsCall`; the `all` mix averages ~0.7 calls per op.

**A/B** (same tree, only the guard toggled; `all`, `web=none`, pool 32 / workers
32, heap snapshot at 120 s):

| | guard removed (= `75f5289`) | guard (`9634345`) |
|---|---|---|
| `_DelayedData` on the Dart heap | **417 543, 13.4 MB** | none |
| `_PendingEvents` | 36 (≈ one per engine) | 5 |
| RSS slope, 20–115 s | 36.5 B/op | 11.4 B/op (warm-up, see below) |

417 543 messages over ~600 k ops × 32 B ≈ 22 B/op, which matches the 25 B/op gap.

**1 h confirmation** (`9634345`, same config, `SOAK_MAX_RSS_GROWTH=0`):

| | `75f5289` | `9634345` |
|---|---|---|
| ops / errors | 25.9 M / 0 | 18.9 M / 0 |
| RSS at 300 s → 3500 s | 263 → 870 MB | 207 → 209 MB |
| slope 300–1800 s | 655 MB/h, 26.1 B/op | 2.2 MB/h, 0.13 B/op |
| slope 1800–3500 s | 707 MB/h, 29.4 B/op | 3.2 MB/h, 0.17 B/op |
| end RSS / peak | 947 / 947 MB | 205 / 220 MB |

After ~5 min of warm-up RSS stays in a 203–211 MB band for the rest of the hour.

**What this means for the 2026-07 matrix.** Its pattern fits the same cause:
`tiny` (evaluate only, which goes through the guarded `jsEval`) and
`js_to_dart` plateaued, while `dart_to_js` and `no_typed_array`, which call JS
functions, climbed 1.1–1.4 GiB/h. The "fragmentation / pages not returned"
reading there was wrong for those profiles; the re-runs below no longer climb.

Regression test: `example/test/event_loop_port_test.dart` makes 1000 calls
with no `dispatch()` running and asserts nothing is waiting on `port` (it
sees 1001 messages with the guard removed).

### Re-run 2026-09-19 (1.5.0)

Same harness (pool 32 / workers 32, `web=none`, 10 min each, run back to back
under a user systemd unit on one Linux x64 host, debug build). `75f5289` and
`87a7363` (1.5.0) load the same native library; only the Dart code differs.
Slopes are least-squares fits of RSS after the first 300 s.

| Profile | reset | tree | ops/s | RSS at 300 s → end | slope | errors |
|---|---|---|---|---|---|---|
| `all` | on | `75f5289` | 5127 | 244 → 307 MB | 573 MB/h, **31 B/op** | 0 |
| `all` | on | 1.5.0 | 5348 | 208 → 222 MB | 37 MB/h, 1.9 B/op | 0 |
| `no_typed_array` | off | 1.5.0 | 6733 | 206 → 212 MB | 99 MB/h, 4.1 B/op | 0 |
| `no_typed_array` | on | 1.5.0 | 5451 | 204 → 208 MB | 51 MB/h, 2.6 B/op | 0 |
| `dart_to_js` | off | 1.5.0 | 13069 | 220 → 212 MB | 18 MB/h, 0.4 B/op | 0 |
| `tiny` | on | 1.5.0 | 21423 | 197 → 200 MB | 44 MB/h, 0.6 B/op | 0 |

- `no_typed_array` and `dart_to_js` climbed 1.1–1.4 GiB/h in 2026-07
  (≈ 190–230 MB per 10 min). On 1.5.0 they end within 10 MB of their 300 s
  value. The remaining slopes are warm-up over a 10 min window; the 1 h `all`
  run above settled at 2–3 MB/h after ~5 min. 10 min cannot rule out a slow
  drift; run 1 h before relying on a flat line for a specific profile.
- `resetOnRelease` (hard reset) no longer raises RSS (`tiny` +3 MB,
  `no_typed_array` 208 vs 212 MB without it), but it still costs throughput:
  −19 % on `no_typed_array`. The 2026-07 `tiny` + reset growth (+269 MiB/h)
  predates 1.2.2, which stopped allocating a class id per context on every
  rebuild; that is the likely cause, not re-verified here.
- The C heap arena stays at 14–27 MB in every run.

The "Executive summary" and "Results matrix" sections above describe the
pre-1.5.0 state; read them as history.

---

## Update 2026-12 (2.2.1+) — `fetchAbort` RSS leak eliminated & v2.2.1+ hot-path verification

### Root cause and fix for `fetchAbort`

In the 2026-09-17 attribution above, `op:fetchAbort` grew at **5.12 MB/s** (~40 KB retained per aborted request in `dart:io`), whereas cancelling the response body subscription (`CONTROL_MODE=cancel` / `cancelpaused`) plateaued cleanly at ~223–228 MB.

Inspection of `lib/src/web/src/fetch_host.dart` (`_HttpClientFetchHandler.call`) showed why:

1. **Unconditional `httpRequest.abort()` after response headers arrived**: `request.onAbort.then((_) => httpRequest.abort())` remained armed after `final response = await httpRequest.close()` had already resolved. Because `op:fetchAbort` aborts 5–24 ms into a streaming `/slow` response (after response headers are already delivered), `_FetchHost` was calling `HttpClientRequest.abort()` instead of simply cancelling the active `HttpClientResponse` stream subscription.
2. **Unbounded `drain<void>()` and redirect hop pinning**: Discarded redirect or post-abort bodies called `response.body.drain<void>()` (downloading unread bytes instead of cancelling the subscription), and multi-hop redirects accumulated `onAbort` closures across prior hops.

**Fix (`caa8656`)**:

- `_HttpClientFetchHandler` now marks `headersReceived = true` immediately when `await httpRequest.close()` completes and uses a per-hop abort listener detached in `finally`. If `AbortSignal` fires *before* response headers arrive (during DNS/TCP connect or request body upload), `httpRequest.abort()` still aborts the in-flight connection immediately; once response headers have arrived, the abort listener returns without calling `httpRequest.abort()`, letting `_FetchHost` cancel the response `StreamSubscription` cleanly.
- Non-delivered response bodies (post-abort, `redirect: 'error'`, redirect hop bodies, `maxRedirects` exceeded) now cancel immediately via `_discardBody` (`listen` + `cancel()`) rather than `drain<void>()`.

### Verification matrix (60 s active + 15 s cooldown, Linux x64 debug build)

Harness: `poolSize=4`, `workers=16`, `opsPerBurst=8`, `SOAK_DURATION_SEC=60`, `SOAK_COOLDOWN_SEC=15`, native debug library built at `584ca57` (`flutter test test/soak_stress_test.dart`).

| Workload | Reset mode | Ops (60 s) | Ops/s | Errors | Baseline RSS | RSS @ 30 s | Peak RSS | Post-cooldown RSS | `nativeHeap` (`arena` / `inUse`) | Σ QJS `mallocSize` | `dartRefs` (4 engines) | FDs (end / base) | Bridge (`alloc == free`) |
|----------|------------|-----------:|------:|-------:|-------------:|-----------:|---------:|------------------:|---------------------------------:|-------------------:|-----------------------:|-----------------:|-------------------------:|
| `op:fetchAbort` (`SOAK_FETCH_STUB=1`) | `hard` | 14,464 | 241.1 | 0 | 124.33 MiB | 185.89 MiB | 195.84 MiB | **193.29 MiB** | 8.32 / 5.49 MiB | 2,644.6 KiB | `[18, 18, 18, 18]` | 91 / 91 | 0 / 0 |
| `op:fetchAbort` (live loopback `HttpClient`) | `hard` | 13,461 | 224.3 | 0 | 126.10 MiB | 232.75 MiB | 246.41 MiB | **236.04 MiB** | 13.64 / 5.99 MiB | 2,644.6 KiB | `[18, 18, 18, 18]` | 91 / 92 | 0 / 0 |
| `mixed_all` (core + Web L0/L1/L2 live HTTP) | `soft` | 51,001 | 850.0 | 0 | 126.49 MiB | 230.61 MiB | 240.41 MiB | **228.99 MiB** | 19.56 / 7.27 MiB | 2,644.7 KiB | `[18, 18, 18, 18]` | 91 / 92 | 22,729 / 22,729 |
| `isolate_churn` (`JsIsolateRuntime` + 32 KiB IPC + `webApis`) | `hard` | 38,697 | 645.0 | 0 | 124.34 MiB | 235.72 MiB | 246.59 MiB | **233.95 MiB** | 46.02 / 6.54 MiB | 1,038.2 KiB | `[7, 7, 7, 7]` | 91 / 91 | 38,697 / 38,697 |
| `v2_all` (all five v2.2.1+ hot paths) | `hard` | 156,942 | 2,615.7 | 0 | 124.54 MiB | 222.44 MiB | 230.13 MiB | **226.21 MiB** | 28.93 / 5.50 MiB | 1,038.7 KiB | `[7, 7, 7, 7]` | 91 / 91 | 12,347 / 12,347 |

Key observations:

1. **`fetchAbort` 5.12 MB/s leak is eliminated**: On the pre-fix code, 13,461 live `fetchAbort` operations retained ~538 MB above baseline (~665+ MB total RSS). With the `headersReceived` guard, live `op:fetchAbort` peaks at **246.41 MiB** and settles to **236.04 MiB** after cooldown (just +3.29 MiB above its 30 s warm-up mark), while all in-flight loopback sockets close cleanly back to baseline (**91 vs 92 FDs**). The stubbed control (`SOAK_FETCH_STUB=1`, 14,464 ops) settles at **193.29 MiB** with **91 / 91 FDs**.
2. **`mixed_all` under `JsResetMode.soft` plateaus cleanly**: Across 51,001 mixed operations (including 5,905 live `fetch` requests — 847 `fetchAbort` and 808 `fetchAbandoned` — and 28.0 MB of streamed payload), post-cooldown RSS (**228.99 MiB**) drops *below* the 30 s sample (**230.61 MiB**), with `allocCalls == freeCalls == 22,729` and zero FD growth (**91 / 92**).
3. **`JsIsolateRuntime` lifecycle & precompiled Web APIs (`isolate_churn`)**: 38,697 full worker isolate spawn / `eval` / periodic `close()`+reopen / `dispose()` cycles (seeding precompiled `JsWebApis.standard()` bytecode and transferring 32 KiB `Uint8List` + non-zero-offset `Float64List` views zero-copy in both directions) complete at **645.0 isolate lifecycles/s** with 0 errors, post-cooldown RSS **233.95 MiB** (below the 30 s mark of 235.72 MiB), `nativeHeap.inUse` flat at **6.54 MiB** (confirming `releaseIsolateNativeScratch()` frees per-isolate native buffers on exit), and **91 / 91 FDs**.
4. **Combined v2.2.1+ hot paths (`v2_all`)**: 156,942 operations (`37,417` `hostCallbacks`, `37,755` `wireNested`, `34,943` `evalCacheChurn`, `34,480` `vmHot`, and `12,347` `isolateChurn`) sustain **2,615.7 ops/s** with 0 errors, flat `nativeHeap.inUse` (**5.50 MiB**), `dartRefs` at **7** per idle engine, and post-cooldown RSS at **226.21 MiB**.

---

## Test instructions

Use **Flutter’s test harness** (plugin native library). Do **not** use bare `dart run` for these FFI plugin tests.

### Prerequisites

```bash
cd /path/to/flutter_qjs_next
cd example && flutter pub get && cd ..
```

Linux desktop assumed for RSS / `/proc` metrics.

### Quick smoke (~30 s)

```bash
cd example
flutter test test/soak_stress_test.dart
```

`soak_stress_test.dart` is tagged `@Tags(['soak'])` and defaults to an auto-cleaned temporary dump directory under `Directory.systemTemp` when `SOAK_DUMP_DIR` is omitted, so running the smoke test never dirties the git working tree.

### Reproduce the local matrix

```bash
# Legacy 1 h matrix — matches soak_profiles/
scripts/run-soak-ab.sh \
  --full-test \
  --profiles tiny,no_typed_array,dart_to_js \
  --duration 3600 \
  --rss-factor 128 \
  --output /tmp/soak_profiles

# v2.2.1+ & Web API verification with soft reset and cooldown
scripts/run-soak-ab.sh \
  --full-test \
  --profiles mixed_all,v2_all,isolate_churn \
  --reset-mode soft \
  --duration 300 \
  --cooldown 30 \
  --rss-factor 128 \
  --output /tmp/soak_v2_verify
```

### Single profile A/B

```bash
scripts/run-soak-ab.sh --profile tiny --duration 3600 --rss-factor 128 --output /tmp/soak_tiny --plot
scripts/run-soak-ab.sh --profile v2_all --reset-mode ab --duration 600 --cooldown 30 --output /tmp/soak_v2_ab --plot
```

Profiles:
- Core / legacy: `all`, `tiny`, `no_typed_array`, `dart_to_js`, `js_to_dart`, `typed_array`
- v2.2.1+ hot paths: `host_callbacks`, `wire_nested`, `eval_cache_churn`, `vm_hot`, `isolate_churn`, `v2_all`
- Web APIs: `web_core`, `web_url`, `web_encoding`, `web_blob`, `web_streams`, `web_crypto`, `web_fetch`, `web_all`, `mixed_all`
- Single op: `op:<opName>` (e.g. `op:fetchAbort`, `op:isolateChurn`)

### Plot existing dumps

```bash
scripts/run-soak-ab.sh --plot-only /tmp/soak_v2_verify
# or
python3 scripts/plot-soak-metrics.py --root /tmp/soak_v2_verify --output /tmp/soak_v2_verify/report
python3 scripts/plot-soak-metrics.py path/to/soak_metrics.jsonl -o report.html
```

Open `…/report/index.html` (Chart.js CDN). Reports plot RSS/PSS, C heap (`nativeHeap.arena` / `inUse` / `free` / `mmapped`), open `fds`, throughput, Web `fetchOps` / `fetchBytes`, QJS heap, pool stats, bridge counters, and op/bridge heatmaps.

### Common flags

| Flag | Meaning |
|------|---------|
| `--profile NAME` / `--profiles CSV` | Single profile or comma-separated matrix list |
| `--reset-mode MODE` | `none`, `soft`, `hard`, or `ab` (`none` vs `hard`, default) |
| `--duration SEC` | Per case active wall time |
| `--cooldown SEC` | Post-load GC / socket drain cooldown window (`SOAK_COOLDOWN_SEC`) |
| `--fetch-stub` | Serve `fetch` from an in-process stub (`SOAK_FETCH_STUB=1`) |
| `--rss-factor N` | RSS limit / stop heuristic factor (128 used for 1 h runs) |
| `--output DIR` | Artifact root |
| `--plot` / `--no-plot` | HTML reports |
| `--full-test` | Multi-profile matrix (plot on by default) |

See `scripts/run-soak-ab.sh --help` and each run’s `config.txt`.

### What to check after a run

1. `summary.tsv` — all `exit_status=0`.
2. Last sample of each `**/soak_metrics.jsonl`:
   - `errors == 0`
   - when used: `bridge.allocCalls == bridge.freeCalls`
   - `nativeHeap.inUse` and `fds` flat after cooldown
   - Σ `engines[].qjs.mallocSize` and `dartRefs` not unbounded vs time
3. RSS: baseline / 30 s+ warm-up / peak / post-cooldown; late-window slope (HTML report or JSONL script).
4. Compare `resetMode` (`none` vs `soft` vs `hard`) for the same profile.

### Regression heuristics

| Check | Pass if |
|-------|---------|
| Correctness | `errors=0`, exit 0 |
| Bridge | `allocCalls == freeCalls` across TypedArray / isolate paths |
| Native & FDs | `nativeHeap.inUse` bounded; post-cooldown `fds` returns to baseline |
| QJS & handles | Σ `mallocSize` and `dartRefs` stable on idle engines |
| RSS baseline | **`tiny` + reset_off**, **`mixed_all` + soft**, and **`v2_all`**: plateau after warm-up; post-cooldown RSS near warm-up floor |

Do **not** fail a build on absolute `dart_to_js` RSS alone without QJS/bridge/`nativeHeap` context — host allocator and Dart GC timing differ.

### Short unit / bridge tests

```bash
cd example
flutter test test/bridge_diagnostics_test.dart
flutter test test/bridge_counter_benchmark_test.dart
flutter test test/leak_and_stress_test.dart
flutter test test/typed_array_test.dart
```

---

## Changelog of this analysis

| Date (UTC) | Dataset | Note |
|------------|---------|------|
| 2026-07-22 | `soak_profiles_postfix` | Intermediate; tiny/reset_off healthy |
| 2026-07-22 | `20260722T080602Z` | 1 h dart_to_js A/B; sawtooth + rising floor |
| 2026-07-22 | **`soak_profiles/`** | Full 1 h tiny / no_typed_array / dart_to_js; **no_typed_array linear without TA** |
| 2026-07-22 | **`20260722T114650Z/`** | Full 1 h js_to_dart; **reset_off plateaus** |
| 2026-09-17 | `profile=all`, `web_fetch`, `op:<name>` | C heap flat; fetch growth traced to `dart:io` `HttpClientRequest.abort()` (see Update 2026-09-17) |
| 2026-09-19 | `profile=all` 1 h, `75f5289` vs `9634345` + 150 s A/B with heap snapshot | Non-fetch climb was `jsCall` queueing on the unlistened event-loop port; fixed, plateaus at ~207 MB |
| 2026-09-19 | 10 min each on 1.5.0: `all` (A/B vs `75f5289`), `no_typed_array` ±reset, `dart_to_js`, `tiny` + reset | 2026-07 climbs gone; hard reset costs throughput, not RSS (see Re-run 2026-09-19) |
| 2026-12-26 | 2.2.1+ (`584ca57`): `op:fetchAbort` (stub & live HTTP), `mixed_all` (`soft`), `isolate_churn`, `v2_all` (60 s + 15 s cooldown) | Guarding `HttpClientRequest.abort()` after response headers arrive eliminates the 5.12 MB/s `fetchAbort` leak; new v2.2.1+ bridge/VM/isolate hot-path profiles plateau with 0 errors and 0 FD/native leaks |
