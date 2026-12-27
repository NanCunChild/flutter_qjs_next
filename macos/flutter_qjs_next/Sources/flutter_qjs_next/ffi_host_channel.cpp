/* JS -> Dart host callback channel (pre-classified args, wire-encoded graphs,
   external binary copies, fast primitive replies) and DartObject classes. */
#include "ffi_internal.h"

extern "C"
{

  /* Class id of host-backed DartObject wrappers (allocated once per process
     by jsNewClass; 0 until the first runtime registers the class). */
  static std::atomic<JSClassID> g_dart_object_class_id{0};
  static std::mutex &g_dart_class_id_mu = *new std::mutex();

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
  struct HostWireHeapEntry {
    uint8_t *ptr;
    size_t len;
  };

  struct HostWireHeapList {
    HostWireHeapEntry items[8];
    size_t count = 0;
    std::vector<HostWireHeapEntry> overflow;
    bool scrub = false;
    bool add(uint8_t *p, size_t len)
    {
      if (count < 8) {
        items[count++] = {p, len};
        return true;
      }
      try {
        overflow.push_back({p, len});
        return true;
      } catch (...) {
        if (scrub && p && len > 0)
          jsSecureZero(p, len);
        free(p);
        return false;
      }
    }
    ~HostWireHeapList()
    {
      for (size_t i = 0; i < count; ++i) {
        if (scrub && items[i].ptr && items[i].len > 0)
          jsSecureZero(items[i].ptr, items[i].len);
        free(items[i].ptr);
      }
      for (const HostWireHeapEntry &e : overflow) {
        if (scrub && e.ptr && e.len > 0)
          jsSecureZero(e.ptr, e.len);
        free(e.ptr);
      }
    }
  };

  struct HostInlineScrubGuard {
    uint8_t *buf;
    size_t *used;
    bool scrub;
    ~HostInlineScrubGuard()
    {
      if (scrub && buf && used && *used > 0)
        jsSecureZero(buf, *used);
    }
  };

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
    const bool scrub = opaque && opaque->scrub_memory_on_free;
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
        1, /* disallow_handles: bail out early on handles/getters/exotics */
        scrub ? jsSecureZero : nullptr,
    };
    QjsWireOutput wout;
    /* SIZE_MAX threshold: binary payloads are copied inline into the wire
       stream, so no external tokens need ownership handoff. */
    int wrc = qjs_encode_wire(ctx, v, dart_class_id,
                              inline_base + *inline_used,
                              inline_cap - *inline_used,
                              SIZE_MAX, &ext_ops, &wout);
    if (wrc == QJS_WIRE_BAILOUT)
      return 0;
    if (wrc < 0)
      return -1;
    if (wout.handle_count != 0) {
      for (uint32_t i = 0; i < wout.handle_count; ++i)
        JS_FreeValue(ctx, wout.handles[i]);
      free(wout.handles);
      if (scrub && wout.data && wout.len > 0)
        jsSecureZero(wout.data, wout.len);
      if (wout.is_heap)
        free(wout.data);
      return 0;
    }
    free(wout.handles);
    if (wout.is_heap) {
      if (!heap->add(wout.data, wout.len)) {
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
    HostInlineScrubGuard wire_inline_guard{wire_inline, &wire_used,
                                           opaque->scrub_memory_on_free};
    HostWireHeapList wire_heap;
    wire_heap.scrub = opaque->scrub_memory_on_free;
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
    JSClassID dart_class_id =
        g_dart_object_class_id.load(std::memory_order_acquire);
    data[4] = (JS_IsObject(*func_data) && dart_class_id != 0)
                  ? JS_GetOpaque(*func_data, dart_class_id)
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
          },
          nullptr,
          nullptr,
          nullptr};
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

}
