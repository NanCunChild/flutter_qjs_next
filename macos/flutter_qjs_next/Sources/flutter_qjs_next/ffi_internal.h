/*
 * Internal declarations shared by the native bridge translation units
 * (ffi*.cpp). Not part of the public C ABI: everything declared here is
 * compiled with hidden visibility so the shared library only exports the
 * DLLEXPORT functions of ffi.h.
 */
#ifndef FLUTTER_QJS_FFI_INTERNAL_H
#define FLUTTER_QJS_FFI_INTERNAL_H

#include "ffi.h"
#include <atomic>
#include <cstddef>
#include <cstdint>
#include <mutex>
#include <new>
#include <stdlib.h>
#include <string>
#include <string.h>
#include <vector>

#if defined(__linux__) || defined(__GLIBC__) || defined(__ANDROID__) || defined(_WIN32)
#include <malloc.h>
#endif
#if defined(__APPLE__)
#include <malloc/malloc.h>
#endif

#if defined(_WIN32)
#include <windows.h>
#endif

/* Cross-TU helpers must never become dynamic exports, independent of the
   build system's default visibility preset. */
#if defined(_MSC_VER)
#define QJS_FFI_INTERNAL
#else
#define QJS_FFI_INTERNAL __attribute__((visibility("hidden")))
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
  std::atomic<int32_t> ref_count{1};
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

static inline void js_interrupt_handle_retain(JSInterruptHandle *h) {
  if (h)
    h->ref_count.fetch_add(1, std::memory_order_relaxed);
}

static inline void js_interrupt_handle_release(JSInterruptHandle *h) {
  if (h && h->ref_count.fetch_sub(1, std::memory_order_acq_rel) == 1)
    delete h;
}

