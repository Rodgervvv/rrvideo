/*
 * libjspider 的 NAPI 导出层：把 JsEngine 暴露给 ArkTS，并承担跨线程回调。
 *
 * 三个 threadsafe function（由 JS 线程调用、在 ArkTS 主线程执行）：
 *   onHttp(id, reqJson)  —— 请求 ArkTS 侧发 HTTP
 *   onLog(level, msg)    —— 日志转发到 hilog
 *   onDone(taskId, json) —— 一次 eval 结束
 */
#include <cstring>
#include <hilog/log.h>
#include <napi/native_api.h>
#include <string>

#include "js_engine.h"

namespace {

constexpr const char *kTag = "JsSpider";
constexpr uint32_t kDomain = 0x5456;

napi_threadsafe_function g_httpTsfn = nullptr;
napi_threadsafe_function g_logTsfn = nullptr;
napi_threadsafe_function g_doneTsfn = nullptr;
uint64_t g_taskSeq = 0;

struct PairPayload {
    std::string a;
    std::string b;
};

std::string EscapeJson(const std::string &s) {
    std::string out;
    out.reserve(s.size() + 16);
    for (char c : s) {
        switch (c) {
            case '"': out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default:
                if ((unsigned char)c < 0x20) {
                    char buf[8];
                    snprintf(buf, sizeof(buf), "\\u%04x", (unsigned char)c);
                    out += buf;
                } else {
                    out.push_back(c);
                }
        }
    }
    return out;
}

std::string MakeEnvelope(const tvbox::EvalResult &r) {
    if (r.ok) {
        return std::string("{\"ok\":true,\"value\":") + (r.valueJson.empty() ? "null" : r.valueJson) + "}";
    }
    return std::string("{\"ok\":false,\"error\":\"") + EscapeJson(r.error) + "\"}";
}

std::string GetStringArg(napi_env env, napi_value v) {
    size_t len = 0;
    if (napi_get_value_string_utf8(env, v, nullptr, 0, &len) != napi_ok) return "";
    std::string s(len, '\0');
    size_t written = 0;
    napi_get_value_string_utf8(env, v, &s[0], len + 1, &written);
    s.resize(written);
    return s;
}

napi_value MakeBool(napi_env env, bool b) {
    napi_value v = nullptr;
    napi_get_boolean(env, b, &v);
    return v;
}

// ---- threadsafe function 的 JS 侧落地 ----

void CallHttpJs(napi_env env, napi_value jsCb, void * /*context*/, void *data) {
    auto *p = static_cast<PairPayload *>(data);
    if (env != nullptr && jsCb != nullptr) {
        napi_value argv[2];
        napi_create_string_utf8(env, p->a.c_str(), p->a.size(), &argv[0]);
        napi_create_string_utf8(env, p->b.c_str(), p->b.size(), &argv[1]);
        napi_value undef = nullptr;
        napi_get_undefined(env, &undef);
        napi_call_function(env, undef, jsCb, 2, argv, nullptr);
    }
    delete p;
}

void CallLogJs(napi_env env, napi_value jsCb, void * /*context*/, void *data) {
    auto *p = static_cast<PairPayload *>(data);
    if (env != nullptr && jsCb != nullptr) {
        napi_value argv[2];
        napi_create_string_utf8(env, p->a.c_str(), p->a.size(), &argv[0]);
        napi_create_string_utf8(env, p->b.c_str(), p->b.size(), &argv[1]);
        napi_value undef = nullptr;
        napi_get_undefined(env, &undef);
        napi_call_function(env, undef, jsCb, 2, argv, nullptr);
    }
    delete p;
}

void CallDoneJs(napi_env env, napi_value jsCb, void * /*context*/, void *data) {
    auto *p = static_cast<PairPayload *>(data);
    if (env != nullptr && jsCb != nullptr) {
        napi_value argv[2];
        napi_create_string_utf8(env, p->a.c_str(), p->a.size(), &argv[0]);
        napi_create_string_utf8(env, p->b.c_str(), p->b.size(), &argv[1]);
        napi_value undef = nullptr;
        napi_get_undefined(env, &undef);
        napi_call_function(env, undef, jsCb, 2, argv, nullptr);
    }
    delete p;
}

napi_threadsafe_function MakeTsfn(napi_env env, napi_value fn, const char *name,
                                  napi_threadsafe_function_call_js cb) {
    napi_value resourceName = nullptr;
    napi_create_string_utf8(env, name, NAPI_AUTO_LENGTH, &resourceName);
    napi_threadsafe_function tsfn = nullptr;
    napi_status st = napi_create_threadsafe_function(env, fn, nullptr, resourceName, 0, 1, nullptr, nullptr,
                                                     nullptr, cb, &tsfn);
    if (st != napi_ok) {
        OH_LOG_Print(LOG_APP, LOG_ERROR, kDomain, kTag, "create tsfn %{public}s failed: %{public}d", name, st);
        return nullptr;
    }
    return tsfn;
}

// ---- 导出给 ArkTS 的函数 ----

// configure(filesDir: string, cacheDir: string): void
napi_value Configure(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value argv[2] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc >= 2) {
        tvbox::JsEngine::Get().Configure(GetStringArg(env, argv[0]), GetStringArg(env, argv[1]));
    }
    return MakeBool(env, true);
}

