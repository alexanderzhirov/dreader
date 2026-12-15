/*
 * TEST ONLY: compile with the exact vendored quickjs.h and target compiler,
 * and check the D ABI against real C values and callback calling conventions.
 * Not part of the reader, worker, or engine archive.
 */
#include "quickjs.h"
#include <stddef.h>
#include <math.h>
#include <string.h>

size_t qjs_probe_value_size(void) { return sizeof(JSValue); }
size_t qjs_probe_value_align(void) { return __alignof__(JSValue); }
size_t qjs_probe_tag_offset(void) {
#ifdef JS_NAN_BOXING
    return 4;
#else
    return offsetof(JSValue, tag);
#endif
}

JSValue qjs_probe_value(unsigned which) {
    switch (which) {
    case 0: return JS_UNDEFINED;
    case 1: return JS_NULL;
    case 2: return JS_TRUE;
    case 3: return JS_NewInt32(NULL, -123);
    case 4: return JS_NewUint32(NULL, 0xffffffffu);
    case 5: return JS_NewFloat64(NULL, -0.5);
    case 6: return JS_NewFloat64(NULL, -0.0);
    case 7: return JS_NAN;
    case 8: return __JS_NewShortBigInt(NULL, -123);
    case 9: return JS_NewUint32(NULL, 0x7fffffffu);
    default: return JS_EXCEPTION;
    }
}

int qjs_probe_tag(JSValue value) { return JS_VALUE_GET_TAG(value); }
int qjs_probe_normalized_tag(JSValue value) { return JS_VALUE_GET_NORM_TAG(value); }
int qjs_probe_equal(JSValue a, JSValue b) {
    return memcmp(&a, &b, sizeof(a)) == 0;
}

int qjs_probe_callback(JSCFunctionMagic *fn) {
    JSValue argv[2] = { JS_NewInt32(NULL, -123), JS_NewUint32(NULL, 0xffffffffu) };
    JSValue returned = fn(NULL, JS_NULL, 2, argv, 12345);
    return qjs_probe_equal(returned, qjs_probe_value(4));
}
JSValue qjs_probe_dup(JSContext *ctx, JSValue value) { return JS_DupValue(ctx, value); }
void *qjs_probe_pointer(JSValue value) { return JS_VALUE_GET_PTR(value); }
int qjs_probe_refcount(JSValue value) {
    return JS_VALUE_HAS_REF_COUNT(value) ? __js_rc(JS_VALUE_GET_PTR(value))->ref_count : 0;
}
