/* Native hook-contract fixture, NOT a bytecode codec or a custom interpreter.
 * QJSP + uint16-le name length + name + source is compiled as a normal module.
 * Marked functions exercise the hooks, then delegate to the stock interpreter.
 */
#ifndef FLUTTER_QJS_BUILD_CODEC_HEADER_H
#define FLUTTER_QJS_BUILD_CODEC_HEADER_H
#define FLUTTER_QJS_CODEC_BUILD_PROBE 1

#ifdef QJS_CUSTOM_CODEC_IMPLEMENTATION

static uint64_t qjs_probe_calls, qjs_probe_resumes;
static uint64_t qjs_probe_allocated, qjs_probe_freed;

static JSValue qjs_probe_stats(JSContext *ctx, JSValueConst this_val,
                               int argc, JSValueConst *argv)
{
    JSValue obj = JS_NewObject(ctx);
    if (JS_IsException(obj))
        return obj;
    if (JS_SetPropertyStr(ctx, obj, "calls", JS_NewInt64(ctx, qjs_probe_calls)) < 0 ||
        JS_SetPropertyStr(ctx, obj, "resumes", JS_NewInt64(ctx, qjs_probe_resumes)) < 0 ||
        JS_SetPropertyStr(ctx, obj, "allocated", JS_NewInt64(ctx, qjs_probe_allocated)) < 0 ||
        JS_SetPropertyStr(ctx, obj, "freed", JS_NewInt64(ctx, qjs_probe_freed)) < 0) {
        JS_FreeValue(ctx, obj);
        return JS_EXCEPTION;
    }
    return obj;
}

static int qjs_probe_mark(JSContext *ctx, JSValueConst value)
{
    JSFunctionBytecode *b;
    int i;
    if (JS_VALUE_GET_TAG(value) != JS_TAG_FUNCTION_BYTECODE)
        return 0;
    b = JS_VALUE_GET_PTR(value);
    assert(b->custom_flags == 0 && b->custom_opaque == NULL);
    b->custom_opaque = js_malloc(ctx, 1);
    if (!b->custom_opaque)
        return -1;
    *(uint8_t *)b->custom_opaque = 0xa5;
    b->custom_flags = 1;
    qjs_probe_allocated++;
    for(i = 0; i < b->cpool_count; i++) {
        if (qjs_probe_mark(ctx, b->cpool[i]) < 0)
            return -1;
    }
    return 0;
}

static JSValue qjs_custom_call_internal(JSContext *ctx, JSValueConst func_obj,
                                      JSValueConst this_obj, JSValueConst new_target,
                                      int argc, JSValue *argv, int flags)
{
    JSFunctionBytecode *b;
    JSValue ret;
    uint8_t saved_flags;
    if (flags & JS_CALL_FLAG_GENERATOR) {
        JSAsyncFunctionState *s = JS_VALUE_GET_PTR(func_obj);
        b = JS_VALUE_GET_OBJ(s->frame.cur_func)->u.func.function_bytecode;
        assert(s->frame.cur_sp != NULL);
        qjs_probe_resumes++;
    } else {
        b = JS_VALUE_GET_OBJ(func_obj)->u.func.function_bytecode;
    }
    assert(b->custom_flags == 1 && *(uint8_t *)b->custom_opaque == 0xa5);
    qjs_probe_calls++;
    saved_flags = b->custom_flags;
    b->custom_flags = 0;
    ret = JS_CallInternal(ctx, func_obj, this_obj, new_target, argc, argv, flags);
    b->custom_flags = saved_flags;
    return ret;
}

static void qjs_custom_free_bytecode(JSRuntime *rt, JSFunctionBytecode *b)
{
    assert(b->custom_flags == 1 && *(uint8_t *)b->custom_opaque == 0xa5);
    *(volatile uint8_t *)b->custom_opaque = 0;
    js_free_rt(rt, b->custom_opaque);
    b->custom_opaque = NULL;
    b->custom_flags = 0;
    qjs_probe_freed++;
}

static JSValue qjs_custom_read_module(JSContext *ctx, const uint8_t *buf,
                                    size_t len, int32_t flags)
{
    JSValue obj, global;
    JSModuleDef *module;
    size_t name_len, source_len;
    char *name, *source;
    int ret;

    /* Contract-only error/timeout probes; no production format uses these. */
    if (flags == 1) {
        while (!js_poll_interrupts(ctx)) {}
        return JS_EXCEPTION;
    }
    if (flags == 2)
        return JS_NewInt32(ctx, 42);
    if (flags == 3)
        return JS_EXCEPTION;
    if (flags != 0)
        return JS_ThrowTypeError(ctx, "unsupported fixture flags");
    if (len < 6 || memcmp(buf, "QJSP", 4))
        return JS_ThrowTypeError(ctx, "invalid fixture container");
    name_len = (size_t)buf[4] | ((size_t)buf[5] << 8);
    if (name_len == 0 || name_len > len - 6 || memchr(buf + 6, 0, name_len))
        return JS_ThrowTypeError(ctx, "invalid fixture module name");
    source_len = len - 6 - name_len;
    if (source_len > INT32_MAX)
        return JS_ThrowRangeError(ctx, "fixture source too large");
    name = js_malloc(ctx, name_len + 1);
    if (!name)
        return JS_EXCEPTION;
    source = js_malloc(ctx, source_len + 1);
    if (!source) {
        js_free(ctx, name);
        return JS_EXCEPTION;
    }
    memcpy(name, buf + 6, name_len);
    name[name_len] = 0;
    memcpy(source, buf + 6 + name_len, source_len);
    source[source_len] = 0;
    obj = JS_Eval(ctx, source, source_len, name,
                  JS_EVAL_TYPE_MODULE | JS_EVAL_FLAG_COMPILE_ONLY);
    js_free(ctx, name);
    memset(source, 0, source_len);
    js_free(ctx, source);
    if (JS_IsException(obj))
        return obj;
    module = JS_VALUE_GET_PTR(obj);
    if (qjs_probe_mark(ctx, module->func_obj) < 0) {
        JS_FreeValue(ctx, obj);
        return JS_EXCEPTION;
    }
    global = JS_GetGlobalObject(ctx);
    ret = JS_SetPropertyStr(ctx, global, "__codecProbeStats",
                           JS_NewCFunction(ctx, qjs_probe_stats, "__codecProbeStats", 0));
    JS_FreeValue(ctx, global);
    if (ret < 0) {
        JS_FreeValue(ctx, obj);
        return JS_EXCEPTION;
    }
    return obj;
}

#endif /* QJS_CUSTOM_CODEC_IMPLEMENTATION */
#endif
