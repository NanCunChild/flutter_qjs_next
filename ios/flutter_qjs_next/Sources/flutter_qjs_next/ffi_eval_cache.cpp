/* Per-runtime LRU cache of compiled global-mode eval bytecode. */
#include "ffi_internal.h"

extern "C"
{

  void js_eval_cache_clear_ctx(RuntimeOpaque *op, JSContext *ctx)
  {
    if (!op)
      return;
    for (size_t i = 0; i < kEvalCacheEntries; ++i) {
      EvalCacheEntry &e = op->eval_cache[i];
      if (e.ctx != nullptr && (ctx == nullptr || e.ctx == ctx)) {
        JS_FreeValue(e.ctx, e.bfunc);
        e.ctx = nullptr;
        e.bfunc = JS_UNDEFINED;
        e.hash = 0;
        e.last_use = 0;
        e.source.clear();
        e.source.shrink_to_fit();
        e.filename.clear();
        e.filename.shrink_to_fit();
      }
    }
  }

  static inline uint64_t js_eval_cache_load64(const char *p)
  {
    uint64_t v;
    memcpy(&v, p, sizeof(v));
    return v;
  }

  static inline uint64_t js_eval_cache_mix(uint64_t h, uint64_t v)
  {
    h ^= v;
    h *= 0x9E3779B97F4A7C15ULL;
    return h ^ (h >> 29);
  }

  /* Word-at-a-time bucket hash. A hit is always confirmed with a full memcmp,
     so this only needs good dispersion, not cryptographic strength. The old
     byte-serial FNV-1a cost ~4 cycles/B (~12K cycles for a 4 KiB script on
     every cached eval); four independent 64-bit lanes run ~1 cycle/8 B. */
  static uint64_t js_eval_cache_hash_bytes(uint64_t seed, const char *p,
                                           size_t n)
  {
    uint64_t h0 = seed, h1 = seed ^ 0xA0761D6478BD642FULL,
             h2 = seed ^ 0xE7037ED1A0B428DBULL,
             h3 = seed ^ 0x8EBC6AF09C88C6E3ULL;
    while (n >= 32) {
      h0 = js_eval_cache_mix(h0, js_eval_cache_load64(p));
      h1 = js_eval_cache_mix(h1, js_eval_cache_load64(p + 8));
      h2 = js_eval_cache_mix(h2, js_eval_cache_load64(p + 16));
      h3 = js_eval_cache_mix(h3, js_eval_cache_load64(p + 24));
      p += 32;
      n -= 32;
    }
    while (n >= 8) {
      h0 = js_eval_cache_mix(h0, js_eval_cache_load64(p));
      p += 8;
      n -= 8;
    }
    if (n > 0) {
      uint64_t tail = 0;
      memcpy(&tail, p, n);
      h1 = js_eval_cache_mix(h1, tail ^ (static_cast<uint64_t>(n) << 56));
    }
    uint64_t h = js_eval_cache_mix(h0, h1);
    h = js_eval_cache_mix(h, h2);
    return js_eval_cache_mix(h, h3);
  }

  static uint64_t js_eval_cache_hash(const char *input, size_t input_len,
                                     const char *filename, size_t fname_len,
                                     int32_t eval_flags, int32_t strip_flags)
  {
    uint64_t meta = (static_cast<uint64_t>(static_cast<uint32_t>(eval_flags)) << 32) |
                    static_cast<uint32_t>(strip_flags);
    uint64_t h = js_eval_cache_mix(0x243F6A8885A308D3ULL ^ input_len, meta);
    if (fname_len > 0)
      h = js_eval_cache_hash_bytes(h ^ fname_len, filename, fname_len);
    h = js_eval_cache_hash_bytes(h, input, input_len);
    return h ? h : 1;
  }

  JSValue js_eval_cached(JSContext *ctx, const char *input,
                         size_t input_len, const char *filename,
                         int32_t eval_flags)
  {
    const char *fname = filename ? filename : kDefaultEvalFilename;
    if ((eval_flags & JS_EVAL_TYPE_MASK) != JS_EVAL_TYPE_GLOBAL ||
        (eval_flags & (JS_EVAL_FLAG_COMPILE_ONLY | JS_EVAL_FLAG_BACKTRACE_BARRIER)) != 0 ||
        input_len == 0 || input_len > kEvalCacheMaxSourceBytes) {
      return JS_Eval(ctx, input, input_len, fname, eval_flags);
    }
    JSRuntime *rt = JS_GetRuntime(ctx);
    auto *op = static_cast<RuntimeOpaque *>(JS_GetRuntimeOpaque(rt));
    if (!op || op->scrub_memory_on_free) {
      return JS_Eval(ctx, input, input_len, fname, eval_flags);
    }
    int32_t strip_flags = JS_GetStripInfo(rt);
    bool is_default_fn = (filename == nullptr);
    size_t fname_len = is_default_fn ? 0 : strlen(filename);
    if (fname_len > kEvalCacheMaxFilenameBytes) {
      return JS_Eval(ctx, input, input_len, fname, eval_flags);
    }
    uint64_t hash = js_eval_cache_hash(input, input_len,
                                       is_default_fn ? "" : filename, fname_len,
                                       eval_flags, strip_flags);

    /* Probe 16-slot LRU cache */
    size_t victim = 0;
    uint64_t oldest_use = UINT64_MAX;
    for (size_t i = 0; i < kEvalCacheEntries; ++i) {
      EvalCacheEntry &e = op->eval_cache[i];
      if (e.ctx == ctx && e.hash == hash && e.eval_flags == eval_flags &&
          e.strip_flags == strip_flags &&
          e.is_default_filename == is_default_fn &&
          e.source.size() == input_len &&
          (is_default_fn ||
           (e.filename.size() == fname_len &&
            memcmp(e.filename.data(), filename, fname_len) == 0)) &&
          memcmp(e.source.data(), input, input_len) == 0) {
        e.last_use = ++op->eval_cache_clock;
        /* Dup BEFORE running in case nested eval evicts/clears this slot. */
        JSValue dup = JS_DupValue(ctx, e.bfunc);
        return JS_EvalFunction(ctx, dup);
      }
      if (e.ctx == nullptr) {
        if (oldest_use > 0) {
          victim = i;
          oldest_use = 0;
        }
      } else if (e.last_use < oldest_use) {
        oldest_use = e.last_use;
        victim = i;
      }
    }

    /* Flush cache under heap pressure so tight memoryLimit callers never OOM. */
    bool allow_insert = true;
    if (op->tracker && op->tracker->active) {
      int64_t lim = op->tracker->active->malloc_limit.load(std::memory_order_relaxed);
      int64_t cur = op->tracker->active->malloc_bytes.load(std::memory_order_relaxed);
      if (lim > 0 && cur >= lim - (lim >> 2)) {
        js_eval_cache_clear_ctx(op, ctx);
        allow_insert = false;
      }
    }

    JSValue compiled =
        JS_Eval(ctx, input, input_len, fname, eval_flags | JS_EVAL_FLAG_COMPILE_ONLY);
    if (JS_IsException(compiled))
      return compiled;
    if (allow_insert && JS_VALUE_GET_TAG(compiled) == JS_TAG_FUNCTION_BYTECODE) {
      EvalCacheEntry &slot = op->eval_cache[victim];
      if (slot.ctx != nullptr) {
        JS_FreeValue(slot.ctx, slot.bfunc);
        slot.ctx = nullptr;
        slot.bfunc = JS_UNDEFINED;
      }
      try {
        slot.source.assign(input, input_len);
        if (is_default_fn) {
          slot.filename.clear();
        } else {
          slot.filename.assign(filename, fname_len);
        }
        slot.ctx = ctx;
        slot.eval_flags = eval_flags;
        slot.strip_flags = strip_flags;
        slot.is_default_filename = is_default_fn;
        slot.hash = hash;
        slot.last_use = ++op->eval_cache_clock;
        slot.bfunc = JS_DupValue(ctx, compiled);
      } catch (...) {
        slot.ctx = nullptr;
        slot.bfunc = JS_UNDEFINED;
        slot.source.clear();
        slot.filename.clear();
      }
    }
    return JS_EvalFunction(ctx, compiled);
  }

}
