//
//  rr_qjs.c
//  RRVideo
//
//  QuickJS 宿主桥。只暴露 host.js 需要的六个原语，其余一律留给 JS 侧：
//    __nativeReq(reqJson) -> respJson
//    __nativeLog(level, msg)
//    __nativeReadFile(path) / __nativeWriteFile(path, text) / __nativeFileExists(path)
//    __nativeTimeMs()
//
//  另外两件只有 native 能做的事：
//    1. ES module 加载器 —— host.js 用 `import('assets://js/lib/cat.js')` 懒加载旧式工具库；
//    2. 事件泵 —— 每次 job 队列排空后调用 JS 侧 `__pumpTimers()`，直到它返回 false。
//       host.js 里的 setTimeout 是「确定性泵」而不是真定时器，必须由这里驱动。
//

#include "rr_qjs.h"
#include "quickjs.h"

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

// MARK: - 宿主回调

static rr_http_fn g_http = NULL;
static rr_log_fn g_log = NULL;
static rr_read_fn g_read = NULL;
static rr_write_fn g_write = NULL;
static rr_exists_fn g_exists = NULL;
static rr_time_fn g_now = NULL;

void rr_qjs_set_host(rr_http_fn http, rr_log_fn log, rr_read_fn read,
                     rr_write_fn write, rr_exists_fn exists, rr_time_fn now) {
    g_http = http;
    g_log = log;
    g_read = read;
    g_write = write;
    g_exists = exists;
    g_now = now;
}

typedef struct {
    JSRuntime *rt;
    JSContext *ctx;
    int64_t deadline_ms;
    int aborted;
} rr_engine;

