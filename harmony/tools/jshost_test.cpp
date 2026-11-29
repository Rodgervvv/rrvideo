/*
 * JS 宿主链路离线测试台（macOS / Linux 开发机）
 *
 * 目的：在不依赖真机的情况下，用同一份 QuickJS、同一份 host.js、同一套
 * js_util.h 工具，跑通"加载远程 JS 蜘蛛 → init 规则 → home/category/detail/"
 * "search/play"的完整链路。设备侧与测试台唯一的差异只有 HTTP 传输
 * （设备用 ArkTS net.http，测试台用 curl），因此这里跑通即代表 JS 侧逻辑正确。
 *
 * 构建（macOS）：
 *   clang++ -std=c++17 -O1 -o build/jshost_test tools/jshost_test.cpp \
 *     entry/src/main/cpp/thirdparty/quickjs/{quickjs,libregexp,libunicode,cutils,libbf}.c \
 *     -Ientry/src/main/cpp/thirdparty/quickjs -Ientry/src/main/cpp/napi \
 *     -DCONFIG_VERSION='"2024-01-13"' -DCONFIG_BIGNUM -D_GNU_SOURCE
 *
 * 用法：
 *   ./build/jshost_test <script.js> [assetsDir] [workDir]
 */
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#include "js_util.h"
#include "quickjs.h"

using namespace tvbox;

