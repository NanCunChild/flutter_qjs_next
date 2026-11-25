/* Include the implementation to test its private allocator table. Linker
 * wrapping observes bytes BEFORE libc free, avoiding reads of freed memory. */
#include "../../../cxx/ffi.cpp"

#include <cstdio>
#include <cstdlib>

static void require(bool condition, const char *message)
{
    if (!condition) {
        std::fprintf(stderr, "scrubbing allocator: %s\n", message);
        std::abort();
    }
}

static void *watched;
static size_t watched_length;
static uint8_t expected_byte;
static bool fail_array_buffer, fail_typed_array;
static bool fail_malloc;

extern "C" void *__real_malloc(size_t size);
extern "C" void *__wrap_malloc(size_t size)
{
    if (fail_malloc) {
        fail_malloc = false;
        return nullptr;
    }
    return __real_malloc(size);
}

extern "C" void __real_free(void *ptr);
extern "C" void __wrap_free(void *ptr)
{
    if (ptr && ptr == watched) {
        watched = nullptr;
        const uint8_t *bytes = static_cast<const uint8_t *>(ptr);
        for (size_t i = 0; i < watched_length; i++)
            require(bytes[i] == expected_byte, "memory was not wiped before system free");
    }
    __real_free(ptr);
}

extern "C" JSValue __real_JS_NewArrayBuffer(JSContext *, uint8_t *, size_t,
                                             JSFreeArrayBufferDataFunc *, void *, JS_BOOL);
extern "C" JSValue __wrap_JS_NewArrayBuffer(JSContext *ctx, uint8_t *buf, size_t len,
                                             JSFreeArrayBufferDataFunc *free_func,
                                             void *opaque, JS_BOOL shared)
{
    if (fail_array_buffer) {
        fail_array_buffer = false;
        return JS_ThrowOutOfMemory(ctx);
    }
    return __real_JS_NewArrayBuffer(ctx, buf, len, free_func, opaque, shared);
}

extern "C" JSValue __real_JS_NewTypedArray(JSContext *, int, JSValueConst *, JSTypedArrayEnum);
extern "C" JSValue __wrap_JS_NewTypedArray(JSContext *ctx, int argc, JSValueConst *argv,
                                           JSTypedArrayEnum type)
{
    if (fail_typed_array) {
        fail_typed_array = false;
        return JS_ThrowOutOfMemory(ctx);
    }
    return __real_JS_NewTypedArray(ctx, argc, argv, type);
}

static void watch(void *ptr, size_t length, uint8_t byte = 0)
{
    require(watched == nullptr, "previous allocation was not freed");
    watched = ptr;
    watched_length = length;
    expected_byte = byte;
}

static void watch_allocation(void *ptr)
{
    auto *header = static_cast<ScrubAllocationHeader *>(ptr) - 1;
    watch(header, header->size + sizeof(*header));
}

static void *channel(JSContext *, size_t, void *) { return nullptr; }

static void eval(JSContext *ctx, const char *source)
{
    JSValue *value = jsEval(ctx, source, strlen(source), "allocator-test.js", 0);
    require(!jsIsException(value), "runtime evaluation failed");
    jsFreeValue(ctx, value, 1);
}

