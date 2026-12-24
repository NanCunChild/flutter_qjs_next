/*
 * Standalone Tier 2 VM Fast-Path Helpers for QuickJS.
 *
 * Not part of upstream QuickJS.
 *
 * All fast-path logic lives in this single header with ZERO struct layout
 * changes, ZERO shape/GC hooks, ZERO extra heap allocations, and ZERO bytecode
 * serialization format changes. Future upstream QuickJS upgrades only need to
 * re-apply 6 small macro hooks inside JS_CallInternal() (and passing
 * -DQJS_OPT_VM=0 compiles every hook away to a no-op).
 *
 * Complete quickjs.c hook inventory (search for "QJS_OPT_" in quickjs.c):
 *   1. Before JS_CallInternal:        #include "qjs_opt_vm.h"
 *   2. JS_CallInternal OP_call:       QJS_OPT_IS_CFUNC / QJS_OPT_CALL_CFUNC_PLAIN
 *   3. JS_CallInternal OP_call_method: QJS_OPT_IS_CFUNC / QJS_OPT_CALL_CFUNC_METHOD
 *   4. JS_CallInternal GET_FIELD_INLINE (STRING / STRING_ROPE):
 *                                     QJS_OPT_GET_STRING_PROP_FAST
 *   5. JS_CallInternal GET_ARRAY_EL_INLINE & OP_get_array_el3:
 *                                     QJS_OPT_GET_ARRAY_EL_EXTRA
 *   6. JS_CallInternal OP_put_array_el:
 *                                     QJS_OPT_PUT_ARRAY_EL_STR
 */
#ifndef QJS_OPT_VM_H
#define QJS_OPT_VM_H

#ifndef QJS_OPT_VM
#define QJS_OPT_VM 1
#endif

#if QJS_OPT_VM

/* Forward declarations of QuickJS internal builtin implementations (defined
   later in quickjs.c within the same translation unit). */
static JSValue js_array_push(JSContext *ctx, JSValueConst this_val,
                             int argc, JSValueConst *argv, int unshift);
static JSValue js_array_pop(JSContext *ctx, JSValueConst this_val,
                            int argc, JSValueConst *argv, int shift);
static JSValue js_string_charCodeAt(JSContext *ctx, JSValueConst this_val,
                                    int argc, JSValueConst *argv);
static JSValue js_math_min_max(JSContext *ctx, JSValueConst this_val,
                               int argc, JSValueConst *argv, int magic);
static JSValue js_math_imul(JSContext *ctx, JSValueConst this_val,
                            int argc, JSValueConst *argv);
static JSValue js_map_get(JSContext *ctx, JSValueConst this_val,
                          int argc, JSValueConst *argv, int magic);
static JSValue js_map_has(JSContext *ctx, JSValueConst this_val,
                          int argc, JSValueConst *argv, int magic);

/* Fast prototype lookup for primitive JS_TAG_STRING / JS_TAG_STRING_ROPE
   non-length, non-integer properties (e.g. str.charCodeAt, str.slice,
   str.indexOf), bypassing JS_GetPropertyInternal. */
static no_inline int qjs_opt_get_string_prop_fast(JSContext *ctx,
                                                  JSAtom atom,
                                                  JSValue *pval)
{
    if (likely(atom != JS_ATOM_length && !__JS_AtomIsTaggedInt(atom) &&
               JS_VALUE_GET_TAG(ctx->class_proto[JS_CLASS_STRING]) ==
                   JS_TAG_OBJECT)) {
        JSObject *p = JS_VALUE_GET_OBJ(ctx->class_proto[JS_CLASS_STRING]);
        JSProperty *pr;
        JSShapeProperty *prs = find_own_property(&pr, p, atom);
        if (likely(prs != NULL && (prs->flags & JS_PROP_TMASK) == 0)) {
            *pval = JS_DupValue(ctx, pr->u.value);
            return 1;
        }
    }
    return 0;
}

/* Fast path for:
   1. Dynamic object lookup obj[strKey] when strKey is already an interned
      JS_ATOM_TYPE_STRING (Object.keys, for..in, JSON keys, string literals),
      bypassing JS_GetPropertyValue -> JS_ValueToAtom -> JS_ToPropertyKey ->
      is_num_string -> refcount churn.
   2. Primitive string character indexing str[intIdx].
   Returns 1 when handled (*pval may be JS_EXCEPTION on OOM for str[intIdx]),
   0 to fall back to the slow path. */
