/* Core FFI exports: runtime / context lifecycle, evaluation, value
   construction and inspection, properties, jobs and bytecode. */
#include "ffi_internal.h"

extern "C"
{

  DLLEXPORT JSValue *jsThrow(JSContext *ctx, JSValue *obj)
  {
    return js_box_value(ctx, JS_Throw(ctx, JS_DupValue(ctx, *obj)));
  }

  DLLEXPORT JSValue *jsEXCEPTION(void)
  {
    return new (std::nothrow) JSValue(JS_EXCEPTION);
  }

  DLLEXPORT JSValue *jsUNDEFINED(void)
  {
    return new (std::nothrow) JSValue(JS_UNDEFINED);
  }

  DLLEXPORT JSValue *jsNULL(void)
  {
    return new (std::nothrow) JSValue(JS_NULL);
  }

  static void js_promise_rejection_tracker(JSContext *ctx, JSValueConst promise,
                                           JSValueConst reason,
                                           JS_BOOL is_handled, void *opaque)
  {
    if (is_handled)
      return;
    RuntimeOpaque *op = static_cast<RuntimeOpaque *>(opaque);
    if (op && op->channel)
      op->channel(ctx, JSChannelType_PROMISE_TRACK, &reason);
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
        0,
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
    if (!rt)
      return;
    auto *opaque = static_cast<RuntimeOpaque *>(JS_GetRuntimeOpaque(rt));
    js_eval_cache_clear_ctx(opaque, nullptr);
    JS_RunGC(rt);
    js_ext_buf_pool_drain_large();
  }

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
    JSInterruptHandle *interrupt = opaque ? opaque->interrupt : nullptr;
    delete opaque;
    delete tracker;
    js_interrupt_handle_release(interrupt);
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
    if (!ctx)
      return;
    JSRuntime *rt = JS_GetRuntime(ctx);
    auto *opaque = static_cast<RuntimeOpaque *>(JS_GetRuntimeOpaque(rt));
    js_eval_cache_clear_ctx(opaque, ctx);
    JS_FreeContext(ctx);
    js_ext_buf_pool_drain_large();
  }

  DLLEXPORT JSRuntime *jsGetRuntime(JSContext *ctx)
  {
    return JS_GetRuntime(ctx);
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
    JSRuntime *rt = JS_GetRuntime(ctx);
    js_begin_call(rt);
    JSValue global = JS_GetGlobalObject(ctx);
    int32_t ret = JS_SetPropertyStr(ctx, global, name, *val);
    delete val;
    JS_FreeValue(ctx, global);
    js_end_call(rt);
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

  DLLEXPORT JSValue *jsNewArrayBufferOwned(JSContext *ctx, uint8_t *buf, size_t len)
  {
    return js_box_value(ctx, js_new_owned_array_buffer(ctx, buf, len, false));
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
    int64_t p = 0;
    JS_ToInt64(ctx, &p, *val);
    return p;
  }

  DLLEXPORT double jsToFloat64(JSContext *ctx, JSValueConst *val)
  {
    double p = 0;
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
    return js_box_value(
        ctx, js_new_typed_array_over(ctx, JS_NewArrayBufferCopy(ctx, buf, len),
                                     type));
  }

  DLLEXPORT JSValue *jsNewTypedArrayOwned(JSContext *ctx, uint8_t *buf, size_t len, int32_t type)
  {
    bridge_owned_typed_array_calls.fetch_add(1, std::memory_order_relaxed);
    return js_box_value(
        ctx, js_new_typed_array_over(
                 ctx, js_new_owned_array_buffer(ctx, buf, len, false), type));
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

  DLLEXPORT uint32_t sizeOfJSValue(void)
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
    /* Keep callee and receiver alive for the whole call even if a host
       callback frees the caller's handles mid-call. */
    JSValue fn_dup = JS_DupValue(ctx, *func_obj);
    JSValue this_dup = this_obj ? JS_DupValue(ctx, *this_obj) : JS_UNDEFINED;
    js_begin_call(rt);
    JSValue val = JS_Call(ctx, fn_dup, this_dup, argc, argv);
    js_end_call(rt);
    if (this_obj)
      JS_FreeValue(ctx, this_dup);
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
      if (!JS_IsJobPending(rt))
        break;
      if (n > 0) {
        if (outermost) {
          if (opaque->timeout_us > 0)
            opaque->start_us = js_monotonic_us();
          if (opaque->tracker)
            opaque->tracker->inc_eval_count();
        }
        if (opaque && opaque->interrupt &&
            opaque->interrupt->fast_stop.load(std::memory_order_acquire) != 0) {
          qjs_force_interrupt_poll_rt(rt);
        }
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
    if (!ctx || !script) {
      if (lengthPtr)
        *lengthPtr = 0;
      return NULL;
    }
    JSRuntime *rt = JS_GetRuntime(ctx);
    js_begin_call(rt);
    JSValue value = JS_Eval(ctx, script, script_len,
                            fileName ? fileName : kDefaultEvalFilename,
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

}