int main()
{
    uint8_t range[] = {1, 2, 3, 4, 5};
    jsSecureZero(range + 1, 3);
    require(range[0] == 1 && range[1] == 0 && range[2] == 0 && range[3] == 0 && range[4] == 5,
            "secure zero exceeded its byte range");
    jsSecureZero(nullptr, 0);
    jsSecureZero(nullptr, 100);
    jsSecureZero(range, 0);

    JSMallocState state = {0, 0, SIZE_MAX, nullptr};
    require(js_scrub_malloc(&state, SIZE_MAX) == nullptr, "allocation size overflow accepted");
    require(js_scrub_realloc(&state, nullptr, 0) == nullptr, "zero-size realloc(NULL) allocated");
    auto *ptr = static_cast<uint8_t *>(js_scrub_malloc(&state, 64));
    require(ptr && reinterpret_cast<uintptr_t>(ptr) % alignof(std::max_align_t) == 0,
            "allocator alignment is insufficient");
    require(state.malloc_count == 1 && state.malloc_size == 64 + sizeof(ScrubAllocationHeader),
            "allocation bookkeeping is incorrect");
    memset(ptr, 0xa5, 64);
    state.malloc_limit = state.malloc_size;
    require(js_scrub_realloc(&state, ptr, 128) == nullptr, "realloc exceeded memory limit");
    require(js_scrub_realloc(&state, ptr, SIZE_MAX) == nullptr, "realloc size overflow accepted");
    require(ptr[0] == 0xa5 && ptr[63] == 0xa5 && state.malloc_count == 1,
            "failed realloc modified or freed the original block");
    state.malloc_limit = SIZE_MAX;
    fail_malloc = true;
    require(js_scrub_realloc(&state, ptr, 128) == nullptr && ptr[63] == 0xa5,
            "system allocation failure destroyed the old block");
    watch_allocation(ptr);
    ptr = static_cast<uint8_t *>(js_scrub_realloc(&state, ptr, 128));
    require(ptr && !watched, "growing realloc did not wipe the old block");
    for (size_t i = 0; i < 64; i++)
        require(ptr[i] == 0xa5, "growing realloc lost data");
    watch_allocation(ptr);
    ptr = static_cast<uint8_t *>(js_scrub_realloc(&state, ptr, 8));
    require(ptr && !watched && ptr[7] == 0xa5, "shrinking realloc failed");
    watch_allocation(ptr);
    require(js_scrub_realloc(&state, ptr, 0) == nullptr && !watched,
            "realloc-to-zero did not wipe and free");
    require(state.malloc_count == 0 && state.malloc_size == 0, "allocation accounting leaked");
    state.malloc_limit = sizeof(ScrubAllocationHeader);
    require(js_scrub_malloc(&state, 1) == nullptr, "allocation header bypassed memory limit");
    js_scrub_free(&state, nullptr);

    fail_malloc = true;
    require(jsNewRuntimeEx(channel, 1000, 1) == nullptr,
            "runtime initialization ignored allocator failure");

    for (int scrub = 0; scrub <= 1; scrub++) {
        JSRuntime *rt = jsNewRuntimeEx(channel, 1000, scrub);
        require(rt != nullptr, "runtime creation failed");
        JSContext *ctx = jsNewContext(rt);
        require(ctx != nullptr, "context creation failed");
        eval(ctx, "globalThis.large = new Uint8Array(100000); large.fill(165); large.buffer.transfer(200000)");
        for (int kind = 0; kind < 4; kind++) {
            uint8_t *buffer = jsAllocBuffer(64);
            require(buffer != nullptr, "owned buffer allocation failed");
            memset(buffer, 0xa5, 64);
            watch(buffer, 64, scrub ? 0 : 0xa5);
            fail_array_buffer = kind == 1;
            fail_typed_array = kind == 3;
            JSValue *value = kind < 2 ? jsNewArrayBufferOwned(ctx, buffer, 64)
                                     : jsNewTypedArrayOwned(ctx, buffer, 64, JS_TYPED_ARRAY_UINT8);
            require(jsIsException(value) == (kind == 1 || kind == 3), "forced allocation failure lost");
            jsFreeValue(ctx, value, 1);
            if (kind == 1 || kind == 3)
                JS_FreeValue(ctx, JS_GetException(ctx));
            require(!watched, "owned buffer cleanup did not run");
        }

        for (int grow = 0; grow <= 1; grow++) {
            uint8_t *buffer = jsAllocBuffer(64);
            memset(buffer, 0xa5, 64);
            watch(buffer, 64, scrub ? 0 : 0xa5);
            JSValue *owned = jsNewArrayBufferOwned(ctx, buffer, 64);
            JSValue global = JS_GetGlobalObject(ctx);
            require(JS_SetPropertyStr(ctx, global, "owned", JS_DupValue(ctx, *owned)) == 1,
                    "could not retain owned buffer");
            JS_FreeValue(ctx, global);
            jsFreeValue(ctx, owned, 1);
            eval(ctx, grow ? "globalThis.moved = owned.transfer(128); delete globalThis.owned;"
                           : "globalThis.moved = owned.transfer(); delete globalThis.owned;");
            require((watched == nullptr) == (grow != 0), "transfer ownership or original length lost");
            eval(ctx, "delete globalThis.moved");
            require(!watched, "transfer lost its scrubbing finalizer");
        }

        jsSetMemoryLimit(rt, 65536);
        JSValue *limited = jsEval(ctx, "new Uint8Array(1000000)", 23, "limit.js", 0);
        require(jsIsException(limited), "runtime allocator ignored memoryLimit");
        jsFreeValue(ctx, limited, 1);
        jsSetMemoryLimit(rt, SIZE_MAX);
        JSValue error = JS_GetException(ctx);
        const char *message = JS_ToCString(ctx, error);
        /* QuickJS throws null if it cannot allocate the OOM Error itself. */
        require(JS_IsNull(error) || (message && strstr(message, "out of memory")),
                "memoryLimit failed for an unrelated reason");
        JS_FreeCString(ctx, message);
        JS_FreeValue(ctx, error);
        eval(ctx, "1 + 1");

        uint8_t *buffer = jsAllocBuffer(64);
        memset(buffer, 0xa5, 64);
        watch(buffer, 64, scrub ? 0 : 0xa5);
        JSValue *owned = jsNewArrayBufferOwned(ctx, buffer, 64);
        JSValue global = JS_GetGlobalObject(ctx);
        JS_SetPropertyStr(ctx, global, "owned", JS_DupValue(ctx, *owned));
        JS_FreeValue(ctx, global);
        jsFreeValue(ctx, owned, 1);
        jsFreeContext(ctx);
        jsFreeRuntime(rt);
        require(!watched, "runtime teardown lost the owned-buffer scrubbing policy");
    }
    std::puts("Scrubbing allocator checks passed");
}