static no_inline int qjs_opt_get_array_el_extra(JSContext *ctx,
                                                JSRuntime *rt,
                                                JSValueConst obj,
                                                JSValueConst prop,
                                                JSValue *pval)
{
    uint32_t obj_tag = JS_VALUE_GET_TAG(obj);
    uint32_t prop_tag = JS_VALUE_GET_TAG(prop);

    if (obj_tag == JS_TAG_OBJECT && prop_tag == JS_TAG_STRING) {
        JSString *s = JS_VALUE_GET_STRING(prop);
        if (likely(s->atom_type == JS_ATOM_TYPE_STRING)) {
            JSObject *p = JS_VALUE_GET_OBJ(obj);
            JSAtom atom = js_get_atom_index(rt, s);
            JSProperty *pr;
            JSShapeProperty *prs = find_own_property(&pr, p, atom);
            if (likely(prs != NULL && (prs->flags & JS_PROP_TMASK) == 0)) {
                *pval = JS_DupValue(ctx, pr->u.value);
                return 1;
            }
        }
    } else if (obj_tag == JS_TAG_STRING && prop_tag == JS_TAG_INT) {
        JSString *s = JS_VALUE_GET_STRING(obj);
        uint32_t idx = (uint32_t)JS_VALUE_GET_INT(prop);
        if (likely(idx < s->len)) {
            *pval = js_new_string_char(
                ctx, s->is_wide_char ? s->u.str16[idx] : s->u.str8[idx]);
            return 1;
        }
    }
    return 0;
}

/* Fast path for dynamic object write obj[strKey] = val when strKey is an
   interned JS_ATOM_TYPE_STRING matching an existing own writable normal
   (non-length, non-accessor, non-varref) property. Consumes `val` iff it
   returns 1. */
static no_inline int qjs_opt_put_array_el_str(JSContext *ctx,
                                              JSRuntime *rt,
                                              JSValueConst obj,
                                              JSValueConst prop,
                                              JSValue val)
{
    if (JS_VALUE_GET_TAG(obj) == JS_TAG_OBJECT &&
        JS_VALUE_GET_TAG(prop) == JS_TAG_STRING) {
        JSString *s = JS_VALUE_GET_STRING(prop);
        if (likely(s->atom_type == JS_ATOM_TYPE_STRING)) {
            JSObject *p = JS_VALUE_GET_OBJ(obj);
            JSAtom atom = js_get_atom_index(rt, s);
            JSProperty *pr;
            JSShapeProperty *prs = find_own_property(&pr, p, atom);
            if (likely(prs != NULL &&
                       (prs->flags & (JS_PROP_TMASK | JS_PROP_WRITABLE |
                                      JS_PROP_LENGTH)) == JS_PROP_WRITABLE)) {
                set_value(ctx, &pr->u.value, val);
                return 1;
            }
        }
    }
    return 0;
}

/* Out-of-line leaf dispatcher for JS_CLASS_C_FUNCTION calls from OP_call and
   OP_call_method. Keeps JS_CallInternal compact (5 register args) while:
   - bypassing the 512-byte recursive JS_CallInternal trampoline for ALL
     JS_CLASS_C_FUNCTION calls (builtins and host callbacks alike), and
   - bypassing JSStackFrame / alloca setup for proven non-throwing leaf
     builtins (Math f_f/f_f_f/min/max/imul, fast Array.push/pop,
     String.charCodeAt, Map.get/has, Set.has). */