namespace {

std::string g_assetsDir = "entry/src/main/resources/rawfile";
std::string g_workDir = "/tmp/jshost_work";

constexpr int kHttpWaitMs = 60000;

// ---------------------------------------------------------------- curl 传输

std::string ShellQuote(const std::string &s) {
    std::string out = "'";
    for (char c : s) {
        if (c == '\'') out += "'\\''";
        else out.push_back(c);
    }
    out += "'";
    return out;
}

struct HttpResponse {
    long status = 0;
    std::string body;
    std::string headers;
    bool ok = false;
    std::string error;
};

std::string ReadWhole(const std::string &path) {
    std::string s;
    ReadFileToString(path, s);
    return s;
}

HttpResponse Curl(const std::string &url, const std::string &method,
                  const std::vector<std::pair<std::string, std::string>> &headers,
                  const std::string &body, int timeoutSec) {
    HttpResponse r;
    const std::string bodyFile = g_workDir + "/resp_body.bin";
    const std::string headFile = g_workDir + "/resp_head.txt";
    const std::string dataFile = g_workDir + "/req_body.bin";
    remove(bodyFile.c_str());
    remove(headFile.c_str());

    std::string cmd = "curl -sS -L --no-buffer -D " + ShellQuote(headFile) + " -o " + ShellQuote(bodyFile);
    cmd += " -w '%{http_code}'";
    cmd += " --max-time " + std::to_string(timeoutSec);
    for (const auto &h : headers) {
        cmd += " -H " + ShellQuote(h.first + ": " + h.second);
    }
    if (method == "POST" || method == "PUT" || method == "PATCH") {
        cmd += " -X " + method;
        if (!body.empty()) {
            std::ofstream f(dataFile, std::ios::binary | std::ios::trunc);
            f.write(body.data(), (std::streamsize)body.size());
            f.close();
            cmd += " --data-binary @" + ShellQuote(dataFile);
        }
    } else if (method == "HEAD") {
        cmd += " -I";
    }
    cmd += " " + ShellQuote(url);

    FILE *p = popen(cmd.c_str(), "r");
    if (p == nullptr) {
        r.error = "popen failed";
        return r;
    }
    char buf[64] = {0};
    size_t n = fread(buf, 1, sizeof(buf) - 1, p);
    buf[n] = 0;
    int rc = pclose(p);
    std::string codeStr(buf);
    while (!codeStr.empty() && (codeStr.back() == '\n' || codeStr.back() == '\r')) codeStr.pop_back();
    if (codeStr.size() >= 3) {
        r.status = strtol(codeStr.c_str(), nullptr, 10);
    }
    r.body = ReadWhole(bodyFile);
    r.headers = ReadWhole(headFile);
    if (rc != 0 && r.status == 0) {
        r.error = "curl exit " + std::to_string(rc);
        return r;
    }
    r.ok = (r.status >= 200 && r.status < 400);
    return r;
}

/** curl -D 输出 → JSON 对象文本（同名头合并为 '; ' 连接，便于取 set-cookie） */
std::string HeadersToJson(const std::string &raw) {
    std::vector<std::pair<std::string, std::string>> kvs;
    size_t i = 0;
    bool firstLine = true;
    while (i < raw.size()) {
        size_t eol = raw.find('\n', i);
        if (eol == std::string::npos) eol = raw.size();
        std::string line = raw.substr(i, eol - i);
        if (!line.empty() && line.back() == '\r') line.pop_back();
        i = eol + 1;
        if (line.empty()) {
            firstLine = true;  // 重定向后的下一段响应
            continue;
        }
        if (firstLine) {
            firstLine = false;
            continue;  // 状态行
        }
        size_t colon = line.find(':');
        if (colon == std::string::npos) continue;
        std::string k = line.substr(0, colon);
        std::string v = line.substr(colon + 1);
        while (!v.empty() && v.front() == ' ') v.erase(v.begin());
        for (auto &kv : kvs) {
            if (kv.first == k) {
                kv.second += "; " + v;
                goto next;
            }
        }
        kvs.emplace_back(k, v);
    next:;
    }
    std::string out = "{";
    for (size_t k = 0; k < kvs.size(); k++) {
        if (k) out += ",";
        out += "\"" + EscapeJson(kvs[k].first) + "\":\"" + EscapeJson(kvs[k].second) + "\"";
    }
    out += "}";
    return out;
}

// ---------------------------------------------------------------- 原生原语

/** 极简 JSON 取值：只处理本工程自己生成的结构（无嵌套同名键冲突） */
std::string JsonStr(const std::string &json, const std::string &key) {
    std::string needle = "\"" + key + "\":\"";
    size_t p = json.find(needle);
    if (p == std::string::npos) return "";
    p += needle.size();
    std::string out;
    for (size_t i = p; i < json.size(); i++) {
        char c = json[i];
        if (c == '\\' && i + 1 < json.size()) {
            char nx = json[++i];
            switch (nx) {
                case 'n': out.push_back('\n'); break;
                case 'r': out.push_back('\r'); break;
                case 't': out.push_back('\t'); break;
                case '"': out.push_back('"'); break;
                case '\\': out.push_back('\\'); break;
                case '/': out.push_back('/'); break;
                default: out.push_back(nx);
            }
            continue;
        }
        if (c == '"') break;
        out.push_back(c);
    }
    return out;
}

int JsonInt(const std::string &json, const std::string &key, int def) {
    std::string needle = "\"" + key + "\":";
    size_t p = json.find(needle);
    if (p == std::string::npos) return def;
    p += needle.size();
    return (int)strtol(json.c_str() + p, nullptr, 10);
}

// 从 {"k":"v",...} 里取出所有键值（headers）
std::vector<std::pair<std::string, std::string>> JsonMap(const std::string &json) {
    std::vector<std::pair<std::string, std::string>> out;
    size_t p = json.find("\"headers\":{");
    if (p == std::string::npos) return out;
    p += strlen("\"headers\":{");
    int depth = 1;
    size_t start = p;
    size_t i = p;
    for (; i < json.size() && depth > 0; i++) {
        if (json[i] == '{') depth++;
        else if (json[i] == '}') depth--;
    }
    std::string inner = json.substr(start, i > start ? i - start - 1 : 0);
    size_t k = 0;
    while (k < inner.size()) {
        size_t q1 = inner.find('"', k);
        if (q1 == std::string::npos) break;
        size_t q2 = inner.find('"', q1 + 1);
        if (q2 == std::string::npos) break;
        std::string key = inner.substr(q1 + 1, q2 - q1 - 1);
        size_t colon = inner.find(':', q2);
        if (colon == std::string::npos) break;
        size_t q3 = inner.find('"', colon);
        if (q3 == std::string::npos) break;
        size_t q4 = q3 + 1;
        std::string val;
        while (q4 < inner.size()) {
            if (inner[q4] == '\\') { val.push_back(inner[q4]); val.push_back(inner[q4 + 1]); q4 += 2; continue; }
            if (inner[q4] == '"') break;
            val.push_back(inner[q4++]);
        }
        out.emplace_back(key, val);
        k = q4 + 1;
    }
    return out;
}

JSValue NativeReq(JSContext *ctx, JSValueConst, int argc, JSValueConst *argv) {
    if (argc < 1) return JS_ThrowTypeError(ctx, "__nativeReq(reqJson) required");
    const char *s = JS_ToCString(ctx, argv[0]);
    if (s == nullptr) return JS_EXCEPTION;
    std::string req(s);
    JS_FreeCString(ctx, s);

    const std::string url = JsonStr(req, "url");
    std::string method = JsonStr(req, "method");
    if (method.empty()) method = "GET";
    const std::string body = JsonStr(req, "body");
    int timeout = JsonInt(req, "timeout", 15000) / 1000;
    if (timeout < 3) timeout = 3;
    const int wantBuffer = JsonInt(req, "buffer", 0);
    const auto headers = JsonMap(req);

    fprintf(stderr, "[http] %s %s (buf=%d)\n", method.c_str(), url.c_str(), wantBuffer);
    HttpResponse r = Curl(url, method, headers, body, timeout);

    std::string bodyField;
    if (wantBuffer == 2) {
        bodyField = Base64Encode(reinterpret_cast<const uint8_t *>(r.body.data()), r.body.size());
    } else {
        bodyField = Base64Encode(reinterpret_cast<const uint8_t *>(r.body.data()), r.body.size());
    }

    std::string resp = "{\"ok\":" + std::string(r.ok ? "true" : "false")
        + ",\"status\":" + std::to_string(r.status)
        + ",\"url\":\"" + EscapeJson(url) + "\""
        + ",\"headers\":" + HeadersToJson(r.headers)
        + ",\"body\":\"" + bodyField + "\"";
    if (!r.ok && !r.error.empty()) resp += ",\"error\":\"" + EscapeJson(r.error) + "\"";
    resp += "}";
    return JS_NewString(ctx, resp.c_str());
}

JSValue NativeLog(JSContext *ctx, JSValueConst, int argc, JSValueConst *argv) {
    if (argc < 2) return JS_UNDEFINED;
    const char *lv = JS_ToCString(ctx, argv[0]);
    const char *ms = JS_ToCString(ctx, argv[1]);
    if (lv && ms) fprintf(stderr, "[%s] %s\n", lv, ms);
    if (lv) JS_FreeCString(ctx, lv);
    if (ms) JS_FreeCString(ctx, ms);
    return JS_UNDEFINED;
}

JSValue NativeReadFile(JSContext *ctx, JSValueConst, int argc, JSValueConst *argv) {
    if (argc < 1) return JS_NULL;
    const char *p = JS_ToCString(ctx, argv[0]);
    if (!p) return JS_EXCEPTION;
    std::string content;
    bool ok = ReadFileToString(p, content);
    JS_FreeCString(ctx, p);
    return ok ? JS_NewStringLen(ctx, content.data(), content.size()) : JS_NULL;
}

JSValue NativeReadFileB64(JSContext *ctx, JSValueConst, int argc, JSValueConst *argv) {
    if (argc < 1) return JS_NULL;
    const char *p = JS_ToCString(ctx, argv[0]);
    if (!p) return JS_EXCEPTION;
    std::string content;
    bool ok = ReadFileToString(p, content);
    JS_FreeCString(ctx, p);
    if (!ok) return JS_NULL;
    std::string b64 = Base64Encode(reinterpret_cast<const uint8_t *>(content.data()), content.size());
    return JS_NewString(ctx, b64.c_str());
}

JSValue NativeWriteFile(JSContext *ctx, JSValueConst, int argc, JSValueConst *argv) {
    if (argc < 2) return JS_FALSE;
    const char *p = JS_ToCString(ctx, argv[0]);
    size_t len = 0;
    const char *d = JS_ToCStringLen(ctx, &len, argv[1]);
    bool ok = false;
    if (p && d) {
        std::ofstream f(p, std::ios::binary | std::ios::trunc);
        if (f.good()) {
            f.write(d, (std::streamsize)len);
            ok = f.good();
        }
    }
    if (p) JS_FreeCString(ctx, p);
    if (d) JS_FreeCString(ctx, d);
    return ok ? JS_TRUE : JS_FALSE;
}

JSValue NativeFileExists(JSContext *ctx, JSValueConst, int argc, JSValueConst *argv) {
    if (argc < 1) return JS_FALSE;
    const char *p = JS_ToCString(ctx, argv[0]);
    if (!p) return JS_EXCEPTION;
    std::string probe;
    bool ok = ReadFileToString(p, probe);
    JS_FreeCString(ctx, p);
    return ok ? JS_TRUE : JS_FALSE;
}

JSValue NativeTimeMs(JSContext *ctx, JSValueConst, int, JSValueConst *) {
    auto now = std::chrono::system_clock::now().time_since_epoch();
    double ms = (double)std::chrono::duration_cast<std::chrono::milliseconds>(now).count();
    return JS_NewFloat64(ctx, ms);
}

// ---------------------------------------------------------------- 模块加载

bool FetchModule(const std::string &name, std::string &out) {
    if (HasScheme(name, "assets://")) {
        std::string rel = name.substr(strlen("assets://"));
        return ReadFileToString(g_assetsDir + "/" + rel, out);
    }
    if (HasScheme(name, "file://")) {
        return ReadFileToString(name.substr(strlen("file://")), out);
    }
    if (HasScheme(name, "http://") || HasScheme(name, "https://")) {
        // 磁盘缓存：批量探测时省掉重复的远程拉取
        uint64_t h = 1469598103934665603ULL;
        for (char c : name) {
            h ^= (unsigned char)c;
            h *= 1099511628211ULL;
        }
        char key[32];
        snprintf(key, sizeof(key), "%016llx", (unsigned long long)h);
        const std::string cachePath = g_workDir + "/modcache/" + key;
        if (ReadFileToString(cachePath, out) && out.size() > 8) {
            return true;
        }
        fprintf(stderr, "[module] fetch %s\n", name.c_str());
        HttpResponse r = Curl(name, "GET", {}, "", 60);
        if (!r.ok) {
            // 与设备侧一致的回退：按文件名找内置 js/lib
            std::string base = BasenameOf(name);
            if (!base.empty() && ReadFileToString(g_assetsDir + "/js/lib/" + base, out)) {
                fprintf(stderr, "[module] fallback to bundled lib: %s\n", base.c_str());
                return true;
            }
            fprintf(stderr, "[module] FAILED %s (status=%ld)\n", name.c_str(), r.status);
            return false;
        }
        out = r.body;
        std::ofstream cf(cachePath, std::ios::binary | std::ios::trunc);
        cf.write(out.data(), (std::streamsize)out.size());
        return true;
    }
    fprintf(stderr, "[module] unsupported scheme: %s\n", name.c_str());
    return false;
}

char *JsModuleNormalize(JSContext *ctx, const char *base, const char *name, void *) {
    std::string resolved = JoinUrl(base ? base : "", name ? name : "");
    return js_strdup(ctx, resolved.c_str());
}

JSModuleDef *JsModuleLoader(JSContext *ctx, const char *moduleName, void *) {
    std::string src;
    if (!FetchModule(moduleName, src)) {
        JS_ThrowReferenceError(ctx, "cannot load module '%s'", moduleName);
        return nullptr;
    }
    JSValue v = JS_Eval(ctx, src.c_str(), src.size(), moduleName,
                        JS_EVAL_TYPE_MODULE | JS_EVAL_FLAG_COMPILE_ONLY);
    if (JS_IsException(v)) return nullptr;
    JSModuleDef *m = static_cast<JSModuleDef *>(JS_VALUE_GET_PTR(v));
    JS_FreeValue(ctx, v);
    return m;
}

int InterruptFlag = 0;
int JsInterrupt(JSRuntime *, void *) { return InterruptFlag; }

void DrainJobs(JSRuntime *rt, JSContext **ctx) {
    int guard = 0;
    while (JS_ExecutePendingJob(rt, ctx) > 0) {
        if (++guard > 1000000) break;
    }
}

/** 与设备侧 JsEngine::Settle 等价：排空 job 队列 + 驱动定时器 */
void Settle(JSRuntime *rt, JSContext *ctx) {
    const auto start = std::chrono::steady_clock::now();
    JSContext *jobCtx = nullptr;
    for (int round = 0; round < 200; round++) {
        DrainJobs(rt, &jobCtx);
        JSValue global = JS_GetGlobalObject(ctx);
        JSValue fn = JS_GetPropertyStr(ctx, global, "__pumpTimers");
        bool more = false;
        if (JS_IsFunction(ctx, fn)) {
            JSValue r = JS_Call(ctx, fn, global, 0, nullptr);
            if (!JS_IsException(r)) {
                more = JS_ToBool(ctx, r) > 0;
                JS_FreeValue(ctx, r);
            } else {
                JS_FreeValue(ctx, r);
            }
        }
        JS_FreeValue(ctx, fn);
        JS_FreeValue(ctx, global);
        if (!more) return;
        auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(
                           std::chrono::steady_clock::now() - start).count();
        if (elapsed > 2000) return;
    }
}

std::string TakeException(JSContext *ctx) {
    JSValue exc = JS_GetException(ctx);
    std::string msg = "unknown error";
    const char *s = JS_ToCString(ctx, exc);
    if (s) {
        msg = s;
        JS_FreeCString(ctx, s);
    }
    JSValue stack = JS_GetPropertyStr(ctx, exc, "stack");
    if (!JS_IsUndefined(stack) && !JS_IsNull(stack)) {
        const char *st = JS_ToCString(ctx, stack);
        if (st) {
            msg += "\n";
            msg += st;
            JS_FreeCString(ctx, st);
        }
    }
    JS_FreeValue(ctx, stack);
    JS_FreeValue(ctx, exc);
    return msg;
}

std::string RunScript(JSRuntime *rt, JSContext *ctx, const std::string &code, const std::string &filename) {
    JSValue v = JS_Eval(ctx, code.c_str(), code.size(), filename.c_str(), JS_EVAL_TYPE_GLOBAL);
    if (JS_IsException(v)) {
        std::string e = TakeException(ctx);
        JS_FreeValue(ctx, v);
        return "ERROR: " + e;
    }
    JS_FreeValue(ctx, v);
    Settle(rt, ctx);

    JSValue global = JS_GetGlobalObject(ctx);
    JSValue err = JS_GetPropertyStr(ctx, global, "__lastError");
    if (!JS_IsUndefined(err) && !JS_IsNull(err)) {
        const char *s = JS_ToCString(ctx, err);
        std::string e = s ? s : "unknown";
        if (s) JS_FreeCString(ctx, s);
        JS_FreeValue(ctx, err);
        JS_FreeValue(ctx, global);
        return "ERROR: " + e;
    }
    JS_FreeValue(ctx, err);
    JSValue res = JS_GetPropertyStr(ctx, global, "__lastResult");
    std::string out = "ERROR: no __lastResult set (promise 未决或脚本未赋值)";
    if (!JS_IsUndefined(res)) {
        JSValue json = JS_JSONStringify(ctx, res, JS_UNDEFINED, JS_UNDEFINED);
        if (!JS_IsException(json) && !JS_IsUndefined(json)) {
            const char *s = JS_ToCString(ctx, json);
            if (s) {
                out = s;
                JS_FreeCString(ctx, s);
            }
        }
        JS_FreeValue(ctx, json);
    }
    JS_FreeValue(ctx, res);
    JS_FreeValue(ctx, global);
    return out;
}

}  // namespace

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "用法: %s <script.js> [assetsDir] [workDir]\n", argv[0]);
        return 2;
    }
    const std::string scriptPath = argv[1];
    if (argc > 2) g_assetsDir = argv[2];
    if (argc > 3) g_workDir = argv[3];

    std::string script;
    if (!ReadFileToString(scriptPath, script)) {
        fprintf(stderr, "读不到脚本: %s\n", scriptPath.c_str());
        return 2;
    }
    std::string hostJs;
    if (!ReadFileToString(g_assetsDir + "/js/host.js", hostJs)) {
        fprintf(stderr, "读不到 host.js（在 %s/js/）\n", g_assetsDir.c_str());
        return 2;
    }

    JSRuntime *rt = JS_NewRuntime();
    JS_SetMemoryLimit(rt, 256 * 1024 * 1024);
    JS_SetMaxStackSize(rt, 2 * 1024 * 1024);
    JS_SetInterruptHandler(rt, JsInterrupt, nullptr);
    JSContext *ctx = JS_NewContext(rt);

    JSValue global = JS_GetGlobalObject(ctx);
    JS_SetPropertyStr(ctx, global, "__nativeReq", JS_NewCFunction(ctx, NativeReq, "__nativeReq", 1));
    JS_SetPropertyStr(ctx, global, "__nativeLog", JS_NewCFunction(ctx, NativeLog, "__nativeLog", 2));
    JS_SetPropertyStr(ctx, global, "__nativeReadFile", JS_NewCFunction(ctx, NativeReadFile, "__nativeReadFile", 1));
    JS_SetPropertyStr(ctx, global, "__nativeReadFileB64",
                      JS_NewCFunction(ctx, NativeReadFileB64, "__nativeReadFileB64", 1));
    JS_SetPropertyStr(ctx, global, "__nativeWriteFile",
                      JS_NewCFunction(ctx, NativeWriteFile, "__nativeWriteFile", 2));
    JS_SetPropertyStr(ctx, global, "__nativeFileExists",
                      JS_NewCFunction(ctx, NativeFileExists, "__nativeFileExists", 1));
    JS_SetPropertyStr(ctx, global, "__nativeTimeMs", JS_NewCFunction(ctx, NativeTimeMs, "__nativeTimeMs", 0));
    JS_FreeValue(ctx, global);

    JS_SetModuleLoaderFunc(rt, JsModuleNormalize, JsModuleLoader, nullptr);

    const std::string full = "globalThis.__filesDir=" + std::string("\"") + g_workDir + "\";\n"
        + hostJs + "\n;(async function(){\n" + script + "\n})();";
    std::string result = RunScript(rt, ctx, full, "harness:" + scriptPath);
    printf("%s\n", result.c_str());

    JS_FreeContext(ctx);
    JS_FreeRuntime(rt);
    return result.rfind("ERROR:", 0) == 0 ? 1 : 0;
}
