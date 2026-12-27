/* Fused single-FFI eval / call bridge using caller-owned binary scratch
   buffers (jsEvalFast / jsEvalJsonFast / jsCallFast). */
#include "ffi_internal.h"

extern "C"
{

  /* ---- Fused single-FFI fast bridge (jsEvalFast / jsCallFast) ---- */

  static inline uint32_t fast_read_u32(const uint8_t *p)
  {
    uint32_t v;
    memcpy(&v, p, sizeof(v));
    return v;
  }

  static inline int32_t fast_read_i32(const uint8_t *p)
  {
    int32_t v;
    memcpy(&v, p, sizeof(v));
    return v;
  }

  static inline uint64_t fast_read_u64(const uint8_t *p)
  {
    uint64_t v;
    memcpy(&v, p, sizeof(v));
    return v;
  }

  static inline int64_t fast_read_i64(const uint8_t *p)
  {
    int64_t v;
    memcpy(&v, p, sizeof(v));
    return v;
  }

  static inline double fast_read_f64(const uint8_t *p)
  {
    double v;
    memcpy(&v, p, sizeof(v));
    return v;
  }

  static void js_fast_release_unconsumed_args(const uint8_t *arg_buf,
                                              size_t pos, size_t arg_bytes,
                                              bool scrub)
  {
    if (!arg_buf)
      return;
    while (pos < arg_bytes) {
      uint8_t tag = arg_buf[pos++];
      switch (tag) {
      case FAST_ARG_UNDEFINED:
      case FAST_ARG_BOOL_FALSE:
      case FAST_ARG_BOOL_TRUE:
        break;
      case FAST_ARG_INT64:
      case FAST_ARG_FLOAT64:
      case FAST_ARG_JSVALUE_HANDLE:
      case FAST_ARG_BIGINT64:
        if (arg_bytes - pos < 8)
          return;
        pos += 8;
        break;
      case FAST_ARG_STR8: {
        if (arg_bytes - pos < 4)
          return;
        uint32_t len = fast_read_u32(arg_buf + pos);
        pos += 4;
        if (len > arg_bytes - pos)
          return;
        pos += len;
        break;
      }
      case FAST_ARG_STR16: {
        if (arg_bytes - pos < 4)
          return;
        uint32_t len = fast_read_u32(arg_buf + pos);
        pos += 4;
        if (len > (arg_bytes - pos) / 2)
          return;
        pos += static_cast<size_t>(len) * 2;
        break;
      }
      case FAST_ARG_TYPED_ARRAY_OWNED:
      case FAST_ARG_TYPED_ARRAY_TRANSFER: {
        if (arg_bytes - pos < 20)
          return;
        size_t byte_len = static_cast<size_t>(fast_read_u64(arg_buf + pos + 4));
        uintptr_t ptr = static_cast<uintptr_t>(fast_read_u64(arg_buf + pos + 12));
        pos += 20;
        if (ptr != 0) {
          uint8_t *buf_ptr = reinterpret_cast<uint8_t *>(ptr);
          if (scrub)
            jsSecureZero(buf_ptr, byte_len);
          jsFreeBuffer(buf_ptr);
        }
        break;
      }
      case FAST_ARG_ARRAY_BUFFER_OWNED: {
        if (arg_bytes - pos < 16)
          return;
        size_t byte_len = static_cast<size_t>(fast_read_u64(arg_buf + pos));
        uintptr_t ptr = static_cast<uintptr_t>(fast_read_u64(arg_buf + pos + 8));
        pos += 16;
        if (ptr != 0) {
          uint8_t *buf_ptr = reinterpret_cast<uint8_t *>(ptr);
          if (scrub)
            jsSecureZero(buf_ptr, byte_len);
          jsFreeBuffer(buf_ptr);
        }
        break;
      }
      case FAST_ARG_TYPED_ARRAY_INLINE: {
        if (arg_bytes - pos < 8)
          return;
        uint32_t len = fast_read_u32(arg_buf + pos + 4);
        pos += 8;
        if (len > arg_bytes - pos)
          return;
        pos += len;
        break;
      }
      case FAST_ARG_ARRAY_BUFFER_INLINE: {
        if (arg_bytes - pos < 4)
          return;
        uint32_t len = fast_read_u32(arg_buf + pos);
        pos += 4;
        if (len > arg_bytes - pos)
          return;
        pos += len;
        break;
      }
      case FAST_ARG_TYPED_ARRAY_POOLED: {
        if (arg_bytes - pos < 20)
          return;
        size_t byte_len = static_cast<size_t>(fast_read_u64(arg_buf + pos + 4));
        uintptr_t ptr = static_cast<uintptr_t>(fast_read_u64(arg_buf + pos + 12));
        pos += 20;
        if (ptr != 0) {
          uint8_t *buf_ptr = reinterpret_cast<uint8_t *>(ptr);
          if (scrub) {
            jsSecureZero(buf_ptr, byte_len);
            bridge_free_calls.fetch_add(1, std::memory_order_relaxed);
            free(reinterpret_cast<ExtBufHeader *>(buf_ptr) - 1);
          } else {
            jsFreePooledBuffer(buf_ptr);
          }
        }
        break;
      }
      case FAST_ARG_ARRAY_BUFFER_POOLED: {
        if (arg_bytes - pos < 16)
          return;
        size_t byte_len = static_cast<size_t>(fast_read_u64(arg_buf + pos));
        uintptr_t ptr = static_cast<uintptr_t>(fast_read_u64(arg_buf + pos + 8));
        pos += 16;
        if (ptr != 0) {
          uint8_t *buf_ptr = reinterpret_cast<uint8_t *>(ptr);
          if (scrub) {
            jsSecureZero(buf_ptr, byte_len);
            bridge_free_calls.fetch_add(1, std::memory_order_relaxed);
            free(reinterpret_cast<ExtBufHeader *>(buf_ptr) - 1);
          } else {
            jsFreePooledBuffer(buf_ptr);
          }
        }
        break;
      }
      case FAST_ARG_LIST:
      case FAST_ARG_MAP:
      case FAST_ARG_BACKREF:
        if (arg_bytes - pos < 4)
          return;
        pos += 4;
        break;
      default:
        return;
      }
    }
  }

  uint8_t *js_wire_alloc_ext(void *opaque, size_t size, void **out_token,
                             uint8_t *out_finalizer_kind)
  {
    auto *runtime = static_cast<RuntimeOpaque *>(opaque);
    const bool scrub = runtime && runtime->scrub_memory_on_free;
    if (!scrub && size <= kExtPoolLargeMaxBytes) {
      *out_finalizer_kind = 2;
      return js_ext_buf_alloc(size, out_token);
    }
    uint8_t *dst = static_cast<uint8_t *>(malloc(size));
    *out_token = dst;
    *out_finalizer_kind = 0;
    return dst;
  }

  void js_wire_free_ext(void *opaque, void *token, size_t byte_length,
                        uint8_t finalizer_kind)
  {
    if (!token)
      return;
    if (finalizer_kind == 1) {
      jsFreeBuffer(static_cast<uint8_t *>(token));
    } else if (finalizer_kind == 2) {
      jsReleaseExternalBuffer(token);
    } else if (finalizer_kind == 3) {
      jsFreePooledBuffer(static_cast<uint8_t *>(token));
    } else if (finalizer_kind == 4) {
      jsReleaseRawBuffer(token);
    } else {
      auto *runtime = static_cast<RuntimeOpaque *>(opaque);
      if (runtime && runtime->scrub_memory_on_free && byte_length > 0)
        jsSecureZero(token, byte_length);
      free(token);
    }
  }

  void js_wire_sub_external(void *opaque, size_t len)
  {
    auto *runtime = static_cast<RuntimeOpaque *>(opaque);
    if (runtime && runtime->tracker && len > 0)
      runtime->tracker->sub_external(static_cast<int64_t>(len));
  }

  static void js_pack_fast_result(JSContext *ctx, JSValue val,
                                  uint32_t dart_class_id, uint8_t *res_buf,
                                  size_t res_cap)
  {
    if (!res_buf || res_cap < kFastResHeaderBytes) {
      JS_FreeValue(ctx, val);
      return;
    }
    int64_t hdr[8] = {};
    uint8_t *payload = res_buf + kFastResHeaderBytes;
    size_t payload_cap = res_cap - kFastResHeaderBytes;

    int32_t tag = JS_VALUE_GET_TAG(val);
    if (JS_TAG_IS_FLOAT64(tag)) {
      double d = JS_VALUE_GET_FLOAT64(val);
      hdr[0] = FAST_RES_FLOAT64;
      memcpy(&hdr[1], &d, sizeof(double));
    } else if (tag == JS_TAG_INT) {
      hdr[0] = FAST_RES_INT64;
      hdr[1] = static_cast<int64_t>(JS_VALUE_GET_INT(val));
    } else if (tag == JS_TAG_BOOL) {
      hdr[0] = FAST_RES_BOOL;
      hdr[1] = JS_VALUE_GET_BOOL(val) ? 1 : 0;
    } else if (tag == JS_TAG_NULL || tag == JS_TAG_UNDEFINED ||
               tag == JS_TAG_SYMBOL) {
      hdr[0] = FAST_RES_NULL_OR_UNDEF;
      JS_FreeValue(ctx, val);
    } else if (tag == JS_TAG_SHORT_BIG_INT) {
      hdr[0] = FAST_RES_BIGINT64;
      hdr[1] = static_cast<int64_t>(JS_VALUE_GET_SHORT_BIG_INT(val));
    } else if (tag == JS_TAG_EXCEPTION) {
      hdr[0] = FAST_RES_EXCEPTION;
    } else if (tag == JS_TAG_STRING || tag == JS_TAG_STRING_ROPE) {
      const void *sptr = nullptr;
      uint32_t slen = 0;
      uint8_t is_wide = 0;
      JSValue owned = JS_UNDEFINED;
      if (qjs_string_get_raw(ctx, val, &sptr, &slen, &is_wide, &owned) < 0) {
        JS_FreeValue(ctx, val);
        hdr[0] = FAST_RES_EXCEPTION;
      } else {
        size_t byte_len = static_cast<size_t>(slen) << is_wide;
        if (byte_len <= payload_cap) {
          if (byte_len > 0)
            memcpy(payload, sptr, byte_len);
          JS_FreeValue(ctx, owned);
          JS_FreeValue(ctx, val);
          hdr[0] = is_wide ? FAST_RES_STR16_INLINE : FAST_RES_STR8_INLINE;
          hdr[1] = static_cast<int64_t>(slen);
        } else {
          if (!JS_IsUndefined(owned)) {
            JS_FreeValue(ctx, val);
            val = owned;
          }
          JSValue *boxed = new (std::nothrow) JSValue(val);
          if (!boxed) {
            JS_FreeValue(ctx, val);
            JS_ThrowOutOfMemory(ctx);
            hdr[0] = FAST_RES_EXCEPTION;
          } else {
            hdr[0] = FAST_RES_STR_LONG;
            hdr[1] = static_cast<int64_t>(slen);
            hdr[2] = is_wide;
            hdr[3] = static_cast<int64_t>(reinterpret_cast<uintptr_t>(sptr));
            hdr[4] = static_cast<int64_t>(reinterpret_cast<uintptr_t>(boxed));
          }
        }
      }
    } else if (tag == JS_TAG_OBJECT) {
      QjsObjectInfo info;
      if (qjs_inspect_object(ctx, val, dart_class_id, &info) < 0) {
        JS_FreeValue(ctx, val);
        hdr[0] = FAST_RES_EXCEPTION;
      } else if (info.kind == QJS_OBJ_DART_OBJECT && info.opaque != nullptr) {
        hdr[0] = FAST_RES_DART_OBJECT;
        hdr[1] = static_cast<int64_t>(reinterpret_cast<uintptr_t>(info.opaque));
        JS_FreeValue(ctx, val);
      } else if (info.kind == QJS_OBJ_TYPED_ARRAY ||
                 info.kind == QJS_OBJ_ARRAY_BUFFER) {
        const bool is_ta = (info.kind == QJS_OBJ_TYPED_ARRAY);
        if (info.byte_length == 0 || info.data == nullptr) {
          if (is_ta) {
            bridge_typed_array_data_calls.fetch_add(1, std::memory_order_relaxed);
            bridge_copy_calls.fetch_add(1, std::memory_order_relaxed);
          }
          hdr[0] = is_ta ? FAST_RES_TYPED_ARRAY_INLINE
                         : FAST_RES_ARRAY_BUFFER_INLINE;
          hdr[1] = info.ta_type;
          hdr[2] = 0;
          JS_FreeValue(ctx, val);
        } else if (info.byte_length >= kFastExternalCopyThreshold) {
          JSRuntime *rt = JS_GetRuntime(ctx);
          auto *runtime = static_cast<RuntimeOpaque *>(JS_GetRuntimeOpaque(rt));
          QjsStolenBuffer stolen;
          if (!(runtime && runtime->scrub_memory_on_free) &&
              qjs_steal_array_buffer(ctx, val, kFastExternalCopyThreshold,
                                     64 * 1024, js_free_owned_buffer,
                                     js_free_pooled_owned_buffer,
                                     &stolen)) {
            if (is_ta) {
              bridge_typed_array_data_calls.fetch_add(1, std::memory_order_relaxed);
            }
            int64_t finalizer_kind = 0;
            if (stolen.kind == QJS_STEAL_LIBC) {
              js_tracked_untrack(stolen.malloc_state, stolen.token);
              /* Recycle warm large libc blocks back into the bounded pool on
                 Dart finalization instead of hitting kernel munmap. */
              finalizer_kind = 4;
            } else {
              size_t orig_len = reinterpret_cast<uintptr_t>(stolen.orig_opaque);
              if (runtime && runtime->tracker && orig_len > 0)
                runtime->tracker->sub_external(static_cast<int64_t>(orig_len));
              finalizer_kind = (stolen.kind == QJS_STEAL_POOLED) ? 3 : 1;
            }
            JS_FreeValue(ctx, val);
            hdr[0] = is_ta ? FAST_RES_TYPED_ARRAY_EXTERNAL
                           : FAST_RES_ARRAY_BUFFER_EXTERNAL;
            hdr[1] = info.ta_type;
            hdr[2] = static_cast<int64_t>(stolen.byte_length);
            hdr[3] = static_cast<int64_t>(
                reinterpret_cast<uintptr_t>(stolen.data));
            hdr[4] = static_cast<int64_t>(
                reinterpret_cast<uintptr_t>(stolen.token));
            hdr[5] = finalizer_kind;
          } else {
            uint8_t *dst = nullptr;
            void *token = nullptr;
            int64_t finalizer_kind = 0;
            const bool scrub = runtime && runtime->scrub_memory_on_free;
            if (!scrub && info.byte_length <= kExtPoolLargeMaxBytes) {
              dst = js_ext_buf_alloc(info.byte_length, &token);
              finalizer_kind = 2;
            } else {
              dst = static_cast<uint8_t *>(malloc(info.byte_length));
              token = dst;
              finalizer_kind = 0;
            }
            if (!dst) {
              JS_FreeValue(ctx, val);
              JS_ThrowOutOfMemory(ctx);
              hdr[0] = FAST_RES_EXCEPTION;
            } else {
              if (is_ta) {
                bridge_typed_array_data_calls.fetch_add(1, std::memory_order_relaxed);
                bridge_copy_calls.fetch_add(1, std::memory_order_relaxed);
                bridge_copy_bytes.fetch_add(info.byte_length, std::memory_order_relaxed);
              }
              bridge_memcpy_calls.fetch_add(1, std::memory_order_relaxed);
              bridge_memcpy_bytes.fetch_add(info.byte_length,
                                            std::memory_order_relaxed);
              memcpy(dst, info.data, info.byte_length);
              JS_FreeValue(ctx, val);
              hdr[0] = is_ta ? FAST_RES_TYPED_ARRAY_EXTERNAL
                             : FAST_RES_ARRAY_BUFFER_EXTERNAL;
              hdr[1] = info.ta_type;
              hdr[2] = static_cast<int64_t>(info.byte_length);
              hdr[3] = static_cast<int64_t>(reinterpret_cast<uintptr_t>(dst));
              hdr[4] = static_cast<int64_t>(reinterpret_cast<uintptr_t>(token));
              hdr[5] = finalizer_kind;
            }
          }
        } else if (info.byte_length <= payload_cap) {
          if (is_ta) {
            bridge_typed_array_data_calls.fetch_add(1, std::memory_order_relaxed);
            bridge_copy_calls.fetch_add(1, std::memory_order_relaxed);
            bridge_copy_bytes.fetch_add(info.byte_length, std::memory_order_relaxed);
          }
          memcpy(payload, info.data, info.byte_length);
          JS_FreeValue(ctx, val);
          hdr[0] = is_ta ? FAST_RES_TYPED_ARRAY_INLINE
                         : FAST_RES_ARRAY_BUFFER_INLINE;
          hdr[1] = info.ta_type;
          hdr[2] = static_cast<int64_t>(info.byte_length);
        } else {
          JSValue *boxed = new (std::nothrow) JSValue(val);
          if (!boxed) {
            JS_FreeValue(ctx, val);
            JS_ThrowOutOfMemory(ctx);
            hdr[0] = FAST_RES_EXCEPTION;
          } else {
            hdr[0] = FAST_RES_HANDLE;
            hdr[1] = static_cast<int64_t>(reinterpret_cast<uintptr_t>(boxed));
          }
        }
      } else if (info.kind == QJS_OBJ_ARRAY || info.kind == QJS_OBJ_PLAIN) {
        JSRuntime *rt = JS_GetRuntime(ctx);
        auto *runtime = static_cast<RuntimeOpaque *>(JS_GetRuntimeOpaque(rt));
        const bool scrub = runtime && runtime->scrub_memory_on_free;
        QjsWireExternalOps ext_ops = {
            runtime,
            js_wire_alloc_ext,
            js_wire_free_ext,
            js_tracked_untrack,
            js_wire_sub_external,
            js_free_owned_buffer,
            js_free_pooled_owned_buffer,
            64 * 1024,
            !scrub ? 1 : 0,
            0, /* allow deferred handles in fast result wire path */
            scrub ? jsSecureZero : nullptr,
        };
        QjsWireOutput wout;
        if (qjs_encode_wire(ctx, val, dart_class_id, payload, payload_cap,
                            kFastExternalCopyThreshold, &ext_ops, &wout) < 0) {
          JS_FreeValue(ctx, val);
          hdr[0] = FAST_RES_EXCEPTION;
        } else {
          JS_FreeValue(ctx, val);
          if (wout.ta_data_calls)
            bridge_typed_array_data_calls.fetch_add(wout.ta_data_calls,
                                                    std::memory_order_relaxed);
          if (wout.ta_copy_calls)
            bridge_copy_calls.fetch_add(wout.ta_copy_calls,
                                        std::memory_order_relaxed);
          if (wout.ta_copy_bytes)
            bridge_copy_bytes.fetch_add(wout.ta_copy_bytes,
                                        std::memory_order_relaxed);
          if (wout.memcpy_calls)
            bridge_memcpy_calls.fetch_add(wout.memcpy_calls,
                                          std::memory_order_relaxed);
          if (wout.memcpy_bytes)
            bridge_memcpy_bytes.fetch_add(wout.memcpy_bytes,
                                          std::memory_order_relaxed);
          hdr[0] = wout.is_heap ? FAST_RES_WIRE_ALLOC : FAST_RES_WIRE_INLINE;
          hdr[1] = static_cast<int64_t>(wout.len);
          hdr[2] = static_cast<int64_t>(wout.handle_count);
          hdr[3] = static_cast<int64_t>(
              reinterpret_cast<uintptr_t>(wout.handles));
          hdr[4] = wout.is_heap
                       ? static_cast<int64_t>(
                             reinterpret_cast<uintptr_t>(wout.data))
                       : 0;
        }
      } else {
        JSValue *boxed = new (std::nothrow) JSValue(val);
        if (!boxed) {
          JS_FreeValue(ctx, val);
          JS_ThrowOutOfMemory(ctx);
          hdr[0] = FAST_RES_EXCEPTION;
        } else {
          hdr[0] = FAST_RES_HANDLE;
          hdr[1] = static_cast<int64_t>(reinterpret_cast<uintptr_t>(boxed));
        }
      }
    } else {
      JSValue *boxed = new (std::nothrow) JSValue(val);
      if (!boxed) {
        JS_FreeValue(ctx, val);
        JS_ThrowOutOfMemory(ctx);
        hdr[0] = FAST_RES_EXCEPTION;
      } else {
        hdr[0] = FAST_RES_HANDLE;
        hdr[1] = static_cast<int64_t>(reinterpret_cast<uintptr_t>(boxed));
      }
    }

    JSRuntime *rt = JS_GetRuntime(ctx);
    RuntimeOpaque *op = static_cast<RuntimeOpaque *>(JS_GetRuntimeOpaque(rt));
    int64_t flags = 0;
    if (JS_IsJobPending(rt))
      flags |= 1;
    if (op && op->freed_dart_count > 0)
      flags |= 2;
    hdr[7] = flags;
    memcpy(res_buf, hdr, sizeof(hdr));
  }

  DLLEXPORT void jsEvalFast(JSContext *ctx, const char *input, size_t input_len,
                            const char *filename, int32_t eval_flags,
                            uint32_t dart_class_id, uint8_t *res_buf,
                            size_t res_cap)
  {
    JSRuntime *rt = JS_GetRuntime(ctx);
    js_begin_call(rt);
    JSValue val = js_eval_cached(ctx, input, input_len, filename, eval_flags);
    js_pack_fast_result(ctx, val, dart_class_id, res_buf, res_cap);
    js_end_call(rt);
  }

  DLLEXPORT void jsEvalJsonFast(JSContext *ctx, const char *input,
                                size_t input_len, const char *filename,
                                uint8_t *res_buf, size_t res_cap)
  {
    JSRuntime *rt = JS_GetRuntime(ctx);
    js_begin_call(rt);
    JSValue val =
        js_eval_cached(ctx, input, input_len, filename, JS_EVAL_TYPE_GLOBAL);
    if (JS_IsException(val)) {
      js_pack_fast_result(ctx, val, 0, res_buf, res_cap);
      js_end_call(rt);
      return;
    }
    JSValue json_val = JS_JSONStringify(ctx, val, JS_UNDEFINED, JS_UNDEFINED);
    JS_FreeValue(ctx, val);
    js_pack_fast_result(ctx, json_val, 0, res_buf, res_cap);
    js_end_call(rt);
  }

  bool js_decode_fast_leaf(JSContext *ctx, uint8_t tag,
                           const uint8_t *arg_buf, size_t *pos_io,
                           size_t arg_bytes, JSValue *out_val,
                           uint8_t *out_owned, bool *out_pos_aligned)
  {
    if (out_pos_aligned)
      *out_pos_aligned = false;
    size_t pos = *pos_io;
    JSValue v = JS_UNDEFINED;
    uint8_t is_owned = 0;
    switch (tag) {
    case FAST_ARG_UNDEFINED:
      v = JS_UNDEFINED;
      break;
    case FAST_ARG_BOOL_FALSE:
      v = JS_FALSE;
      break;
    case FAST_ARG_BOOL_TRUE:
      v = JS_TRUE;
      break;
    case FAST_ARG_INT64: {
      if (arg_bytes - pos < 8) {
        JS_ThrowInternalError(ctx, "truncated fast arg int64");
        return false;
      }
      int64_t i = fast_read_i64(arg_buf + pos);
      pos += 8;
      v = JS_NewInt64(ctx, i);
      break;
    }
    case FAST_ARG_FLOAT64: {
      if (arg_bytes - pos < 8) {
        JS_ThrowInternalError(ctx, "truncated fast arg float64");
        return false;
      }
      double d = fast_read_f64(arg_buf + pos);
      pos += 8;
      v = JS_NewFloat64(ctx, d);
      break;
    }
    case FAST_ARG_BIGINT64: {
      if (arg_bytes - pos < 8) {
        JS_ThrowInternalError(ctx, "truncated fast arg bigint64");
        return false;
      }
      int64_t i = fast_read_i64(arg_buf + pos);
      pos += 8;
      v = JS_NewBigInt64(ctx, i);
      is_owned = 1;
      break;
    }
    case FAST_ARG_STR8: {
      if (arg_bytes - pos < 4) {
        JS_ThrowInternalError(ctx, "truncated fast arg str8");
        return false;
      }
      uint32_t len = fast_read_u32(arg_buf + pos);
      pos += 4;
      if (len > arg_bytes - pos) {
        JS_ThrowInternalError(ctx, "truncated fast arg str8 payload");
        return false;
      }
      v = qjs_new_string_latin1(ctx, arg_buf + pos, len);
      pos += len;
      is_owned = 1;
      break;
    }
    case FAST_ARG_STR16: {
      if (arg_bytes - pos < 4) {
        JS_ThrowInternalError(ctx, "truncated fast arg str16");
        return false;
      }
      uint32_t len = fast_read_u32(arg_buf + pos);
      pos += 4;
      if (len > (arg_bytes - pos) / 2) {
        JS_ThrowInternalError(ctx, "truncated fast arg str16 payload");
        return false;
      }
      size_t byte_len = static_cast<size_t>(len) * 2;
      /* qjs_new_string_utf16 copies bytewise; no alignment bounce needed. */
      v = qjs_new_string_utf16(ctx, arg_buf + pos, len);
      pos += byte_len;
      is_owned = 1;
      break;
    }
    case FAST_ARG_TYPED_ARRAY_OWNED:
    case FAST_ARG_TYPED_ARRAY_TRANSFER: {
      if (arg_bytes - pos < 20) {
        JS_ThrowInternalError(ctx, "truncated fast arg typed array");
        return false;
      }
      int32_t ta_type = fast_read_i32(arg_buf + pos);
      size_t byte_len = static_cast<size_t>(fast_read_u64(arg_buf + pos + 4));
      uint8_t *buf_ptr = reinterpret_cast<uint8_t *>(
          static_cast<uintptr_t>(fast_read_u64(arg_buf + pos + 12)));
      pos += 20;
      if (tag == FAST_ARG_TYPED_ARRAY_OWNED) {
        bridge_copy_calls.fetch_add(1, std::memory_order_relaxed);
        bridge_copy_bytes.fetch_add(byte_len, std::memory_order_relaxed);
      }
      bridge_owned_typed_array_calls.fetch_add(1, std::memory_order_relaxed);
      v = js_new_typed_array_over(
          ctx, js_new_owned_array_buffer(ctx, buf_ptr, byte_len, false),
          ta_type);
      is_owned = 1;
      break;
    }
    case FAST_ARG_ARRAY_BUFFER_OWNED: {
      if (arg_bytes - pos < 16) {
        JS_ThrowInternalError(ctx, "truncated fast arg array buffer");
        return false;
      }
      size_t byte_len = static_cast<size_t>(fast_read_u64(arg_buf + pos));
      uint8_t *buf_ptr = reinterpret_cast<uint8_t *>(
          static_cast<uintptr_t>(fast_read_u64(arg_buf + pos + 8)));
      pos += 16;
      v = js_new_owned_array_buffer(ctx, buf_ptr, byte_len, false);
      is_owned = 1;
      break;
    }
    case FAST_ARG_TYPED_ARRAY_INLINE: {
      if (arg_bytes - pos < 8) {
        JS_ThrowInternalError(ctx, "truncated fast arg inline typed array");
        return false;
      }
      int32_t ta_type = fast_read_i32(arg_buf + pos);
      uint32_t byte_len = fast_read_u32(arg_buf + pos + 4);
      pos += 8;
      if (byte_len > arg_bytes - pos) {
        JS_ThrowInternalError(ctx, "truncated fast arg inline typed array payload");
        return false;
      }
      bridge_copy_calls.fetch_add(1, std::memory_order_relaxed);
      bridge_copy_bytes.fetch_add(byte_len, std::memory_order_relaxed);
      v = js_new_typed_array_over(
          ctx, JS_NewArrayBufferCopy(ctx, arg_buf + pos, byte_len), ta_type);
      pos += byte_len;
      is_owned = 1;
      break;
    }
    case FAST_ARG_ARRAY_BUFFER_INLINE: {
      if (arg_bytes - pos < 4) {
        JS_ThrowInternalError(ctx, "truncated fast arg inline array buffer");
        return false;
      }
      uint32_t byte_len = fast_read_u32(arg_buf + pos);
      pos += 4;
      if (byte_len > arg_bytes - pos) {
        JS_ThrowInternalError(ctx, "truncated fast arg inline array buffer payload");
        return false;
      }
      v = JS_NewArrayBufferCopy(ctx, arg_buf + pos, byte_len);
      pos += byte_len;
      is_owned = 1;
      break;
    }
    case FAST_ARG_TYPED_ARRAY_POOLED: {
      if (arg_bytes - pos < 20) {
        JS_ThrowInternalError(ctx, "truncated fast arg pooled typed array");
        return false;
      }
      int32_t ta_type = fast_read_i32(arg_buf + pos);
      size_t byte_len = static_cast<size_t>(fast_read_u64(arg_buf + pos + 4));
      uint8_t *buf_ptr = reinterpret_cast<uint8_t *>(
          static_cast<uintptr_t>(fast_read_u64(arg_buf + pos + 12)));
      pos += 20;
      bridge_copy_calls.fetch_add(1, std::memory_order_relaxed);
      bridge_copy_bytes.fetch_add(byte_len, std::memory_order_relaxed);
      bridge_owned_typed_array_calls.fetch_add(1, std::memory_order_relaxed);
      v = js_new_typed_array_over(
          ctx, js_new_owned_array_buffer(ctx, buf_ptr, byte_len, true),
          ta_type);
      is_owned = 1;
      break;
    }
    case FAST_ARG_ARRAY_BUFFER_POOLED: {
      if (arg_bytes - pos < 16) {
        JS_ThrowInternalError(ctx, "truncated fast arg pooled array buffer");
        return false;
      }
      size_t byte_len = static_cast<size_t>(fast_read_u64(arg_buf + pos));
      uint8_t *buf_ptr = reinterpret_cast<uint8_t *>(
          static_cast<uintptr_t>(fast_read_u64(arg_buf + pos + 8)));
      pos += 16;
      v = js_new_owned_array_buffer(ctx, buf_ptr, byte_len, true);
      is_owned = 1;
      break;
    }
    case FAST_ARG_JSVALUE_HANDLE: {
      if (arg_bytes - pos < 8) {
        JS_ThrowInternalError(ctx, "truncated fast arg handle");
        return false;
      }
      JSValueConst *handle = reinterpret_cast<JSValueConst *>(
          static_cast<uintptr_t>(fast_read_u64(arg_buf + pos)));
      pos += 8;
      v = JS_DupValue(ctx, *handle);
      is_owned = 1;
      break;
    }
    default:
      JS_ThrowInternalError(ctx, "unknown fast arg tag %u", tag);
      return false;
    }
    *pos_io = pos;
    if (out_pos_aligned)
      *out_pos_aligned = true;
    if (JS_IsException(v))
      return false;
    *out_val = v;
    *out_owned = is_owned;
    return true;
  }

  struct FastArgContainerFrame {
    uint8_t kind;  /* 0 = list, 1 = map */
    uint8_t state; /* map: 0 = expect key, 1 = expect value, 2 = key value pending */
    JSValue container;
    uint32_t index;
    uint32_t count;
    JSAtom pending_key;
  };

  static bool js_decode_fast_container(JSContext *ctx, uint8_t root_tag,
                                       const uint8_t *arg_buf, size_t *pos_io,
                                       size_t arg_bytes, JSValue *out_val,
                                       bool *out_pos_aligned)
  {
    if (out_pos_aligned)
      *out_pos_aligned = false;
    size_t pos = *pos_io;
    FastArgContainerFrame stack_inline[16];
    std::vector<FastArgContainerFrame> stack_heap;
    FastArgContainerFrame *stack = stack_inline;
    size_t stack_len = 0;
    size_t stack_cap = 16;

    JSValue objs_inline[16];
    std::vector<JSValue> objs_heap;
    JSValue *objs = objs_inline;
    size_t objs_len = 0;
    size_t objs_cap = 16;

    auto push_obj = [&](JSValue obj) -> bool {
      JSValue dup = JS_DupValue(ctx, obj);
      if (objs_len < objs_cap && objs == objs_inline) {
        objs[objs_len++] = dup;
        return true;
      }
      try {
        if (objs == objs_inline) {
          objs_heap.reserve(objs_len * 2);
          objs_heap.assign(objs_inline, objs_inline + objs_len);
        }
        objs_heap.push_back(dup);
        objs = objs_heap.data();
        objs_len = objs_heap.size();
        objs_cap = objs_heap.capacity();
        return true;
      } catch (...) {
        JS_FreeValue(ctx, dup);
        JS_ThrowOutOfMemory(ctx);
        return false;
      }
    };

    auto push_frame = [&](FastArgContainerFrame f) -> bool {
      if (stack_len < stack_cap && stack == stack_inline) {
        stack[stack_len++] = f;
        return true;
      }
      try {
        if (stack == stack_inline) {
          stack_heap.reserve(stack_len * 2);
          stack_heap.assign(stack_inline, stack_inline + stack_len);
        }
        stack_heap.push_back(f);
        stack = stack_heap.data();
        stack_len = stack_heap.size();
        stack_cap = stack_heap.capacity();
        return true;
      } catch (...) {
        JS_ThrowOutOfMemory(ctx);
        return false;
      }
    };

    auto cleanup = [&]() {
      for (size_t i = 0; i < stack_len; ++i) {
        if (stack[i].pending_key != JS_ATOM_NULL)
          JS_FreeAtom(ctx, stack[i].pending_key);
        JS_FreeValue(ctx, stack[i].container);
      }
      for (size_t i = 0; i < objs_len; ++i)
        JS_FreeValue(ctx, objs[i]);
    };

    auto open_container = [&](uint8_t tag, JSValue *done_val, bool *pushed,
                              bool *aligned) -> bool {
      *pushed = false;
      *aligned = false;
      if (arg_bytes - pos < 4) {
        JS_ThrowInternalError(ctx, "truncated fast arg container header");
        return false;
      }
      uint32_t count = fast_read_u32(arg_buf + pos);
      pos += 4;
      *aligned = true;
      JSValue c = (tag == FAST_ARG_LIST) ? JS_NewArray(ctx) : JS_NewObject(ctx);
      if (JS_IsException(c))
        return false;
      if (!push_obj(c)) {
        JS_FreeValue(ctx, c);
        return false;
      }
      if (count == 0) {
        *done_val = c;
        return true;
      }
      FastArgContainerFrame f;
      f.kind = (tag == FAST_ARG_LIST) ? 0 : 1;
      f.state = 0;
      f.container = c;
      f.index = 0;
      f.count = count;
      f.pending_key = JS_ATOM_NULL;
      if (!push_frame(f)) {
        JS_FreeValue(ctx, c);
        return false;
      }
      *pushed = true;
      return true;
    };

    JSValue root_done = JS_UNDEFINED;
    bool root_pushed = false;
    bool open_aligned = false;
    if (!open_container(root_tag, &root_done, &root_pushed, &open_aligned)) {
      *pos_io = pos;
      if (out_pos_aligned)
        *out_pos_aligned = open_aligned;
      cleanup();
      return false;
    }
    if (!root_pushed) {
      *pos_io = pos;
      if (out_pos_aligned)
        *out_pos_aligned = true;
      for (size_t i = 0; i < objs_len; ++i)
        JS_FreeValue(ctx, objs[i]);
      *out_val = root_done;
      return true;
    }

    auto deliver_value = [&](JSValue val, JSValue *completed_root,
                             bool *root_finished) -> bool {
      *root_finished = false;
      while (stack_len > 0) {
        FastArgContainerFrame &top = stack[stack_len - 1];
        if (top.kind == 0) {
          if (JS_DefinePropertyValueUint32(ctx, top.container, top.index++,
                                           val, JS_PROP_C_W_E) < 0)
            return false;
          if (top.index < top.count)
            return true;
          val = top.container;
          stack_len--;
          if (stack != stack_inline)
            stack_heap.pop_back();
        } else if (top.state == 2) {
          JSAtom atom = JS_ValueToAtom(ctx, val);
          JS_FreeValue(ctx, val);
          if (atom == JS_ATOM_NULL)
            return false;
          top.pending_key = atom;
          top.state = 1;
          return true;
        } else {
          int rc = JS_DefinePropertyValue(ctx, top.container, top.pending_key,
                                          val, JS_PROP_C_W_E);
          JS_FreeAtom(ctx, top.pending_key);
          top.pending_key = JS_ATOM_NULL;
          if (rc < 0)
            return false;
          top.index++;
          top.state = 0;
          if (top.index < top.count)
            return true;
          val = top.container;
          stack_len--;
          if (stack != stack_inline)
            stack_heap.pop_back();
        }
      }
      *completed_root = val;
      *root_finished = true;
      return true;
    };

    while (stack_len > 0) {
      FastArgContainerFrame &top = stack[stack_len - 1];
      if (top.kind == 1 && top.state == 0) {
        /* Fast path for Map keys: create JSAtom directly without JSValue string. */
        if (pos >= arg_bytes) {
          JS_ThrowInternalError(ctx, "truncated fast map key");
          *pos_io = pos;
          cleanup();
          return false;
        }
        uint8_t ktag = arg_buf[pos];
        if (ktag == FAST_ARG_STR8) {
          pos++;
          if (arg_bytes - pos < 4) {
            JS_ThrowInternalError(ctx, "truncated fast map key str8");
            *pos_io = pos;
            cleanup();
            return false;
          }
          uint32_t len = fast_read_u32(arg_buf + pos);
          pos += 4;
          if (len > arg_bytes - pos) {
            JS_ThrowInternalError(ctx, "truncated fast map key str8 payload");
            *pos_io = pos;
            cleanup();
            return false;
          }
          JSAtom atom = qjs_new_atom_latin1(ctx, arg_buf + pos, len);
          pos += len;
          if (atom == JS_ATOM_NULL) {
            *pos_io = pos;
            if (out_pos_aligned)
              *out_pos_aligned = true;
            cleanup();
            return false;
          }
          top.pending_key = atom;
          top.state = 1;
          continue;
        } else if (ktag == FAST_ARG_STR16) {
          pos++;
          if (arg_bytes - pos < 4) {
            JS_ThrowInternalError(ctx, "truncated fast map key str16");
            *pos_io = pos;
            cleanup();
            return false;
          }
          uint32_t len = fast_read_u32(arg_buf + pos);
          pos += 4;
          if (len > (arg_bytes - pos) / 2) {
            JS_ThrowInternalError(ctx, "truncated fast map key str16 payload");
            *pos_io = pos;
            cleanup();
            return false;
          }
          size_t byte_len = static_cast<size_t>(len) * 2;
          JSAtom atom = qjs_new_atom_utf16(ctx, arg_buf + pos, len);
          pos += byte_len;
          if (atom == JS_ATOM_NULL) {
            *pos_io = pos;
            if (out_pos_aligned)
              *out_pos_aligned = true;
            cleanup();
            return false;
          }
          top.pending_key = atom;
          top.state = 1;
          continue;
        } else if (ktag == FAST_ARG_INT64) {
          pos++;
          if (arg_bytes - pos < 8) {
            JS_ThrowInternalError(ctx, "truncated fast map key int64");
            *pos_io = pos;
            cleanup();
            return false;
          }
          int64_t ki = fast_read_i64(arg_buf + pos);
          pos += 8;
          JSAtom atom;
          if (ki >= 0 && ki <= 0x7FFFFFFFLL) {
            atom = JS_NewAtomUInt32(ctx, static_cast<uint32_t>(ki));
          } else {
            JSValue kv = JS_NewInt64(ctx, ki);
            atom = JS_ValueToAtom(ctx, kv);
            JS_FreeValue(ctx, kv);
          }
          if (atom == JS_ATOM_NULL) {
            *pos_io = pos;
            if (out_pos_aligned)
              *out_pos_aligned = true;
            cleanup();
            return false;
          }
          top.pending_key = atom;
          top.state = 1;
          continue;
        } else {
          top.state = 2;
        }
      }

      if (pos >= arg_bytes) {
        JS_ThrowInternalError(ctx, "truncated fast container element");
        *pos_io = pos;
        cleanup();
        return false;
      }
      uint8_t tag = arg_buf[pos++];
      JSValue val = JS_UNDEFINED;
      if (tag == FAST_ARG_LIST || tag == FAST_ARG_MAP) {
        bool pushed = false;
        bool child_aligned = false;
        if (!open_container(tag, &val, &pushed, &child_aligned)) {
          *pos_io = pos;
          if (out_pos_aligned)
            *out_pos_aligned = child_aligned;
          cleanup();
          return false;
        }
        if (pushed)
          continue;
      } else if (tag == FAST_ARG_BACKREF) {
        if (arg_bytes - pos < 4) {
          JS_ThrowInternalError(ctx, "truncated fast arg backref");
          *pos_io = pos;
          cleanup();
          return false;
        }
        uint32_t ref_id = fast_read_u32(arg_buf + pos);
        pos += 4;
        if (ref_id >= objs_len) {
          JS_ThrowInternalError(ctx, "invalid fast arg backref %u", ref_id);
          *pos_io = pos;
          cleanup();
          return false;
        }
        val = JS_DupValue(ctx, objs[ref_id]);
      } else {
        uint8_t leaf_owned = 0;
        bool leaf_aligned = false;
        if (!js_decode_fast_leaf(ctx, tag, arg_buf, &pos, arg_bytes, &val,
                                 &leaf_owned, &leaf_aligned)) {
          *pos_io = pos;
          if (out_pos_aligned)
            *out_pos_aligned = leaf_aligned;
          cleanup();
          return false;
        }
      }

      bool finished = false;
      if (!deliver_value(val, &root_done, &finished)) {
        *pos_io = pos;
        if (out_pos_aligned)
          *out_pos_aligned = true;
        cleanup();
        return false;
      }
      if (finished) {
        *pos_io = pos;
        if (out_pos_aligned)
          *out_pos_aligned = true;
        for (size_t i = 0; i < objs_len; ++i)
          JS_FreeValue(ctx, objs[i]);
        *out_val = root_done;
        return true;
      }
    }

    *pos_io = pos;
    cleanup();
    JS_ThrowInternalError(ctx, "unexpected end of fast container decode");
    return false;
  }

  DLLEXPORT void jsCallFast(JSContext *ctx, JSValueConst *func_obj,
                            JSValueConst *this_obj, const uint8_t *arg_buf,
                            size_t arg_bytes, int32_t argc,
                            uint32_t dart_class_id, uint8_t *res_buf,
                            size_t res_cap)
  {
    JSRuntime *rt = JS_GetRuntime(ctx);
    auto *runtime = static_cast<RuntimeOpaque *>(JS_GetRuntimeOpaque(rt));
    const bool scrub = runtime && runtime->scrub_memory_on_free;
    if (arg_buf == nullptr)
      arg_bytes = 0;

    if (argc < 0) {
      JS_ThrowRangeError(ctx, "negative fast call argument count");
      js_pack_fast_result(ctx, JS_EXCEPTION, dart_class_id, res_buf, res_cap);
      return;
    }

    JSValue argv_stack[16];
    uint8_t owned_stack[16];
    std::vector<JSValue> argv_heap;
    std::vector<uint8_t> owned_heap;
    JSValue *argv = argv_stack;
    uint8_t *owned = owned_stack;
    if (argc > 16) {
      try {
        argv_heap.resize(static_cast<size_t>(argc));
        owned_heap.resize(static_cast<size_t>(argc));
      } catch (...) {
        js_fast_release_unconsumed_args(arg_buf, 0, arg_bytes, scrub);
        JS_ThrowOutOfMemory(ctx);
        js_pack_fast_result(ctx, JS_EXCEPTION, dart_class_id, res_buf, res_cap);
        return;
      }
      argv = argv_heap.data();
      owned = owned_heap.data();
    }

    js_begin_call(rt);
    /* Pin func_obj and this_obj before decoding any arguments: decoding a Map
       key can invoke JS_ValueToAtom (user toString), which could call into
       Dart and dispose the caller's JSValue* handles mid-decode. */
    JSValue fn_dup = JS_DupValue(ctx, *func_obj);
    JSValue this_dup = this_obj ? JS_DupValue(ctx, *this_obj) : JS_UNDEFINED;
    size_t pos = 0;
    int32_t decoded = 0;
    bool ok = true;
    bool pos_aligned = true;
    for (; decoded < argc; ++decoded) {
      if (pos >= arg_bytes) {
        JS_ThrowInternalError(ctx, "truncated fast call argument buffer");
        ok = false;
        pos_aligned = false;
        break;
      }
      uint8_t tag = arg_buf[pos++];
      JSValue v = JS_UNDEFINED;
      uint8_t is_owned = 0;
      if (tag == FAST_ARG_LIST || tag == FAST_ARG_MAP) {
        ok = js_decode_fast_container(ctx, tag, arg_buf, &pos, arg_bytes, &v,
                                      &pos_aligned);
        is_owned = 1;
      } else {
        ok = js_decode_fast_leaf(ctx, tag, arg_buf, &pos, arg_bytes, &v,
                                 &is_owned, &pos_aligned);
      }
      if (!ok)
        break;
      argv[decoded] = v;
      owned[decoded] = is_owned;
    }

    if (!ok) {
      if (this_obj)
        JS_FreeValue(ctx, this_dup);
      JS_FreeValue(ctx, fn_dup);
      for (int32_t i = 0; i < decoded; ++i) {
        if (owned[i])
          JS_FreeValue(ctx, argv[i]);
      }
      if (pos_aligned)
        js_fast_release_unconsumed_args(arg_buf, pos, arg_bytes, scrub);
      js_pack_fast_result(ctx, JS_EXCEPTION, dart_class_id, res_buf, res_cap);
      js_end_call(rt);
      return;
    }

    JSValue ret = JS_Call(ctx, fn_dup, this_dup, argc, argv);
    if (this_obj)
      JS_FreeValue(ctx, this_dup);
    JS_FreeValue(ctx, fn_dup);
    for (int32_t i = 0; i < argc; ++i) {
      if (owned[i])
        JS_FreeValue(ctx, argv[i]);
    }
    js_pack_fast_result(ctx, ret, dart_class_id, res_buf, res_cap);
    js_end_call(rt);
  }

}