// setSinks(onHttp, onLog, onDone): void
napi_value SetSinks(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value argv[3] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);

    if (g_httpTsfn != nullptr) {
        napi_release_threadsafe_function(g_httpTsfn, napi_tsfn_release);
        g_httpTsfn = nullptr;
    }
    if (g_logTsfn != nullptr) {
        napi_release_threadsafe_function(g_logTsfn, napi_tsfn_release);
        g_logTsfn = nullptr;
    }
    if (g_doneTsfn != nullptr) {
        napi_release_threadsafe_function(g_doneTsfn, napi_tsfn_release);
        g_doneTsfn = nullptr;
    }

    napi_valuetype t0 = napi_undefined;
    napi_valuetype t1 = napi_undefined;
    napi_valuetype t2 = napi_undefined;
    if (argc >= 1) napi_typeof(env, argv[0], &t0);
    if (argc >= 2) napi_typeof(env, argv[1], &t1);
    if (argc >= 3) napi_typeof(env, argv[2], &t2);

    if (argc >= 1 && t0 == napi_function) g_httpTsfn = MakeTsfn(env, argv[0], "jspider.http", CallHttpJs);
    if (argc >= 2 && t1 == napi_function) g_logTsfn = MakeTsfn(env, argv[1], "jspider.log", CallLogJs);
    if (argc >= 3 && t2 == napi_function) g_doneTsfn = MakeTsfn(env, argv[2], "jspider.done", CallDoneJs);

    tvbox::JsEngine::Get().SetHttpSink([](const std::string &id, const std::string &req) {
        if (g_httpTsfn == nullptr) return;
        auto *p = new PairPayload{id, req};
        if (napi_call_threadsafe_function(g_httpTsfn, p, napi_tsfn_blocking) != napi_ok) delete p;
    });
    tvbox::JsEngine::Get().SetLogSink([](const std::string &level, const std::string &msg) {
        OH_LOG_Print(LOG_APP, LOG_INFO, kDomain, kTag, "[%{public}s] %{public}s", level.c_str(), msg.c_str());
        if (g_logTsfn == nullptr) return;
        auto *p = new PairPayload{level, msg};
        if (napi_call_threadsafe_function(g_logTsfn, p, napi_tsfn_nonblocking) != napi_ok) delete p;
    });
    return MakeBool(env, true);
}

// evalAsync(code: string, filename: string): string  —— 返回 taskId
napi_value EvalAsync(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value argv[2] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);

    std::string code = (argc >= 1) ? GetStringArg(env, argv[0]) : std::string();
    std::string filename = (argc >= 2) ? GetStringArg(env, argv[1]) : std::string("spider.js");
    std::string taskId = "t" + std::to_string(++g_taskSeq);

    tvbox::JsEngine::Get().EvalAsync(code, filename, [taskId](const tvbox::EvalResult &r) {
        if (g_doneTsfn == nullptr) return;
        auto *p = new PairPayload{taskId, MakeEnvelope(r)};
        if (napi_call_threadsafe_function(g_doneTsfn, p, napi_tsfn_blocking) != napi_ok) delete p;
    });

    napi_value out = nullptr;
    napi_create_string_utf8(env, taskId.c_str(), taskId.size(), &out);
    return out;
}

// resolveHttp(id: string, respJson: string): void
napi_value ResolveHttp(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value argv[2] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc >= 2) {
        tvbox::JsEngine::Get().ResolveHttp(GetStringArg(env, argv[0]), GetStringArg(env, argv[1]));
    }
    return MakeBool(env, true);
}

napi_value Interrupt(napi_env env, napi_callback_info info) {
    (void)info;
    tvbox::JsEngine::Get().Interrupt();
    return MakeBool(env, true);
}

napi_value ResetRuntime(napi_env env, napi_callback_info info) {
    (void)info;
    tvbox::JsEngine::Get().Reset();
    return MakeBool(env, true);
}

napi_value Init(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        {"configure", nullptr, Configure, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setSinks", nullptr, SetSinks, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"evalAsync", nullptr, EvalAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"resolveHttp", nullptr, ResolveHttp, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"interrupt", nullptr, Interrupt, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"reset", nullptr, ResetRuntime, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    OH_LOG_Print(LOG_APP, LOG_INFO, kDomain, kTag, "libjspider loaded");
    return exports;
}

napi_module g_module = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = Init,
    .nm_modname = "jspider",
    .nm_priv = nullptr,
    .reserved = {0},
};

}  // namespace

extern "C" __attribute__((constructor)) void RegisterJspiderModule() {
    napi_module_register(&g_module);
}
