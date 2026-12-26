/*
 * @Description:
 * @Author: ekibun
 * @Date: 2020-09-06 18:32:45
 * @LastEditors: ekibun
 * @LastEditTime: 2020-12-02 11:11:42
 */
#include "ffi.h"
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstddef>
#include <cstdint>
#include <functional>
#include <future>
#include <mutex>
#include <new>
#include <stdlib.h>
#include <string>
#include <string.h>
#include <time.h>
#include <vector>

#if defined(__linux__) || defined(__GLIBC__) || defined(__ANDROID__) || defined(_WIN32)
#include <malloc.h>
#endif
#if defined(__ANDROID__)
#include <dlfcn.h>
#endif
#if defined(__APPLE__)
#include <malloc/malloc.h>
#endif

#if defined(_WIN32)
#include <windows.h>
#endif

#if defined(__APPLE__)
#define QJS_MALLOC_OVERHEAD 0
#else
#define QJS_MALLOC_OVERHEAD 8
#endif

struct RuntimeMetrics {
  std::atomic<int64_t> malloc_bytes{0};
  std::atomic<int64_t> malloc_limit{0};
  std::atomic<int64_t> peak_malloc_bytes{0};
  std::atomic<int64_t> malloc_count{0};
  std::atomic<int64_t> external_owned_bytes{0};
  std::atomic<int64_t> peak_external_owned_bytes{0};
  std::atomic<int64_t> cpu_time_us{0};
  std::atomic<int64_t> active_wall_time_us{0};
  std::atomic<int64_t> eval_count{0};
  std::atomic<int64_t> interrupt_poll_count{0};

  void record_alloc_state(size_t size, size_t count) {
    int64_t cur = static_cast<int64_t>(size);
    malloc_bytes.store(cur, std::memory_order_relaxed);
    malloc_count.store(static_cast<int64_t>(count), std::memory_order_relaxed);
    int64_t peak = peak_malloc_bytes.load(std::memory_order_relaxed);
    if (cur > peak)
      peak_malloc_bytes.store(cur, std::memory_order_relaxed);
  }

  void record_free_state(size_t size, size_t count) {
    malloc_bytes.store(static_cast<int64_t>(size), std::memory_order_relaxed);
    malloc_count.store(static_cast<int64_t>(count), std::memory_order_relaxed);
  }

  void set_limit(size_t limit) {
    int64_t normalized = (limit == SIZE_MAX) ? 0 : static_cast<int64_t>(limit);
    malloc_limit.store(normalized, std::memory_order_relaxed);
  }

  /* Single-writer (JS runtime thread) relaxed updates; cross-thread readers
     load relaxed snapshots. */
  void add_external(int64_t delta) {
    int64_t cur = external_owned_bytes.load(std::memory_order_relaxed) + delta;
    if (cur < 0)
      cur = 0;
    external_owned_bytes.store(cur, std::memory_order_relaxed);
    int64_t peak = peak_external_owned_bytes.load(std::memory_order_relaxed);
    if (cur > peak)
      peak_external_owned_bytes.store(cur, std::memory_order_relaxed);
  }

  void sub_external(int64_t delta) {
    int64_t cur = external_owned_bytes.load(std::memory_order_relaxed) - delta;
    if (cur < 0)
      cur = 0;
    external_owned_bytes.store(cur, std::memory_order_relaxed);
  }

  void add_cpu_us(int64_t delta) {
    if (delta > 0) {
      int64_t cur = cpu_time_us.load(std::memory_order_relaxed) + delta;
      cpu_time_us.store(cur, std::memory_order_relaxed);
    }
  }

  void add_wall_us(int64_t delta) {
    if (delta > 0) {
      int64_t cur = active_wall_time_us.load(std::memory_order_relaxed) + delta;
      active_wall_time_us.store(cur, std::memory_order_relaxed);
    }
  }

  void inc_eval_count() {
    eval_count.store(eval_count.load(std::memory_order_relaxed) + 1,
                     std::memory_order_relaxed);
  }

  void inc_poll_count() {
    interrupt_poll_count.store(
        interrupt_poll_count.load(std::memory_order_relaxed) + 1,
        std::memory_order_relaxed);
  }

  void copy_from(const RuntimeMetrics &src) {
    malloc_bytes.store(src.malloc_bytes.load(std::memory_order_relaxed),
                       std::memory_order_relaxed);
    malloc_limit.store(src.malloc_limit.load(std::memory_order_relaxed),
                       std::memory_order_relaxed);
    peak_malloc_bytes.store(
        src.peak_malloc_bytes.load(std::memory_order_relaxed),
        std::memory_order_relaxed);
    malloc_count.store(src.malloc_count.load(std::memory_order_relaxed),
                       std::memory_order_relaxed);
    external_owned_bytes.store(
        src.external_owned_bytes.load(std::memory_order_relaxed),
        std::memory_order_relaxed);
    peak_external_owned_bytes.store(
        src.peak_external_owned_bytes.load(std::memory_order_relaxed),
        std::memory_order_relaxed);
    cpu_time_us.store(src.cpu_time_us.load(std::memory_order_relaxed),
                      std::memory_order_relaxed);
    active_wall_time_us.store(
        src.active_wall_time_us.load(std::memory_order_relaxed),
        std::memory_order_relaxed);
    eval_count.store(src.eval_count.load(std::memory_order_relaxed),
                     std::memory_order_relaxed);
    interrupt_poll_count.store(
        src.interrupt_poll_count.load(std::memory_order_relaxed),
        std::memory_order_relaxed);
  }
};

struct RuntimeAllocTracker {
  RuntimeMetrics local;
  RuntimeMetrics *active{&local}; /* &local or &handle->metrics when attached */

  void attach(RuntimeMetrics *mirror) {
    if (!mirror || active == mirror)
      return;
    mirror->copy_from(*active);
    active = mirror;
  }

  void detach() {
    if (active != &local) {
      local.copy_from(*active);
      active = &local;
    }
  }

  void record_alloc_state(size_t size, size_t count) {
    active->record_alloc_state(size, count);
  }

  void record_free_state(size_t size, size_t count) {
    active->record_free_state(size, count);
  }

  void set_limit(size_t limit) {
    active->set_limit(limit);
  }

  void add_external(int64_t delta) {
    active->add_external(delta);
  }

  void sub_external(int64_t delta) {
    active->sub_external(delta);
  }

  void add_cpu_us(int64_t delta) {
    active->add_cpu_us(delta);
  }

  void add_wall_us(int64_t delta) {
    active->add_wall_us(delta);
  }

  void inc_eval_count() {
    active->inc_eval_count();
  }

  void inc_poll_count() {
    active->inc_poll_count();
  }
};

struct JSInterruptHandle {
  std::mutex mu;
  std::atomic<int32_t> fast_stop{0}; /* non-zero if cancel/triggered/expired */
  int32_t cancel_requested{0};
  int32_t triggered_reason{0};
  int64_t deadline_us{0};
  int64_t budget_us{0};
  int64_t budget_used_us{0};
  int64_t active_since_us{0};
  int64_t wall_active_since_us{0};
  uint64_t budget_generation{0};
  bool active{false};
  /* Pad across a full 64-byte cache line to separate worker-thread allocation
     counters from host-polled interrupt state (mu / fast_stop) without
     requiring C++17 over-aligned operator new on older Apple/Android ABIs. */
  uint8_t cache_line_pad[64]{};
  RuntimeMetrics metrics;
};

struct JSModuleSlot {
  std::mutex mu;
  std::condition_variable cv;
  int ref_count{2}; /* 1 worker + 1 host */
  int32_t state{0}; /* 0=pending, 1=resolved, 2=rejected, 3=aborted */
  char *source{nullptr};
};