extern "C"
{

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

  /* Builds a TypedArray of JSTypedArrayEnum `type` viewing the whole
     `array_buffer`, consuming the buffer reference (an exception value is
     passed through unchanged). */
  static inline JSValue js_new_typed_array_over(JSContext *ctx,
                                                JSValue array_buffer,
                                                int32_t type)
  {
    if (JS_IsException(array_buffer))
      return array_buffer;
    /* argv[1] / argv[2] (offset, length) undefined: view the whole buffer. */
    JSValueConst argv[3] = {array_buffer, JS_UNDEFINED, JS_UNDEFINED};
    JSValue ta = JS_NewTypedArray(ctx, 3, argv, (JSTypedArrayEnum)type);
    JS_FreeValue(ctx, array_buffer);
    return ta;
  }

  /* Header in front of every pooled external buffer payload. Match malloc()'s
     guaranteed alignment (std::max_align_t) so 32-bit targets never cast an
     8-byte-aligned malloc pointer to an over-aligned struct. */
  struct alignas(std::max_align_t) ExtBufHeader {
    size_t cap;
    size_t pad;
  };

  /* Largest block the shared native buffer pool keeps (see ffi_pool.cpp). */
  static constexpr size_t kExtPoolLargeMaxBytes = 16 * 1024 * 1024;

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
    JSInterruptHandle *interrupt; /* retained reference; released on detach/free */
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

  inline constexpr char kDefaultEvalFilename[] = "<eval>";

  /* JS -> Dart binary payloads at or above this size are handed off as
     external buffers instead of inline copies. */
  static constexpr size_t kFastExternalCopyThreshold = 16 * 1024;

  /* Wire ABI shared with lib/src/quickjs (FastArgTag / FastResKind). */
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

  /* ---- ffi_metrics.cpp ---- */
  QJS_FFI_INTERNAL extern std::atomic<uint64_t> bridge_alloc_calls;
  QJS_FFI_INTERNAL extern std::atomic<uint64_t> bridge_alloc_bytes;
  QJS_FFI_INTERNAL extern std::atomic<uint64_t> bridge_free_calls;
  QJS_FFI_INTERNAL extern std::atomic<uint64_t> bridge_memcpy_calls;
  QJS_FFI_INTERNAL extern std::atomic<uint64_t> bridge_memcpy_bytes;
  QJS_FFI_INTERNAL extern std::atomic<uint64_t> bridge_copy_calls;
  QJS_FFI_INTERNAL extern std::atomic<uint64_t> bridge_copy_bytes;
  QJS_FFI_INTERNAL extern std::atomic<uint64_t> bridge_owned_typed_array_calls;
  QJS_FFI_INTERNAL extern std::atomic<uint64_t> bridge_typed_array_data_calls;

  /* Monotonic wall clock in microseconds (never 0). */
  QJS_FFI_INTERNAL int64_t js_monotonic_us(void);
  QJS_FFI_INTERNAL int32_t js_interrupt_effective_reason_locked(
      JSInterruptHandle *handle, int64_t now_us, bool include_budget);
  /* Flushes the active window's wall/CPU/budget metrics (taking the interrupt
     handle lock when attached) and returns the timestamp it used. */
  QJS_FFI_INTERNAL int64_t js_flush_active_metrics(RuntimeOpaque *op,
                                                   bool end_window);
  QJS_FFI_INTERNAL int js_interrupt_handler(JSRuntime *rt, void *opaque);
  /* Nestable timeout / accounting window around host entries into JS. */
  QJS_FFI_INTERNAL void js_begin_call(JSRuntime *rt);
  QJS_FFI_INTERNAL void js_end_call(JSRuntime *rt);

  /* ---- ffi_pool.cpp ---- */
  QJS_FFI_INTERNAL bool js_ext_buf_pool_drain_large(void);
  QJS_FFI_INTERNAL bool js_ext_buf_pool_drain(void);
  /* Pooled external buffer: returns the payload, *out_token is its header. */
  QJS_FFI_INTERNAL uint8_t *js_ext_buf_alloc(size_t size, void **out_token);
  /* Drops QuickJS allocator accounting for a block whose ownership moved. */
  QJS_FFI_INTERNAL void js_tracked_untrack(JSMallocState *s, void *ptr);
  QJS_FFI_INTERNAL extern const JSMallocFunctions tracked_malloc_funcs;
  QJS_FFI_INTERNAL extern const JSMallocFunctions scrub_malloc_funcs;
  QJS_FFI_INTERNAL void js_free_owned_buffer(JSRuntime *rt, void *opaque,
                                             void *ptr);
  QJS_FFI_INTERNAL void js_free_pooled_owned_buffer(JSRuntime *rt, void *opaque,
                                                    void *ptr);
  /* Wraps a host-owned buffer (libc malloc, or a jsAllocPooledBuffer payload
     when pooled) in an ArrayBuffer with the runtime's (scrubbing) finalizer.
     The buffer is released on failure. */
  QJS_FFI_INTERNAL JSValue js_new_owned_array_buffer(JSContext *ctx,
                                                     uint8_t *buf, size_t len,
                                                     bool pooled);

  /* ---- ffi_eval_cache.cpp ---- */
  QJS_FFI_INTERNAL void js_eval_cache_clear_ctx(RuntimeOpaque *op,
                                                JSContext *ctx);
  QJS_FFI_INTERNAL JSValue js_eval_cached(JSContext *ctx, const char *input,
                                          size_t input_len,
                                          const char *filename,
                                          int32_t eval_flags);

  /* ---- ffi_module_slot.cpp ---- */
  QJS_FFI_INTERNAL JSModuleDef *js_module_loader(JSContext *ctx,
                                                 const char *module_name,
                                                 void *opaque);

  /* ---- ffi_host_channel.cpp ---- */
  QJS_FFI_INTERNAL JSValue js_channel(JSContext *ctx, JSValueConst this_val,
                                      int argc, JSValueConst *argv, int magic,
                                      JSValue *func_data);

  /* ---- ffi_fast_bridge.cpp ---- */
  QJS_FFI_INTERNAL bool js_decode_fast_leaf(JSContext *ctx, uint8_t tag,
                                            const uint8_t *arg_buf,
                                            size_t *pos_io, size_t arg_bytes,
                                            JSValue *out_val,
                                            uint8_t *out_owned,
                                            bool *out_pos_aligned = nullptr);
  QJS_FFI_INTERNAL uint8_t *js_wire_alloc_ext(void *opaque, size_t size,
                                              void **out_token,
                                              uint8_t *out_finalizer_kind);
  QJS_FFI_INTERNAL void js_wire_free_ext(void *opaque, void *token,
                                         size_t byte_length,
                                         uint8_t finalizer_kind);
  QJS_FFI_INTERNAL void js_wire_sub_external(void *opaque, size_t len);

}

#endif /* FLUTTER_QJS_FFI_INTERNAL_H */