static int64_t monotonic_ms(void) {
    if (g_now) return (int64_t)g_now();
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

// MARK: - 原语

static JSValue rr_native_log(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv) {
    if (argc < 2 || !g_log) return JS_UNDEFINED;
    int level = 0;
    JS_ToInt32(ctx, &level, argv[0]);
    const char *message = JS_ToCString(ctx, argv[1]);
    if (message) {
        g_log(level, message);
        JS_FreeCString(ctx, message);
    }
    return JS_UNDEFINED;
}

static JSValue rr_native_req(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv) {
    if (argc < 1 || !g_http) {
        return JS_NewString(ctx, "{\"ok\":false,\"status\":0,\"body\":\"\",\"url\":\"\","
                                 "\"headers\":{},\"error\":\"native http unavailable\"}");
    }
    const char *request = JS_ToCString(ctx, argv[0]);
    if (!request) {
        return JS_NewString(ctx, "{\"ok\":false,\"status\":0,\"body\":\"\",\"url\":\"\","
                                 "\"headers\":{},\"error\":\"bad request\"}");
    }
    char *response = g_http(request);
    JS_FreeCString(ctx, request);
    if (!response) {
        return JS_NewString(ctx, "{\"ok\":false,\"status\":0,\"body\":\"\",\"url\":\"\","
                                 "\"headers\":{},\"error\":\"request failed\"}");
    }
    JSValue value = JS_NewString(ctx, response);
    free(response);
    return value;
}

static JSValue rr_native_read_file(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv) {
    if (argc < 1 || !g_read) return JS_NULL;
    const char *path = JS_ToCString(ctx, argv[0]);
    if (!path) return JS_NULL;
    char *text = g_read(path);
    JS_FreeCString(ctx, path);
    if (!text) return JS_NULL;
    JSValue value = JS_NewString(ctx, text);
    free(text);
    return value;
}

static JSValue rr_native_write_file(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv) {
    if (argc < 2 || !g_write) return JS_FALSE;
    const char *path = JS_ToCString(ctx, argv[0]);
    const char *text = JS_ToCString(ctx, argv[1]);
    int ok = 0;
    if (path && text) ok = g_write(path, text) ? 1 : 0;
    if (path) JS_FreeCString(ctx, path);
    if (text) JS_FreeCString(ctx, text);
    return JS_NewBool(ctx, ok);
}

static JSValue rr_native_file_exists(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv) {
    if (argc < 1 || !g_exists) return JS_FALSE;
    const char *path = JS_ToCString(ctx, argv[0]);
    if (!path) return JS_FALSE;
    int exists = g_exists(path) ? 1 : 0;
    JS_FreeCString(ctx, path);
    return JS_NewBool(ctx, exists);
}

static JSValue rr_native_time_ms(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv) {
    return JS_NewFloat64(ctx, (double)monotonic_ms());
}

// MARK: - 超时中断

static int rr_interrupt_handler(JSRuntime *rt, void *opaque) {
    rr_engine *engine = (rr_engine *)opaque;
    if (!engine) return 0;
    if (engine->deadline_ms > 0 && monotonic_ms() > engine->deadline_ms) {
        engine->aborted = 1;
        return 1;
    }
    return 0;
}

// MARK: - ES module 加载器（assets:// 走宿主读文件）

static JSModuleDef *rr_module_loader(JSContext *ctx, const char *module_name, void *opaque) {
    if (!g_read) return NULL;
    char *source = g_read(module_name);
    if (!source) {
        if (g_log) {
            char buffer[512];
            snprintf(buffer, sizeof(buffer), "module not found: %s", module_name);
            g_log(3, buffer);
        }
        return NULL;
    }
    // COMPILE_ONLY + MODULE 的返回值就是 JSModuleDef*
    JSValue compiled = JS_Eval(ctx, source, strlen(source), module_name,
                               JS_EVAL_TYPE_MODULE | JS_EVAL_FLAG_COMPILE_ONLY);
    free(source);
    if (JS_IsException(compiled)) return NULL;
    JSModuleDef *module = (JSModuleDef *)JS_VALUE_GET_PTR(compiled);
    // 注意：这里刻意不 JS_FreeValue —— 模块对象的所有权交给运行时，与 quickjs-libc 的写法一致
    return module;
}

// MARK: - JSON 结果拼装

typedef struct {
    char *data;
    size_t length;
    size_t capacity;
} rr_buffer;

static void buffer_reserve(rr_buffer *buffer, size_t extra) {
    if (buffer->length + extra + 1 <= buffer->capacity) return;
    size_t next = buffer->capacity ? buffer->capacity : 256;
    while (next < buffer->length + extra + 1) next *= 2;
    char *grown = (char *)realloc(buffer->data, next);
    if (!grown) return;
    buffer->data = grown;
    buffer->capacity = next;
}

static void buffer_append(rr_buffer *buffer, const char *text) {
    size_t n = strlen(text);
    buffer_reserve(buffer, n);
    memcpy(buffer->data + buffer->length, text, n);
    buffer->length += n;
    buffer->data[buffer->length] = '\0';
}

/// 追加一个已转义好的 JSON 字符串（含两侧引号）
static void buffer_append_json_string(rr_buffer *buffer, const char *text) {
    buffer_append(buffer, "\"");
    const unsigned char *p = (const unsigned char *)text;
    char escape[8];
    while (*p) {
        switch (*p) {
            case '"': buffer_append(buffer, "\\\""); break;
            case '\\': buffer_append(buffer, "\\\\"); break;
            case '\n': buffer_append(buffer, "\\n"); break;
            case '\r': buffer_append(buffer, "\\r"); break;
            case '\t': buffer_append(buffer, "\\t"); break;
            default:
                if (*p < 0x20) {
                    snprintf(escape, sizeof(escape), "\\u%04x", *p);
                    buffer_append(buffer, escape);
                } else {
                    char one[2] = {(char)*p, 0};
                    buffer_append(buffer, one);
                }
        }
        p++;
    }
    buffer_append(buffer, "\"");
}

// MARK: - 引擎

static void rr_install_globals(rr_engine *engine) {
    JSContext *ctx = engine->ctx;
    JSValue global = JS_GetGlobalObject(ctx);

    JS_SetPropertyStr(ctx, global, "__nativeReq",
                      JS_NewCFunction(ctx, rr_native_req, "__nativeReq", 1));
    JS_SetPropertyStr(ctx, global, "__nativeLog",
                      JS_NewCFunction(ctx, rr_native_log, "__nativeLog", 2));
    JS_SetPropertyStr(ctx, global, "__nativeReadFile",
                      JS_NewCFunction(ctx, rr_native_read_file, "__nativeReadFile", 1));
    JS_SetPropertyStr(ctx, global, "__nativeWriteFile",
                      JS_NewCFunction(ctx, rr_native_write_file, "__nativeWriteFile", 2));
    JS_SetPropertyStr(ctx, global, "__nativeFileExists",
                      JS_NewCFunction(ctx, rr_native_file_exists, "__nativeFileExists", 1));
    JS_SetPropertyStr(ctx, global, "__nativeTimeMs",
                      JS_NewCFunction(ctx, rr_native_time_ms, "__nativeTimeMs", 0));

    JS_FreeValue(ctx, global);
}

void *rr_qjs_create(const char *host_js, const char *files_dir) {
    rr_engine *engine = (rr_engine *)calloc(1, sizeof(rr_engine));
    if (!engine) return NULL;

    engine->rt = JS_NewRuntime();
    if (!engine->rt) {
        free(engine);
        return NULL;
    }
    // 客户端只跑小型蜘蛛脚本：64MB 上限足够，也能挡住死循环式的内存爆炸
    JS_SetMemoryLimit(engine->rt, 64 * 1024 * 1024);
    JS_SetMaxStackSize(engine->rt, 2 * 1024 * 1024);
    JS_SetInterruptHandler(engine->rt, rr_interrupt_handler, engine);
    JS_SetModuleLoaderFunc(engine->rt, NULL, rr_module_loader, NULL);

    engine->ctx = JS_NewContext(engine->rt);
    if (!engine->ctx) {
        JS_FreeRuntime(engine->rt);
        free(engine);
        return NULL;
    }
    rr_install_globals(engine);

    // ★必须在求值 host.js 之前设好：host.js 的 IIFE 里就会读 __filesDir 拼 storePath。
    //   在 Swift 侧 ensureReady() 之后再赋全局是来不及的（已实测）。
    if (files_dir && files_dir[0]) {
        char prefix[1024];
        snprintf(prefix, sizeof(prefix), "globalThis.__filesDir=%s;", files_dir);
        JSValue injected = JS_Eval(engine->ctx, prefix, strlen(prefix), "<filesDir>",
                                   JS_EVAL_TYPE_GLOBAL);
        JS_FreeValue(engine->ctx, injected);
    }

    if (host_js && host_js[0]) {
        engine->deadline_ms = monotonic_ms() + 10000;
        JSValue result = JS_Eval(engine->ctx, host_js, strlen(host_js), "<host>", JS_EVAL_TYPE_GLOBAL);
        if (JS_IsException(result)) {
            if (g_log) {
                JSValue exception = JS_GetException(engine->ctx);
                const char *message = JS_ToCString(engine->ctx, exception);
                char buffer[512];
                snprintf(buffer, sizeof(buffer), "host.js failed: %s", message ? message : "unknown");
                g_log(3, buffer);
                if (message) JS_FreeCString(engine->ctx, message);
                JS_FreeValue(engine->ctx, exception);
            }
            JS_FreeValue(engine->ctx, result);
            JS_FreeContext(engine->ctx);
            JS_FreeRuntime(engine->rt);
            free(engine);
            return NULL;
        }
        JS_FreeValue(engine->ctx, result);
        engine->deadline_ms = 0;
    }
    return engine;
}

void rr_qjs_destroy(void *handle) {
    rr_engine *engine = (rr_engine *)handle;
    if (!engine) return;
    if (engine->ctx) JS_FreeContext(engine->ctx);
    if (engine->rt) JS_FreeRuntime(engine->rt);
    free(engine);
}

/// 排空 job 队列 + 驱动 JS 侧定时器泵。返回 0 表示已完全静止。
static int rr_drain(rr_engine *engine, int64_t deadline) {
    JSContext *ctx = engine->ctx;
    int rounds = 0;
    while (rounds++ < 4096) {
        if (monotonic_ms() > deadline) return -1;
        int did_work = 0;
        while (JS_IsJobPending(engine->rt)) {
            JSContext *job_ctx = NULL;
            int status = JS_ExecutePendingJob(engine->rt, &job_ctx);
            if (status < 0) return -1;
            if (status == 0) break;
            did_work = 1;
            if (monotonic_ms() > deadline) return -1;
        }
        // __pumpTimers 由 host.js 提供；没有就当作静止
        JSValue global = JS_GetGlobalObject(ctx);
        JSValue pump = JS_GetPropertyStr(ctx, global, "__pumpTimers");
        JS_FreeValue(ctx, global);
        if (!JS_IsFunction(ctx, pump)) {
            JS_FreeValue(ctx, pump);
            return did_work ? 0 : 0;
        }
        JSValue more = JS_Call(ctx, pump, JS_UNDEFINED, 0, NULL);
        JS_FreeValue(ctx, pump);
        if (JS_IsException(more)) {
            JS_FreeValue(ctx, more);
            return -1;
        }
        int pending = JS_ToBool(ctx, more);
        JS_FreeValue(ctx, more);
        if (!pending) return did_work ? 0 : 0;
        did_work = 1;
        struct timespec delay = { .tv_sec = 0, .tv_nsec = 10 * 1000 * 1000 };
        nanosleep(&delay, NULL);
    }
    return 0;
}

char *rr_qjs_eval(void *handle, const char *code, const char *filename, int timeout_ms) {
    rr_engine *engine = (rr_engine *)handle;
    rr_buffer out = {0};
    int64_t started = monotonic_ms();
    if (!engine || !code) {
        return strdup("{\"ok\":false,\"error\":\"engine not ready\",\"ms\":0}");
    }
    engine->aborted = 0;
    engine->deadline_ms = started + (timeout_ms > 0 ? timeout_ms : 20000);

    JSContext *ctx = engine->ctx;
    JSValue value = JS_Eval(ctx, code, strlen(code), filename ? filename : "<spider>",
                            JS_EVAL_TYPE_GLOBAL);

    char *error_message = NULL;
    int is_ok = !JS_IsException(value);
    if (is_ok) {
        int drain = rr_drain(engine, engine->deadline_ms);
        if (drain < 0 && JS_IsException(value) == 0) {
            // 事件泵里抛的异常会留在 context 上，这里统一取出
            JSValue exception = JS_GetException(ctx);
            if (!JS_IsNull(exception) && !JS_IsUndefined(exception)) {
                is_ok = 0;
                const char *text = JS_ToCString(ctx, exception);
                error_message = text ? strdup(text) : NULL;
                if (text) JS_FreeCString(ctx, text);
            } else if (engine->aborted) {
                is_ok = 0;
            }
            JS_FreeValue(ctx, exception);
        }
    } else {
        JSValue exception = JS_GetException(ctx);
        const char *text = JS_ToCString(ctx, exception);
        error_message = text ? strdup(text) : NULL;
        if (text) JS_FreeCString(ctx, text);
        JS_FreeValue(ctx, exception);
    }

    // 异步驱动（import + await）无法通过脚本返回值传结果，约定写入
    // __lastResult / __lastError。同步脚本仍可直接 return。
    if (is_ok) {
        JSValue global = JS_GetGlobalObject(ctx);
        JSValue last_error = JS_GetPropertyStr(ctx, global, "__lastError");
        if (!JS_IsUndefined(last_error) && !JS_IsNull(last_error)) {
            const char *text = JS_ToCString(ctx, last_error);
            error_message = text ? strdup(text) : NULL;
            if (text) JS_FreeCString(ctx, text);
            is_ok = 0;
        }
        JS_FreeValue(ctx, last_error);
        JS_SetPropertyStr(ctx, global, "__lastError", JS_UNDEFINED);

        JSValue last_result = JS_GetPropertyStr(ctx, global, "__lastResult");
        if (is_ok && !JS_IsUndefined(last_result)) {
            JS_FreeValue(ctx, value);
            value = last_result;
        } else {
            JS_FreeValue(ctx, last_result);
        }
        JS_SetPropertyStr(ctx, global, "__lastResult", JS_UNDEFINED);
        JS_FreeValue(ctx, global);
    }

    char *serialized = NULL;
    if (is_ok) {
        if (JS_IsString(value)) {
            const char *text = JS_ToCString(ctx, value);
            serialized = text ? strdup(text) : NULL;
            if (text) JS_FreeCString(ctx, text);
        } else if (!JS_IsUndefined(value) && !JS_IsNull(value)) {
            JSValue json = JS_JSONStringify(ctx, value, JS_UNDEFINED, JS_UNDEFINED);
            if (JS_IsException(json)) {
                JS_FreeValue(ctx, JS_GetException(ctx));
            } else if (JS_IsString(json)) {
                const char *text = JS_ToCString(ctx, json);
                serialized = text ? strdup(text) : NULL;
                if (text) JS_FreeCString(ctx, text);
            }
            JS_FreeValue(ctx, json);
        }
    }
    JS_FreeValue(ctx, value);

    int64_t elapsed = monotonic_ms() - started;
    buffer_append(&out, "{\"ok\":");
    buffer_append(&out, is_ok ? "true" : "false");
    if (is_ok) {
        buffer_append(&out, ",\"value\":");
        buffer_append_json_string(&out, serialized ? serialized : "");
    } else {
        buffer_append(&out, ",\"error\":");
        if (engine->aborted) {
            buffer_append_json_string(&out, "脚本超时被中断");
        } else {
            buffer_append_json_string(&out, error_message ? error_message : "unknown error");
        }
    }
    char tail[64];
    snprintf(tail, sizeof(tail), ",\"ms\":%lld}", (long long)elapsed);
    buffer_append(&out, tail);
    engine->deadline_ms = 0;

    free(serialized);
    free(error_message);
    return out.data;
}

void rr_qjs_free(char *pointer) {
    free(pointer);
}
