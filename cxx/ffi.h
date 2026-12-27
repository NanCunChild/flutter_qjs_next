#ifndef FLUTTER_QJS_FFI_H
#define FLUTTER_QJS_FFI_H

#if defined(__clang__)
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wshorten-64-to-32"
#endif
#include "quickjs/quickjs.h"
#if defined(__clang__)
#pragma clang diagnostic pop
#endif

#ifdef _MSC_VER
#define DLLEXPORT __declspec(dllexport)
#else
#define DLLEXPORT __attribute__((visibility("default"))) __attribute__((used))
#endif

#ifdef __cplusplus
extern "C" {
#endif

  enum JSChannelType {
    JSChannelType_METHON = 0,
    JSChannelType_MODULE = 1,
    JSChannelType_PROMISE_TRACK = 2,
    JSChannelType_FREE_OBJECT = 3,
  };

  typedef void *JSChannel(JSContext *ctx, size_t type, void *argv);

  enum JSInterruptReasonCode {
    JSInterruptReason_NONE = 0,
    JSInterruptReason_CANCELLED = 1,
    JSInterruptReason_WALL_DEADLINE = 2,
    JSInterruptReason_EXECUTION_BUDGET = 3,
    JSInterruptReason_TIMEOUT = 4,
  };

  typedef struct JSInterruptHandle JSInterruptHandle;
  typedef struct JSModuleSlot JSModuleSlot;

  /* Shared, thread-safe interruption and resource-metrics control block.
     The host owns the handle; attach it to a runtime with jsSetInterruptHandle.
     All setters/getters are safe from the spawning isolate while JS runs on
     the worker thread. */
  DLLEXPORT JSInterruptHandle *jsNewInterruptHandle(void);
  DLLEXPORT void jsFreeInterruptHandle(JSInterruptHandle *handle);
  DLLEXPORT void jsSetInterruptHandle(JSRuntime *rt, JSInterruptHandle *handle);
  DLLEXPORT void jsInterruptHandleCancel(JSInterruptHandle *handle);
  /* Mark the wall deadline as expired immediately (e.g. from a host timer). */
  DLLEXPORT void jsInterruptHandleExpireDeadline(JSInterruptHandle *handle);
  /* delay_ms <= 0 disables the deadline. Relative to the native monotonic clock. */
  DLLEXPORT void jsInterruptHandleSetDeadlineIn(JSInterruptHandle *handle, int64_t delay_ms);
  /* budget_ms <= 0 disables the cumulative JS-execution budget. */
  DLLEXPORT void jsInterruptHandleResetBudget(JSInterruptHandle *handle, int64_t budget_ms);
  /* Pure read-only query of the current interrupt reason (no side effects). */
  DLLEXPORT int32_t jsInterruptHandleReason(JSInterruptHandle *handle);
  /* Last interrupt reason observed on this runtime, cleared by the read. */
  DLLEXPORT int32_t jsRuntimeTakeInterruptReason(JSRuntime *rt);

  /* Live per-container resource snapshot (O(1), non-blocking even mid-eval):
     out[0]  malloc_bytes (QuickJS allocator live bytes)
     out[1]  malloc_limit (0 = unlimited)
     out[2]  peak_malloc_bytes
     out[3]  malloc_count
     out[4]  external_owned_bytes (owned ArrayBuffer/TypedArray native buffers)
     out[5]  peak_external_owned_bytes
     out[6]  cpu_time_us (cumulative worker OS thread CPU time in microseconds)
     out[7]  active_wall_time_us (cumulative active JS wall time in microseconds)
     out[8]  is_executing (0 or 1)
     out[9]  eval_count (outermost JS call windows entered)
     out[10] interrupt_poll_count (interrupt handler polls)
     n must be >= 11. */
  DLLEXPORT void jsInterruptHandleResourceUsage(JSInterruptHandle *handle, int64_t *out, int32_t n);
  DLLEXPORT void jsRuntimeResourceUsage(JSRuntime *rt, int64_t *out, int32_t n);

  /* Reference-counted cross-isolate handoff for synchronous module loading. */
  DLLEXPORT JSModuleSlot *jsNewModuleSlot(void);
  DLLEXPORT void jsModuleSlotResolve(JSModuleSlot *slot, const char *source, size_t len);
  DLLEXPORT void jsModuleSlotReject(JSModuleSlot *slot);
  /* out_status: 0 = resolved (caller frees returned string with jsFreeModuleSource),
     1 = rejected, 2 = interrupted. */
  DLLEXPORT char *jsModuleSlotWait(JSModuleSlot *slot, JSInterruptHandle *handle, int32_t *out_status);
  DLLEXPORT void jsFreeModuleSource(char *source);

  DLLEXPORT JSValue *jsThrow(JSContext *ctx, JSValue *obj);

  DLLEXPORT JSValue *jsEXCEPTION(void);

  DLLEXPORT JSValue *jsUNDEFINED(void);

  DLLEXPORT JSValue *jsNULL(void);

  DLLEXPORT JSRuntime *jsNewRuntime(JSChannel channel, int64_t timeout);

  /* Preserves jsNewRuntime's ABI. Nonzero scrub_memory_on_free selects the
     scrubbing backing allocator and scrubbing owned-buffer finalizers. */
  DLLEXPORT JSRuntime *jsNewRuntimeEx(JSChannel channel, int64_t timeout,
                                      int32_t scrub_memory_on_free);

  /* Wipe len bytes with non-elidable writes; NULL is a no-op. */
  DLLEXPORT void jsSecureZero(void *ptr, size_t len);

  DLLEXPORT uint32_t jsNewClass(JSContext *ctx, const char *name);

  DLLEXPORT void *jsGetObjectOpaque(JSValue *obj, uint32_t classid);

  DLLEXPORT JSValue *jsNewObjectClass(JSContext *ctx, uint32_t QJSClassId, void *opaque);

  DLLEXPORT void jsSetMaxStackSize(JSRuntime *rt, size_t stack_size);

  DLLEXPORT void jsSetMemoryLimit(JSRuntime *rt, size_t limit);

  /* JS_STRIP_SOURCE / JS_STRIP_DEBUG for code compiled afterwards. */
  DLLEXPORT void jsSetStripInfo(JSRuntime *rt, int32_t flags);

  DLLEXPORT int32_t jsGetStripInfo(JSRuntime *rt);

  DLLEXPORT void jsRunGC(JSRuntime *rt);

  /* Ask the C allocator to return free pages to the OS. QuickJS heaps are made
     of many small blocks, so churning engines leaves the process holding pages
     that hold almost nothing. Returns 1 if memory was released, 0 if the
     platform allocator has no equivalent. */
  DLLEXPORT int32_t jsTrimNativeHeap(void);

  /* C heap accounting, for telling a real leak apart from allocator residency:
     out[0] arena bytes, out[1] in use, out[2] free inside the arena,
     out[3] mmapped. Zero where the platform has no equivalent (n must be >= 4). */
  DLLEXPORT void jsNativeHeapUsage(int64_t *out, int32_t n);

  /* Fills *out with JS_ComputeMemoryUsage fields (malloc_size, memory_used_size, …). */
  DLLEXPORT void jsComputeMemoryUsage(JSRuntime *rt, int64_t *out, int32_t n);

  DLLEXPORT void jsFreeRuntime(JSRuntime *rt);

  DLLEXPORT JSValue *jsNewCFunction(JSContext *ctx, JSValue *funcData);

  DLLEXPORT JSValue *jsGetGlobalObject(JSContext *ctx);

  DLLEXPORT JSContext *jsNewContext(JSRuntime *rt);

  DLLEXPORT void jsFreeContext(JSContext *ctx);

  DLLEXPORT JSRuntime *jsGetRuntime(JSContext *ctx);

  /* Nestable timeout window around host work that may run JS (getters, traps). */
  DLLEXPORT void jsBeginCall(JSContext *ctx);

  DLLEXPORT void jsEndCall(JSContext *ctx);

  DLLEXPORT JSValue *jsEval(JSContext *ctx, const char *input, size_t input_len, const char *filename, int32_t eval_flags);

  /* Evaluate `input` in global mode and JSON.stringify the result natively
     without re-entering JS via globalThis.JSON.stringify. */
  DLLEXPORT JSValue *jsEvalJson(JSContext *ctx, const char *input, size_t input_len, const char *filename);

  /* Set a property on ctx's global object, taking ownership of `val` (deletes `val`). */
  DLLEXPORT int32_t jsSetGlobalProperty(JSContext *ctx, const char *name, JSValue *val);

  /* Single-call O(1) object classification without throwing on non-ArrayBuffer objects.
     out_info[0]=kind, [1]=ta_type, [2]=data_ptr, [3]=byte_length,
     [4]=dart_opaque, [5]=array_len, [6]=is_fast_array, [7]=obj_ptr. */
  DLLEXPORT int32_t jsInspectObject(JSContext *ctx, JSValueConst *val,
                                    uint32_t dart_class_id, int64_t *out_info);

  /* Deferred DartObject destructor queue: returns a pointer to the runtime's
     pending-free counter so Dart can check in O(1) without an FFI call. */
  DLLEXPORT int32_t *jsRuntimeFreedCountPtr(JSRuntime *rt);
  DLLEXPORT size_t jsDrainFreedDartObjects(JSRuntime *rt, uintptr_t *out, size_t cap);

  /* Direct Latin-1 / UTF-16 string bridge without UTF-8 transcoding. */
  DLLEXPORT JSValue *jsNewStringLatin1(JSContext *ctx, const uint8_t *buf, uint32_t len);
  DLLEXPORT JSValue *jsNewStringUtf16(JSContext *ctx, const uint16_t *buf, uint32_t len);
  DLLEXPORT const void *jsGetStringRaw(JSContext *ctx, JSValueConst *val,
                                       uint32_t *out_len, int32_t *out_is_wide,
                                       JSValue **out_owned_val);

  /* Fused single-FFI eval and call entry points using caller-owned binary
     arg/result scratch buffers (avoids per-value heap JSValue allocations). */
  DLLEXPORT void jsEvalFast(JSContext *ctx, const char *input, size_t input_len,
                            const char *filename, int32_t eval_flags,
                            uint32_t dart_class_id, uint8_t *res_buf,
                            size_t res_cap);
  DLLEXPORT void jsEvalJsonFast(JSContext *ctx, const char *input,
                                size_t input_len, const char *filename,
                                uint8_t *res_buf, size_t res_cap);
  DLLEXPORT void jsCallFast(JSContext *ctx, JSValueConst *func_obj,
                            JSValueConst *this_obj, const uint8_t *arg_buf,
                            size_t arg_bytes, int32_t argc,
                            uint32_t dart_class_id, uint8_t *res_buf,
                            size_t res_cap);

  DLLEXPORT int32_t jsValueGetTag(JSValue *val);

  DLLEXPORT void *jsValueGetPtr(JSValue *val);

  DLLEXPORT int32_t jsTagIsFloat64(int32_t tag);

  DLLEXPORT JSValue *jsNewBool(JSContext *ctx, int32_t val);

  DLLEXPORT JSValue *jsNewInt64(JSContext *ctx, int64_t val);

  DLLEXPORT JSValue *jsNewBigInt64(JSContext *ctx, int64_t v);

  DLLEXPORT JSValue *jsNewFloat64(JSContext *ctx, double val);

  DLLEXPORT JSValue *jsNewString(JSContext *ctx, const char *str, size_t len);

  DLLEXPORT JSValue *jsNewArrayBufferCopy(JSContext *ctx, const uint8_t *buf, size_t len);

  DLLEXPORT uint8_t *jsAllocBuffer(size_t len);

  DLLEXPORT void jsFreeBuffer(uint8_t *buf);

  /* CRT-matched malloc/free for callers (e.g. Dart FFI on Windows) that pass
     buffers to or receive buffers from native code without mixing allocators. */
  DLLEXPORT void *jsLibcAlloc(size_t size);

  DLLEXPORT void jsLibcFree(void *ptr);

  /* Internal pooled native buffer alloc/free for Dart->JS TypedArray copies. */
  DLLEXPORT uint8_t *jsAllocPooledBuffer(size_t len);

  DLLEXPORT void jsFreePooledBuffer(uint8_t *buf);

  /* NativeFinalizer callback for pooled JS->Dart external copy buffers. */
  DLLEXPORT void jsReleaseExternalBuffer(void *token);

  /* NativeFinalizer callback for stolen raw QuickJS large ArrayBuffer blocks,
     recycling warm pages back into the bounded native buffer pool. */
  DLLEXPORT void jsReleaseRawBuffer(void *ptr);

  DLLEXPORT void jsMemcpy(uint8_t *dst, const uint8_t *src, size_t len);

  /* Diagnostic counters for bridge allocation and copy paths. */
  DLLEXPORT void jsBridgeStatsReset(void);
  DLLEXPORT uint64_t jsBridgeStatsAllocCalls(void);
  DLLEXPORT uint64_t jsBridgeStatsAllocBytes(void);
  DLLEXPORT uint64_t jsBridgeStatsFreeCalls(void);
  DLLEXPORT uint64_t jsBridgeStatsMemcpyCalls(void);
  DLLEXPORT uint64_t jsBridgeStatsMemcpyBytes(void);
  DLLEXPORT void jsBridgeStatsRecordCopy(size_t len);
  DLLEXPORT uint64_t jsBridgeStatsCopyCalls(void);
  DLLEXPORT uint64_t jsBridgeStatsCopyBytes(void);
  DLLEXPORT uint64_t jsBridgeStatsOwnedTypedArrayCalls(void);
  DLLEXPORT uint64_t jsBridgeStatsTypedArrayDataCalls(void);

  DLLEXPORT JSValue *jsNewArrayBufferOwned(JSContext *ctx, uint8_t *buf, size_t len);

  DLLEXPORT JSValue *jsNewArray(JSContext *ctx);

  DLLEXPORT JSValue *jsNewObject(JSContext *ctx);

  DLLEXPORT void jsFreeValue(JSContext *ctx, JSValue *v, int32_t free);

  DLLEXPORT void jsFreeValueRT(JSRuntime *rt, JSValue *v, int32_t free);

  DLLEXPORT JSValue *jsDupValue(JSContext *ctx, JSValueConst *v);

  DLLEXPORT JSValue *jsDupValueRT(JSRuntime *rt, JSValue *v);

  DLLEXPORT int32_t jsToBool(JSContext *ctx, JSValueConst *val);

  DLLEXPORT int64_t jsToInt64(JSContext *ctx, JSValueConst *val);

  DLLEXPORT double jsToFloat64(JSContext *ctx, JSValueConst *val);

  DLLEXPORT const char *jsToCString(JSContext *ctx, JSValueConst *val, size_t *plen);

  DLLEXPORT void jsFreeCString(JSContext *ctx, const char *ptr);

  DLLEXPORT uint8_t *jsGetArrayBuffer(JSContext *ctx, size_t *psize, JSValueConst *obj);

  DLLEXPORT JSValue *jsNewTypedArray(JSContext *ctx, const uint8_t *buf, size_t len, int32_t type);

  DLLEXPORT JSValue *jsNewTypedArrayOwned(JSContext *ctx, uint8_t *buf, size_t len, int32_t type);

  DLLEXPORT uint8_t *jsGetTypedArrayData(JSContext *ctx, JSValueConst *val,
                                         size_t *plength, int32_t *ptype);

  DLLEXPORT int32_t jsIsFunction(JSContext *ctx, JSValueConst *val);

  DLLEXPORT int32_t jsIsPromise(JSContext *ctx, JSValueConst *val);

  DLLEXPORT int32_t jsIsArray(JSContext *ctx, JSValueConst *val);

  DLLEXPORT int32_t jsIsMap(JSContext *ctx, JSValueConst *val);

  DLLEXPORT int32_t jsIsError(JSContext *ctx, JSValueConst *val);

  DLLEXPORT JSValue *jsNewError(JSContext *ctx);

  DLLEXPORT JSValue *jsGetProperty(JSContext *ctx, JSValueConst *this_obj,
                                   JSAtom prop);

  DLLEXPORT int32_t jsDefinePropertyValue(JSContext *ctx, JSValueConst *this_obj,
                                          JSAtom prop, JSValue *val, int32_t flags);

  DLLEXPORT JSValue *jsGetPropertyUint32(JSContext *ctx, JSValueConst *this_obj,
                                         uint32_t idx);

  DLLEXPORT int32_t jsDefinePropertyValueUint32(JSContext *ctx, JSValueConst *this_obj,
                                                uint32_t idx, JSValue *val, int32_t flags);

  DLLEXPORT void jsFreeAtom(JSContext *ctx, JSAtom v);

  DLLEXPORT JSAtom jsValueToAtom(JSContext *ctx, JSValueConst *val);

  DLLEXPORT JSValue *jsAtomToValue(JSContext *ctx, JSAtom val);

  DLLEXPORT int32_t jsGetOwnPropertyNames(JSContext *ctx, JSPropertyEnum **ptab,
                                          uint32_t *plen, JSValueConst *obj, int32_t flags);

  DLLEXPORT JSAtom jsPropertyEnumGetAtom(JSPropertyEnum *ptab, int32_t i);

  DLLEXPORT uint32_t sizeOfJSValue(void);

  DLLEXPORT void setJSValueList(JSValue *list, uint32_t i, JSValue *val);

  DLLEXPORT JSValue *jsCall(JSContext *ctx, JSValueConst *func_obj, JSValueConst *this_obj,
                            int32_t argc, JSValueConst *argv);

  DLLEXPORT int32_t jsIsException(JSValueConst *val);

  DLLEXPORT JSValue *jsGetException(JSContext *ctx);

  DLLEXPORT int32_t jsExecutePendingJob(JSRuntime *rt);

  DLLEXPORT int32_t jsExecutePendingJobs(JSRuntime *rt, int32_t max_jobs,
                                         int32_t *out_error);

  DLLEXPORT int32_t jsIsJobPending(JSRuntime *rt);

  DLLEXPORT JSValue *jsNewPromiseCapability(JSContext *ctx, JSValue *resolving_funcs);

  DLLEXPORT void jsFree(JSContext *ctx, void *ptab);

  DLLEXPORT uint8_t *CompileScript(JSContext *ctx, const char *script, const char *fileName, size_t *lengthPtr);

  /* Like CompileScript, but `eval_flags` selects the compilation mode
     (JS_EVAL_TYPE_MODULE for an ES module). JS_EVAL_FLAG_COMPILE_ONLY is
     always added. For a module, `fileName` becomes the name later imports
     resolve to, so it must match the normalized specifier. */
  DLLEXPORT uint8_t *jsCompile(JSContext *ctx, const char *script, const char *fileName,
                               int32_t eval_flags, size_t *lengthPtr);

  /* Like jsCompile, with an explicit byte length so embedded U+0000 does not truncate. */
  DLLEXPORT uint8_t *jsCompileLen(JSContext *ctx, const char *script, size_t script_len,
                                  const char *fileName, int32_t eval_flags, size_t *lengthPtr);

  /* Register module bytecode in `ctx` without running it, so that imports of
     its name resolve from the context instead of calling the module loader.
     `resolve` also links the module's dependencies (they must already be
     registered). Returns 0, or -1 with a pending exception. */
  DLLEXPORT int32_t jsReadModuleBytecode(JSContext *ctx, size_t length, uint8_t *buf,
                                         int32_t resolve);

  DLLEXPORT int32_t jsHasCustomCodec(void);

  /* Borrows buf for this call only. Returns 0, or -1 with a pending exception.
     Registration does not evaluate the module. flags belongs to the codec. */
  DLLEXPORT int32_t jsRegisterCustomModule(JSContext *ctx, const uint8_t *buf,
                                           size_t len, int32_t flags,
                                           int32_t resolve);

  DLLEXPORT JSValue *EvaluateBytecode(JSContext *ctx, size_t length, uint8_t *buf);

  /* Object of C helpers for the Web API layer: utf8Encode, utf8EncodeInto,
     utf8Decode, now. */
  DLLEXPORT JSValue *jsNewWebNatives(JSContext *ctx);

#ifdef __cplusplus
}
#endif

#endif /* FLUTTER_QJS_FFI_H */
