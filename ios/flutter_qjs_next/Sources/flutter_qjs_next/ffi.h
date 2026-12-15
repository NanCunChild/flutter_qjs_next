#include "quickjs/quickjs.h"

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

  /* Shared, lock-free interruption control block. The host owns the handle;
     attach it to a runtime with jsSetInterruptHandle. All setters/getters are
     safe from the spawning isolate while JS runs on the worker thread. */
  DLLEXPORT JSInterruptHandle *jsNewInterruptHandle(void);
  DLLEXPORT void jsFreeInterruptHandle(JSInterruptHandle *handle);
  DLLEXPORT void jsSetInterruptHandle(JSRuntime *rt, JSInterruptHandle *handle);
  DLLEXPORT void jsInterruptHandleCancel(JSInterruptHandle *handle);
  /* delay_ms <= 0 disables the deadline. Relative to the native monotonic clock. */
  DLLEXPORT void jsInterruptHandleSetDeadlineIn(JSInterruptHandle *handle, int64_t delay_ms);
  /* budget_ms <= 0 disables the cumulative JS-execution budget. */
  DLLEXPORT void jsInterruptHandleResetBudget(JSInterruptHandle *handle, int64_t budget_ms);
  DLLEXPORT int32_t jsInterruptHandleReason(JSInterruptHandle *handle);
  /* Last interrupt reason observed on this runtime, cleared by the read. */
  DLLEXPORT int32_t jsRuntimeTakeInterruptReason(JSRuntime *rt);

  DLLEXPORT JSValue *jsThrow(JSContext *ctx, JSValue *obj);

  DLLEXPORT JSValue *jsEXCEPTION();

  DLLEXPORT JSValue *jsUNDEFINED();

  DLLEXPORT JSValue *jsNULL();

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

  DLLEXPORT uint32_t sizeOfJSValue();

  DLLEXPORT void setJSValueList(JSValue *list, uint32_t i, JSValue *val);

  DLLEXPORT JSValue *jsCall(JSContext *ctx, JSValueConst *func_obj, JSValueConst *this_obj,
                            int32_t argc, JSValueConst *argv);

  DLLEXPORT int32_t jsIsException(JSValueConst *val);

  DLLEXPORT JSValue *jsGetException(JSContext *ctx);

  DLLEXPORT int32_t jsExecutePendingJob(JSRuntime *rt);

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
