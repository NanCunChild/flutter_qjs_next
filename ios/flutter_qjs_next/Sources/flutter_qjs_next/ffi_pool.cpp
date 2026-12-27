/* Bounded native buffer recycle pool, tracked / scrubbing QuickJS allocators,
   host buffer exports and owned ArrayBuffer helpers. */
#include "ffi_internal.h"

extern "C"
{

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
  struct ExtBufPoolEntry {
    void *ptr;    /* ExtBufHeader* when !is_raw; raw malloc ptr when is_raw */
    size_t cap;
    bool is_raw;
  };

  static constexpr size_t kExtPoolMaxEntries = 32;
  static constexpr size_t kExtPoolMaxBlockBytes = 2 * 1024 * 1024;
  static constexpr size_t kExtPoolMaxTotalBytes = 16 * 1024 * 1024;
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

  /* Detaches the cached large block (caller holds g_ext_pool_mu) and returns
     it so the caller can free or reuse it outside the lock. */
  static void *js_ext_large_take_locked()
  {
    void *large = g_ext_large_ptr;
    g_ext_large_ptr = nullptr;
    g_ext_large_cap = 0;
    g_ext_large_is_raw = false;
    g_ext_large_returned_us = 0;
    g_ext_large_present.store(false, std::memory_order_relaxed);
    return large;
  }

  bool js_ext_buf_pool_drain_large(void)
  {
    if (!g_ext_pool_alive.load(std::memory_order_acquire) ||
        !g_ext_large_present.load(std::memory_order_relaxed))
      return false;
    void *large = nullptr;
    {
      std::lock_guard<std::mutex> lock(g_ext_pool_mu);
      large = js_ext_large_take_locked();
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
      large = js_ext_large_take_locked();
    }
    for (size_t i = 0; i < n; ++i)
      free(to_free[i]);
    if (large)
      free(large);
    return n > 0 || large != nullptr;
  }

  bool js_ext_buf_pool_drain(void)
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
          expired_large = js_ext_large_take_locked();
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
          hit_cap = g_ext_large_cap;
          hit = js_ext_large_take_locked();
        } else if (now_us != 0 &&
                   now_us - g_ext_large_returned_us > kExtPoolLargeIdleUs) {
          expired_large = js_ext_large_take_locked();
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

  uint8_t *js_ext_buf_alloc(size_t size, void **out_token)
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
  void js_tracked_untrack(JSMallocState *s, void *ptr)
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

  const JSMallocFunctions tracked_malloc_funcs = {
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

  const JSMallocFunctions scrub_malloc_funcs = {
    js_scrub_malloc,
    js_scrub_free,
    js_scrub_realloc,
    js_scrub_malloc_usable_size,
  };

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
    if (len == 0 || !dst || !src)
      return;
    bridge_memcpy_calls.fetch_add(1, std::memory_order_relaxed);
    bridge_memcpy_bytes.fetch_add(len, std::memory_order_relaxed);
    memcpy(dst, src, len);
  }

  /* ---- Owned ArrayBuffer finalizers ----
     opaque carries the original allocation length so external-byte
     accounting and scrubbing stay exact across transfer() and runtime
     teardown. qjs_steal_array_buffer() recognises the two non-scrubbing
     finalizers by address, so all four must remain distinct functions. */
  static void js_owned_buffer_release_accounting(JSRuntime *rt, size_t len)
  {
    if (rt && len > 0) {
      auto *runtime = static_cast<RuntimeOpaque *>(JS_GetRuntimeOpaque(rt));
      if (runtime && runtime->tracker)
        runtime->tracker->sub_external(static_cast<int64_t>(len));
    }
    bridge_free_calls.fetch_add(1, std::memory_order_relaxed);
  }

  void js_free_owned_buffer(JSRuntime *rt, void *opaque, void *ptr)
  {
    js_owned_buffer_release_accounting(
        rt, static_cast<size_t>(reinterpret_cast<uintptr_t>(opaque)));
    free(ptr);
  }

  static void js_free_scrubbed_owned_buffer(JSRuntime *rt, void *opaque, void *ptr)
  {
    size_t len = static_cast<size_t>(reinterpret_cast<uintptr_t>(opaque));
    jsSecureZero(ptr, len);
    js_owned_buffer_release_accounting(rt, len);
    free(ptr);
  }

  void js_free_pooled_owned_buffer(JSRuntime *rt, void *opaque, void *ptr)
  {
    js_owned_buffer_release_accounting(
        rt, static_cast<size_t>(reinterpret_cast<uintptr_t>(opaque)));
    if (ptr)
      jsReleaseExternalBuffer(reinterpret_cast<ExtBufHeader *>(ptr) - 1);
  }

  static void js_free_scrubbed_pooled_owned_buffer(JSRuntime *rt, void *opaque, void *ptr)
  {
    size_t len = static_cast<size_t>(reinterpret_cast<uintptr_t>(opaque));
    jsSecureZero(ptr, len);
    js_owned_buffer_release_accounting(rt, len);
    /* Scrubbed blocks never return to the shared pool. */
    if (ptr)
      free(reinterpret_cast<ExtBufHeader *>(ptr) - 1);
  }

  JSValue js_new_owned_array_buffer(JSContext *ctx, uint8_t *buf, size_t len,
                                    bool pooled)
  {
    JSRuntime *rt = JS_GetRuntime(ctx);
    auto *runtime = static_cast<RuntimeOpaque *>(JS_GetRuntimeOpaque(rt));
    bool scrub = runtime && runtime->scrub_memory_on_free;
    JSFreeArrayBufferDataFunc *free_func =
        pooled ? (scrub ? js_free_scrubbed_pooled_owned_buffer
                        : js_free_pooled_owned_buffer)
               : (scrub ? js_free_scrubbed_owned_buffer : js_free_owned_buffer);
    void *opaque = reinterpret_cast<void *>(static_cast<uintptr_t>(len));
    if (runtime && runtime->tracker && len > 0)
      runtime->tracker->add_external(static_cast<int64_t>(len));
    JSValue ret = JS_NewArrayBuffer(ctx, buf, len, free_func, opaque, 0);
    if (JS_IsException(ret))
      free_func(rt, opaque, buf);
    return ret;
  }

}
