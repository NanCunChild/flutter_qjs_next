/* Bridge diagnostics counters, monotonic/CPU clocks, cross-thread interrupt
   handles, JS call-window accounting and per-runtime resource snapshots. */
#include "ffi_internal.h"
#include <chrono>
#include <time.h>
#if defined(__ANDROID__)
#include <dlfcn.h>
#endif

extern "C"
{

  std::atomic<uint64_t> bridge_alloc_calls{0};
  std::atomic<uint64_t> bridge_alloc_bytes{0};
  std::atomic<uint64_t> bridge_free_calls{0};
  std::atomic<uint64_t> bridge_memcpy_calls{0};
  std::atomic<uint64_t> bridge_memcpy_bytes{0};
  std::atomic<uint64_t> bridge_copy_calls{0};
  std::atomic<uint64_t> bridge_copy_bytes{0};
  std::atomic<uint64_t> bridge_owned_typed_array_calls{0};
  std::atomic<uint64_t> bridge_typed_array_data_calls{0};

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
  int64_t js_monotonic_us(void)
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

  int32_t js_interrupt_effective_reason_locked(JSInterruptHandle *handle,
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

  int64_t js_flush_active_metrics(RuntimeOpaque *op, bool end_window) {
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
      /* Only clear start_us on the outermost call depth: if a nested host
         callback catches an inner timeout and returns to outer JS, the outer
         call must stay expired instead of escaping callTimeout permanently. */
      if (op->call_depth <= 1)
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
    js_interrupt_handle_release(handle);
  }

  DLLEXPORT void jsSetInterruptHandle(JSRuntime *rt, JSInterruptHandle *handle) {
    if (!rt)
      return;
    RuntimeOpaque *opaque = (RuntimeOpaque *)JS_GetRuntimeOpaque(rt);
    if (!opaque || opaque->interrupt == handle)
      return;
    js_interrupt_handle_retain(handle);
    JSInterruptHandle *old = opaque->interrupt;
    if (old && opaque->local_active) {
      std::lock_guard<std::mutex> old_lock(old->mu);
      int64_t now_us = js_monotonic_us();
      js_flush_active_metrics_locked(opaque, now_us, false);
      old->active = false;
      old->active_since_us = 0;
      old->wall_active_since_us = 0;
    }
    opaque->interrupt = handle;
    if (opaque->tracker) {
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
    /* Release old only after tracker->attach/detach has finished reading
       &old->metrics via tracker->active. */
    js_interrupt_handle_release(old);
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
    (void)drained;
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

  void js_begin_call(JSRuntime *rt) {
    RuntimeOpaque *opaque = (RuntimeOpaque *)JS_GetRuntimeOpaque(rt);
    if (!opaque) {
      JS_UpdateStackTop(rt);
      return;
    }
    if (opaque->call_depth == 0) {
      /* Only anchor QuickJS's stack top on the outermost host entry; calling
         JS_UpdateStackTop on reentrant JS->Dart->JS entries shifts stack_limit
         downward each recursion and defeats native stack overflow protection. */
      JS_UpdateStackTop(rt);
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

  void js_end_call(JSRuntime *rt) {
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

}