extern "C"
{

  static std::atomic<uint64_t> bridge_alloc_calls{0};
  static std::atomic<uint64_t> bridge_alloc_bytes{0};
  static std::atomic<uint64_t> bridge_free_calls{0};
  static std::atomic<uint64_t> bridge_memcpy_calls{0};
  static std::atomic<uint64_t> bridge_memcpy_bytes{0};
  static std::atomic<uint64_t> bridge_copy_calls{0};
  static std::atomic<uint64_t> bridge_copy_bytes{0};
  static std::atomic<uint64_t> bridge_owned_typed_array_calls{0};
  static std::atomic<uint64_t> bridge_typed_array_data_calls{0};

  DLLEXPORT void jsBridgeStatsReset(void)
  {
    bridge_alloc_calls.store(0, std::memory_order_relaxed);
    bridge_alloc_bytes.store(0, std::memory_order_relaxed);
    bridge_free_calls.store(0, std::memory_order_relaxed);
    bridge_memcpy_calls.store(0, std::memory_order_relaxed);
    bridge_memcpy_bytes.store(0, std::memory_order_relaxed);
    bridge_copy_calls.store(0, std::memory_order_relaxed);
    bridge_copy_bytes.store(0, std::memory_order_relaxed);
    bridge_owned_typed_array_calls.store(0, std::memory_order_relaxed);
    bridge_typed_array_data_calls.store(0, std::memory_order_relaxed);
  }

  DLLEXPORT uint64_t jsBridgeStatsAllocCalls(void) { return bridge_alloc_calls.load(std::memory_order_relaxed); }
  DLLEXPORT uint64_t jsBridgeStatsAllocBytes(void) { return bridge_alloc_bytes.load(std::memory_order_relaxed); }
  DLLEXPORT uint64_t jsBridgeStatsFreeCalls(void) { return bridge_free_calls.load(std::memory_order_relaxed); }
  DLLEXPORT uint64_t jsBridgeStatsMemcpyCalls(void) { return bridge_memcpy_calls.load(std::memory_order_relaxed); }
  DLLEXPORT uint64_t jsBridgeStatsMemcpyBytes(void) { return bridge_memcpy_bytes.load(std::memory_order_relaxed); }
  DLLEXPORT void jsBridgeStatsRecordCopy(size_t len)
  {
    bridge_copy_calls.fetch_add(1, std::memory_order_relaxed);
    bridge_copy_bytes.fetch_add(len, std::memory_order_relaxed);
  }
  DLLEXPORT uint64_t jsBridgeStatsCopyCalls(void) { return bridge_copy_calls.load(std::memory_order_relaxed); }
  DLLEXPORT uint64_t jsBridgeStatsCopyBytes(void) { return bridge_copy_bytes.load(std::memory_order_relaxed); }
  DLLEXPORT uint64_t jsBridgeStatsOwnedTypedArrayCalls(void) { return bridge_owned_typed_array_calls.load(std::memory_order_relaxed); }
  DLLEXPORT uint64_t jsBridgeStatsTypedArrayDataCalls(void) { return bridge_typed_array_data_calls.load(std::memory_order_relaxed); }

  /* High-resolution monotonic wall-clock in microseconds (all platforms,
     including Windows via QueryPerformanceCounter-backed steady_clock). */
  static int64_t js_monotonic_us(void)
  {
    using namespace std::chrono;
    int64_t us = duration_cast<microseconds>(
                     steady_clock::now().time_since_epoch())
                     .count();
    return us > 0 ? us : 1;
  }

  /* Current OS thread CPU time in microseconds (excludes sleeping/idle waits). */
  static int64_t js_thread_cpu_us(void)
  {
#if defined(_WIN32)
    FILETIME creation, exit, kernel, user;
    if (GetThreadTimes(GetCurrentThread(), &creation, &exit, &kernel, &user)) {
      uint64_t k = (static_cast<uint64_t>(kernel.dwHighDateTime) << 32) |
                   kernel.dwLowDateTime;
      uint64_t u = (static_cast<uint64_t>(user.dwHighDateTime) << 32) |
                   user.dwLowDateTime;
      return static_cast<int64_t>((k + u) / 10);
    }
    return 0;
#elif defined(CLOCK_THREAD_CPUTIME_ID)
    struct timespec ts;
    if (clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts) == 0) {
      return static_cast<int64_t>(ts.tv_sec) * 1000000 + ts.tv_nsec / 1000;
    }
    return 0;
#else
    return 0;
#endif
  }

  static inline JSValue *js_box_value(JSContext *ctx, JSValue v)
  {
    JSValue *p = new (std::nothrow) JSValue(v);
    if (!p && ctx) {
      JS_FreeValue(ctx, v);
      JS_ThrowOutOfMemory(ctx);
    }
    return p;
  }

  static inline JSValue *js_box_value_rt(JSRuntime *rt, JSValue v)
  {
    JSValue *p = new (std::nothrow) JSValue(v);
    if (!p && rt)
      JS_FreeValueRT(rt, v);
    return p;
  }

  DLLEXPORT JSValue *jsThrow(JSContext *ctx, JSValue *obj)
  {
    return js_box_value(ctx, JS_Throw(ctx, JS_DupValue(ctx, *obj)));
  }

  DLLEXPORT JSValue *jsEXCEPTION()
  {
    return new (std::nothrow) JSValue(JS_EXCEPTION);
  }

  DLLEXPORT JSValue *jsUNDEFINED()
  {
    return new (std::nothrow) JSValue(JS_UNDEFINED);
  }

  DLLEXPORT JSValue *jsNULL()
  {
    return new (std::nothrow) JSValue(JS_NULL);
  }

  DLLEXPORT void jsSecureZero(void *ptr, size_t len)
  {
    if (!ptr || len == 0)
      return;
#if defined(_WIN32)
    SecureZeroMemory(ptr, len);
#elif defined(__GNUC__) || defined(__clang__)
    /* memset runs at full store bandwidth; the empty asm that takes ptr as an
       input and clobbers memory makes the zeroed bytes observable, so the
       compiler cannot elide the store as dead (same idiom as glibc's
       explicit_bzero, but available on Android API 21). */
    memset(ptr, 0, len);
    __asm__ __volatile__("" : : "r"(ptr) : "memory");
#else
    /* Volatile stores work on every supported compiler without a dependency
       on newer libc explicit_bzero implementations. */
    volatile uint8_t *bytes = static_cast<volatile uint8_t *>(ptr);
    while (len-- != 0)
      *bytes++ = 0;
    std::atomic_signal_fence(std::memory_order_seq_cst);
#endif
  }

  static size_t js_tracked_malloc_usable_size(const void *ptr)
  {
    if (!ptr)
      return 0;
#if defined(__APPLE__)
    return malloc_size(ptr);
#elif defined(_WIN32)
    return _msize(const_cast<void *>(ptr));
#elif defined(__EMSCRIPTEN__)
    return 0;
#else
    return malloc_usable_size(const_cast<void *>(ptr));
#endif
  }

  /* ---- Tiered native buffer recycle pool (external + raw large blocks) ---- */
  struct alignas(16) ExtBufHeader {
    size_t cap;
    size_t pad;
  };

  struct ExtBufPoolEntry {
    void *ptr;    /* ExtBufHeader* when !is_raw; raw malloc ptr when is_raw */
    size_t cap;
    bool is_raw;
  };

  static constexpr size_t kExtPoolMaxEntries = 32;
  static constexpr size_t kExtPoolMaxBlockBytes = 2 * 1024 * 1024;
  static constexpr size_t kExtPoolMaxTotalBytes = 16 * 1024 * 1024;
  static constexpr size_t kExtPoolLargeMaxBytes = 16 * 1024 * 1024;
  /* Raw QuickJS large blocks (>= 64 KiB) share the same bounded pool budget so
     stolen / freed ArrayBuffers recycle warm already-mapped pages instead of
     hitting kernel mmap / munmap / zero-page faults on every allocation. The
     +64 KiB slack absorbs OS page rounding (4 KiB / 16 KiB / 64 KiB pages)
     plus sizeof(JSMallocLargeBlockHeader). */
  static constexpr size_t kRawPoolMinBlockBytes = 64 * 1024;
  static constexpr size_t kRawPoolMaxBlockBytes = kExtPoolMaxBlockBytes + 64 * 1024;
  static constexpr size_t kRawPoolLargeMaxBytes = kExtPoolLargeMaxBytes + 64 * 1024;
  static constexpr int64_t kExtPoolLargeIdleUs = 2000000; /* 2 seconds */

  /* Immortal heap-allocated mutex so process-exit static destruction cannot
     destroy the lock while Dart NativeFinalizer threads are still running. */
  static std::mutex &g_ext_pool_mu = *new std::mutex();
  static ExtBufPoolEntry g_ext_pool[kExtPoolMaxEntries];
  static size_t g_ext_pool_count = 0;
  static size_t g_ext_pool_bytes = 0;
  static void *g_ext_large_ptr = nullptr;
  static size_t g_ext_large_cap = 0;
  static bool g_ext_large_is_raw = false;
  static int64_t g_ext_large_returned_us = 0;
  static std::atomic<bool> g_ext_pool_alive{true};
  static std::atomic<bool> g_ext_large_present{false};
  static std::atomic<size_t> g_ext_pool_count_approx{0};

  static bool js_ext_buf_pool_drain_large()
  {
    if (!g_ext_pool_alive.load(std::memory_order_acquire) ||
        !g_ext_large_present.load(std::memory_order_relaxed))
      return false;
    void *large = nullptr;
    {
      std::lock_guard<std::mutex> lock(g_ext_pool_mu);
      large = g_ext_large_ptr;
      g_ext_large_ptr = nullptr;
      g_ext_large_cap = 0;
      g_ext_large_is_raw = false;
      g_ext_large_returned_us = 0;
      g_ext_large_present.store(false, std::memory_order_relaxed);
    }
    if (large) {
      free(large);
      return true;
    }
    return false;
  }

  static bool js_ext_buf_pool_drain_impl(bool shutdown)
  {
    if (!g_ext_pool_alive.load(std::memory_order_acquire))
      return false;
    void *to_free[kExtPoolMaxEntries];
    void *large = nullptr;
    size_t n = 0;
    {
      std::lock_guard<std::mutex> lock(g_ext_pool_mu);
      if (shutdown)
        g_ext_pool_alive.store(false, std::memory_order_release);
      n = g_ext_pool_count;
      for (size_t i = 0; i < n; ++i)
        to_free[i] = g_ext_pool[i].ptr;
      g_ext_pool_count = 0;
      g_ext_pool_bytes = 0;
      g_ext_pool_count_approx.store(0, std::memory_order_relaxed);
      large = g_ext_large_ptr;
      g_ext_large_ptr = nullptr;
      g_ext_large_cap = 0;
      g_ext_large_is_raw = false;
      g_ext_large_returned_us = 0;
      g_ext_large_present.store(false, std::memory_order_relaxed);
    }
    for (size_t i = 0; i < n; ++i)
      free(to_free[i]);
    if (large)
      free(large);
    return n > 0 || large != nullptr;
  }

  static bool js_ext_buf_pool_drain()
  {
    return js_ext_buf_pool_drain_impl(false);
  }

  struct ExtBufPoolShutdownGuard {
    ~ExtBufPoolShutdownGuard()
    {
      js_ext_buf_pool_drain_impl(true);
    }
  };
  static ExtBufPoolShutdownGuard g_ext_pool_guard;

  /* Pop a matching small/medium or large block from the shared pool.
     Never calls free() while holding g_ext_pool_mu, and skips reading the
     monotonic clock when no large block is cached. */
  static void *js_pool_try_pop(size_t size, size_t max_usable, bool want_raw,
                               size_t *out_cap)
  {
    if (!g_ext_pool_alive.load(std::memory_order_acquire))
      return nullptr;
    const size_t small_max = want_raw ? kRawPoolMaxBlockBytes : kExtPoolMaxBlockBytes;
    const size_t large_max = want_raw ? kRawPoolLargeMaxBytes : kExtPoolLargeMaxBytes;
    const bool large_present = g_ext_large_present.load(std::memory_order_relaxed);
    if (size <= small_max &&
        g_ext_pool_count_approx.load(std::memory_order_relaxed) == 0 &&
        !large_present) {
      return nullptr;
    }
    if (size > small_max && (size > large_max || !large_present))
      return nullptr;

    const int64_t now_us = large_present ? js_monotonic_us() : 0;
    void *hit = nullptr;
    size_t hit_cap = 0;
    void *expired_large = nullptr;
    {
      std::lock_guard<std::mutex> lock(g_ext_pool_mu);
      size_t max_acceptable = size + (size >> 2);
      if (max_acceptable > max_usable)
        max_acceptable = max_usable;
      if (size <= small_max) {
        size_t best = kExtPoolMaxEntries;
        /* Scan backwards (LIFO) so exact-size hits immediately return the
           most recently recycled (cache-hot) block instead of churning cold
           entries across the pool. */
        for (size_t i = g_ext_pool_count; i > 0;) {
          --i;
          if (g_ext_pool[i].is_raw != want_raw)
            continue;
          size_t cap = g_ext_pool[i].cap;
          if (cap == size && cap <= max_acceptable) {
            best = i;
            break;
          }
          if (cap >= size && cap <= max_acceptable) {
            if (best == kExtPoolMaxEntries || cap < g_ext_pool[best].cap)
              best = i;
          }
        }
        if (g_ext_large_ptr != nullptr && now_us != 0 &&
            now_us - g_ext_large_returned_us > kExtPoolLargeIdleUs) {
          expired_large = g_ext_large_ptr;
          g_ext_large_ptr = nullptr;
          g_ext_large_cap = 0;
          g_ext_large_is_raw = false;
          g_ext_large_returned_us = 0;
          g_ext_large_present.store(false, std::memory_order_relaxed);
        }
        if (best != kExtPoolMaxEntries) {
          hit = g_ext_pool[best].ptr;
          hit_cap = g_ext_pool[best].cap;
          g_ext_pool_bytes -= hit_cap;
          --g_ext_pool_count;
          if (best < g_ext_pool_count) {
            memmove(&g_ext_pool[best], &g_ext_pool[best + 1],
                    (g_ext_pool_count - best) * sizeof(ExtBufPoolEntry));
          }
          g_ext_pool_count_approx.store(g_ext_pool_count,
                                        std::memory_order_relaxed);
        }
      } else if (size <= large_max && g_ext_large_ptr != nullptr) {
        if (g_ext_large_is_raw == want_raw &&
            g_ext_large_cap >= size && g_ext_large_cap <= max_acceptable) {
          hit = g_ext_large_ptr;
          hit_cap = g_ext_large_cap;
          g_ext_large_ptr = nullptr;
          g_ext_large_cap = 0;
          g_ext_large_is_raw = false;
          g_ext_large_returned_us = 0;
          g_ext_large_present.store(false, std::memory_order_relaxed);
        } else if (now_us != 0 &&
                   now_us - g_ext_large_returned_us > kExtPoolLargeIdleUs) {
          expired_large = g_ext_large_ptr;
          g_ext_large_ptr = nullptr;
          g_ext_large_cap = 0;
          g_ext_large_is_raw = false;
          g_ext_large_returned_us = 0;
          g_ext_large_present.store(false, std::memory_order_relaxed);
        }
      }
    } /* g_ext_pool_mu released */
    if (expired_large)
      free(expired_large);
    if (hit && out_cap)
      *out_cap = hit_cap;
    return hit;
  }

  /* Return a block to the shared pool; evicts oldest cold small/medium entries
     when full instead of dropping the hot newly returned block, freeing any
     displaced blocks outside g_ext_pool_mu. */
  static void js_pool_return(void *ptr, size_t cap, bool is_raw)
  {
    const size_t small_max = is_raw ? kRawPoolMaxBlockBytes : kExtPoolMaxBlockBytes;
    const size_t large_max = is_raw ? kRawPoolLargeMaxBytes : kExtPoolLargeMaxBytes;
    void *evicted[kExtPoolMaxEntries];
    size_t evicted_n = 0;
    void *to_free = ptr;
    if (g_ext_pool_alive.load(std::memory_order_acquire)) {
      if (cap <= small_max && cap <= kExtPoolMaxTotalBytes) {
        std::lock_guard<std::mutex> lock(g_ext_pool_mu);
        if (g_ext_pool_alive.load(std::memory_order_relaxed)) {
          size_t drop = 0;
          while (drop < g_ext_pool_count &&
                 ((g_ext_pool_count - drop) >= kExtPoolMaxEntries ||
                  g_ext_pool_bytes + cap > kExtPoolMaxTotalBytes)) {
            evicted[evicted_n++] = g_ext_pool[drop].ptr;
            g_ext_pool_bytes -= g_ext_pool[drop].cap;
            ++drop;
          }
          if (drop > 0) {
            g_ext_pool_count -= drop;
            if (g_ext_pool_count > 0) {
              memmove(&g_ext_pool[0], &g_ext_pool[drop],
                      g_ext_pool_count * sizeof(ExtBufPoolEntry));
            }
          }
          g_ext_pool[g_ext_pool_count++] = {ptr, cap, is_raw};
          g_ext_pool_bytes += cap;
          g_ext_pool_count_approx.store(g_ext_pool_count,
                                        std::memory_order_relaxed);
          to_free = nullptr;
        }
      } else if (cap <= large_max) {
        int64_t now_us = js_monotonic_us();
        std::lock_guard<std::mutex> lock(g_ext_pool_mu);
        if (g_ext_pool_alive.load(std::memory_order_relaxed)) {
          to_free = g_ext_large_ptr;
          g_ext_large_ptr = ptr;
          g_ext_large_cap = cap;
          g_ext_large_is_raw = is_raw;
          g_ext_large_returned_us = now_us;
          g_ext_large_present.store(true, std::memory_order_relaxed);
        }
      }
    }
    for (size_t i = 0; i < evicted_n; ++i)
      free(evicted[i]);
    if (to_free)
      free(to_free);
  }

  static uint8_t *js_ext_buf_alloc(size_t size, void **out_token)
  {
    void *hit = js_pool_try_pop(size, SIZE_MAX, false, nullptr);
    if (hit) {
      auto *hdr = static_cast<ExtBufHeader *>(hit);
      *out_token = hdr;
      return reinterpret_cast<uint8_t *>(hdr + 1);
    }
    if (size > SIZE_MAX - sizeof(ExtBufHeader))
      return nullptr;
    auto *hdr = static_cast<ExtBufHeader *>(malloc(sizeof(ExtBufHeader) + size));
    if (!hdr)
      return nullptr;
    hdr->cap = size;
    hdr->pad = 0;
    *out_token = hdr;
    return reinterpret_cast<uint8_t *>(hdr + 1);
  }

  DLLEXPORT void jsReleaseExternalBuffer(void *token)
  {
    if (!token)
      return;
    auto *hdr = static_cast<ExtBufHeader *>(token);
    js_pool_return(hdr, hdr->cap, false);
  }

  DLLEXPORT void jsReleaseRawBuffer(void *ptr)
  {
    if (!ptr)
      return;
#if !defined(__EMSCRIPTEN__)
    size_t usable = js_tracked_malloc_usable_size(ptr);
    if (usable >= kRawPoolMinBlockBytes && usable <= kRawPoolLargeMaxBytes) {
      js_pool_return(ptr, usable, true);
      return;
    }
#endif
    free(ptr);
  }

  static void *js_tracked_malloc(JSMallocState *s, size_t size)
  {
    if (size == 0 || size > SIZE_MAX - QJS_MALLOC_OVERHEAD)
      return nullptr;
    if (s->malloc_size > s->malloc_limit || size > s->malloc_limit - s->malloc_size)
      return nullptr;
    void *ptr = nullptr;
    size_t usable = 0;
#if !defined(__EMSCRIPTEN__)
    if (size >= kRawPoolMinBlockBytes && size <= kRawPoolLargeMaxBytes) {
      size_t headroom = s->malloc_limit - s->malloc_size;
      size_t max_usable =
          headroom > QJS_MALLOC_OVERHEAD ? (headroom - QJS_MALLOC_OVERHEAD) : 0;
      if (max_usable >= size)
        ptr = js_pool_try_pop(size, max_usable, true, &usable);
    }
#endif
    if (!ptr) {
      ptr = malloc(size);
      if (!ptr)
        return nullptr;
      usable = js_tracked_malloc_usable_size(ptr);
    }
    s->malloc_count++;
    s->malloc_size += usable + QJS_MALLOC_OVERHEAD;
    if (auto *tracker = static_cast<RuntimeAllocTracker *>(s->opaque))
      tracker->record_alloc_state(s->malloc_size, s->malloc_count);
    return ptr;
  }

  static void js_tracked_free(JSMallocState *s, void *ptr)
  {
    if (!ptr)
      return;
    size_t usable = js_tracked_malloc_usable_size(ptr);
    size_t delta = usable + QJS_MALLOC_OVERHEAD;
    s->malloc_count--;
    s->malloc_size = s->malloc_size >= delta ? s->malloc_size - delta : 0;
    if (auto *tracker = static_cast<RuntimeAllocTracker *>(s->opaque))
      tracker->record_free_state(s->malloc_size, s->malloc_count);
#if !defined(__EMSCRIPTEN__)
    if (usable >= kRawPoolMinBlockBytes && usable <= kRawPoolLargeMaxBytes) {
      js_pool_return(ptr, usable, true);
      return;
    }
#endif
    free(ptr);
  }

  /* Same accounting update as js_tracked_free without calling free(ptr), used
     when ownership of a QuickJS large ArrayBuffer block transfers to Dart GC. */
  static void js_tracked_untrack(JSMallocState *s, void *ptr)
  {
    if (!s || !ptr)
      return;
    size_t delta = js_tracked_malloc_usable_size(ptr) + QJS_MALLOC_OVERHEAD;
    s->malloc_count--;
    s->malloc_size = s->malloc_size >= delta ? s->malloc_size - delta : 0;
    if (auto *tracker = static_cast<RuntimeAllocTracker *>(s->opaque))
      tracker->record_free_state(s->malloc_size, s->malloc_count);
  }

  static void *js_tracked_realloc(JSMallocState *s, void *ptr, size_t size)
  {
    if (!ptr) {
      if (size == 0)
        return nullptr;
      return js_tracked_malloc(s, size);
    }
    if (size == 0) {
      js_tracked_free(s, ptr);
      return nullptr;
    }
    if (size > SIZE_MAX - QJS_MALLOC_OVERHEAD)
      return nullptr;
    size_t old_usable = js_tracked_malloc_usable_size(ptr);
    size_t old_total = old_usable + QJS_MALLOC_OVERHEAD;
    size_t remaining = s->malloc_size >= old_total ? s->malloc_size - old_total : 0;
    if (remaining > s->malloc_limit || size > s->malloc_limit - remaining)
      return nullptr;
    void *new_ptr = realloc(ptr, size);
    if (!new_ptr)
      return nullptr;
    s->malloc_size = remaining + js_tracked_malloc_usable_size(new_ptr) + QJS_MALLOC_OVERHEAD;
    if (auto *tracker = static_cast<RuntimeAllocTracker *>(s->opaque))
      tracker->record_alloc_state(s->malloc_size, s->malloc_count);
    return new_ptr;
  }

  static const JSMallocFunctions tracked_malloc_funcs = {
    js_tracked_malloc,
    js_tracked_free,
    js_tracked_realloc,
    js_tracked_malloc_usable_size,
  };

  union ScrubAllocationHeader {
    size_t size;
    std::max_align_t alignment;
  };

  static void *js_scrub_malloc(JSMallocState *s, size_t size)
  {
    if (size == 0 || size > SIZE_MAX - sizeof(ScrubAllocationHeader))
      return nullptr;
    size_t total = size + sizeof(ScrubAllocationHeader);
    if (s->malloc_size > s->malloc_limit || total > s->malloc_limit - s->malloc_size)
      return nullptr;
    auto *header = static_cast<ScrubAllocationHeader *>(malloc(total));
    if (!header)
      return nullptr;
    header->size = size;
    s->malloc_count++;
    s->malloc_size += total;
    if (auto *tracker = static_cast<RuntimeAllocTracker *>(s->opaque))
      tracker->record_alloc_state(s->malloc_size, s->malloc_count);
    return header + 1;
  }

  static size_t js_scrub_malloc_usable_size(const void *ptr)
  {
    return ptr ? (static_cast<const ScrubAllocationHeader *>(ptr) - 1)->size : 0;
  }

  static void js_scrub_free(JSMallocState *s, void *ptr)
  {
    if (!ptr)
      return;
    auto *header = static_cast<ScrubAllocationHeader *>(ptr) - 1;
    size_t total = header->size + sizeof(*header);
    s->malloc_count--;
    s->malloc_size -= total;
    if (auto *tracker = static_cast<RuntimeAllocTracker *>(s->opaque))
      tracker->record_free_state(s->malloc_size, s->malloc_count);
    jsSecureZero(header, total);
    free(header);
  }

  static void *js_scrub_realloc(JSMallocState *s, void *ptr, size_t size)
  {
    if (!ptr)
      return js_scrub_malloc(s, size);
    if (size == 0) {
      js_scrub_free(s, ptr);
      return nullptr;
    }
    if (size > SIZE_MAX - sizeof(ScrubAllocationHeader))
      return nullptr;
    auto *old_header = static_cast<ScrubAllocationHeader *>(ptr) - 1;
    size_t old_size = old_header->size;
    size_t remaining = s->malloc_size - old_size - sizeof(*old_header);
    size_t total = size + sizeof(*old_header);
    if (remaining > s->malloc_limit || total > s->malloc_limit - remaining)
      return nullptr;
    /* libc realloc may release or shrink the old block before it can be
       wiped. Allocate/copy/wipe/free instead, preserving ptr on failure. */
    auto *header = static_cast<ScrubAllocationHeader *>(malloc(total));
    if (!header)
      return nullptr;
    header->size = size;
    memcpy(header + 1, ptr, size < old_size ? size : old_size);
    s->malloc_size = remaining + total;
    if (auto *tracker = static_cast<RuntimeAllocTracker *>(s->opaque))
      tracker->record_alloc_state(s->malloc_size, s->malloc_count);
    jsSecureZero(old_header, old_size + sizeof(*old_header));
    free(old_header);
    return header + 1;
  }

  static const JSMallocFunctions scrub_malloc_funcs = {
    js_scrub_malloc,
    js_scrub_free,
    js_scrub_realloc,
    js_scrub_malloc_usable_size,
  };

  static constexpr size_t kEvalCacheEntries = 16;
  static constexpr size_t kEvalCacheMaxSourceBytes = 4096;
  static constexpr size_t kEvalCacheMaxFilenameBytes = 1024;

  struct EvalCacheEntry {
    JSContext *ctx = nullptr;
    int32_t eval_flags = 0;
    int32_t strip_flags = 0;
    bool is_default_filename = true;
    uint64_t hash = 0;
    uint64_t last_use = 0;
    std::string filename;
    std::string source;
    /* Zero-init instead of JS_UNDEFINED (C99 compound literal) so MSVC C++20
       does not ICE (C1903) on a default member initializer; unread while
       ctx == nullptr. */
    JSValue bfunc{};
  };

  struct RuntimeOpaque {
    JSChannel *channel;
    int64_t timeout_us; /* us, 0 = off */
    int64_t start_us; /* monotonic us when outermost call began; 0 = inactive */
    int call_depth; /* nested js_begin_call / end */
    bool scrub_memory_on_free;
    JSInterruptHandle *interrupt; /* not owned */
    int32_t last_interrupt_reason;
    RuntimeAllocTracker *tracker; /* owned; deleted after JS_FreeRuntime */
    int64_t local_active_since_us;
    int64_t local_active_cpu_since_us;
    bool local_active;
    bool cpu_clock_started;
    int32_t freed_dart_count;
    std::vector<uintptr_t> freed_dart_objects;
    uint64_t observed_budget_generation = 0;
    uint64_t eval_cache_clock = 0;
    EvalCacheEntry eval_cache[kEvalCacheEntries];
  };

  static void js_eval_cache_clear_ctx(RuntimeOpaque *op, JSContext *ctx)
  {
    if (!op)
      return;
    for (size_t i = 0; i < kEvalCacheEntries; ++i) {
      EvalCacheEntry &e = op->eval_cache[i];
      if (e.ctx != nullptr && (ctx == nullptr || e.ctx == ctx)) {
        JS_FreeValue(e.ctx, e.bfunc);
        e.ctx = nullptr;
        e.bfunc = JS_UNDEFINED;
        e.hash = 0;
        e.last_use = 0;
        e.source.clear();
        e.source.shrink_to_fit();
        e.filename.clear();
        e.filename.shrink_to_fit();
      }
    }
  }

  static inline uint64_t js_eval_cache_load64(const char *p)
  {
    uint64_t v;
    memcpy(&v, p, sizeof(v));
    return v;
  }

  static inline uint64_t js_eval_cache_mix(uint64_t h, uint64_t v)
  {
    h ^= v;
    h *= 0x9E3779B97F4A7C15ULL;
    return h ^ (h >> 29);
  }

  /* Word-at-a-time bucket hash. A hit is always confirmed with a full memcmp,
     so this only needs good dispersion, not cryptographic strength. The old
     byte-serial FNV-1a cost ~4 cycles/B (~12K cycles for a 4 KiB script on
     every cached eval); four independent 64-bit lanes run ~1 cycle/8 B. */
  static uint64_t js_eval_cache_hash_bytes(uint64_t seed, const char *p,
                                           size_t n)
  {
    uint64_t h0 = seed, h1 = seed ^ 0xA0761D6478BD642FULL,
             h2 = seed ^ 0xE7037ED1A0B428DBULL,
             h3 = seed ^ 0x8EBC6AF09C88C6E3ULL;
    while (n >= 32) {
      h0 = js_eval_cache_mix(h0, js_eval_cache_load64(p));
      h1 = js_eval_cache_mix(h1, js_eval_cache_load64(p + 8));
      h2 = js_eval_cache_mix(h2, js_eval_cache_load64(p + 16));
      h3 = js_eval_cache_mix(h3, js_eval_cache_load64(p + 24));
      p += 32;
      n -= 32;
    }
    while (n >= 8) {
      h0 = js_eval_cache_mix(h0, js_eval_cache_load64(p));
      p += 8;
      n -= 8;
    }
    if (n > 0) {
      uint64_t tail = 0;
      memcpy(&tail, p, n);
      h1 = js_eval_cache_mix(h1, tail ^ (static_cast<uint64_t>(n) << 56));
    }
    uint64_t h = js_eval_cache_mix(h0, h1);
    h = js_eval_cache_mix(h, h2);
    return js_eval_cache_mix(h, h3);
  }

  static uint64_t js_eval_cache_hash(const char *input, size_t input_len,
                                     const char *filename, size_t fname_len,
                                     int32_t eval_flags, int32_t strip_flags)
  {
    uint64_t meta = (static_cast<uint64_t>(static_cast<uint32_t>(eval_flags)) << 32) |
                    static_cast<uint32_t>(strip_flags);
    uint64_t h = js_eval_cache_mix(0x243F6A8885A308D3ULL ^ input_len, meta);
    if (fname_len > 0)
      h = js_eval_cache_hash_bytes(h ^ fname_len, filename, fname_len);
    h = js_eval_cache_hash_bytes(h, input, input_len);
    return h ? h : 1;
  }

  static const char kDefaultEvalFilename[] = "<eval>";

  static JSValue js_eval_cached(JSContext *ctx, const char *input,
                                size_t input_len, const char *filename,
                                int32_t eval_flags)
  {
    const char *fname = filename ? filename : kDefaultEvalFilename;
    if ((eval_flags & JS_EVAL_TYPE_MASK) != JS_EVAL_TYPE_GLOBAL ||
        (eval_flags & (JS_EVAL_FLAG_COMPILE_ONLY | JS_EVAL_FLAG_BACKTRACE_BARRIER)) != 0 ||
        input_len == 0 || input_len > kEvalCacheMaxSourceBytes) {
      return JS_Eval(ctx, input, input_len, fname, eval_flags);
    }
    JSRuntime *rt = JS_GetRuntime(ctx);
    auto *op = static_cast<RuntimeOpaque *>(JS_GetRuntimeOpaque(rt));
    if (!op || op->scrub_memory_on_free) {
      return JS_Eval(ctx, input, input_len, fname, eval_flags);
    }
    int32_t strip_flags = JS_GetStripInfo(rt);
    bool is_default_fn = (filename == nullptr);
    size_t fname_len = is_default_fn ? 0 : strlen(filename);
    if (fname_len > kEvalCacheMaxFilenameBytes) {
      return JS_Eval(ctx, input, input_len, fname, eval_flags);
    }
    uint64_t hash = js_eval_cache_hash(input, input_len,
                                       is_default_fn ? "" : filename, fname_len,
                                       eval_flags, strip_flags);

    /* Probe 16-slot LRU cache */
    size_t victim = 0;
    uint64_t oldest_use = UINT64_MAX;
    for (size_t i = 0; i < kEvalCacheEntries; ++i) {
      EvalCacheEntry &e = op->eval_cache[i];
      if (e.ctx == ctx && e.hash == hash && e.eval_flags == eval_flags &&
          e.strip_flags == strip_flags &&
          e.is_default_filename == is_default_fn &&
          e.source.size() == input_len &&
          (is_default_fn ||
           (e.filename.size() == fname_len &&
            memcmp(e.filename.data(), filename, fname_len) == 0)) &&
          memcmp(e.source.data(), input, input_len) == 0) {
        e.last_use = ++op->eval_cache_clock;
        /* Dup BEFORE running in case nested eval evicts/clears this slot. */
        JSValue dup = JS_DupValue(ctx, e.bfunc);
        return JS_EvalFunction(ctx, dup);
      }
      if (e.ctx == nullptr) {
        if (oldest_use > 0) {
          victim = i;
          oldest_use = 0;
        }
      } else if (e.last_use < oldest_use) {
        oldest_use = e.last_use;
        victim = i;
      }
    }

    /* Flush cache under heap pressure so tight memoryLimit callers never OOM. */
    bool allow_insert = true;
    if (op->tracker && op->tracker->active) {
      int64_t lim = op->tracker->active->malloc_limit.load(std::memory_order_relaxed);
      int64_t cur = op->tracker->active->malloc_bytes.load(std::memory_order_relaxed);
      if (lim > 0 && cur >= lim - (lim >> 2)) {
        js_eval_cache_clear_ctx(op, ctx);
        allow_insert = false;
      }
    }

    JSValue compiled =
        JS_Eval(ctx, input, input_len, fname, eval_flags | JS_EVAL_FLAG_COMPILE_ONLY);
    if (JS_IsException(compiled))
      return compiled;
    if (allow_insert && JS_VALUE_GET_TAG(compiled) == JS_TAG_FUNCTION_BYTECODE) {
      EvalCacheEntry &slot = op->eval_cache[victim];
      if (slot.ctx != nullptr) {
        JS_FreeValue(slot.ctx, slot.bfunc);
        slot.ctx = nullptr;
        slot.bfunc = JS_UNDEFINED;
      }
      try {
        slot.source.assign(input, input_len);
        if (is_default_fn) {
          slot.filename.clear();
        } else {
          slot.filename.assign(filename, fname_len);
        }
        slot.ctx = ctx;
        slot.eval_flags = eval_flags;
        slot.strip_flags = strip_flags;
        slot.is_default_filename = is_default_fn;
        slot.hash = hash;
        slot.last_use = ++op->eval_cache_clock;
        slot.bfunc = JS_DupValue(ctx, compiled);
      } catch (...) {
        slot.ctx = nullptr;
        slot.bfunc = JS_UNDEFINED;
        slot.source.clear();
        slot.filename.clear();
      }
    }
    return JS_EvalFunction(ctx, compiled);
  }

  static int32_t js_interrupt_effective_reason_locked(JSInterruptHandle *handle,
                                                      int64_t now_us,
                                                      bool include_budget) {
    if (!handle)
      return JSInterruptReason_NONE;
    if (handle->triggered_reason != 0)
      return handle->triggered_reason;
    if (handle->cancel_requested != 0)
      return JSInterruptReason_CANCELLED;
    if (handle->deadline_us != 0 && now_us >= handle->deadline_us)
      return JSInterruptReason_WALL_DEADLINE;
    if (include_budget && handle->budget_us > 0) {
      int64_t used = handle->budget_used_us;
      if (handle->active && now_us > handle->active_since_us)
        used += now_us - handle->active_since_us;
      if (used >= handle->budget_us)
        return JSInterruptReason_EXECUTION_BUDGET;
    }
    return JSInterruptReason_NONE;
  }

  static void js_flush_active_metrics_locked(RuntimeOpaque *op,
                                             int64_t now_us,
                                             bool end_window) {
    if (!op || !op->local_active)
      return;
    int64_t delta_wall = now_us > op->local_active_since_us
                             ? (now_us - op->local_active_since_us)
                             : 0;
    int64_t cpu_us = 0;
    int64_t delta_cpu = 0;
    if (op->cpu_clock_started) {
      cpu_us = js_thread_cpu_us();
      delta_cpu = cpu_us > op->local_active_cpu_since_us
                      ? (cpu_us - op->local_active_cpu_since_us)
                      : 0;
    } else if (!end_window) {
      /* Transition lazily to exact OS thread CPU clock on the first poll of a
         long-running call, crediting the short pre-poll synchronous slice. */
      cpu_us = js_thread_cpu_us();
      op->cpu_clock_started = true;
      delta_cpu = delta_wall;
    } else {
      /* Sub-poll synchronous call: avoid two CLOCK_THREAD_CPUTIME_ID syscalls
         on microsecond calls by attributing the active synchronous wall delta. */
      delta_cpu = delta_wall;
    }
    if (op->interrupt) {
      op->interrupt->metrics.add_wall_us(delta_wall);
      op->interrupt->metrics.add_cpu_us(delta_cpu);
      if (op->interrupt->active) {
        if (op->interrupt->budget_generation != op->observed_budget_generation)
          op->observed_budget_generation = op->interrupt->budget_generation;
        if (now_us > op->interrupt->active_since_us)
          op->interrupt->budget_used_us += now_us - op->interrupt->active_since_us;
        if (end_window) {
          op->interrupt->active = false;
          op->interrupt->active_since_us = 0;
          op->interrupt->wall_active_since_us = 0;
        } else {
          if (now_us > op->interrupt->active_since_us)
            op->interrupt->active_since_us = now_us;
          if (now_us > op->interrupt->wall_active_since_us)
            op->interrupt->wall_active_since_us = now_us;
        }
      }
    } else if (op->tracker) {
      op->tracker->add_wall_us(delta_wall);
      op->tracker->add_cpu_us(delta_cpu);
    }
    if (end_window) {
      op->local_active = false;
      op->local_active_since_us = 0;
      op->local_active_cpu_since_us = 0;
      op->cpu_clock_started = false;
    } else {
      op->local_active_since_us = now_us;
      op->local_active_cpu_since_us = cpu_us;
    }
  }

  static int64_t js_flush_active_metrics(RuntimeOpaque *op, bool end_window) {
    if (!op)
      return js_monotonic_us();
    if (op->interrupt) {
      std::lock_guard<std::mutex> lock(op->interrupt->mu);
      int64_t now_us = js_monotonic_us();
      js_flush_active_metrics_locked(op, now_us, end_window);
      return now_us;
    }
    int64_t now_us = js_monotonic_us();
    js_flush_active_metrics_locked(op, now_us, end_window);
    return now_us;
  }

  JSModuleDef *js_module_loader(
      JSContext *ctx,
      const char *module_name, void *opaque)
  {
    auto *op = static_cast<RuntimeOpaque *>(opaque);
    JSRuntime *rt = JS_GetRuntime(ctx);
    /* Pause active JS execution timing while waiting for host module I/O so
       slow host resolution does not consume executionBudget or per-call timeout. */
    int64_t elapsed_before_module = 0;
    bool had_start = false;
    bool paused = false;
    if (op && op->local_active) {
      int64_t pause_us = js_flush_active_metrics(op, true);
      had_start = op->start_us > 0;
      if (had_start && pause_us > op->start_us)
        elapsed_before_module = pause_us - op->start_us;
      op->start_us = 0;
      paused = true;
    }
    char *str = op && op->channel
                    ? (char *)op->channel(ctx, JSChannelType_MODULE, (void *)module_name)
                    : nullptr;
    if (paused) {
      int64_t resume_us = 0;
      if (op->interrupt) {
        std::lock_guard<std::mutex> lock(op->interrupt->mu);
        resume_us = js_monotonic_us();
        op->interrupt->active = true;
        op->interrupt->active_since_us = resume_us;
        op->interrupt->wall_active_since_us = resume_us;
        op->observed_budget_generation = op->interrupt->budget_generation;
        if (js_interrupt_effective_reason_locked(op->interrupt, resume_us, true) != 0)
          qjs_force_interrupt_poll_rt(rt);
      } else {
        resume_us = js_monotonic_us();
      }
      if (had_start) {
        op->start_us = resume_us > elapsed_before_module
                           ? (resume_us - elapsed_before_module)
                           : 1;
      }
      op->local_active = true;
      op->local_active_since_us = resume_us;
      op->local_active_cpu_since_us = 0;
      op->cpu_clock_started = false;
    }
    if (str == 0)
    {
      /* The host reports "no such module" by returning null, which leaves no
         pending exception; without this the failure surfaces as a null error
         far from the import that caused it. */
      if (!JS_HasException(ctx))
        JS_ThrowReferenceError(ctx, "could not load module '%s'", module_name);
      return NULL;
    }
    size_t str_len = strlen(str);
    JSValue func_val = JS_Eval(ctx, str, str_len, module_name, JS_EVAL_TYPE_MODULE | JS_EVAL_FLAG_COMPILE_ONLY);
    /* Dart allocates module source with malloc; scrub when enabled, then free. */
    if (op && op->scrub_memory_on_free)
      jsSecureZero(str, str_len);
    free(str);
    if (JS_IsException(func_val))
      return NULL;
    /* the module is already referenced, so we must free it */
    JSModuleDef *m = (JSModuleDef *)JS_VALUE_GET_PTR(func_val);
    JS_FreeValue(ctx, func_val);
    return m;
  }

  /* Class id of host-backed DartObject wrappers (allocated once per process
     by jsNewClass; 0 until the first runtime registers the class). */
  static std::atomic<JSClassID> g_dart_object_class_id{0};
  static std::mutex &g_dart_class_id_mu = *new std::mutex();

  static bool js_decode_fast_leaf(JSContext *ctx, uint8_t tag,
                                  const uint8_t *arg_buf, size_t *pos_io,
                                  size_t arg_bytes, JSValue *out_val,
                                  uint8_t *out_owned,
                                  bool *out_pos_aligned = nullptr);

  /* Pre-classified host-callback argument (3 x int64, read directly by Dart
     without any per-argument FFI call). */
  enum HostArgKind : int64_t {
    HOST_ARG_NULLISH = 0, /* undefined / null / symbol -> Dart null */
    HOST_ARG_BOOL = 1,    /* a = 0 / 1 */
    HOST_ARG_INT = 2,     /* a = int32 value */
    HOST_ARG_FLOAT64 = 3, /* a = IEEE-754 bits */
    HOST_ARG_STR8 = 4,    /* a = Latin-1 data ptr, b = length */
    HOST_ARG_STR16 = 5,   /* a = UTF-16 data ptr, b = length */
    HOST_ARG_DART_OBJECT = 6, /* a = DartObject opaque id */
    HOST_ARG_SLOW = 7,    /* convert argv[i] with the generic path */
    HOST_ARG_WIRE = 8,    /* a = wire data ptr, b = wire length (plain
                             object / array graph, no deferred handles) */
    HOST_ARG_TYPED_ARRAY_RAW = 9,   /* a = data ptr, b = (len << 8) | ta_type */
    HOST_ARG_ARRAY_BUFFER_RAW = 10, /* a = data ptr, b = len */
    HOST_ARG_TYPED_ARRAY_EXT = 11,  /* a = HostExtRec* */
    HOST_ARG_ARRAY_BUFFER_EXT = 12, /* a = HostExtRec* */
  };

  struct HostArgRec {
    int64_t kind;
    int64_t a;
    int64_t b;
  };

  /* External pooled copy handed off to Dart on a host callback (>= 16 KiB).
     Dart clears token to 0 immediately upon taking ownership; any remaining
     non-zero token is released when js_channel returns (e.g. early throw). */
  struct HostExtRec {
    int64_t data;
    int64_t token;
    int64_t byte_length;
    int64_t ta_type;
    int64_t finalizer_kind;
  };

  struct HostExtRecList {
    HostExtRec items[4];
    size_t count = 0;
    bool scrub = false;
    ~HostExtRecList()
    {
      for (size_t i = 0; i < count; ++i) {
        void *tok = reinterpret_cast<void *>(static_cast<uintptr_t>(items[i].token));
        if (!tok)
          continue;
        if (items[i].finalizer_kind == 2) {
          jsReleaseExternalBuffer(tok);
        } else {
          if (scrub && items[i].byte_length > 0)
            jsSecureZero(tok, static_cast<size_t>(items[i].byte_length));
          free(tok);
        }
      }
    }
  };

  /* Reply slot: the host may encode a primitive return value (FastArgTag
     leaf: null/bool/int/float/string/bigint64) into its own scratch buffer and
     return &HostRet instead of a heap-allocated `new JSValue`. Fixed 2xuint64
     layout matches Dart's Uint64[2] write across both 32-bit and 64-bit ABIs. */
  struct HostRet {
    uint64_t buf_addr;
    uint64_t len;
  };
  static_assert(sizeof(HostRet) == 16 && offsetof(HostRet, len) == 8,
                "HostRet must match Dart Uint64[2] layout");

  static inline void js_classify_host_arg(JSContext *ctx, JSValueConst v,
                                          HostArgRec *r)
  {
    int32_t tag = JS_VALUE_GET_TAG(v);
    r->a = 0;
    r->b = 0;
    if (JS_TAG_IS_FLOAT64(tag)) {
      double d = JS_VALUE_GET_FLOAT64(v);
      r->kind = HOST_ARG_FLOAT64;
      memcpy(&r->a, &d, sizeof(d));
      return;
    }
    switch (tag) {
    case JS_TAG_INT:
      r->kind = HOST_ARG_INT;
      r->a = JS_VALUE_GET_INT(v);
      return;
    case JS_TAG_BOOL:
      r->kind = HOST_ARG_BOOL;
      r->a = JS_VALUE_GET_BOOL(v) ? 1 : 0;
      return;
    case JS_TAG_UNDEFINED:
    case JS_TAG_NULL:
    case JS_TAG_SYMBOL:
      r->kind = HOST_ARG_NULLISH;
      return;
    case JS_TAG_STRING: {
      /* argv stays alive for the whole host call, so Dart can read the
         JSString's internal buffer in place (ropes take the slow path). */
      const void *ptr = nullptr;
      uint32_t len = 0;
      uint8_t is_wide = 0;
      JSValue owned = JS_UNDEFINED;
      if (qjs_string_get_raw(ctx, v, &ptr, &len, &is_wide, &owned) == 0) {
        r->kind = is_wide ? HOST_ARG_STR16 : HOST_ARG_STR8;
        r->a = static_cast<int64_t>(reinterpret_cast<uintptr_t>(ptr));
        r->b = len;
        return;
      }
      break;
    }
    case JS_TAG_OBJECT: {
      JSClassID dart_class_id =
          g_dart_object_class_id.load(std::memory_order_acquire);
      if (dart_class_id != 0 && JS_GetClassID(v) == dart_class_id) {
        void *op = JS_GetOpaque(v, dart_class_id);
        if (op != nullptr) {
          r->kind = HOST_ARG_DART_OBJECT;
          r->a = static_cast<int64_t>(reinterpret_cast<uintptr_t>(op));
          return;
        }
      }
      break;
    }
    default:
      break;
    }
    r->kind = HOST_ARG_SLOW;
  }

  /* Heap wire buffers produced for one host call; freed when the call ends
     (Dart copies everything out while decoding). */
  struct HostWireHeapList {
    uint8_t *items[8];
    size_t count = 0;
    std::vector<uint8_t *> overflow;
    bool add(uint8_t *p)
    {
      if (count < 8) {
        items[count++] = p;
        return true;
      }
      try {
        overflow.push_back(p);
        return true;
      } catch (...) {
        free(p);
        return false;
      }
    }
    ~HostWireHeapList()
    {
      for (size_t i = 0; i < count; ++i)
        free(items[i]);
      for (uint8_t *p : overflow)
        free(p);
    }
  };

  static uint8_t *js_wire_alloc_ext(void *opaque, size_t size, void **out_token,
                                    uint8_t *out_finalizer_kind);
  static void js_wire_free_ext(void *opaque, void *token,
                               uint8_t finalizer_kind);
  static void js_wire_sub_external(void *opaque, size_t len);
  static void js_free_owned_buffer(JSRuntime *rt, void *opaque, void *ptr);
  static void js_free_pooled_owned_buffer(JSRuntime *rt, void *opaque,
                                          void *ptr);

  /* Returns 1 if rec was rewritten to HOST_ARG_WIRE, 2 if it is a
     TypedArray/ArrayBuffer candidate for pass 3, 0 to keep the slow path,
     -1 with a pending exception. */
  static int js_host_arg_try_wire(JSContext *ctx, RuntimeOpaque *opaque,
                                  JSValueConst v, uint8_t *inline_base,
                                  size_t inline_cap, size_t *inline_used,
                                  HostWireHeapList *heap, HostArgRec *rec)
  {
    JSClassID dart_class_id =
        g_dart_object_class_id.load(std::memory_order_acquire);
    QjsObjectInfo info;
    if (qjs_inspect_object(ctx, v, dart_class_id, &info) < 0) {
      JS_FreeValue(ctx, JS_GetException(ctx));
      return 0;
    }
    if (info.kind == QJS_OBJ_TYPED_ARRAY || info.kind == QJS_OBJ_ARRAY_BUFFER)
      return 2;
    if (info.kind != QJS_OBJ_ARRAY && info.kind != QJS_OBJ_PLAIN)
      return 0;
    QjsWireExternalOps ext_ops = {
        opaque,
        js_wire_alloc_ext,
        js_wire_free_ext,
        js_tracked_untrack,
        js_wire_sub_external,
        js_free_owned_buffer,
        js_free_pooled_owned_buffer,
        0,
        0, /* never steal: argv belongs to the JS caller */
    };
    QjsWireOutput wout;
    /* SIZE_MAX threshold: binary payloads are copied inline into the wire
       stream, so no external tokens need ownership handoff. */
    if (qjs_encode_wire(ctx, v, dart_class_id,
                        inline_base + *inline_used, inline_cap - *inline_used,
                        SIZE_MAX, &ext_ops, &wout) < 0)
      return -1;
    if (wout.handle_count != 0) {
      for (uint32_t i = 0; i < wout.handle_count; ++i)
        JS_FreeValue(ctx, wout.handles[i]);
      free(wout.handles);
      if (wout.is_heap)
        free(wout.data);
      return 0;
    }
    free(wout.handles);
    if (wout.is_heap) {
      if (!heap->add(wout.data)) {
        JS_ThrowOutOfMemory(ctx);
        return -1;
      }
    } else {
      *inline_used += wout.len;
    }
    if (wout.ta_data_calls)
      bridge_typed_array_data_calls.fetch_add(wout.ta_data_calls,
                                              std::memory_order_relaxed);
    if (wout.ta_copy_calls)
      bridge_copy_calls.fetch_add(wout.ta_copy_calls, std::memory_order_relaxed);
    if (wout.ta_copy_bytes)
      bridge_copy_bytes.fetch_add(wout.ta_copy_bytes, std::memory_order_relaxed);
    rec->kind = HOST_ARG_WIRE;
    rec->a = static_cast<int64_t>(reinterpret_cast<uintptr_t>(wout.data));
    rec->b = static_cast<int64_t>(wout.len);
    return 1;
  }

  static constexpr size_t kFastExternalCopyThreshold = 16 * 1024;

  JSValue js_channel(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv, int magic, JSValue *func_data)
  {
    JSRuntime *rt = JS_GetRuntime(ctx);
    RuntimeOpaque *opaque = (RuntimeOpaque *)JS_GetRuntimeOpaque(rt);
    if (!opaque || !opaque->channel)
      return JS_ThrowInternalError(ctx, "host channel closed");
    HostArgRec recs_stack[8];
    std::vector<HostArgRec> recs_heap;
    HostArgRec *recs = recs_stack;
    if (argc > 8) {
      try {
        recs_heap.resize(static_cast<size_t>(argc));
      } catch (...) {
        return JS_ThrowOutOfMemory(ctx);
      }
      recs = recs_heap.data();
    }
    for (int i = 0; i < argc; ++i)
      js_classify_host_arg(ctx, argv[i], &recs[i]);
    /* Plain objects / arrays are serialized with the binary wire codec (one
       native walk, decoded by Dart without per-property FFI). Graphs that
       would need deferred JS handles (functions, promises, ...) keep the
       generic per-value path, preserving its semantics. */
    uint8_t wire_inline[1024];
    size_t wire_used = 0;
    HostWireHeapList wire_heap;
    bool has_binary_candidate = false;
    for (int i = 0; i < argc; ++i) {
      if (recs[i].kind != HOST_ARG_SLOW ||
          JS_VALUE_GET_TAG(argv[i]) != JS_TAG_OBJECT)
        continue;
      int rc = js_host_arg_try_wire(ctx, opaque, argv[i], wire_inline,
                                    sizeof(wire_inline), &wire_used,
                                    &wire_heap, &recs[i]);
      if (rc < 0)
        return JS_EXCEPTION; /* getter / interrupt threw while walking */
      if (rc == 2)
        has_binary_candidate = true;
    }
    /* Pass 3 (only when a TypedArray/ArrayBuffer argument is present):
       runs after all wire-encoding getters above have completed, and skips
       any argument preceded by a HOST_ARG_SLOW argument (whose Dart-side
       conversion could execute JS traps and detach this buffer). */
    HostExtRecList ext_list;
    ext_list.scrub = opaque->scrub_memory_on_free;
    if (has_binary_candidate) {
      JSClassID dart_class_id =
          g_dart_object_class_id.load(std::memory_order_acquire);
      bool has_slow_before = false;
      for (int i = 0; i < argc; ++i) {
        if (recs[i].kind != HOST_ARG_SLOW)
          continue;
        if (has_slow_before || JS_VALUE_GET_TAG(argv[i]) != JS_TAG_OBJECT) {
          has_slow_before = true;
          continue;
        }
        QjsObjectInfo info;
        if (qjs_inspect_object(ctx, argv[i], dart_class_id, &info) < 0) {
          JS_FreeValue(ctx, JS_GetException(ctx));
          has_slow_before = true;
          continue;
        }
        if (info.kind != QJS_OBJ_TYPED_ARRAY &&
            info.kind != QJS_OBJ_ARRAY_BUFFER) {
          has_slow_before = true;
          continue;
        }
        const bool is_ta = (info.kind == QJS_OBJ_TYPED_ARRAY);
        if (info.byte_length == 0 || info.data == nullptr) {
          if (is_ta) {
            bridge_typed_array_data_calls.fetch_add(1, std::memory_order_relaxed);
            bridge_copy_calls.fetch_add(1, std::memory_order_relaxed);
          }
          recs[i].kind = is_ta ? HOST_ARG_TYPED_ARRAY_RAW
                               : HOST_ARG_ARRAY_BUFFER_RAW;
          recs[i].a = 0;
          recs[i].b = is_ta ? (info.ta_type & 0xFF) : 0;
        } else if (info.byte_length < kFastExternalCopyThreshold) {
          if (is_ta) {
            bridge_typed_array_data_calls.fetch_add(1, std::memory_order_relaxed);
            bridge_copy_calls.fetch_add(1, std::memory_order_relaxed);
            bridge_copy_bytes.fetch_add(info.byte_length, std::memory_order_relaxed);
          }
          recs[i].kind = is_ta ? HOST_ARG_TYPED_ARRAY_RAW
                               : HOST_ARG_ARRAY_BUFFER_RAW;
          recs[i].a = static_cast<int64_t>(reinterpret_cast<uintptr_t>(info.data));
          recs[i].b = is_ta
                          ? ((static_cast<int64_t>(info.byte_length) << 8) |
                             (info.ta_type & 0xFF))
                          : static_cast<int64_t>(info.byte_length);
        } else if (ext_list.count < 4) {
          uint8_t *dst = nullptr;
          void *token = nullptr;
          int64_t fk = 0;
          if (!opaque->scrub_memory_on_free &&
              info.byte_length <= kExtPoolLargeMaxBytes) {
            dst = js_ext_buf_alloc(info.byte_length, &token);
            fk = 2;
          } else {
            dst = static_cast<uint8_t *>(malloc(info.byte_length));
            token = dst;
            fk = 0;
          }
          if (!dst)
            return JS_ThrowOutOfMemory(ctx);
          if (is_ta) {
            bridge_typed_array_data_calls.fetch_add(1, std::memory_order_relaxed);
            bridge_copy_calls.fetch_add(1, std::memory_order_relaxed);
            bridge_copy_bytes.fetch_add(info.byte_length, std::memory_order_relaxed);
          }
          bridge_memcpy_calls.fetch_add(1, std::memory_order_relaxed);
          bridge_memcpy_bytes.fetch_add(info.byte_length, std::memory_order_relaxed);
          memcpy(dst, info.data, info.byte_length);
          HostExtRec &er = ext_list.items[ext_list.count++];
          er.data = static_cast<int64_t>(reinterpret_cast<uintptr_t>(dst));
          er.token = static_cast<int64_t>(reinterpret_cast<uintptr_t>(token));
          er.byte_length = static_cast<int64_t>(info.byte_length);
          er.ta_type = info.ta_type;
          er.finalizer_kind = fk;
          recs[i].kind = is_ta ? HOST_ARG_TYPED_ARRAY_EXT
                               : HOST_ARG_ARRAY_BUFFER_EXT;
          recs[i].a = static_cast<int64_t>(reinterpret_cast<uintptr_t>(&er));
          recs[i].b = 0;
        } else {
          has_slow_before = true;
        }
      }
    }
    HostRet hret = {0, 0};
    void *data[7];
    data[0] = &this_val;
    data[1] = &argc;
    data[2] = argv;
    data[3] = func_data;
    data[4] = JS_IsObject(*func_data)
                  ? JS_GetOpaque(*func_data, JS_GetClassID(*func_data))
                  : nullptr;
    data[5] = recs;
    data[6] = &hret;
    /* The host allocates the reply with `new JSValue` (jsNewString, jsThrow,
       …) and hands over ownership; without this delete every call from JS into
       Dart leaked the cell. A null reply means the Dart callback itself threw.
       A reply equal to &hret means a primitive was encoded into hret instead
       (no heap cell, no extra FFI round trips). */
    JSValue *reply = (JSValue *)opaque->channel(ctx, JSChannelType_METHON, data);
    if (reply == NULL)
      return JS_ThrowInternalError(ctx, "host call failed");
    if (reply == reinterpret_cast<JSValue *>(&hret)) {
      const uint8_t *buf = reinterpret_cast<const uint8_t *>(
          static_cast<uintptr_t>(hret.buf_addr));
      if (buf == nullptr || hret.len == 0)
        return JS_UNDEFINED;
      if (hret.len > SIZE_MAX)
        return JS_ThrowInternalError(ctx, "host reply exceeds address space");
      size_t pos = 1;
      JSValue v = JS_UNDEFINED;
      uint8_t owned = 0;
      if (!js_decode_fast_leaf(ctx, buf[0], buf, &pos,
                               static_cast<size_t>(hret.len), &v, &owned))
        return JS_EXCEPTION;
      return v;
    }
    JSValue ret = *reply;
    delete reply;
    return ret;
  }

  void js_promise_rejection_tracker(JSContext *ctx, JSValueConst promise,
                                    JSValueConst reason,
                                    JS_BOOL is_handled, void *opaque)
  {
    if (is_handled)
      return;
    RuntimeOpaque *op = static_cast<RuntimeOpaque *>(opaque);
    if (op && op->channel)
      op->channel(ctx, JSChannelType_PROMISE_TRACK, &reason);
  }

  int js_interrupt_handler(JSRuntime *rt, void *opaque) {
    RuntimeOpaque *op = static_cast<RuntimeOpaque *>(opaque);
    if (!op)
      return 0;
    if (op->tracker)
      op->tracker->inc_poll_count();
    if (!op->interrupt && op->timeout_us <= 0) {
      /* No timeout and no cross-thread interrupt handle: transition to exact
         thread CPU clock once on the first poll of a long call, then stay
         syscall-free for all remaining polls of this window. */
      if (!op->cpu_clock_started && op->local_active)
        js_flush_active_metrics(op, false);
      return 0;
    }
    int64_t now_us = 0;
    if (op->interrupt) {
      std::lock_guard<std::mutex> lock(op->interrupt->mu);
      now_us = js_monotonic_us();
      if (op->local_active)
        js_flush_active_metrics_locked(op, now_us, false);
      int32_t reason = js_interrupt_effective_reason_locked(
          op->interrupt, now_us, true);
      if (reason != 0) {
        if (op->interrupt->triggered_reason == 0)
          op->interrupt->triggered_reason = reason;
        else
          reason = op->interrupt->triggered_reason;
        op->interrupt->fast_stop.store(reason, std::memory_order_release);
        op->last_interrupt_reason = reason;
        return 1;
      }
    } else {
      now_us = js_monotonic_us();
      if (!op->cpu_clock_started && op->local_active)
        js_flush_active_metrics_locked(op, now_us, false);
    }
    if (op->timeout_us > 0 && op->start_us > 0 &&
        (now_us - op->start_us) > op->timeout_us) {
      op->start_us = 0;
      op->last_interrupt_reason = JSInterruptReason_TIMEOUT;
      return 1;
    }
    return 0;
  }

  DLLEXPORT JSInterruptHandle *jsNewInterruptHandle(void) {
    return new (std::nothrow) JSInterruptHandle();
  }

  DLLEXPORT void jsFreeInterruptHandle(JSInterruptHandle *handle) {
    delete handle;
  }

  DLLEXPORT void jsSetInterruptHandle(JSRuntime *rt, JSInterruptHandle *handle) {
    if (!rt)
      return;
    RuntimeOpaque *opaque = (RuntimeOpaque *)JS_GetRuntimeOpaque(rt);
    if (!opaque || opaque->interrupt == handle)
      return;
    if (opaque->interrupt && opaque->local_active) {
      std::lock_guard<std::mutex> old_lock(opaque->interrupt->mu);
      int64_t now_us = js_monotonic_us();
      js_flush_active_metrics_locked(opaque, now_us, false);
      opaque->interrupt->active = false;
      opaque->interrupt->active_since_us = 0;
      opaque->interrupt->wall_active_since_us = 0;
    }
    opaque->interrupt = handle;
    if (!opaque->tracker)
      return;
    if (handle) {
      std::lock_guard<std::mutex> lock(handle->mu);
      int64_t now_us = js_monotonic_us();
      opaque->tracker->attach(&handle->metrics);
      if (opaque->local_active) {
        handle->active = true;
        handle->active_since_us = now_us;
        handle->wall_active_since_us = opaque->local_active_since_us;
      }
      opaque->observed_budget_generation = handle->budget_generation;
      if (js_interrupt_effective_reason_locked(handle, now_us, true) != 0)
        qjs_force_interrupt_poll_rt(rt);
    } else {
      opaque->tracker->detach();
    }
  }

  DLLEXPORT void jsInterruptHandleCancel(JSInterruptHandle *handle) {
    if (!handle)
      return;
    std::lock_guard<std::mutex> lock(handle->mu);
    handle->cancel_requested = 1;
    if (handle->triggered_reason == 0)
      handle->triggered_reason = JSInterruptReason_CANCELLED;
    handle->fast_stop.store(handle->triggered_reason, std::memory_order_release);
  }

  DLLEXPORT void jsInterruptHandleExpireDeadline(JSInterruptHandle *handle) {
    if (!handle)
      return;
    std::lock_guard<std::mutex> lock(handle->mu);
    handle->deadline_us = 1; /* strictly in the past */
    if (handle->triggered_reason == 0)
      handle->triggered_reason = JSInterruptReason_WALL_DEADLINE;
    handle->fast_stop.store(handle->triggered_reason, std::memory_order_release);
  }

  DLLEXPORT void jsInterruptHandleSetDeadlineIn(JSInterruptHandle *handle,
                                                int64_t delay_ms) {
    if (!handle)
      return;
    std::lock_guard<std::mutex> lock(handle->mu);
    int64_t now_us = js_monotonic_us();
    if (delay_ms <= 0) {
      handle->deadline_us = 0;
      if (handle->triggered_reason == JSInterruptReason_WALL_DEADLINE)
        handle->triggered_reason = 0;
      handle->fast_stop.store(
          js_interrupt_effective_reason_locked(handle, now_us, true),
          std::memory_order_release);
      return;
    }
    int64_t delay_us = delay_ms > INT64_MAX / 1000 ? INT64_MAX : delay_ms * 1000;
    handle->deadline_us =
        now_us > INT64_MAX - delay_us ? INT64_MAX : now_us + delay_us;
    if (handle->triggered_reason == JSInterruptReason_WALL_DEADLINE)
      handle->triggered_reason = 0;
    handle->fast_stop.store(
        js_interrupt_effective_reason_locked(handle, now_us, true),
        std::memory_order_release);
  }

  DLLEXPORT void jsInterruptHandleResetBudget(JSInterruptHandle *handle,
                                              int64_t budget_ms) {
    if (!handle)
      return;
    std::lock_guard<std::mutex> lock(handle->mu);
    int64_t now_us = js_monotonic_us();
    handle->budget_used_us = 0;
    handle->budget_us =
        budget_ms <= 0
            ? 0
            : (budget_ms > INT64_MAX / 1000 ? INT64_MAX : budget_ms * 1000);
    handle->budget_generation++;
    /* If a JS window is currently active, anchor budget accounting at now so
       pre-reset time cannot leak into the new budget (wall_active_since_us is
       left untouched so activeWallTime stays monotonic). */
    if (handle->active)
      handle->active_since_us = now_us;
    if (handle->triggered_reason == JSInterruptReason_EXECUTION_BUDGET)
      handle->triggered_reason = 0;
    handle->fast_stop.store(
        js_interrupt_effective_reason_locked(handle, now_us, true),
        std::memory_order_release);
  }

  /* Pure read-only query: must never mutate triggered_reason. */
  DLLEXPORT int32_t jsInterruptHandleReason(JSInterruptHandle *handle) {
    if (!handle)
      return JSInterruptReason_NONE;
    std::lock_guard<std::mutex> lock(handle->mu);
    return js_interrupt_effective_reason_locked(handle, js_monotonic_us(), true);
  }

  DLLEXPORT int32_t jsRuntimeTakeInterruptReason(JSRuntime *rt) {
    if (!rt)
      return JSInterruptReason_NONE;
    RuntimeOpaque *opaque = (RuntimeOpaque *)JS_GetRuntimeOpaque(rt);
    if (!opaque)
      return JSInterruptReason_NONE;
    int32_t reason = opaque->last_interrupt_reason;
    opaque->last_interrupt_reason = JSInterruptReason_NONE;
    return reason;
  }

  DLLEXPORT void jsInterruptHandleResourceUsage(JSInterruptHandle *handle,
                                                int64_t *out, int32_t n) {
    if (!out || n < 11)
      return;
    for (int32_t i = 0; i < 11; i++)
      out[i] = 0;
    if (!handle)
      return;
    int64_t extra_wall_us = 0;
    int64_t is_executing = 0;
    int64_t cpu_us = 0;
    int64_t wall_us = 0;
    {
      std::lock_guard<std::mutex> lock(handle->mu);
      int64_t now_us = js_monotonic_us();
      cpu_us = handle->metrics.cpu_time_us.load(std::memory_order_relaxed);
      wall_us = handle->metrics.active_wall_time_us.load(std::memory_order_relaxed);
      if (handle->active) {
        is_executing = 1;
        if (now_us > handle->wall_active_since_us)
          extra_wall_us = now_us - handle->wall_active_since_us;
      }
    }
    out[0] = handle->metrics.malloc_bytes.load(std::memory_order_relaxed);
    out[1] = handle->metrics.malloc_limit.load(std::memory_order_relaxed);
    out[2] = handle->metrics.peak_malloc_bytes.load(std::memory_order_relaxed);
    out[3] = handle->metrics.malloc_count.load(std::memory_order_relaxed);
    out[4] = handle->metrics.external_owned_bytes.load(std::memory_order_relaxed);
    out[5] = handle->metrics.peak_external_owned_bytes.load(std::memory_order_relaxed);
    out[6] = cpu_us;
    out[7] = wall_us + extra_wall_us;
    out[8] = is_executing;
    out[9] = handle->metrics.eval_count.load(std::memory_order_relaxed);
    out[10] = handle->metrics.interrupt_poll_count.load(std::memory_order_relaxed);
  }

  DLLEXPORT void jsRuntimeResourceUsage(JSRuntime *rt, int64_t *out, int32_t n) {
    if (!out || n < 11)
      return;
    for (int32_t i = 0; i < 11; i++)
      out[i] = 0;
    if (!rt)
      return;
    RuntimeOpaque *opaque = (RuntimeOpaque *)JS_GetRuntimeOpaque(rt);
    if (!opaque || !opaque->tracker)
      return;
    int64_t extra_wall_us = 0;
    int64_t extra_cpu_us = 0;
    int64_t is_executing = 0;
    if (opaque->local_active) {
      is_executing = 1;
      int64_t now_us = js_monotonic_us();
      if (now_us > opaque->local_active_since_us)
        extra_wall_us = now_us - opaque->local_active_since_us;
      if (opaque->cpu_clock_started) {
        int64_t cpu_us = js_thread_cpu_us();
        if (cpu_us > opaque->local_active_cpu_since_us)
          extra_cpu_us = cpu_us - opaque->local_active_cpu_since_us;
      } else {
        extra_cpu_us = extra_wall_us;
      }
    }
    const RuntimeMetrics &m = *opaque->tracker->active;
    out[0] = m.malloc_bytes.load(std::memory_order_relaxed);
    out[1] = m.malloc_limit.load(std::memory_order_relaxed);
    out[2] = m.peak_malloc_bytes.load(std::memory_order_relaxed);
    out[3] = m.malloc_count.load(std::memory_order_relaxed);
    out[4] = m.external_owned_bytes.load(std::memory_order_relaxed);
    out[5] = m.peak_external_owned_bytes.load(std::memory_order_relaxed);
    out[6] = m.cpu_time_us.load(std::memory_order_relaxed) + extra_cpu_us;
    out[7] = m.active_wall_time_us.load(std::memory_order_relaxed) + extra_wall_us;
    out[8] = is_executing;
    out[9] = m.eval_count.load(std::memory_order_relaxed);
    out[10] = m.interrupt_poll_count.load(std::memory_order_relaxed);
  }

  DLLEXPORT JSModuleSlot *jsNewModuleSlot(void) {
    return new (std::nothrow) JSModuleSlot();
  }

  DLLEXPORT void jsModuleSlotResolve(JSModuleSlot *slot, const char *source, size_t len) {
    if (!slot)
      return;
    bool destroy = false;
    {
      std::lock_guard<std::mutex> lock(slot->mu);
      if (slot->state == 0) {
        char *copy = len < SIZE_MAX ? static_cast<char *>(malloc(len + 1)) : nullptr;
        if (copy) {
          if (len > 0 && source)
            memcpy(copy, source, len);
          copy[len] = '\0';
          slot->source = copy;
          slot->state = 1;
        } else {
          slot->state = 2;
        }
      }
      destroy = (--slot->ref_count == 0);
      if (!destroy)
        slot->cv.notify_one();
    }
    if (destroy)
      delete slot;
  }

  DLLEXPORT void jsModuleSlotReject(JSModuleSlot *slot) {
    if (!slot)
      return;
    bool destroy = false;
    {
      std::lock_guard<std::mutex> lock(slot->mu);
      if (slot->state == 0)
        slot->state = 2;
      destroy = (--slot->ref_count == 0);
      if (!destroy)
        slot->cv.notify_one();
    }
    if (destroy)
      delete slot;
  }

  DLLEXPORT char *jsModuleSlotWait(JSModuleSlot *slot,
                                   JSInterruptHandle *handle,
                                   int32_t *out_status) {
    if (out_status)
      *out_status = 1;
    if (!slot)
      return nullptr;
    char *result = nullptr;
    int32_t status = 1;
    bool destroy = false;
    {
      std::unique_lock<std::mutex> lock(slot->mu);
      while (slot->state == 0) {
        if (handle && jsInterruptHandleReason(handle) != JSInterruptReason_NONE) {
          slot->state = 3;
          break;
        }
        slot->cv.wait_for(lock, std::chrono::milliseconds(5));
      }
      if (slot->state == 1) {
        result = slot->source;
        slot->source = nullptr;
        status = 0;
      } else if (slot->state == 2) {
        status = 1;
      } else {
        if (slot->source) {
          free(slot->source);
          slot->source = nullptr;
        }
        status = 2;
      }
      destroy = (--slot->ref_count == 0);
    }
    if (destroy)
      delete slot;
    if (out_status)
      *out_status = status;
    return result;
  }

  DLLEXPORT void jsFreeModuleSource(char *source) {
    free(source);
  }

  DLLEXPORT JSRuntime *jsNewRuntime(JSChannel channel, int64_t timeout)
  {
    return jsNewRuntimeEx(channel, timeout, 0);
  }

  DLLEXPORT JSRuntime *jsNewRuntimeEx(JSChannel channel, int64_t timeout,
                                      int32_t scrub_memory_on_free)
  {
    auto *tracker = new (std::nothrow) RuntimeAllocTracker();
    if (!tracker)
      return nullptr;
    JSRuntime *rt = JS_NewRuntime2(
        scrub_memory_on_free ? &scrub_malloc_funcs : &tracked_malloc_funcs,
        tracker);
    if (!rt) {
      delete tracker;
      return nullptr;
    }
    int64_t timeout_us =
        timeout <= 0
            ? 0
            : (timeout > INT64_MAX / 1000 ? INT64_MAX : timeout * 1000);
    auto *opaque = new (std::nothrow) RuntimeOpaque{
        channel,
        timeout_us,
        0,
        0,
        scrub_memory_on_free != 0,
        nullptr,
        JSInterruptReason_NONE,
        tracker,
        0,
        0,
        false,
        false,
        0,
        {},
    };
    if (!opaque) {
      JS_FreeRuntime(rt);
      delete tracker;
      return nullptr;
    }
    JS_SetRuntimeOpaque(rt, opaque);
    JS_SetHostPromiseRejectionTracker(rt, js_promise_rejection_tracker, opaque);
    JS_SetModuleLoaderFunc(rt, nullptr, js_module_loader, opaque);
    JS_SetInterruptHandler(rt, js_interrupt_handler, opaque);
    return rt;
  }

  DLLEXPORT uint32_t jsNewClass(JSContext *ctx, const char *name)
  {
    /* Allocate the class id once per process: JS_NewClassID only allocates
       while the id is 0, and ids are global and limited to 16 bits. */
    JSClassID QJSClassId = g_dart_object_class_id.load(std::memory_order_acquire);
    if (QJSClassId == 0) {
      std::lock_guard<std::mutex> lock(g_dart_class_id_mu);
      QJSClassId = g_dart_object_class_id.load(std::memory_order_relaxed);
      if (QJSClassId == 0) {
        JSClassID allocated = 0;
        QJSClassId = JS_NewClassID(&allocated);
        g_dart_object_class_id.store(QJSClassId, std::memory_order_release);
      }
    }
    JSRuntime *rt = JS_GetRuntime(ctx);
    if (!JS_IsRegisteredClass(rt, QJSClassId))
    {
      JSClassDef def{
          name,
          // destructor
          [](JSRuntime *rt, JSValue obj) noexcept
          {
            JSClassID classid = JS_GetClassID(obj);
            void *opaque = JS_GetOpaque(obj, classid);
            RuntimeOpaque *runtimeOpaque = (RuntimeOpaque *)JS_GetRuntimeOpaque(rt);
            if (runtimeOpaque == nullptr || runtimeOpaque->channel == nullptr)
              return;
            try {
              runtimeOpaque->freed_dart_objects.push_back(
                  reinterpret_cast<uintptr_t>(opaque));
              runtimeOpaque->freed_dart_count =
                  static_cast<int32_t>(runtimeOpaque->freed_dart_objects.size());
            } catch (...) {
            }
          }};
      int e = JS_NewClass(rt, QJSClassId, &def);
      if (e < 0)
      {
        JS_ThrowInternalError(ctx, "Cant register class %s", name);
        return 0;
      }
    }
    return QJSClassId;
  }

  DLLEXPORT int32_t *jsRuntimeFreedCountPtr(JSRuntime *rt)
  {
    if (!rt)
      return nullptr;
    RuntimeOpaque *opaque = (RuntimeOpaque *)JS_GetRuntimeOpaque(rt);
    return opaque ? &opaque->freed_dart_count : nullptr;
  }

  DLLEXPORT size_t jsDrainFreedDartObjects(JSRuntime *rt, uintptr_t *out, size_t cap)
  {
    if (!rt || !out || cap == 0)
      return 0;
    RuntimeOpaque *opaque = (RuntimeOpaque *)JS_GetRuntimeOpaque(rt);
    if (!opaque || opaque->freed_dart_objects.empty())
      return 0;
    auto &vec = opaque->freed_dart_objects;
    size_t n = vec.size() < cap ? vec.size() : cap;
    size_t start = vec.size() - n;
    memcpy(out, vec.data() + start, n * sizeof(uintptr_t));
    vec.resize(start);
    opaque->freed_dart_count = static_cast<int32_t>(vec.size());
    return n;
  }

  DLLEXPORT void *jsGetObjectOpaque(JSValue *obj, uint32_t classid)
  {
    return JS_GetOpaque(*obj, classid);
  }

  DLLEXPORT JSValue *jsNewObjectClass(JSContext *ctx, uint32_t QJSClassId, void *opaque)
  {
    JSValue val = JS_NewObjectClass(ctx, QJSClassId);
    if (!JS_IsException(val))
      JS_SetOpaque(val, opaque);
    return js_box_value(ctx, val);
  }

  DLLEXPORT void jsSetMaxStackSize(JSRuntime *rt, size_t stack_size)
  {
    JS_SetMaxStackSize(rt, stack_size);
  }

  DLLEXPORT void jsSetMemoryLimit(JSRuntime *rt, size_t limit)
  {
    if (!rt)
      return;
    JS_SetMemoryLimit(rt, limit);
    RuntimeOpaque *opaque = (RuntimeOpaque *)JS_GetRuntimeOpaque(rt);
    if (opaque && opaque->tracker)
      opaque->tracker->set_limit(limit);
  }

  DLLEXPORT void jsSetStripInfo(JSRuntime *rt, int32_t flags)
  {
    JS_SetStripInfo(rt, flags);
  }

  DLLEXPORT int32_t jsGetStripInfo(JSRuntime *rt)
  {
    return JS_GetStripInfo(rt);
  }

  DLLEXPORT void jsRunGC(JSRuntime *rt)
  {
    if (rt) {
      auto *opaque = static_cast<RuntimeOpaque *>(JS_GetRuntimeOpaque(rt));
      js_eval_cache_clear_ctx(opaque, nullptr);
    }
    JS_RunGC(rt);
    js_ext_buf_pool_drain_large();
  }

  DLLEXPORT int32_t jsTrimNativeHeap(void)
  {
    int32_t drained = js_ext_buf_pool_drain() ? 1 : 0;
#if defined(__GLIBC__)
    return (malloc_trim(0) || drained) ? 1 : 0;
#elif defined(__ANDROID__)
    // mallopt() is only available since API 26 (M_PURGE since API 28), while this
    // library supports minSdk 21. Resolve it at runtime so that builds targeting
    // older API levels link everywhere, old devices simply report "no trim",
    // and API 28+ devices still get the purge.
    typedef int (*MalloptFn)(int, int);
    static MalloptFn mallopt_fn = (MalloptFn)dlsym(RTLD_DEFAULT, "mallopt");
    return ((mallopt_fn != nullptr && mallopt_fn(M_PURGE, 0)) || drained) ? 1 : 0;
#elif defined(__APPLE__)
    malloc_zone_pressure_relief(NULL, 0);
    return 1;
#else
    return drained;
#endif
  }

  DLLEXPORT void jsNativeHeapUsage(int64_t *out, int32_t n)
  {
    if (!out || n < 4)
      return;
    out[0] = out[1] = out[2] = out[3] = 0;
#if defined(__GLIBC__) && defined(__GLIBC_PREREQ)
#if __GLIBC_PREREQ(2, 33)
    struct mallinfo2 info = mallinfo2();
    out[0] = (int64_t)info.arena;
    out[1] = (int64_t)info.uordblks;
    out[2] = (int64_t)info.fordblks;
    out[3] = (int64_t)info.hblkhd;
#endif
#endif
  }

  /* out[0..12]: malloc_size, malloc_limit, memory_used_size, malloc_count,
     memory_used_count, atom_count, atom_size, str_count, str_size,
     obj_count, obj_size, prop_count, prop_size (n must be >= 13).
     If n >= 26, also fills out[13..25]: shape_count, shape_size,
     js_func_count, js_func_size, js_func_code_size, js_func_pc2line_count,
     js_func_pc2line_size, c_func_count, array_count, fast_array_count,
     fast_array_elements, binary_object_count, binary_object_size. */
  DLLEXPORT void jsComputeMemoryUsage(JSRuntime *rt, int64_t *out, int32_t n)
  {
    if (!rt || !out || n < 13)
      return;
    JSMemoryUsage s;
    JS_ComputeMemoryUsage(rt, &s);
    out[0] = s.malloc_size;
    out[1] = s.malloc_limit;
    out[2] = s.memory_used_size;
    out[3] = s.malloc_count;
    out[4] = s.memory_used_count;
    out[5] = s.atom_count;
    out[6] = s.atom_size;
    out[7] = s.str_count;
    out[8] = s.str_size;
    out[9] = s.obj_count;
    out[10] = s.obj_size;
    out[11] = s.prop_count;
    out[12] = s.prop_size;
    if (n >= 26) {
      out[13] = s.shape_count;
      out[14] = s.shape_size;
      out[15] = s.js_func_count;
      out[16] = s.js_func_size;
      out[17] = s.js_func_code_size;
      out[18] = s.js_func_pc2line_count;
      out[19] = s.js_func_pc2line_size;
      out[20] = s.c_func_count;
      out[21] = s.array_count;
      out[22] = s.fast_array_count;
      out[23] = s.fast_array_elements;
      out[24] = s.binary_object_count;
      out[25] = s.binary_object_size;
    }
  }

  static void js_end_call(JSRuntime *rt);

  DLLEXPORT void jsFreeRuntime(JSRuntime *rt)
  {
    if (!rt)
      return;
    RuntimeOpaque *opaque = (RuntimeOpaque *)JS_GetRuntimeOpaque(rt);
    RuntimeAllocTracker *tracker = opaque ? opaque->tracker : nullptr;
    if (opaque) {
      js_eval_cache_clear_ctx(opaque, nullptr);
      if (opaque->call_depth > 0) {
        opaque->call_depth = 1;
        js_end_call(rt);
      }
      opaque->channel = nullptr;
    }
    /* Keep RuntimeOpaque & tracker alive during JS_FreeRuntime so owned-buffer
       finalizers and allocator frees update external/heap accounting cleanly,
       while DartObject destructors skip calling Dart (channel == nullptr). */
    JS_FreeRuntime(rt);
    js_ext_buf_pool_drain_large();
    if (tracker)
      tracker->active = &tracker->local;
    delete opaque;
    delete tracker;
  }

  DLLEXPORT JSValue *jsNewCFunction(JSContext *ctx, JSValue *funcData)
  {
    return js_box_value(ctx, JS_NewCFunctionData(ctx, js_channel, 0, 0, 1, funcData));
  }

  DLLEXPORT JSValue *jsGetGlobalObject(JSContext *ctx)
  {
    return js_box_value(ctx, JS_GetGlobalObject(ctx));
  }

  DLLEXPORT JSContext *jsNewContext(JSRuntime *rt)
  {
    JS_UpdateStackTop(rt);
    JSContext *ctx = JS_NewContext(rt);
    return ctx;
  }

  DLLEXPORT void jsFreeContext(JSContext *ctx)
  {
    if (ctx) {
      JSRuntime *rt = JS_GetRuntime(ctx);
      auto *opaque = static_cast<RuntimeOpaque *>(JS_GetRuntimeOpaque(rt));
      js_eval_cache_clear_ctx(opaque, ctx);
    }
    JS_FreeContext(ctx);
    js_ext_buf_pool_drain_large();
  }

  DLLEXPORT JSRuntime *jsGetRuntime(JSContext *ctx)
  {
    return JS_GetRuntime(ctx);
  }

  static void js_begin_call(JSRuntime *rt) {
    JS_UpdateStackTop(rt);
    RuntimeOpaque *opaque = (RuntimeOpaque *)JS_GetRuntimeOpaque(rt);
    if (!opaque)
      return;
    if (opaque->call_depth == 0) {
      int64_t now_us = 0;
      if (opaque->interrupt) {
        std::lock_guard<std::mutex> lock(opaque->interrupt->mu);
        now_us = js_monotonic_us();
        opaque->interrupt->active = true;
        opaque->interrupt->active_since_us = now_us;
        opaque->interrupt->wall_active_since_us = now_us;
        opaque->observed_budget_generation = opaque->interrupt->budget_generation;
        if (js_interrupt_effective_reason_locked(opaque->interrupt, now_us, true) != 0)
          qjs_force_interrupt_poll_rt(rt);
      } else {
        now_us = js_monotonic_us();
      }
      opaque->start_us = now_us;
      opaque->local_active = true;
      opaque->local_active_since_us = now_us;
      opaque->local_active_cpu_since_us = 0;
      opaque->cpu_clock_started = false;
      if (opaque->tracker)
        opaque->tracker->inc_eval_count();
    } else if (opaque->interrupt &&
               opaque->interrupt->fast_stop.load(std::memory_order_acquire) != 0) {
      qjs_force_interrupt_poll_rt(rt);
    }
    opaque->call_depth++;
  }

  static void js_end_call(JSRuntime *rt) {
    RuntimeOpaque *opaque = (RuntimeOpaque *)JS_GetRuntimeOpaque(rt);
    if (!opaque || opaque->call_depth <= 0)
      return;
    opaque->call_depth--;
    if (opaque->call_depth == 0) {
      js_flush_active_metrics(opaque, true);
      opaque->start_us = 0;
    }
  }

  DLLEXPORT void jsBeginCall(JSContext *ctx)
  {
    js_begin_call(JS_GetRuntime(ctx));
  }

  DLLEXPORT void jsEndCall(JSContext *ctx)
  {
    js_end_call(JS_GetRuntime(ctx));
  }

  DLLEXPORT JSValue *jsEval(JSContext *ctx, const char *input, size_t input_len, const char *filename, int32_t eval_flags)
  {
    JSRuntime *rt = JS_GetRuntime(ctx);
    js_begin_call(rt);
    JSValue val = JS_Eval(ctx, input, input_len,
                          filename ? filename : kDefaultEvalFilename, eval_flags);
    js_end_call(rt);
    return js_box_value(ctx, val);
  }

  DLLEXPORT JSValue *jsEvalJson(JSContext *ctx, const char *input, size_t input_len, const char *filename)
  {
    JSRuntime *rt = JS_GetRuntime(ctx);
    js_begin_call(rt);
    JSValue val = JS_Eval(ctx, input, input_len,
                          filename ? filename : kDefaultEvalFilename,
                          JS_EVAL_TYPE_GLOBAL);
    if (JS_IsException(val)) {
      js_end_call(rt);
      return js_box_value(ctx, val);
    }
    JSValue json_val = JS_JSONStringify(ctx, val, JS_UNDEFINED, JS_UNDEFINED);
    JS_FreeValue(ctx, val);
    js_end_call(rt);
    return js_box_value(ctx, json_val);
  }

  DLLEXPORT int32_t jsSetGlobalProperty(JSContext *ctx, const char *name, JSValue *val)
  {
    JSValue global = JS_GetGlobalObject(ctx);
    int32_t ret = JS_SetPropertyStr(ctx, global, name, *val);
    delete val;
    JS_FreeValue(ctx, global);
    return ret;
  }

  DLLEXPORT int32_t jsInspectObject(JSContext *ctx, JSValueConst *val,
                                    uint32_t dart_class_id, int64_t *out_info)
  {
    QjsObjectInfo info;
    int ret = qjs_inspect_object(ctx, *val, dart_class_id, &info);
    if (ret < 0)
      return ret;
    if (info.kind == QJS_OBJ_TYPED_ARRAY)
      bridge_typed_array_data_calls.fetch_add(1, std::memory_order_relaxed);
    out_info[0] = info.kind;
    out_info[1] = info.ta_type;
    out_info[2] = static_cast<int64_t>(reinterpret_cast<uintptr_t>(info.data));
    out_info[3] = static_cast<int64_t>(info.byte_length);
    out_info[4] = static_cast<int64_t>(reinterpret_cast<uintptr_t>(info.opaque));
    out_info[5] = static_cast<int64_t>(info.array_len);
    out_info[6] = static_cast<int64_t>(info.is_fast_array);
    out_info[7] = static_cast<int64_t>(reinterpret_cast<uintptr_t>(JS_VALUE_GET_PTR(*val)));
    return 0;
  }

  DLLEXPORT int32_t jsValueGetTag(JSValue *val)
  {
    return JS_VALUE_GET_TAG(*val);
  }

  DLLEXPORT void *jsValueGetPtr(JSValue *val)
  {
    return JS_VALUE_GET_PTR(*val);
  }

  DLLEXPORT int32_t jsTagIsFloat64(int32_t tag)
  {
    return JS_TAG_IS_FLOAT64(tag);
  }

  DLLEXPORT JSValue *jsNewBool(JSContext *ctx, int32_t val)
  {
    return js_box_value(ctx, JS_NewBool(ctx, val));
  }

  DLLEXPORT JSValue *jsNewInt64(JSContext *ctx, int64_t val)
  {
    return js_box_value(ctx, JS_NewInt64(ctx, val));
  }

  DLLEXPORT JSValue *jsNewBigInt64(JSContext *ctx, int64_t v)
  {
    return js_box_value(ctx, JS_NewBigInt64(ctx, v));
  }

  DLLEXPORT JSValue *jsNewFloat64(JSContext *ctx, double val)
  {
    return js_box_value(ctx, JS_NewFloat64(ctx, val));
  }

  DLLEXPORT JSValue *jsNewString(JSContext *ctx, const char *str, size_t len)
  {
    return js_box_value(ctx, JS_NewStringLen(ctx, str, len));
  }

  DLLEXPORT JSValue *jsNewStringLatin1(JSContext *ctx, const uint8_t *buf, uint32_t len)
  {
    return js_box_value(ctx, qjs_new_string_latin1(ctx, buf, len));
  }

  DLLEXPORT JSValue *jsNewStringUtf16(JSContext *ctx, const uint16_t *buf, uint32_t len)
  {
    return js_box_value(ctx, qjs_new_string_utf16(ctx, buf, len));
  }

  DLLEXPORT const void *jsGetStringRaw(JSContext *ctx, JSValueConst *val,
                                       uint32_t *out_len, int32_t *out_is_wide,
                                       JSValue **out_owned_val)
  {
    const void *ptr = nullptr;
    uint32_t len = 0;
    uint8_t is_wide = 0;
    JSValue owned = JS_UNDEFINED;
    if (out_owned_val)
      *out_owned_val = nullptr;
    if (qjs_string_get_raw(ctx, *val, &ptr, &len, &is_wide, &owned) < 0)
      return nullptr;
    if (out_len)
      *out_len = len;
    if (out_is_wide)
      *out_is_wide = is_wide;
    if (!JS_IsUndefined(owned)) {
      if (out_owned_val) {
        JSValue *boxed = new (std::nothrow) JSValue(owned);
        if (!boxed) {
          JS_FreeValue(ctx, owned);
          JS_ThrowOutOfMemory(ctx);
          return nullptr;
        }
        *out_owned_val = boxed;
      } else {
        JS_FreeValue(ctx, owned);
        return nullptr;
      }
    }
    return ptr;
  }

  DLLEXPORT JSValue *jsNewArrayBufferCopy(JSContext *ctx, const uint8_t *buf, size_t len)
  {
    return js_box_value(ctx, JS_NewArrayBufferCopy(ctx, buf, len));
  }

  DLLEXPORT uint8_t *jsAllocBuffer(size_t len)
  {
    bridge_alloc_calls.fetch_add(1, std::memory_order_relaxed);
    bridge_alloc_bytes.fetch_add(len, std::memory_order_relaxed);
    return (uint8_t *)malloc(len == 0 ? 1 : len);
  }

  DLLEXPORT void jsFreeBuffer(uint8_t *buf)
  {
    if (!buf)
      return;
    bridge_free_calls.fetch_add(1, std::memory_order_relaxed);
    free(buf);
  }

  DLLEXPORT void *jsLibcAlloc(size_t size)
  {
    return malloc(size == 0 ? 1 : size);
  }

  DLLEXPORT void jsLibcFree(void *ptr)
  {
    if (!ptr)
      return;
    free(ptr);
  }

  DLLEXPORT uint8_t *jsAllocPooledBuffer(size_t len)
  {
    void *token = nullptr;
    uint8_t *ptr = js_ext_buf_alloc(len == 0 ? 1 : len, &token);
    if (!ptr)
      return nullptr;
    bridge_alloc_calls.fetch_add(1, std::memory_order_relaxed);
    bridge_alloc_bytes.fetch_add(len, std::memory_order_relaxed);
    return ptr;
  }

  DLLEXPORT void jsFreePooledBuffer(uint8_t *buf)
  {
    if (!buf)
      return;
    bridge_free_calls.fetch_add(1, std::memory_order_relaxed);
    jsReleaseExternalBuffer(reinterpret_cast<ExtBufHeader *>(buf) - 1);
  }

  DLLEXPORT void jsMemcpy(uint8_t *dst, const uint8_t *src, size_t len)
  {
    bridge_memcpy_calls.fetch_add(1, std::memory_order_relaxed);
    bridge_memcpy_bytes.fetch_add(len, std::memory_order_relaxed);
    memcpy(dst, src, len);
  }

  static void js_free_owned_buffer(JSRuntime *rt, void *opaque, void *ptr)
  {
    size_t len = static_cast<size_t>(reinterpret_cast<uintptr_t>(opaque));
    if (rt && len > 0) {
      auto *runtime = static_cast<RuntimeOpaque *>(JS_GetRuntimeOpaque(rt));
      if (runtime && runtime->tracker)
        runtime->tracker->sub_external(static_cast<int64_t>(len));
    }
    bridge_free_calls.fetch_add(1, std::memory_order_relaxed);
    free(ptr);
  }

  static void js_free_scrubbed_owned_buffer(JSRuntime *rt, void *opaque, void *ptr)
  {
    jsSecureZero(ptr, reinterpret_cast<uintptr_t>(opaque));
    js_free_owned_buffer(rt, opaque, ptr);
  }

  static void js_free_pooled_owned_buffer(JSRuntime *rt, void *opaque, void *ptr)
  {
    size_t len = static_cast<size_t>(reinterpret_cast<uintptr_t>(opaque));
    if (rt && len > 0) {
      auto *runtime = static_cast<RuntimeOpaque *>(JS_GetRuntimeOpaque(rt));
      if (runtime && runtime->tracker)
        runtime->tracker->sub_external(static_cast<int64_t>(len));
    }
    bridge_free_calls.fetch_add(1, std::memory_order_relaxed);
    if (ptr)
      jsReleaseExternalBuffer(reinterpret_cast<ExtBufHeader *>(ptr) - 1);
  }

  static void js_free_scrubbed_pooled_owned_buffer(JSRuntime *rt, void *opaque, void *ptr)
  {
    size_t len = static_cast<size_t>(reinterpret_cast<uintptr_t>(opaque));
    jsSecureZero(ptr, len);
    if (rt && len > 0) {
      auto *runtime = static_cast<RuntimeOpaque *>(JS_GetRuntimeOpaque(rt));
      if (runtime && runtime->tracker)
        runtime->tracker->sub_external(static_cast<int64_t>(len));
    }
    bridge_free_calls.fetch_add(1, std::memory_order_relaxed);
    if (ptr)
      free(reinterpret_cast<ExtBufHeader *>(ptr) - 1);
  }

  static JSValue js_new_owned_array_buffer(JSContext *ctx, uint8_t *buf, size_t len)
  {
    JSRuntime *rt = JS_GetRuntime(ctx);
    auto *runtime = static_cast<RuntimeOpaque *>(JS_GetRuntimeOpaque(rt));
    bool scrub = runtime && runtime->scrub_memory_on_free;
    JSFreeArrayBufferDataFunc *free_func = scrub ? js_free_scrubbed_owned_buffer
                                                : js_free_owned_buffer;
    /* Capture the original allocation length for both external-byte accounting
       and scrubbing across transfer() and runtime teardown. */
    void *opaque = reinterpret_cast<void *>(static_cast<uintptr_t>(len));
    if (runtime && runtime->tracker && len > 0)
      runtime->tracker->add_external(static_cast<int64_t>(len));
    JSValue ret = JS_NewArrayBuffer(ctx, buf, len, free_func, opaque, 0);
    if (JS_IsException(ret))
      free_func(rt, opaque, buf);
    return ret;
  }

  static JSValue js_new_pooled_owned_array_buffer(JSContext *ctx, uint8_t *buf, size_t len)
  {
    JSRuntime *rt = JS_GetRuntime(ctx);
    auto *runtime = static_cast<RuntimeOpaque *>(JS_GetRuntimeOpaque(rt));
    bool scrub = runtime && runtime->scrub_memory_on_free;
    JSFreeArrayBufferDataFunc *free_func = scrub
                                               ? js_free_scrubbed_pooled_owned_buffer
                                               : js_free_pooled_owned_buffer;
    void *opaque = reinterpret_cast<void *>(static_cast<uintptr_t>(len));
    if (runtime && runtime->tracker && len > 0)
      runtime->tracker->add_external(static_cast<int64_t>(len));
    JSValue ret = JS_NewArrayBuffer(ctx, buf, len, free_func, opaque, 0);
    if (JS_IsException(ret))
      free_func(rt, opaque, buf);
    return ret;
  }

  DLLEXPORT JSValue *jsNewArrayBufferOwned(JSContext *ctx, uint8_t *buf, size_t len)
  {
    return js_box_value(ctx, js_new_owned_array_buffer(ctx, buf, len));
  }

  DLLEXPORT JSValue *jsNewArray(JSContext *ctx)
  {
    return js_box_value(ctx, JS_NewArray(ctx));
  }

  DLLEXPORT JSValue *jsNewObject(JSContext *ctx)
  {
    return js_box_value(ctx, JS_NewObject(ctx));
  }

  DLLEXPORT void jsFreeValue(JSContext *ctx, JSValue *v, int32_t free)
  {
    JS_FreeValue(ctx, *v);
    if (free)
      delete v;
  }

  DLLEXPORT void jsFreeValueRT(JSRuntime *rt, JSValue *v, int32_t free)
  {
    JS_FreeValueRT(rt, *v);
    if (free)
      delete v;
  }

  DLLEXPORT JSValue *jsDupValue(JSContext *ctx, JSValueConst *v)
  {
    return js_box_value(ctx, JS_DupValue(ctx, *v));
  }

  DLLEXPORT JSValue *jsDupValueRT(JSRuntime *rt, JSValue *v)
  {
    return js_box_value_rt(rt, JS_DupValueRT(rt, *v));
  }

  DLLEXPORT int32_t jsToBool(JSContext *ctx, JSValueConst *val)
  {
    return JS_ToBool(ctx, *val);
  }

  DLLEXPORT int64_t jsToInt64(JSContext *ctx, JSValueConst *val)
  {
    int64_t p;
    JS_ToInt64(ctx, &p, *val);
    return p;
  }

  DLLEXPORT double jsToFloat64(JSContext *ctx, JSValueConst *val)
  {
    double p;
    JS_ToFloat64(ctx, &p, *val);
    return p;
  }

  DLLEXPORT const char *jsToCString(JSContext *ctx, JSValueConst *val, size_t *plen)
  {
    int32_t tag = JS_VALUE_GET_TAG(*val);
    if (tag == JS_TAG_STRING || tag == JS_TAG_STRING_ROPE)
      return JS_ToCStringLen(ctx, plen, *val);
    JSRuntime *rt = JS_GetRuntime(ctx);
    js_begin_call(rt);
    const char *ret = JS_ToCStringLen(ctx, plen, *val);
    js_end_call(rt);
    return ret;
  }

  DLLEXPORT void jsFreeCString(JSContext *ctx, const char *ptr)
  {
    return JS_FreeCString(ctx, ptr);
  }

  DLLEXPORT uint8_t *jsGetArrayBuffer(JSContext *ctx, size_t *psize, JSValueConst *obj)
  {
    uint8_t *ptr = JS_GetArrayBuffer(ctx, psize, *obj);
    /* The host uses this as a probe on every object, and QuickJS reports "not
       an ArrayBuffer" by throwing. Drop that exception so it cannot resurface
       later as a bogus failure of an unrelated call. */
    if (ptr == NULL)
      JS_FreeValue(ctx, JS_GetException(ctx));
    return ptr;
  }

  // Create a JS TypedArray of `type` (JSTypedArrayEnum) from a raw byte buffer.
  DLLEXPORT JSValue *jsNewTypedArray(JSContext *ctx, const uint8_t *buf, size_t len, int32_t type)
  {
    JSValue arrayBuffer = JS_NewArrayBufferCopy(ctx, buf, len);
    if (JS_IsException(arrayBuffer))
      return js_box_value(ctx, arrayBuffer);
    // The typed array constructor reads argv[0]=buffer, argv[1]=offset,
    // argv[2]=length; pass undefined offset/length to view the whole buffer.
    JSValueConst argv[3] = {arrayBuffer, JS_UNDEFINED, JS_UNDEFINED};
    JSValue ta = JS_NewTypedArray(ctx, 3, argv, (JSTypedArrayEnum)type);
    JS_FreeValue(ctx, arrayBuffer);
    return js_box_value(ctx, ta);
  }

  DLLEXPORT JSValue *jsNewTypedArrayOwned(JSContext *ctx, uint8_t *buf, size_t len, int32_t type)
  {
    bridge_owned_typed_array_calls.fetch_add(1, std::memory_order_relaxed);
    JSValue arrayBuffer = js_new_owned_array_buffer(ctx, buf, len);
    if (JS_IsException(arrayBuffer))
      return js_box_value(ctx, arrayBuffer);
    JSValueConst argv[3] = {arrayBuffer, JS_UNDEFINED, JS_UNDEFINED};
    JSValue ta = JS_NewTypedArray(ctx, 3, argv, (JSTypedArrayEnum)type);
    JS_FreeValue(ctx, arrayBuffer);
    return js_box_value(ctx, ta);
  }

  /* ---- Fused single-FFI fast bridge (jsEvalFast / jsCallFast) ---- */

  enum FastArgTag : uint8_t {
    FAST_ARG_UNDEFINED = 0,
    FAST_ARG_BOOL_FALSE = 1,
    FAST_ARG_BOOL_TRUE = 2,
    FAST_ARG_INT64 = 3,
    FAST_ARG_FLOAT64 = 4,
    FAST_ARG_STR8 = 5,
    FAST_ARG_STR16 = 6,
    FAST_ARG_TYPED_ARRAY_OWNED = 7,
    FAST_ARG_ARRAY_BUFFER_OWNED = 8,
    FAST_ARG_JSVALUE_HANDLE = 9,
    FAST_ARG_BIGINT64 = 10,
    FAST_ARG_TYPED_ARRAY_TRANSFER = 11,
    FAST_ARG_LIST = 12,
    FAST_ARG_MAP = 13,
    FAST_ARG_BACKREF = 14,
    FAST_ARG_TYPED_ARRAY_INLINE = 15,
    FAST_ARG_ARRAY_BUFFER_INLINE = 16,
    FAST_ARG_TYPED_ARRAY_POOLED = 17,
    FAST_ARG_ARRAY_BUFFER_POOLED = 18,
  };

  enum FastResKind : int64_t {
    FAST_RES_NULL_OR_UNDEF = 0,
    FAST_RES_BOOL = 1,
    FAST_RES_INT64 = 2,
    FAST_RES_FLOAT64 = 3,
    FAST_RES_STR8_INLINE = 4,
    FAST_RES_STR16_INLINE = 5,
    FAST_RES_STR_LONG = 6,
    FAST_RES_TYPED_ARRAY_INLINE = 7,
    FAST_RES_TYPED_ARRAY_EXTERNAL = 8,
    FAST_RES_ARRAY_BUFFER_INLINE = 9,
    FAST_RES_ARRAY_BUFFER_EXTERNAL = 10,
    FAST_RES_EXCEPTION = 11,
    FAST_RES_HANDLE = 12,
    FAST_RES_BIGINT64 = 13,
    FAST_RES_DART_OBJECT = 14,
    FAST_RES_WIRE_INLINE = 15,
    FAST_RES_WIRE_ALLOC = 16,
  };

  static constexpr size_t kFastResHeaderBytes = 64;

  static inline uint32_t fast_read_u32(const uint8_t *p)
  {
    uint32_t v;
    memcpy(&v, p, sizeof(v));
    return v;
  }

  static inline int32_t fast_read_i32(const uint8_t *p)
  {
    int32_t v;
    memcpy(&v, p, sizeof(v));
    return v;
  }

  static inline uint64_t fast_read_u64(const uint8_t *p)
  {
    uint64_t v;
    memcpy(&v, p, sizeof(v));
    return v;
  }

  static inline int64_t fast_read_i64(const uint8_t *p)
  {
    int64_t v;
    memcpy(&v, p, sizeof(v));
    return v;
  }

  static inline double fast_read_f64(const uint8_t *p)
  {
    double v;
    memcpy(&v, p, sizeof(v));
    return v;
  }

  static void js_fast_release_unconsumed_args(const uint8_t *arg_buf,
                                              size_t pos, size_t arg_bytes,
                                              bool scrub)
  {
    if (!arg_buf)
      return;
    while (pos < arg_bytes) {
      uint8_t tag = arg_buf[pos++];
      switch (tag) {
      case FAST_ARG_UNDEFINED:
      case FAST_ARG_BOOL_FALSE:
      case FAST_ARG_BOOL_TRUE:
        break;
      case FAST_ARG_INT64:
      case FAST_ARG_FLOAT64:
      case FAST_ARG_JSVALUE_HANDLE:
      case FAST_ARG_BIGINT64:
        if (arg_bytes - pos < 8)
          return;
        pos += 8;
        break;
      case FAST_ARG_STR8: {
        if (arg_bytes - pos < 4)
          return;
        uint32_t len = fast_read_u32(arg_buf + pos);
        pos += 4;
        if (len > arg_bytes - pos)
          return;
        pos += len;
        break;
      }
      case FAST_ARG_STR16: {
        if (arg_bytes - pos < 4)
          return;
        uint32_t len = fast_read_u32(arg_buf + pos);
        pos += 4;
        if (len > (arg_bytes - pos) / 2)
          return;
        pos += static_cast<size_t>(len) * 2;
        break;
      }
      case FAST_ARG_TYPED_ARRAY_OWNED:
      case FAST_ARG_TYPED_ARRAY_TRANSFER: {
        if (arg_bytes - pos < 20)
          return;
        size_t byte_len = static_cast<size_t>(fast_read_u64(arg_buf + pos + 4));
        uintptr_t ptr = static_cast<uintptr_t>(fast_read_u64(arg_buf + pos + 12));
        pos += 20;
        if (ptr != 0) {
          uint8_t *buf_ptr = reinterpret_cast<uint8_t *>(ptr);
          if (scrub)
            jsSecureZero(buf_ptr, byte_len);
          jsFreeBuffer(buf_ptr);
        }
        break;
      }
      case FAST_ARG_ARRAY_BUFFER_OWNED: {
        if (arg_bytes - pos < 16)
          return;
        size_t byte_len = static_cast<size_t>(fast_read_u64(arg_buf + pos));
        uintptr_t ptr = static_cast<uintptr_t>(fast_read_u64(arg_buf + pos + 8));
        pos += 16;
        if (ptr != 0) {
          uint8_t *buf_ptr = reinterpret_cast<uint8_t *>(ptr);
          if (scrub)
            jsSecureZero(buf_ptr, byte_len);
          jsFreeBuffer(buf_ptr);
        }
        break;
      }
      case FAST_ARG_TYPED_ARRAY_INLINE: {
        if (arg_bytes - pos < 8)
          return;
        uint32_t len = fast_read_u32(arg_buf + pos + 4);
        pos += 8;
        if (len > arg_bytes - pos)
          return;
        pos += len;
        break;
      }
      case FAST_ARG_ARRAY_BUFFER_INLINE: {
        if (arg_bytes - pos < 4)
          return;
        uint32_t len = fast_read_u32(arg_buf + pos);
        pos += 4;
        if (len > arg_bytes - pos)
          return;
        pos += len;
        break;
      }
      case FAST_ARG_TYPED_ARRAY_POOLED: {
        if (arg_bytes - pos < 20)
          return;
        size_t byte_len = static_cast<size_t>(fast_read_u64(arg_buf + pos + 4));
        uintptr_t ptr = static_cast<uintptr_t>(fast_read_u64(arg_buf + pos + 12));
        pos += 20;
        if (ptr != 0) {
          uint8_t *buf_ptr = reinterpret_cast<uint8_t *>(ptr);
          if (scrub) {
            jsSecureZero(buf_ptr, byte_len);
            bridge_free_calls.fetch_add(1, std::memory_order_relaxed);
            free(reinterpret_cast<ExtBufHeader *>(buf_ptr) - 1);
          } else {
            jsFreePooledBuffer(buf_ptr);
          }
        }
        break;
      }
      case FAST_ARG_ARRAY_BUFFER_POOLED: {
        if (arg_bytes - pos < 16)
          return;
        size_t byte_len = static_cast<size_t>(fast_read_u64(arg_buf + pos));
        uintptr_t ptr = static_cast<uintptr_t>(fast_read_u64(arg_buf + pos + 8));
        pos += 16;
        if (ptr != 0) {
          uint8_t *buf_ptr = reinterpret_cast<uint8_t *>(ptr);
          if (scrub) {
            jsSecureZero(buf_ptr, byte_len);
            bridge_free_calls.fetch_add(1, std::memory_order_relaxed);
            free(reinterpret_cast<ExtBufHeader *>(buf_ptr) - 1);
          } else {
            jsFreePooledBuffer(buf_ptr);
          }
        }
        break;
      }
      case FAST_ARG_LIST:
      case FAST_ARG_MAP:
      case FAST_ARG_BACKREF:
        if (arg_bytes - pos < 4)
          return;
        pos += 4;
        break;
      default:
        return;
      }
    }
  }

  static uint8_t *js_wire_alloc_ext(void *opaque, size_t size, void **out_token,
                                    uint8_t *out_finalizer_kind)
  {
    auto *runtime = static_cast<RuntimeOpaque *>(opaque);
    const bool scrub = runtime && runtime->scrub_memory_on_free;
    if (!scrub && size <= kExtPoolLargeMaxBytes) {
      *out_finalizer_kind = 2;
      return js_ext_buf_alloc(size, out_token);
    }
    uint8_t *dst = static_cast<uint8_t *>(malloc(size));
    *out_token = dst;
    *out_finalizer_kind = 0;
    return dst;
  }

  static void js_wire_free_ext(void *opaque, void *token,
                               uint8_t finalizer_kind)
  {
    (void)opaque;
    if (!token)
      return;
    if (finalizer_kind == 1) {
      jsFreeBuffer(static_cast<uint8_t *>(token));
    } else if (finalizer_kind == 2) {
      jsReleaseExternalBuffer(token);
    } else if (finalizer_kind == 3) {
      jsFreePooledBuffer(static_cast<uint8_t *>(token));
    } else if (finalizer_kind == 4) {
      jsReleaseRawBuffer(token);
    } else {
      free(token);
    }
  }

  static void js_wire_sub_external(void *opaque, size_t len)
  {
    auto *runtime = static_cast<RuntimeOpaque *>(opaque);
    if (runtime && runtime->tracker && len > 0)
      runtime->tracker->sub_external(static_cast<int64_t>(len));
  }

  static void js_pack_fast_result(JSContext *ctx, JSValue val,
                                  uint32_t dart_class_id, uint8_t *res_buf,
                                  size_t res_cap)
  {
    int64_t *hdr = reinterpret_cast<int64_t *>(res_buf);
    uint8_t *payload = res_buf + kFastResHeaderBytes;
    size_t payload_cap =
        res_cap > kFastResHeaderBytes ? (res_cap - kFastResHeaderBytes) : 0;

    int32_t tag = JS_VALUE_GET_TAG(val);
    if (JS_TAG_IS_FLOAT64(tag)) {
      double d = JS_VALUE_GET_FLOAT64(val);
      hdr[0] = FAST_RES_FLOAT64;
      memcpy(&hdr[1], &d, sizeof(double));
    } else if (tag == JS_TAG_INT) {
      hdr[0] = FAST_RES_INT64;
      hdr[1] = static_cast<int64_t>(JS_VALUE_GET_INT(val));
    } else if (tag == JS_TAG_BOOL) {
      hdr[0] = FAST_RES_BOOL;
      hdr[1] = JS_VALUE_GET_BOOL(val) ? 1 : 0;
    } else if (tag == JS_TAG_NULL || tag == JS_TAG_UNDEFINED ||
               tag == JS_TAG_SYMBOL) {
      hdr[0] = FAST_RES_NULL_OR_UNDEF;
      JS_FreeValue(ctx, val);
    } else if (tag == JS_TAG_SHORT_BIG_INT) {
      hdr[0] = FAST_RES_BIGINT64;
      hdr[1] = static_cast<int64_t>(JS_VALUE_GET_SHORT_BIG_INT(val));
    } else if (tag == JS_TAG_EXCEPTION) {
      hdr[0] = FAST_RES_EXCEPTION;
    } else if (tag == JS_TAG_STRING || tag == JS_TAG_STRING_ROPE) {
      const void *sptr = nullptr;
      uint32_t slen = 0;
      uint8_t is_wide = 0;
      JSValue owned = JS_UNDEFINED;
      if (qjs_string_get_raw(ctx, val, &sptr, &slen, &is_wide, &owned) < 0) {
        JS_FreeValue(ctx, val);
        hdr[0] = FAST_RES_EXCEPTION;
      } else {
        size_t byte_len = static_cast<size_t>(slen) << is_wide;
        if (byte_len <= payload_cap) {
          if (byte_len > 0)
            memcpy(payload, sptr, byte_len);
          JS_FreeValue(ctx, owned);
          JS_FreeValue(ctx, val);
          hdr[0] = is_wide ? FAST_RES_STR16_INLINE : FAST_RES_STR8_INLINE;
          hdr[1] = static_cast<int64_t>(slen);
        } else {
          if (!JS_IsUndefined(owned)) {
            JS_FreeValue(ctx, val);
            val = owned;
          }
          JSValue *boxed = new (std::nothrow) JSValue(val);
          if (!boxed) {
            JS_FreeValue(ctx, val);
            JS_ThrowOutOfMemory(ctx);
            hdr[0] = FAST_RES_EXCEPTION;
          } else {
            hdr[0] = FAST_RES_STR_LONG;
            hdr[1] = static_cast<int64_t>(slen);
            hdr[2] = is_wide;
            hdr[3] = static_cast<int64_t>(reinterpret_cast<uintptr_t>(sptr));
            hdr[4] = static_cast<int64_t>(reinterpret_cast<uintptr_t>(boxed));
          }
        }
      }
    } else if (tag == JS_TAG_OBJECT) {
      QjsObjectInfo info;
      if (qjs_inspect_object(ctx, val, dart_class_id, &info) < 0) {
        JS_FreeValue(ctx, val);
        hdr[0] = FAST_RES_EXCEPTION;
      } else if (info.kind == QJS_OBJ_DART_OBJECT && info.opaque != nullptr) {
        hdr[0] = FAST_RES_DART_OBJECT;
        hdr[1] = static_cast<int64_t>(reinterpret_cast<uintptr_t>(info.opaque));
        JS_FreeValue(ctx, val);
      } else if (info.kind == QJS_OBJ_TYPED_ARRAY ||
                 info.kind == QJS_OBJ_ARRAY_BUFFER) {
        const bool is_ta = (info.kind == QJS_OBJ_TYPED_ARRAY);
        if (info.byte_length == 0 || info.data == nullptr) {
          if (is_ta) {
            bridge_typed_array_data_calls.fetch_add(1, std::memory_order_relaxed);
            bridge_copy_calls.fetch_add(1, std::memory_order_relaxed);
          }
          hdr[0] = is_ta ? FAST_RES_TYPED_ARRAY_INLINE
                         : FAST_RES_ARRAY_BUFFER_INLINE;
          hdr[1] = info.ta_type;
          hdr[2] = 0;
          JS_FreeValue(ctx, val);
        } else if (info.byte_length >= kFastExternalCopyThreshold) {
          JSRuntime *rt = JS_GetRuntime(ctx);
          auto *runtime = static_cast<RuntimeOpaque *>(JS_GetRuntimeOpaque(rt));
          QjsStolenBuffer stolen;
          if (!(runtime && runtime->scrub_memory_on_free) &&
              qjs_steal_array_buffer(ctx, val, kFastExternalCopyThreshold,
                                     64 * 1024, js_free_owned_buffer,
                                     js_free_pooled_owned_buffer,
                                     &stolen)) {
            if (is_ta) {
              bridge_typed_array_data_calls.fetch_add(1, std::memory_order_relaxed);
            }
            int64_t finalizer_kind = 0;
            if (stolen.kind == QJS_STEAL_LIBC) {
              js_tracked_untrack(stolen.malloc_state, stolen.token);
              /* Recycle warm large libc blocks back into the bounded pool on
                 Dart finalization instead of hitting kernel munmap. */
              finalizer_kind = 4;
            } else {
              size_t orig_len = reinterpret_cast<uintptr_t>(stolen.orig_opaque);
              if (runtime && runtime->tracker && orig_len > 0)
                runtime->tracker->sub_external(static_cast<int64_t>(orig_len));
              finalizer_kind = (stolen.kind == QJS_STEAL_POOLED) ? 3 : 1;
            }
            JS_FreeValue(ctx, val);
            hdr[0] = is_ta ? FAST_RES_TYPED_ARRAY_EXTERNAL
                           : FAST_RES_ARRAY_BUFFER_EXTERNAL;
            hdr[1] = info.ta_type;
            hdr[2] = static_cast<int64_t>(stolen.byte_length);
            hdr[3] = static_cast<int64_t>(
                reinterpret_cast<uintptr_t>(stolen.data));
            hdr[4] = static_cast<int64_t>(
                reinterpret_cast<uintptr_t>(stolen.token));
            hdr[5] = finalizer_kind;
          } else {
            uint8_t *dst = nullptr;
            void *token = nullptr;
            int64_t finalizer_kind = 0;
            const bool scrub = runtime && runtime->scrub_memory_on_free;
            if (!scrub && info.byte_length <= kExtPoolLargeMaxBytes) {
              dst = js_ext_buf_alloc(info.byte_length, &token);
              finalizer_kind = 2;
            } else {
              dst = static_cast<uint8_t *>(malloc(info.byte_length));
              token = dst;
              finalizer_kind = 0;
            }
            if (!dst) {
              JS_FreeValue(ctx, val);
              JS_ThrowOutOfMemory(ctx);
              hdr[0] = FAST_RES_EXCEPTION;
            } else {
              if (is_ta) {
                bridge_typed_array_data_calls.fetch_add(1, std::memory_order_relaxed);
                bridge_copy_calls.fetch_add(1, std::memory_order_relaxed);
                bridge_copy_bytes.fetch_add(info.byte_length, std::memory_order_relaxed);
              }
              bridge_memcpy_calls.fetch_add(1, std::memory_order_relaxed);
              bridge_memcpy_bytes.fetch_add(info.byte_length,
                                            std::memory_order_relaxed);
              memcpy(dst, info.data, info.byte_length);
              JS_FreeValue(ctx, val);
              hdr[0] = is_ta ? FAST_RES_TYPED_ARRAY_EXTERNAL
                             : FAST_RES_ARRAY_BUFFER_EXTERNAL;
              hdr[1] = info.ta_type;
              hdr[2] = static_cast<int64_t>(info.byte_length);
              hdr[3] = static_cast<int64_t>(reinterpret_cast<uintptr_t>(dst));
              hdr[4] = static_cast<int64_t>(reinterpret_cast<uintptr_t>(token));
              hdr[5] = finalizer_kind;
            }
          }
        } else if (info.byte_length <= payload_cap) {
          if (is_ta) {
            bridge_typed_array_data_calls.fetch_add(1, std::memory_order_relaxed);
            bridge_copy_calls.fetch_add(1, std::memory_order_relaxed);
            bridge_copy_bytes.fetch_add(info.byte_length, std::memory_order_relaxed);
          }
          memcpy(payload, info.data, info.byte_length);
          JS_FreeValue(ctx, val);
          hdr[0] = is_ta ? FAST_RES_TYPED_ARRAY_INLINE
                         : FAST_RES_ARRAY_BUFFER_INLINE;
          hdr[1] = info.ta_type;
          hdr[2] = static_cast<int64_t>(info.byte_length);
        } else {
          JSValue *boxed = new (std::nothrow) JSValue(val);
          if (!boxed) {
            JS_FreeValue(ctx, val);
            JS_ThrowOutOfMemory(ctx);
            hdr[0] = FAST_RES_EXCEPTION;
          } else {
            hdr[0] = FAST_RES_HANDLE;
            hdr[1] = static_cast<int64_t>(reinterpret_cast<uintptr_t>(boxed));
          }
        }
      } else if (info.kind == QJS_OBJ_ARRAY || info.kind == QJS_OBJ_PLAIN) {
        JSRuntime *rt = JS_GetRuntime(ctx);
        auto *runtime = static_cast<RuntimeOpaque *>(JS_GetRuntimeOpaque(rt));
        QjsWireExternalOps ext_ops = {
            runtime,
            js_wire_alloc_ext,
            js_wire_free_ext,
            js_tracked_untrack,
            js_wire_sub_external,
            js_free_owned_buffer,
            js_free_pooled_owned_buffer,
            64 * 1024,
            !(runtime && runtime->scrub_memory_on_free) ? 1 : 0,
        };
        QjsWireOutput wout;
        if (qjs_encode_wire(ctx, val, dart_class_id, payload, payload_cap,
                            kFastExternalCopyThreshold, &ext_ops, &wout) < 0) {
          JS_FreeValue(ctx, val);
          hdr[0] = FAST_RES_EXCEPTION;
        } else {
          JS_FreeValue(ctx, val);
          if (wout.ta_data_calls)
            bridge_typed_array_data_calls.fetch_add(wout.ta_data_calls,
                                                    std::memory_order_relaxed);
          if (wout.ta_copy_calls)
            bridge_copy_calls.fetch_add(wout.ta_copy_calls,
                                        std::memory_order_relaxed);
          if (wout.ta_copy_bytes)
            bridge_copy_bytes.fetch_add(wout.ta_copy_bytes,
                                        std::memory_order_relaxed);
          if (wout.memcpy_calls)
            bridge_memcpy_calls.fetch_add(wout.memcpy_calls,
                                          std::memory_order_relaxed);
          if (wout.memcpy_bytes)
            bridge_memcpy_bytes.fetch_add(wout.memcpy_bytes,
                                          std::memory_order_relaxed);
          hdr[0] = wout.is_heap ? FAST_RES_WIRE_ALLOC : FAST_RES_WIRE_INLINE;
          hdr[1] = static_cast<int64_t>(wout.len);
          hdr[2] = static_cast<int64_t>(wout.handle_count);
          hdr[3] = static_cast<int64_t>(
              reinterpret_cast<uintptr_t>(wout.handles));
          hdr[4] = wout.is_heap
                       ? static_cast<int64_t>(
                             reinterpret_cast<uintptr_t>(wout.data))
                       : 0;
        }
      } else {
        JSValue *boxed = new (std::nothrow) JSValue(val);
        if (!boxed) {
          JS_FreeValue(ctx, val);
          JS_ThrowOutOfMemory(ctx);
          hdr[0] = FAST_RES_EXCEPTION;
        } else {
          hdr[0] = FAST_RES_HANDLE;
          hdr[1] = static_cast<int64_t>(reinterpret_cast<uintptr_t>(boxed));
        }
      }
    } else {
      JSValue *boxed = new (std::nothrow) JSValue(val);
      if (!boxed) {
        JS_FreeValue(ctx, val);
        JS_ThrowOutOfMemory(ctx);
        hdr[0] = FAST_RES_EXCEPTION;
      } else {
        hdr[0] = FAST_RES_HANDLE;
        hdr[1] = static_cast<int64_t>(reinterpret_cast<uintptr_t>(boxed));
      }
    }

    JSRuntime *rt = JS_GetRuntime(ctx);
    RuntimeOpaque *op = static_cast<RuntimeOpaque *>(JS_GetRuntimeOpaque(rt));
    int64_t flags = 0;
    if (JS_IsJobPending(rt))
      flags |= 1;
    if (op && op->freed_dart_count > 0)
      flags |= 2;
    hdr[7] = flags;
  }

  DLLEXPORT void jsEvalFast(JSContext *ctx, const char *input, size_t input_len,
                            const char *filename, int32_t eval_flags,
                            uint32_t dart_class_id, uint8_t *res_buf,
                            size_t res_cap)
  {
    JSRuntime *rt = JS_GetRuntime(ctx);
    js_begin_call(rt);
    JSValue val = js_eval_cached(ctx, input, input_len, filename, eval_flags);
    js_pack_fast_result(ctx, val, dart_class_id, res_buf, res_cap);
    js_end_call(rt);
  }

  DLLEXPORT void jsEvalJsonFast(JSContext *ctx, const char *input,
                                size_t input_len, const char *filename,
                                uint8_t *res_buf, size_t res_cap)
  {
    JSRuntime *rt = JS_GetRuntime(ctx);
    js_begin_call(rt);
    JSValue val =
        js_eval_cached(ctx, input, input_len, filename, JS_EVAL_TYPE_GLOBAL);
    if (JS_IsException(val)) {
      js_pack_fast_result(ctx, val, 0, res_buf, res_cap);
      js_end_call(rt);
      return;
    }
    JSValue json_val = JS_JSONStringify(ctx, val, JS_UNDEFINED, JS_UNDEFINED);
    JS_FreeValue(ctx, val);
    js_pack_fast_result(ctx, json_val, 0, res_buf, res_cap);
    js_end_call(rt);
  }

  static bool js_decode_fast_leaf(JSContext *ctx, uint8_t tag,
                                  const uint8_t *arg_buf, size_t *pos_io,
                                  size_t arg_bytes, JSValue *out_val,
                                  uint8_t *out_owned,
                                  bool *out_pos_aligned)
  {
    if (out_pos_aligned)
      *out_pos_aligned = false;
    size_t pos = *pos_io;
    JSValue v = JS_UNDEFINED;
    uint8_t is_owned = 0;
    switch (tag) {
    case FAST_ARG_UNDEFINED:
      v = JS_UNDEFINED;
      break;
    case FAST_ARG_BOOL_FALSE:
      v = JS_FALSE;
      break;
    case FAST_ARG_BOOL_TRUE:
      v = JS_TRUE;
      break;
    case FAST_ARG_INT64: {
      if (arg_bytes - pos < 8) {
        JS_ThrowInternalError(ctx, "truncated fast arg int64");
        return false;
      }
      int64_t i = fast_read_i64(arg_buf + pos);
      pos += 8;
      v = JS_NewInt64(ctx, i);
      break;
    }
    case FAST_ARG_FLOAT64: {
      if (arg_bytes - pos < 8) {
        JS_ThrowInternalError(ctx, "truncated fast arg float64");
        return false;
      }
      double d = fast_read_f64(arg_buf + pos);
      pos += 8;
      v = JS_NewFloat64(ctx, d);
      break;
    }
    case FAST_ARG_BIGINT64: {
      if (arg_bytes - pos < 8) {
        JS_ThrowInternalError(ctx, "truncated fast arg bigint64");
        return false;
      }
      int64_t i = fast_read_i64(arg_buf + pos);
      pos += 8;
      v = JS_NewBigInt64(ctx, i);
      is_owned = 1;
      break;
    }
    case FAST_ARG_STR8: {
      if (arg_bytes - pos < 4) {
        JS_ThrowInternalError(ctx, "truncated fast arg str8");
        return false;
      }
      uint32_t len = fast_read_u32(arg_buf + pos);
      pos += 4;
      if (len > arg_bytes - pos) {
        JS_ThrowInternalError(ctx, "truncated fast arg str8 payload");
        return false;
      }
      v = qjs_new_string_latin1(ctx, arg_buf + pos, len);
      pos += len;
      is_owned = 1;
      break;
    }
    case FAST_ARG_STR16: {
      if (arg_bytes - pos < 4) {
        JS_ThrowInternalError(ctx, "truncated fast arg str16");
        return false;
      }
      uint32_t len = fast_read_u32(arg_buf + pos);
      pos += 4;
      if (len > (arg_bytes - pos) / 2) {
        JS_ThrowInternalError(ctx, "truncated fast arg str16 payload");
        return false;
      }
      size_t byte_len = static_cast<size_t>(len) * 2;
      /* qjs_new_string_utf16 copies bytewise; no alignment bounce needed. */
      v = qjs_new_string_utf16(ctx, arg_buf + pos, len);
      pos += byte_len;
      is_owned = 1;
      break;
    }
    case FAST_ARG_TYPED_ARRAY_OWNED:
    case FAST_ARG_TYPED_ARRAY_TRANSFER: {
      if (arg_bytes - pos < 20) {
        JS_ThrowInternalError(ctx, "truncated fast arg typed array");
        return false;
      }
      int32_t ta_type = fast_read_i32(arg_buf + pos);
      size_t byte_len = static_cast<size_t>(fast_read_u64(arg_buf + pos + 4));
      uint8_t *buf_ptr = reinterpret_cast<uint8_t *>(
          static_cast<uintptr_t>(fast_read_u64(arg_buf + pos + 12)));
      pos += 20;
      if (tag == FAST_ARG_TYPED_ARRAY_OWNED) {
        bridge_copy_calls.fetch_add(1, std::memory_order_relaxed);
        bridge_copy_bytes.fetch_add(byte_len, std::memory_order_relaxed);
      }
      bridge_owned_typed_array_calls.fetch_add(1, std::memory_order_relaxed);
      JSValue ab = js_new_owned_array_buffer(ctx, buf_ptr, byte_len);
      if (JS_IsException(ab)) {
        v = ab;
      } else {
        JSValueConst ta_args[3] = {ab, JS_UNDEFINED, JS_UNDEFINED};
        v = JS_NewTypedArray(ctx, 3, ta_args, (JSTypedArrayEnum)ta_type);
        JS_FreeValue(ctx, ab);
      }
      is_owned = 1;
      break;
    }
    case FAST_ARG_ARRAY_BUFFER_OWNED: {
      if (arg_bytes - pos < 16) {
        JS_ThrowInternalError(ctx, "truncated fast arg array buffer");
        return false;
      }
      size_t byte_len = static_cast<size_t>(fast_read_u64(arg_buf + pos));
      uint8_t *buf_ptr = reinterpret_cast<uint8_t *>(
          static_cast<uintptr_t>(fast_read_u64(arg_buf + pos + 8)));
      pos += 16;
      v = js_new_owned_array_buffer(ctx, buf_ptr, byte_len);
      is_owned = 1;
      break;
    }
    case FAST_ARG_TYPED_ARRAY_INLINE: {
      if (arg_bytes - pos < 8) {
        JS_ThrowInternalError(ctx, "truncated fast arg inline typed array");
        return false;
      }
      int32_t ta_type = fast_read_i32(arg_buf + pos);
      uint32_t byte_len = fast_read_u32(arg_buf + pos + 4);
      pos += 8;
      if (byte_len > arg_bytes - pos) {
        JS_ThrowInternalError(ctx, "truncated fast arg inline typed array payload");
        return false;
      }
      bridge_copy_calls.fetch_add(1, std::memory_order_relaxed);
      bridge_copy_bytes.fetch_add(byte_len, std::memory_order_relaxed);
      JSValue ab = JS_NewArrayBufferCopy(ctx, arg_buf + pos, byte_len);
      pos += byte_len;
      if (JS_IsException(ab)) {
        v = ab;
      } else {
        JSValueConst ta_args[3] = {ab, JS_UNDEFINED, JS_UNDEFINED};
        v = JS_NewTypedArray(ctx, 3, ta_args, (JSTypedArrayEnum)ta_type);
        JS_FreeValue(ctx, ab);
      }
      is_owned = 1;
      break;
    }
    case FAST_ARG_ARRAY_BUFFER_INLINE: {
      if (arg_bytes - pos < 4) {
        JS_ThrowInternalError(ctx, "truncated fast arg inline array buffer");
        return false;
      }
      uint32_t byte_len = fast_read_u32(arg_buf + pos);
      pos += 4;
      if (byte_len > arg_bytes - pos) {
        JS_ThrowInternalError(ctx, "truncated fast arg inline array buffer payload");
        return false;
      }
      v = JS_NewArrayBufferCopy(ctx, arg_buf + pos, byte_len);
      pos += byte_len;
      is_owned = 1;
      break;
    }
    case FAST_ARG_TYPED_ARRAY_POOLED: {
      if (arg_bytes - pos < 20) {
        JS_ThrowInternalError(ctx, "truncated fast arg pooled typed array");
        return false;
      }
      int32_t ta_type = fast_read_i32(arg_buf + pos);
      size_t byte_len = static_cast<size_t>(fast_read_u64(arg_buf + pos + 4));
      uint8_t *buf_ptr = reinterpret_cast<uint8_t *>(
          static_cast<uintptr_t>(fast_read_u64(arg_buf + pos + 12)));
      pos += 20;
      bridge_copy_calls.fetch_add(1, std::memory_order_relaxed);
      bridge_copy_bytes.fetch_add(byte_len, std::memory_order_relaxed);
      bridge_owned_typed_array_calls.fetch_add(1, std::memory_order_relaxed);
      JSValue ab = js_new_pooled_owned_array_buffer(ctx, buf_ptr, byte_len);
      if (JS_IsException(ab)) {
        v = ab;
      } else {
        JSValueConst ta_args[3] = {ab, JS_UNDEFINED, JS_UNDEFINED};
        v = JS_NewTypedArray(ctx, 3, ta_args, (JSTypedArrayEnum)ta_type);
        JS_FreeValue(ctx, ab);
      }
      is_owned = 1;
      break;
    }
    case FAST_ARG_ARRAY_BUFFER_POOLED: {
      if (arg_bytes - pos < 16) {
        JS_ThrowInternalError(ctx, "truncated fast arg pooled array buffer");
        return false;
      }
      size_t byte_len = static_cast<size_t>(fast_read_u64(arg_buf + pos));
      uint8_t *buf_ptr = reinterpret_cast<uint8_t *>(
          static_cast<uintptr_t>(fast_read_u64(arg_buf + pos + 8)));
      pos += 16;
      v = js_new_pooled_owned_array_buffer(ctx, buf_ptr, byte_len);
      is_owned = 1;
      break;
    }
    case FAST_ARG_JSVALUE_HANDLE: {
      if (arg_bytes - pos < 8) {
        JS_ThrowInternalError(ctx, "truncated fast arg handle");
        return false;
      }
      JSValueConst *handle = reinterpret_cast<JSValueConst *>(
          static_cast<uintptr_t>(fast_read_u64(arg_buf + pos)));
      pos += 8;
      v = JS_DupValue(ctx, *handle);
      is_owned = 1;
      break;
    }
    default:
      JS_ThrowInternalError(ctx, "unknown fast arg tag %u", tag);
      return false;
    }
    *pos_io = pos;
    if (out_pos_aligned)
      *out_pos_aligned = true;
    if (JS_IsException(v))
      return false;
    *out_val = v;
    *out_owned = is_owned;
    return true;
  }

  struct FastArgContainerFrame {
    uint8_t kind;  /* 0 = list, 1 = map */
    uint8_t state; /* map: 0 = expect key, 1 = expect value, 2 = key value pending */
    JSValue container;
    uint32_t index;
    uint32_t count;
    JSAtom pending_key;
  };

  static bool js_decode_fast_container(JSContext *ctx, uint8_t root_tag,
                                       const uint8_t *arg_buf, size_t *pos_io,
                                       size_t arg_bytes, JSValue *out_val,
                                       bool *out_pos_aligned)
  {
    if (out_pos_aligned)
      *out_pos_aligned = false;
    size_t pos = *pos_io;
    FastArgContainerFrame stack_inline[16];
    std::vector<FastArgContainerFrame> stack_heap;
    FastArgContainerFrame *stack = stack_inline;
    size_t stack_len = 0;
    size_t stack_cap = 16;

    JSValue objs_inline[16];
    std::vector<JSValue> objs_heap;
    JSValue *objs = objs_inline;
    size_t objs_len = 0;
    size_t objs_cap = 16;

    auto push_obj = [&](JSValue obj) -> bool {
      JSValue dup = JS_DupValue(ctx, obj);
      if (objs_len < objs_cap && objs == objs_inline) {
        objs[objs_len++] = dup;
        return true;
      }
      try {
        if (objs == objs_inline) {
          objs_heap.reserve(objs_len * 2);
          objs_heap.assign(objs_inline, objs_inline + objs_len);
        }
        objs_heap.push_back(dup);
        objs = objs_heap.data();
        objs_len = objs_heap.size();
        objs_cap = objs_heap.capacity();
        return true;
      } catch (...) {
        JS_FreeValue(ctx, dup);
        JS_ThrowOutOfMemory(ctx);
        return false;
      }
    };

    auto push_frame = [&](FastArgContainerFrame f) -> bool {
      if (stack_len < stack_cap && stack == stack_inline) {
        stack[stack_len++] = f;
        return true;
      }
      try {
        if (stack == stack_inline) {
          stack_heap.reserve(stack_len * 2);
          stack_heap.assign(stack_inline, stack_inline + stack_len);
        }
        stack_heap.push_back(f);
        stack = stack_heap.data();
        stack_len = stack_heap.size();
        stack_cap = stack_heap.capacity();
        return true;
      } catch (...) {
        JS_ThrowOutOfMemory(ctx);
        return false;
      }
    };

    auto cleanup = [&]() {
      for (size_t i = 0; i < stack_len; ++i) {
        if (stack[i].pending_key != JS_ATOM_NULL)
          JS_FreeAtom(ctx, stack[i].pending_key);
        JS_FreeValue(ctx, stack[i].container);
      }
      for (size_t i = 0; i < objs_len; ++i)
        JS_FreeValue(ctx, objs[i]);
    };

    auto open_container = [&](uint8_t tag, JSValue *done_val, bool *pushed,
                              bool *aligned) -> bool {
      *pushed = false;
      *aligned = false;
      if (arg_bytes - pos < 4) {
        JS_ThrowInternalError(ctx, "truncated fast arg container header");
        return false;
      }
      uint32_t count = fast_read_u32(arg_buf + pos);
      pos += 4;
      *aligned = true;
      JSValue c = (tag == FAST_ARG_LIST) ? JS_NewArray(ctx) : JS_NewObject(ctx);
      if (JS_IsException(c))
        return false;
      if (!push_obj(c)) {
        JS_FreeValue(ctx, c);
        return false;
      }
      if (count == 0) {
        *done_val = c;
        return true;
      }
      FastArgContainerFrame f;
      f.kind = (tag == FAST_ARG_LIST) ? 0 : 1;
      f.state = 0;
      f.container = c;
      f.index = 0;
      f.count = count;
      f.pending_key = JS_ATOM_NULL;
      if (!push_frame(f)) {
        JS_FreeValue(ctx, c);
        return false;
      }
      *pushed = true;
      return true;
    };

    JSValue root_done = JS_UNDEFINED;
    bool root_pushed = false;
    bool open_aligned = false;
    if (!open_container(root_tag, &root_done, &root_pushed, &open_aligned)) {
      *pos_io = pos;
      if (out_pos_aligned)
        *out_pos_aligned = open_aligned;
      cleanup();
      return false;
    }
    if (!root_pushed) {
      *pos_io = pos;
      if (out_pos_aligned)
        *out_pos_aligned = true;
      for (size_t i = 0; i < objs_len; ++i)
        JS_FreeValue(ctx, objs[i]);
      *out_val = root_done;
      return true;
    }

    auto deliver_value = [&](JSValue val, JSValue *completed_root,
                             bool *root_finished) -> bool {
      *root_finished = false;
      while (stack_len > 0) {
        FastArgContainerFrame &top = stack[stack_len - 1];
        if (top.kind == 0) {
          if (JS_DefinePropertyValueUint32(ctx, top.container, top.index++,
                                           val, JS_PROP_C_W_E) < 0)
            return false;
          if (top.index < top.count)
            return true;
          val = top.container;
          stack_len--;
          if (stack != stack_inline)
            stack_heap.pop_back();
        } else if (top.state == 2) {
          JSAtom atom = JS_ValueToAtom(ctx, val);
          JS_FreeValue(ctx, val);
          if (atom == JS_ATOM_NULL)
            return false;
          top.pending_key = atom;
          top.state = 1;
          return true;
        } else {
          int rc = JS_DefinePropertyValue(ctx, top.container, top.pending_key,
                                          val, JS_PROP_C_W_E);
          JS_FreeAtom(ctx, top.pending_key);
          top.pending_key = JS_ATOM_NULL;
          if (rc < 0)
            return false;
          top.index++;
          top.state = 0;
          if (top.index < top.count)
            return true;
          val = top.container;
          stack_len--;
          if (stack != stack_inline)
            stack_heap.pop_back();
        }
      }
      *completed_root = val;
      *root_finished = true;
      return true;
    };

    while (stack_len > 0) {
      FastArgContainerFrame &top = stack[stack_len - 1];
      if (top.kind == 1 && top.state == 0) {
        /* Fast path for Map keys: create JSAtom directly without JSValue string. */
        if (pos >= arg_bytes) {
          JS_ThrowInternalError(ctx, "truncated fast map key");
          *pos_io = pos;
          cleanup();
          return false;
        }
        uint8_t ktag = arg_buf[pos];
        if (ktag == FAST_ARG_STR8) {
          pos++;
          if (arg_bytes - pos < 4) {
            JS_ThrowInternalError(ctx, "truncated fast map key str8");
            *pos_io = pos;
            cleanup();
            return false;
          }
          uint32_t len = fast_read_u32(arg_buf + pos);
          pos += 4;
          if (len > arg_bytes - pos) {
            JS_ThrowInternalError(ctx, "truncated fast map key str8 payload");
            *pos_io = pos;
            cleanup();
            return false;
          }
          JSAtom atom = qjs_new_atom_latin1(ctx, arg_buf + pos, len);
          pos += len;
          if (atom == JS_ATOM_NULL) {
            *pos_io = pos;
            if (out_pos_aligned)
              *out_pos_aligned = true;
            cleanup();
            return false;
          }
          top.pending_key = atom;
          top.state = 1;
          continue;
        } else if (ktag == FAST_ARG_STR16) {
          pos++;
          if (arg_bytes - pos < 4) {
            JS_ThrowInternalError(ctx, "truncated fast map key str16");
            *pos_io = pos;
            cleanup();
            return false;
          }
          uint32_t len = fast_read_u32(arg_buf + pos);
          pos += 4;
          if (len > (arg_bytes - pos) / 2) {
            JS_ThrowInternalError(ctx, "truncated fast map key str16 payload");
            *pos_io = pos;
            cleanup();
            return false;
          }
          size_t byte_len = static_cast<size_t>(len) * 2;
          JSAtom atom = qjs_new_atom_utf16(ctx, arg_buf + pos, len);
          pos += byte_len;
          if (atom == JS_ATOM_NULL) {
            *pos_io = pos;
            if (out_pos_aligned)
              *out_pos_aligned = true;
            cleanup();
            return false;
          }
          top.pending_key = atom;
          top.state = 1;
          continue;
        } else if (ktag == FAST_ARG_INT64) {
          pos++;
          if (arg_bytes - pos < 8) {
            JS_ThrowInternalError(ctx, "truncated fast map key int64");
            *pos_io = pos;
            cleanup();
            return false;
          }
          int64_t ki = fast_read_i64(arg_buf + pos);
          pos += 8;
          JSAtom atom;
          if (ki >= 0 && ki <= 0x7FFFFFFFLL) {
            atom = JS_NewAtomUInt32(ctx, static_cast<uint32_t>(ki));
          } else {
            JSValue kv = JS_NewInt64(ctx, ki);
            atom = JS_ValueToAtom(ctx, kv);
            JS_FreeValue(ctx, kv);
          }
          if (atom == JS_ATOM_NULL) {
            *pos_io = pos;
            if (out_pos_aligned)
              *out_pos_aligned = true;
            cleanup();
            return false;
          }
          top.pending_key = atom;
          top.state = 1;
          continue;
        } else {
          top.state = 2;
        }
      }

      if (pos >= arg_bytes) {
        JS_ThrowInternalError(ctx, "truncated fast container element");
        *pos_io = pos;
        cleanup();
        return false;
      }
      uint8_t tag = arg_buf[pos++];
      JSValue val = JS_UNDEFINED;
      if (tag == FAST_ARG_LIST || tag == FAST_ARG_MAP) {
        bool pushed = false;
        bool child_aligned = false;
        if (!open_container(tag, &val, &pushed, &child_aligned)) {
          *pos_io = pos;
          if (out_pos_aligned)
            *out_pos_aligned = child_aligned;
          cleanup();
          return false;
        }
        if (pushed)
          continue;
      } else if (tag == FAST_ARG_BACKREF) {
        if (arg_bytes - pos < 4) {
          JS_ThrowInternalError(ctx, "truncated fast arg backref");
          *pos_io = pos;
          cleanup();
          return false;
        }
        uint32_t ref_id = fast_read_u32(arg_buf + pos);
        pos += 4;
        if (ref_id >= objs_len) {
          JS_ThrowInternalError(ctx, "invalid fast arg backref %u", ref_id);
          *pos_io = pos;
          cleanup();
          return false;
        }
        val = JS_DupValue(ctx, objs[ref_id]);
      } else {
        uint8_t leaf_owned = 0;
        bool leaf_aligned = false;
        if (!js_decode_fast_leaf(ctx, tag, arg_buf, &pos, arg_bytes, &val,
                                 &leaf_owned, &leaf_aligned)) {
          *pos_io = pos;
          if (out_pos_aligned)
            *out_pos_aligned = leaf_aligned;
          cleanup();
          return false;
        }
      }

      bool finished = false;
      if (!deliver_value(val, &root_done, &finished)) {
        *pos_io = pos;
        if (out_pos_aligned)
          *out_pos_aligned = true;
        cleanup();
        return false;
      }
      if (finished) {
        *pos_io = pos;
        if (out_pos_aligned)
          *out_pos_aligned = true;
        for (size_t i = 0; i < objs_len; ++i)
          JS_FreeValue(ctx, objs[i]);
        *out_val = root_done;
        return true;
      }
    }

    *pos_io = pos;
    cleanup();
    JS_ThrowInternalError(ctx, "unexpected end of fast container decode");
    return false;
  }

  DLLEXPORT void jsCallFast(JSContext *ctx, JSValueConst *func_obj,
                            JSValueConst *this_obj, const uint8_t *arg_buf,
                            size_t arg_bytes, int32_t argc,
                            uint32_t dart_class_id, uint8_t *res_buf,
                            size_t res_cap)
  {
    JSRuntime *rt = JS_GetRuntime(ctx);
    auto *runtime = static_cast<RuntimeOpaque *>(JS_GetRuntimeOpaque(rt));
    const bool scrub = runtime && runtime->scrub_memory_on_free;
    if (arg_buf == nullptr)
      arg_bytes = 0;

    if (argc < 0) {
      JS_ThrowRangeError(ctx, "negative fast call argument count");
      js_pack_fast_result(ctx, JS_EXCEPTION, dart_class_id, res_buf, res_cap);
      return;
    }

    JSValue argv_stack[16];
    uint8_t owned_stack[16];
    std::vector<JSValue> argv_heap;
    std::vector<uint8_t> owned_heap;
    JSValue *argv = argv_stack;
    uint8_t *owned = owned_stack;
    if (argc > 16) {
      try {
        argv_heap.resize(static_cast<size_t>(argc));
        owned_heap.resize(static_cast<size_t>(argc));
      } catch (...) {
        js_fast_release_unconsumed_args(arg_buf, 0, arg_bytes, scrub);
        JS_ThrowOutOfMemory(ctx);
        js_pack_fast_result(ctx, JS_EXCEPTION, dart_class_id, res_buf, res_cap);
        return;
      }
      argv = argv_heap.data();
      owned = owned_heap.data();
    }

    js_begin_call(rt);
    size_t pos = 0;
    int32_t decoded = 0;
    bool ok = true;
    bool pos_aligned = true;
    for (; decoded < argc; ++decoded) {
      if (pos >= arg_bytes) {
        JS_ThrowInternalError(ctx, "truncated fast call argument buffer");
        ok = false;
        pos_aligned = false;
        break;
      }
      uint8_t tag = arg_buf[pos++];
      JSValue v = JS_UNDEFINED;
      uint8_t is_owned = 0;
      if (tag == FAST_ARG_LIST || tag == FAST_ARG_MAP) {
        ok = js_decode_fast_container(ctx, tag, arg_buf, &pos, arg_bytes, &v,
                                      &pos_aligned);
        is_owned = 1;
      } else {
        ok = js_decode_fast_leaf(ctx, tag, arg_buf, &pos, arg_bytes, &v,
                                 &is_owned, &pos_aligned);
      }
      if (!ok)
        break;
      argv[decoded] = v;
      owned[decoded] = is_owned;
    }

    if (!ok) {
      for (int32_t i = 0; i < decoded; ++i) {
        if (owned[i])
          JS_FreeValue(ctx, argv[i]);
      }
      if (pos_aligned)
        js_fast_release_unconsumed_args(arg_buf, pos, arg_bytes, scrub);
      js_pack_fast_result(ctx, JS_EXCEPTION, dart_class_id, res_buf, res_cap);
      js_end_call(rt);
      return;
    }

    JSValue fn_dup = JS_DupValue(ctx, *func_obj);
    JSValue this_dup = this_obj ? JS_DupValue(ctx, *this_obj) : JS_UNDEFINED;
    JSValue ret = JS_Call(ctx, fn_dup, this_dup, argc, argv);
    if (this_obj)
      JS_FreeValue(ctx, this_dup);
    JS_FreeValue(ctx, fn_dup);
    for (int32_t i = 0; i < argc; ++i) {
      if (owned[i])
        JS_FreeValue(ctx, argv[i]);
    }
    js_pack_fast_result(ctx, ret, dart_class_id, res_buf, res_cap);
    js_end_call(rt);
  }

  // If `val` is a typed array (including subclasses), return a pointer to its
  // element data, set `*plength` to the byte length and `*ptype` to the
  // JSTypedArrayEnum. Returns NULL when `val` is not a typed array / DataView.
  DLLEXPORT uint8_t *jsGetTypedArrayData(JSContext *ctx, JSValueConst *val,
                                         size_t *plength, int32_t *ptype)
  {
    bridge_typed_array_data_calls.fetch_add(1, std::memory_order_relaxed);
    int32_t type = qjs_get_typed_array_type(*val);
    if (type < 0)
      return NULL;
    size_t byte_offset = 0, byte_length = 0, bytes_per_element = 0;
    JSValue buffer = JS_GetTypedArrayBuffer(ctx, *val, &byte_offset, &byte_length, &bytes_per_element);
    if (JS_IsException(buffer))
    {
      JS_FreeValue(ctx, buffer);
      /* Detached / OOB typed array probe fails by throwing; clear it so no
         stale exception leaks to a subsequent unrelated call. */
      JS_FreeValue(ctx, JS_GetException(ctx));
      return NULL;
    }
    size_t buf_size = 0;
    uint8_t *ptr = JS_GetArrayBuffer(ctx, &buf_size, buffer);
    // The typed array still holds a reference to the same underlying buffer,
    // so `ptr` stays valid after freeing this duplicated handle.
    JS_FreeValue(ctx, buffer);
    if (ptr == nullptr)
    {
      JS_FreeValue(ctx, JS_GetException(ctx));
      return NULL;
    }
    if (byte_offset > buf_size || byte_length > buf_size - byte_offset)
      return NULL;
    *plength = byte_length;
    *ptype = type;
    return ptr + byte_offset;
  }

  DLLEXPORT int32_t jsIsFunction(JSContext *ctx, JSValueConst *val)
  {
    return JS_IsFunction(ctx, *val);
  }

  DLLEXPORT int32_t jsIsPromise(JSContext *ctx, JSValueConst *val)
  {
    return JS_IsPromise(ctx, *val);
  }

  DLLEXPORT int32_t jsIsArray(JSContext *ctx, JSValueConst *val)
  {
    return JS_IsArray(ctx, *val);
  }

  DLLEXPORT int32_t jsIsMap(JSContext *ctx, JSValueConst *val)
  {
    return JS_IsMap(ctx, *val);
  }

  DLLEXPORT int32_t jsIsError(JSContext *ctx, JSValueConst *val)
  {
    return JS_IsError(ctx, *val);
  }

  DLLEXPORT JSValue *jsNewError(JSContext *ctx)
  {
    return js_box_value(ctx, JS_NewError(ctx));
  }

  DLLEXPORT JSValue *jsGetProperty(JSContext *ctx, JSValueConst *this_obj,
                                   JSAtom prop)
  {
    return js_box_value(ctx, JS_GetProperty(ctx, *this_obj, prop));
  }

  DLLEXPORT int32_t jsDefinePropertyValue(JSContext *ctx, JSValueConst *this_obj,
                                          JSAtom prop, JSValue *val, int32_t flags)
  {
    int32_t ret = JS_DefinePropertyValue(ctx, *this_obj, prop, *val, flags);
    delete val;
    return ret;
  }

  DLLEXPORT JSValue *jsGetPropertyUint32(JSContext *ctx, JSValueConst *this_obj,
                                         uint32_t idx)
  {
    return js_box_value(ctx, JS_GetPropertyUint32(ctx, *this_obj, idx));
  }

  DLLEXPORT int32_t jsDefinePropertyValueUint32(JSContext *ctx, JSValueConst *this_obj,
                                                uint32_t idx, JSValue *val, int32_t flags)
  {
    int32_t ret = JS_DefinePropertyValueUint32(ctx, *this_obj, idx, *val, flags);
    delete val;
    return ret;
  }

  DLLEXPORT void jsFreeAtom(JSContext *ctx, JSAtom v)
  {
    JS_FreeAtom(ctx, v);
  }

  DLLEXPORT JSAtom jsValueToAtom(JSContext *ctx, JSValueConst *val)
  {
    return JS_ValueToAtom(ctx, *val);
  }

  DLLEXPORT JSValue *jsAtomToValue(JSContext *ctx, JSAtom val)
  {
    return js_box_value(ctx, JS_AtomToValue(ctx, val));
  }

  DLLEXPORT int32_t jsGetOwnPropertyNames(JSContext *ctx, JSPropertyEnum **ptab,
                                          uint32_t *plen, JSValueConst *obj, int32_t flags)
  {
    return JS_GetOwnPropertyNames(ctx, ptab, plen, *obj, flags);
  }

  DLLEXPORT JSAtom jsPropertyEnumGetAtom(JSPropertyEnum *ptab, int32_t i)
  {
    return ptab[i].atom;
  }

  DLLEXPORT uint32_t sizeOfJSValue()
  {
    return sizeof(JSValue);
  }

  DLLEXPORT void setJSValueList(JSValue *list, uint32_t i, JSValue *val)
  {
    list[i] = *val;
  }

  DLLEXPORT JSValue *jsCall(JSContext *ctx, JSValueConst *func_obj, JSValueConst *this_obj,
                            int32_t argc, JSValueConst *argv)
  {
    JSRuntime *rt = JS_GetRuntime(ctx);
    /* Keep the callee alive for the whole call even if a host callback frees
       the caller's handle mid-call (JS_CallInternal does not own func_obj). */
    JSValue fn_dup = JS_DupValue(ctx, *func_obj);
    js_begin_call(rt);
    JSValue val = JS_Call(ctx, fn_dup, *this_obj, argc, argv);
    js_end_call(rt);
    JS_FreeValue(ctx, fn_dup);
    return js_box_value(ctx, val);
  }

  DLLEXPORT int32_t jsIsException(JSValueConst *val)
  {
    return JS_IsException(*val);
  }

  DLLEXPORT JSValue *jsGetException(JSContext *ctx)
  {
    return js_box_value(ctx, JS_GetException(ctx));
  }

  DLLEXPORT int32_t jsExecutePendingJob(JSRuntime *rt)
  {
    if (!JS_IsJobPending(rt))
      return 0;
    js_begin_call(rt);
    JSContext *ctx;
    int ret = JS_ExecutePendingJob(rt, &ctx);
    js_end_call(rt);
    return ret;
  }

  /* Runs up to max_jobs pending jobs inside one begin/end accounting window
     (one FFI transition, one pair of clock reads and interrupt-handle locks
     instead of one per job). Per-job semantics are preserved: the per-call
     timeout restarts for every job when this is the outermost host entry, and
     evalCount still advances once per job. Stops at the first failing job,
     setting *out_error = 1 with the exception left pending on the job's
     context. Returns the number of jobs that completed successfully. */
  DLLEXPORT int32_t jsExecutePendingJobs(JSRuntime *rt, int32_t max_jobs,
                                         int32_t *out_error)
  {
    if (out_error)
      *out_error = 0;
    if (!rt || max_jobs <= 0 || !JS_IsJobPending(rt))
      return 0;
    js_begin_call(rt);
    RuntimeOpaque *opaque = static_cast<RuntimeOpaque *>(JS_GetRuntimeOpaque(rt));
    const bool outermost = opaque && opaque->call_depth == 1;
    int32_t n = 0;
    while (n < max_jobs) {
      if (n > 0 && outermost) {
        if (opaque->timeout_us > 0)
          opaque->start_us = js_monotonic_us();
        if (opaque->tracker)
          opaque->tracker->inc_eval_count();
      }
      JSContext *ctx;
      int ret = JS_ExecutePendingJob(rt, &ctx);
      if (ret < 0) {
        if (out_error)
          *out_error = 1;
        break;
      }
      if (ret == 0)
        break;
      n++;
    }
    js_end_call(rt);
    return n;
  }

  DLLEXPORT int32_t jsIsJobPending(JSRuntime *rt)
  {
    return JS_IsJobPending(rt);
  }

  DLLEXPORT JSValue *jsNewPromiseCapability(JSContext *ctx, JSValue *resolving_funcs)
  {
    return js_box_value(ctx, JS_NewPromiseCapability(ctx, resolving_funcs));
  }

  DLLEXPORT void jsFree(JSContext *ctx, void *ptab)
  {
    js_free(ctx, ptab);
  }

  DLLEXPORT uint8_t *jsCompileLen(JSContext *ctx, const char *script, size_t script_len,
                                  const char *fileName, int32_t eval_flags, size_t *lengthPtr) {
    JSRuntime *rt = JS_GetRuntime(ctx);
    js_begin_call(rt);
    JSValue value = JS_Eval(ctx, script, script_len, fileName,
                            eval_flags | JS_EVAL_FLAG_COMPILE_ONLY);

    if (JS_IsException(value)) {
      JS_FreeValue(ctx, value);
      js_end_call(rt);
      return NULL;
    }

    uint8_t *out = JS_WriteObject(ctx, lengthPtr, value, JS_WRITE_OBJ_BYTECODE);
    JS_FreeValue(ctx, value);
    js_end_call(rt);
    return out;
  }

  DLLEXPORT uint8_t *jsCompile(JSContext *ctx, const char *script, const char *fileName,
                               int32_t eval_flags, size_t *lengthPtr) {
    return jsCompileLen(ctx, script, script ? strlen(script) : 0, fileName, eval_flags, lengthPtr);
  }

  DLLEXPORT uint8_t *CompileScript(JSContext *ctx, const char *script, const char *fileName, size_t *lengthPtr) {
    return jsCompile(ctx, script, fileName, JS_EVAL_TYPE_GLOBAL, lengthPtr);
  }

  DLLEXPORT int32_t jsReadModuleBytecode(JSContext *ctx, size_t length, uint8_t *buf,
                                         int32_t resolve) {
    JSRuntime *rt = JS_GetRuntime(ctx);
    js_begin_call(rt);
    /* Reading a module registers it in ctx->loaded_modules; the returned value
       is an extra reference, so dropping it keeps the module registered. */
    JSValue obj = JS_ReadObject(ctx, buf, length, JS_READ_OBJ_BYTECODE);
    if (JS_IsException(obj)) {
      js_end_call(rt);
      return -1;
    }
    if (JS_VALUE_GET_TAG(obj) != JS_TAG_MODULE) {
      JS_FreeValue(ctx, obj);
      JS_ThrowTypeError(ctx, "bytecode is not a module");
      js_end_call(rt);
      return -1;
    }
    int32_t ret = 0;
    if (resolve && JS_ResolveModule(ctx, obj) < 0)
      ret = -1;
    JS_FreeValue(ctx, obj);
    js_end_call(rt);
    return ret;
  }

  DLLEXPORT int32_t jsHasCustomCodec(void)
  {
#ifdef QJS_CUSTOM_CODEC_HEADER
    return 1;
#else
    return 0;
#endif
  }

  DLLEXPORT int32_t jsRegisterCustomModule(JSContext *ctx, const uint8_t *buf,
                                           size_t len, int32_t flags, int32_t resolve)
  {
    JSRuntime *rt = JS_GetRuntime(ctx);
    js_begin_call(rt);
#ifdef QJS_CUSTOM_CODEC_HEADER
    int32_t ret = qjs_custom_register_module(ctx, buf, len, flags, resolve);
#else
    JS_ThrowTypeError(ctx, "custom bytecode codec is not enabled in this build");
    int32_t ret = -1;
#endif
    js_end_call(rt);
    return ret;
  }

  DLLEXPORT JSValue *EvaluateBytecode(JSContext *ctx, size_t length, uint8_t *buf) {
    JSRuntime *rt = JS_GetRuntime(ctx);
    js_begin_call(rt);
    JSValue obj = JS_ReadObject(ctx, buf, length, JS_READ_OBJ_BYTECODE);

    if (JS_IsException(obj)) {
      js_end_call(rt);
      return NULL;
    }

    /* A module read back from bytecode still has to link its imports; with the
       rest of the bundle already registered this resolves from the context and
       never reaches the module loader. */
    if (JS_VALUE_GET_TAG(obj) == JS_TAG_MODULE && JS_ResolveModule(ctx, obj) < 0) {
      JS_FreeValue(ctx, obj);
      js_end_call(rt);
      return NULL;
    }

    JSValue value = JS_EvalFunction(ctx, obj);
    js_end_call(rt);

    return js_box_value(ctx, value);
  }

  /* Web API natives (TextEncoder / TextDecoder / performance.now). */

  // Byte view of a TypedArray argument. Returns -1 with a pending exception.
  static int js_web_get_bytes(JSContext *ctx, JSValueConst val, uint8_t **pdata, size_t *plen)
  {
    size_t offset = 0, length = 0, bytes_per_element = 0;
    JSValue buffer = JS_GetTypedArrayBuffer(ctx, val, &offset, &length, &bytes_per_element);
    if (JS_IsException(buffer))
      return -1;
    *pdata = NULL;
    *plen = 0;
    if (length > 0)
    {
      size_t size = 0;
      uint8_t *ptr = JS_GetArrayBuffer(ctx, &size, buffer);
      if (!ptr)
      {
        JS_FreeValue(ctx, buffer);
        return -1;
      }
      if (offset > size || length > size - offset)
      {
        JS_FreeValue(ctx, buffer);
        JS_ThrowRangeError(ctx, "TypedArray buffer out of bounds");
        return -1;
      }
      *pdata = ptr + offset;
      *plen = length;
    }
    JS_FreeValue(ctx, buffer);
    return 0;
  }

  // QuickJS emits lone surrogates as 3-byte WTF-8 (ED A0..BF xx); TextEncoder
  // must emit U+FFFD instead. 0xED is never a continuation byte.
  static void js_web_replace_surrogates(uint8_t *p, size_t len)
  {
    for (size_t i = 0; i + 2 < len; i++)
    {
      if (p[i] == 0xED && p[i + 1] >= 0xA0)
      {
        p[i] = 0xEF;
        p[i + 1] = 0xBF;
        p[i + 2] = 0xBD;
        i += 2;
      }
    }
  }

  // WHATWG UTF-8 decoder step: length of the valid sequence at p, or 0 with
  // *pskip set to the maximal invalid subpart to replace by one U+FFFD.
  static size_t js_web_utf8_valid(const uint8_t *p, size_t n, size_t *pskip)
  {
    uint8_t b = p[0];
    uint8_t lo = 0x80, hi = 0xBF;
    size_t need;
    if (b < 0x80)
      return 1;
    if (b >= 0xC2 && b <= 0xDF)
      need = 1;
    else if (b >= 0xE0 && b <= 0xEF)
    {
      need = 2;
      if (b == 0xE0)
        lo = 0xA0;
      else if (b == 0xED)
        hi = 0x9F;
    }
    else if (b >= 0xF0 && b <= 0xF4)
    {
      need = 3;
      if (b == 0xF0)
        lo = 0x90;
      else if (b == 0xF4)
        hi = 0x8F;
    }
    else
    {
      *pskip = 1;
      return 0;
    }
    for (size_t j = 1; j <= need; j++)
    {
      if (j >= n || p[j] < lo || p[j] > hi)
      {
        *pskip = j;
        return 0;
      }
      lo = 0x80;
      hi = 0xBF;
    }
    return need + 1;
  }

  static inline size_t js_web_scan_ascii(const uint8_t *p, size_t len)
  {
    size_t i = 0;
    while (i + 8 <= len)
    {
      uint64_t w;
      memcpy(&w, p + i, sizeof(w));
      if ((w & 0x8080808080808080ULL) != 0)
        break;
      i += 8;
    }
    while (i < len && p[i] < 0x80)
      i++;
    return i;
  }

  // utf8Encode(string) -> Uint8Array
  static JSValue js_web_utf8_encode(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv)
  {
    JSValueConst input = argc > 0 ? argv[0] : JS_UNDEFINED;
    int32_t tag = JS_VALUE_GET_TAG(input);
    if (tag == JS_TAG_STRING || tag == JS_TAG_STRING_ROPE)
    {
      const void *sptr = nullptr;
      uint32_t slen = 0;
      uint8_t is_wide = 0;
      JSValue owned = JS_UNDEFINED;
      if (qjs_string_get_raw(ctx, input, &sptr, &slen, &is_wide, &owned) < 0)
        return JS_EXCEPTION;
      if (!is_wide)
      {
        const uint8_t *u8 = static_cast<const uint8_t *>(sptr);
        size_t ascii_prefix = js_web_scan_ascii(u8, slen);
        if (ascii_prefix == slen)
        {
          /* Pure ASCII fast path: single copy, no JS_ToCStringLen, no surrogate scan. */
          JSValue buffer = JS_NewArrayBufferCopy(ctx, u8, slen);
          JS_FreeValue(ctx, owned);
          if (JS_IsException(buffer))
            return buffer;
          JSValueConst args[3] = {buffer, JS_UNDEFINED, JS_UNDEFINED};
          JSValue ta = JS_NewTypedArray(ctx, 3, args, JS_TYPED_ARRAY_UINT8);
          JS_FreeValue(ctx, buffer);
          return ta;
        }
        if (slen <= 2048)
        {
          /* Short Latin-1 fast path: expand directly onto stack, no surrogates possible. */
          uint8_t stack_buf[4096];
          memcpy(stack_buf, u8, ascii_prefix);
          size_t out = ascii_prefix;
          for (size_t i = ascii_prefix; i < slen; ++i)
          {
            uint8_t b = u8[i];
            if (b < 0x80)
            {
              stack_buf[out++] = b;
            }
            else
            {
              stack_buf[out++] = static_cast<uint8_t>(0xC0 | (b >> 6));
              stack_buf[out++] = static_cast<uint8_t>(0x80 | (b & 0x3F));
            }
          }
          JS_FreeValue(ctx, owned);
          JSValue buffer = JS_NewArrayBufferCopy(ctx, stack_buf, out);
          if (JS_IsException(buffer))
            return buffer;
          JSValueConst args[3] = {buffer, JS_UNDEFINED, JS_UNDEFINED};
          JSValue ta = JS_NewTypedArray(ctx, 3, args, JS_TYPED_ARRAY_UINT8);
          JS_FreeValue(ctx, buffer);
          return ta;
        }
      }
      JS_FreeValue(ctx, owned);
    }
    size_t len = 0;
    const char *str = JS_ToCStringLen(ctx, &len, input);
    if (!str)
      return JS_EXCEPTION;
    JSValue buffer = JS_NewArrayBufferCopy(ctx, (const uint8_t *)str, len);
    JS_FreeCString(ctx, str);
    if (JS_IsException(buffer))
      return buffer;
    if (len > 0)
    {
      size_t size = 0;
      uint8_t *data = JS_GetArrayBuffer(ctx, &size, buffer);
      if (data)
        js_web_replace_surrogates(data, size);
    }
    JSValueConst args[3] = {buffer, JS_UNDEFINED, JS_UNDEFINED};
    JSValue ta = JS_NewTypedArray(ctx, 3, args, JS_TYPED_ARRAY_UINT8);
    JS_FreeValue(ctx, buffer);
    return ta;
  }

  // utf8EncodeInto(string, Uint8Array) -> [read (UTF-16 units), written]
  static JSValue js_web_utf8_encode_into(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv)
  {
    if (argc < 2)
      return JS_ThrowTypeError(ctx, "utf8EncodeInto requires 2 arguments");
    size_t len = 0;
    const char *str = JS_ToCStringLen(ctx, &len, argv[0]);
    if (!str)
      return JS_EXCEPTION;
    uint8_t *dst = NULL;
    size_t cap = 0;
    if (js_web_get_bytes(ctx, argv[1], &dst, &cap) < 0)
    {
      JS_FreeCString(ctx, str);
      return JS_EXCEPTION;
    }
    const uint8_t *src = (const uint8_t *)str;
    size_t i = 0, written = 0;
    int64_t read = 0;
    while (i < len)
    {
      uint8_t b = src[i];
      size_t n = b < 0x80 ? 1 : b < 0xE0 ? 2 : b < 0xF0 ? 3 : 4;
      if (n > len - i || n > cap - written)
        break;
      if (n == 3 && b == 0xED && src[i + 1] >= 0xA0)
      {
        dst[written] = 0xEF;
        dst[written + 1] = 0xBF;
        dst[written + 2] = 0xBD;
      }
      else
      {
        memcpy(dst + written, src + i, n);
      }
      written += n;
      i += n;
      read += n == 4 ? 2 : 1;
    }
    JS_FreeCString(ctx, str);
    JSValue ret = JS_NewArray(ctx);
    if (JS_IsException(ret))
      return ret;
    JS_SetPropertyUint32(ctx, ret, 0, JS_NewInt64(ctx, read));
    JS_SetPropertyUint32(ctx, ret, 1, JS_NewInt64(ctx, (int64_t)written));
    return ret;
  }

  // utf8Decode(Uint8Array, fatal) -> string; invalid input throws when fatal.
  static JSValue js_web_utf8_decode(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv)
  {
    if (argc < 1)
      return JS_ThrowTypeError(ctx, "utf8Decode requires at least 1 argument");
    uint8_t *src = NULL;
    size_t len = 0;
    if (js_web_get_bytes(ctx, argv[0], &src, &len) < 0)
      return JS_EXCEPTION;
    int fatal = argc >= 2 ? JS_ToBool(ctx, argv[1]) : 0;
    size_t i = js_web_scan_ascii(src, len);
    if (i == len)
    {
      if (len == 0)
        return JS_NewStringLen(ctx, "", 0);
      if (len <= UINT32_MAX)
        return qjs_new_string_latin1(ctx, src, static_cast<uint32_t>(len));
      return JS_NewStringLen(ctx, (const char *)src, len);
    }
    size_t skip = 0;
    while (i < len)
    {
      if (src[i] < 0x80)
      {
        i += js_web_scan_ascii(src + i, len - i);
        continue;
      }
      size_t k = js_web_utf8_valid(src + i, len - i, &skip);
      if (!k)
        break;
      i += k;
    }
    if (i == len)
      return JS_NewStringLen(ctx, len ? (const char *)src : "", len);
    if (fatal)
      return JS_ThrowTypeError(ctx, "The encoded data was not valid");
    if (len > SIZE_MAX / 3)
      return JS_ThrowOutOfMemory(ctx);
    uint8_t *out = (uint8_t *)js_malloc(ctx, len * 3);
    if (!out)
      return JS_EXCEPTION;
    memcpy(out, src, i);
    size_t o = i;
    while (i < len)
    {
      if (src[i] < 0x80)
      {
        out[o++] = src[i++];
        continue;
      }
      size_t k = js_web_utf8_valid(src + i, len - i, &skip);
      if (k)
      {
        memcpy(out + o, src + i, k);
        o += k;
        i += k;
      }
      else
      {
        out[o++] = 0xEF;
        out[o++] = 0xBF;
        out[o++] = 0xBD;
        i += skip;
      }
    }
    JSValue ret = JS_NewStringLen(ctx, (const char *)out, o);
    js_free(ctx, out);
    return ret;
  }

  // now() -> monotonic milliseconds (double)
  static JSValue js_web_now(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv)
  {
    using namespace std::chrono;
    return JS_NewFloat64(ctx, duration<double, std::milli>(steady_clock::now().time_since_epoch()).count());
  }

  DLLEXPORT JSValue *jsNewWebNatives(JSContext *ctx)
  {
    static const struct
    {
      const char *name;
      int length;
      JSCFunction *func;
    } funcs[] = {
        {"utf8Encode", 1, js_web_utf8_encode},
        {"utf8EncodeInto", 2, js_web_utf8_encode_into},
        {"utf8Decode", 2, js_web_utf8_decode},
        {"now", 0, js_web_now},
    };
    JSValue obj = JS_NewObject(ctx);
    if (JS_IsException(obj))
      return js_box_value(ctx, obj);
    for (const auto &f : funcs)
    {
      JSValue fn = JS_NewCFunction(ctx, f.func, f.name, f.length);
      if (JS_IsException(fn) || JS_SetPropertyStr(ctx, obj, f.name, fn) < 0)
      {
        JS_FreeValue(ctx, obj);
        return new (std::nothrow) JSValue(JS_EXCEPTION);
      }
    }
    return js_box_value(ctx, obj);
  }

}