static no_inline JSValue qjs_opt_call_cfunc(JSContext *ctx,
                                            JSValueConst func_obj,
                                            JSValueConst this_obj,
                                            int argc,
                                            JSValueConst *argv)
{
    JSObject *p = JS_VALUE_GET_OBJ(func_obj);
    JSCFunctionEnum cproto = p->u.cfunc.cproto;

    if (cproto == JS_CFUNC_f_f && argc >= 1) {
        JSValueConst a0 = argv[0];
        uint32_t tag = JS_VALUE_GET_TAG(a0);
        if (tag == JS_TAG_INT) {
            return JS_NewFloat64(
                ctx, p->u.cfunc.c_function.f_f((double)JS_VALUE_GET_INT(a0)));
        }
        if (JS_TAG_IS_FLOAT64(tag)) {
            return JS_NewFloat64(
                ctx, p->u.cfunc.c_function.f_f(JS_VALUE_GET_FLOAT64(a0)));
        }
    } else if (cproto == JS_CFUNC_f_f_f && argc >= 2) {
        JSValueConst a0 = argv[0], a1 = argv[1];
        uint32_t t0 = JS_VALUE_GET_TAG(a0), t1 = JS_VALUE_GET_TAG(a1);
        if ((t0 == JS_TAG_INT || JS_TAG_IS_FLOAT64(t0)) &&
            (t1 == JS_TAG_INT || JS_TAG_IS_FLOAT64(t1))) {
            double d0 = (t0 == JS_TAG_INT) ? (double)JS_VALUE_GET_INT(a0)
                                           : JS_VALUE_GET_FLOAT64(a0);
            double d1 = (t1 == JS_TAG_INT) ? (double)JS_VALUE_GET_INT(a1)
                                           : JS_VALUE_GET_FLOAT64(a1);
            return JS_NewFloat64(ctx, p->u.cfunc.c_function.f_f_f(d0, d1));
        }
    } else if (cproto == JS_CFUNC_generic_magic) {
        JSCFunctionMagic *fn = p->u.cfunc.c_function.generic_magic;
        int magic = p->u.cfunc.magic;
        if (fn == js_array_push && magic == 0 && argc == 1 &&
            JS_VALUE_GET_TAG(this_obj) == JS_TAG_OBJECT) {
            JSObject *arr = JS_VALUE_GET_OBJ(this_obj);
            if (likely(arr->class_id == JS_CLASS_ARRAY && arr->fast_array &&
                       arr->extensible &&
                       (arr->shape->proto == NULL ||
                        arr->shape->proto->is_std_array_prototype) &&
                       arr->u.array.count < arr->u.array.u1.size &&
                       arr->u.array.count < INT32_MAX &&
                       JS_VALUE_GET_TAG(arr->prop[0].u.value) == JS_TAG_INT &&
                       JS_VALUE_GET_INT(arr->prop[0].u.value) ==
                           arr->u.array.count &&
                       (get_shape_prop(arr->shape)->flags &
                        JS_PROP_WRITABLE) != 0)) {
                uint32_t n = arr->u.array.count;
                arr->u.array.u.values[n] = JS_DupValue(ctx, argv[0]);
                n++;
                arr->u.array.count = n;
                arr->prop[0].u.value = JS_NewInt32(ctx, n);
                return JS_NewInt32(ctx, n);
            }
        } else if (fn == js_array_pop && magic == 0 &&
                   JS_VALUE_GET_TAG(this_obj) == JS_TAG_OBJECT) {
            JSObject *arr = JS_VALUE_GET_OBJ(this_obj);
            if (likely(arr->class_id == JS_CLASS_ARRAY && arr->fast_array &&
                       arr->u.array.count > 0 &&
                       JS_VALUE_GET_TAG(arr->prop[0].u.value) == JS_TAG_INT &&
                       JS_VALUE_GET_INT(arr->prop[0].u.value) ==
                           arr->u.array.count &&
                       (get_shape_prop(arr->shape)->flags &
                        JS_PROP_WRITABLE) != 0)) {
                uint32_t n = arr->u.array.count - 1;
                JSValue v = arr->u.array.u.values[n];
                arr->u.array.count = n;
                arr->prop[0].u.value = JS_NewInt32(ctx, n);
                return v;
            }
        } else if (fn == js_math_min_max && argc == 2 &&
                   JS_VALUE_GET_TAG(argv[0]) == JS_TAG_INT &&
                   JS_VALUE_GET_TAG(argv[1]) == JS_TAG_INT) {
            int32_t a = JS_VALUE_GET_INT(argv[0]);
            int32_t b = JS_VALUE_GET_INT(argv[1]);
            return JS_NewInt32(ctx, magic ? (a > b ? a : b) : (a < b ? a : b));
        } else if (fn == js_map_get && argc >= 1 &&
                   JS_VALUE_GET_TAG(this_obj) == JS_TAG_OBJECT &&
                   JS_VALUE_GET_OBJ(this_obj)->class_id ==
                       (uint16_t)(JS_CLASS_MAP + magic) &&
                   JS_VALUE_GET_OBJ(this_obj)->u.map_state != NULL) {
            return js_map_get(ctx, this_obj, argc, argv, magic);
        } else if (fn == js_map_has && argc >= 1 &&
                   JS_VALUE_GET_TAG(this_obj) == JS_TAG_OBJECT &&
                   JS_VALUE_GET_OBJ(this_obj)->class_id ==
                       (uint16_t)(JS_CLASS_MAP + magic) &&
                   JS_VALUE_GET_OBJ(this_obj)->u.map_state != NULL) {
            return js_map_has(ctx, this_obj, argc, argv, magic);
        }
    } else if (cproto == JS_CFUNC_generic) {
        JSCFunction *fn = p->u.cfunc.c_function.generic;
        if (fn == js_string_charCodeAt && argc >= 1 &&
            JS_VALUE_GET_TAG(this_obj) == JS_TAG_STRING &&
            JS_VALUE_GET_TAG(argv[0]) == JS_TAG_INT) {
            JSString *s = JS_VALUE_GET_STRING(this_obj);
            int idx = JS_VALUE_GET_INT(argv[0]);
            if ((unsigned)idx < (unsigned)s->len) {
                return JS_NewInt32(
                    ctx, s->is_wide_char ? s->u.str16[idx] : s->u.str8[idx]);
            }
            return JS_NAN;
        } else if (fn == js_math_imul && argc >= 2 &&
                   JS_VALUE_GET_TAG(argv[0]) == JS_TAG_INT &&
                   JS_VALUE_GET_TAG(argv[1]) == JS_TAG_INT) {
            uint32_t r = (uint32_t)JS_VALUE_GET_INT(argv[0]) *
                         (uint32_t)JS_VALUE_GET_INT(argv[1]);
            int32_t d;
            memcpy(&d, &r, sizeof(d));
            return JS_NewInt32(ctx, d);
        }
    }

    return js_call_c_function(ctx, func_obj, this_obj, argc, argv, 0);
}

