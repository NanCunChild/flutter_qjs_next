/* Cross-isolate synchronous module source handoff and the runtime module
   loader callback. */
#include "ffi_internal.h"
#include <chrono>
#include <condition_variable>

struct JSModuleSlot {
  std::mutex mu;
  std::condition_variable cv;
  int ref_count{2}; /* 1 worker + 1 host */
  int32_t state{0}; /* 0=pending, 1=resolved, 2=rejected, 3=aborted */
  char *source{nullptr};
};

extern "C"
{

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
    int saved_call_depth = 0;
    if (op && op->local_active) {
      int64_t pause_us = js_flush_active_metrics(op, true);
      had_start = op->start_us > 0;
      if (had_start && pause_us > op->start_us)
        elapsed_before_module = pause_us - op->start_us;
      op->start_us = 0;
      /* Temporarily reset call_depth so any reentrant JS run by the host
         moduleHandler opens a real timeout/budget/metrics window instead of
         executing unguarded with start_us == 0 and local_active == false. */
      saved_call_depth = op->call_depth;
      op->call_depth = 0;
      paused = true;
    }
    char *str = op && op->channel
                    ? (char *)op->channel(ctx, JSChannelType_MODULE, (void *)module_name)
                    : nullptr;
    if (paused) {
      op->call_depth = saved_call_depth;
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
        if (len > 0 && !source) {
          slot->state = 2;
        } else {
          char *copy = len < SIZE_MAX ? static_cast<char *>(malloc(len + 1)) : nullptr;
          if (copy) {
            if (len > 0)
              memcpy(copy, source, len);
            copy[len] = '\0';
            slot->source = copy;
            slot->state = 1;
          } else {
            slot->state = 2;
          }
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

}