#define QJS_OPT_IS_CFUNC(v)                                                    \
    (JS_VALUE_GET_TAG(v) == JS_TAG_OBJECT &&                                   \
     JS_VALUE_GET_OBJ(v)->class_id == JS_CLASS_C_FUNCTION)
#define QJS_OPT_CALL_CFUNC_PLAIN(ctx, fn, argc, argv)                          \
    qjs_opt_call_cfunc((ctx), (fn), JS_UNDEFINED, (argc), (argv))
#define QJS_OPT_CALL_CFUNC_METHOD(ctx, fn, this_obj, argc, argv)               \
    qjs_opt_call_cfunc((ctx), (fn), (this_obj), (argc), (argv))
#define QJS_OPT_GET_STRING_PROP_FAST(ctx, atom, pval)                          \
    qjs_opt_get_string_prop_fast((ctx), (atom), (pval))
#define QJS_OPT_GET_ARRAY_EL_EXTRA(ctx, rt, obj, prop, pval)                   \
    qjs_opt_get_array_el_extra((ctx), (rt), (obj), (prop), (pval))
#define QJS_OPT_PUT_ARRAY_EL_STR(ctx, rt, obj, prop, val)                      \
    qjs_opt_put_array_el_str((ctx), (rt), (obj), (prop), (val))

#else /* !QJS_OPT_VM */

#define QJS_OPT_IS_CFUNC(v) (0)
#define QJS_OPT_CALL_CFUNC_PLAIN(ctx, fn, argc, argv) (JS_UNDEFINED)
#define QJS_OPT_CALL_CFUNC_METHOD(ctx, fn, this_obj, argc, argv) (JS_UNDEFINED)
#define QJS_OPT_GET_STRING_PROP_FAST(ctx, atom, pval) (0)
#define QJS_OPT_GET_ARRAY_EL_EXTRA(ctx, rt, obj, prop, pval) (0)
#define QJS_OPT_PUT_ARRAY_EL_STR(ctx, rt, obj, prop, val) (0)

#endif /* QJS_OPT_VM */
#endif /* QJS_OPT_VM_H */
