#include "js_engine.h"

#include <chrono>
#include <cstdio>
#include <cstring>
#include <hilog/log.h>
#include <sys/stat.h>
#include <unistd.h>
#include <dirent.h>
#include <fstream>
#include <sstream>

#include "quickjs.h"
#include "js_util.h"

namespace tvbox {

namespace {

constexpr const char *kTag = "JsEngine";
constexpr uint32_t kDomain = 0x5456;  // hilog domain 必须 <= 0xFFFF

// HTTP 单次等待上限：ArkTS 侧网络请求自身有超时，这里只兜底防死锁
constexpr int kHttpWaitMs = 90000;
// 定时器泵总预算：限速/重试类短延时要能等到，长延时（心跳等）不阻塞调用
constexpr int kTimerPumpBudgetMs = 2000;
// 模块缓存上限，防止长会话内存无界增长
constexpr size_t kModuleCacheMax = 200;

int JsInterruptHandler(JSRuntime *rt, void *opaque) {
    (void)rt;
    auto *flag = static_cast<std::atomic<bool> *>(opaque);
    return flag && flag->load() ? 1 : 0;
}

}  // namespace

JsEngine &JsEngine::Get() {
    static JsEngine inst;
    return inst;
}

JsEngine::~JsEngine() { Shutdown(); }

void JsEngine::Configure(const std::string &filesDir, const std::string &cacheDir) {
    filesDir_ = filesDir;
    cacheDir_ = cacheDir;
}

void JsEngine::SetHttpSink(Sink sink) {
    std::lock_guard<std::mutex> lk(sinkMu_);
    httpSink_ = std::move(sink);
}

void JsEngine::SetLogSink(Sink sink) {
    std::lock_guard<std::mutex> lk(sinkMu_);
    logSink_ = std::move(sink);
}

// ---------------------------------------------------------------- 模块加载

bool JsEngine::FetchModule(const std::string &name, std::string &out) {
    if (HasScheme(name, "assets://")) {
        // 内置库：assets://js/lib/x.js → <filesDir>/assets/js/lib/x.js
        std::string rel = name.substr(strlen("assets://"));
        std::string path = filesDir_ + "/assets/" + rel;
        if (ReadFileToString(path, out)) return true;
        OH_LOG_Print(LOG_APP, LOG_WARN, kDomain, kTag, "asset module miss: %{public}s", path.c_str());
        return false;
    }
    if (HasScheme(name, "file://")) {
        std::string path = name.substr(strlen("file://"));
        return ReadFileToString(path, out);
    }
    if (HasScheme(name, "http://") || HasScheme(name, "https://")) {
        // 远程模块：走阻塞式 HTTP 桥取源码
        std::string req = std::string("{\"url\":\"") + name + "\",\"method\":\"GET\"}";
        std::string resp;
        if (BlockingHttp(req, resp) && ExtractBodyB64(resp, out)) {
            return true;
        }
        // 回退：不少配置写 `./lib/cat.js`，但该文件实际只存在于内置资源里
        return FetchBundledLib(name, out);
    }
    OH_LOG_Print(LOG_APP, LOG_WARN, kDomain, kTag, "unsupported module scheme: %{public}s", name.c_str());
    return false;
}

/** 按文件名回退到内置 js/lib（TVBox 生态里 ./lib/xxx 常指向内置资源） */
bool JsEngine::FetchBundledLib(const std::string &name, std::string &out) {
    std::string base = BasenameOf(name);
    if (base.empty()) return false;
    std::string path = filesDir_ + "/assets/js/lib/" + base;
    if (ReadFileToString(path, out)) {
        OH_LOG_Print(LOG_APP, LOG_INFO, kDomain, kTag, "module fallback to bundled lib: %{public}s",
                     base.c_str());
        return true;
    }
    return false;
}

bool JsEngine::BlockingHttp(const std::string &reqJson, std::string &outJson) {
    const std::string id = NextHttpId();
    HttpPending *slot = nullptr;
    {
        std::lock_guard<std::mutex> lk(httpMu_);
        slot = &httpPending_[id];
    }
    Sink sink;
    {
        std::lock_guard<std::mutex> lk(sinkMu_);
        sink = httpSink_;
    }
    if (!sink) return false;
    sink(id, reqJson);

    bool got = false;
    {
        std::unique_lock<std::mutex> lk(slot->mu);
        auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(kHttpWaitMs);
        while (!slot->ready) {
            if (interrupted_.load()) break;
            if (slot->cv.wait_for(lk, std::chrono::milliseconds(200)) == std::cv_status::timeout) {
                if (std::chrono::steady_clock::now() >= deadline) break;
            }
        }
        got = slot->ready;
        if (got) outJson = slot->resp;
    }
    {
        std::lock_guard<std::mutex> lk(httpMu_);
        httpPending_.erase(id);
    }
    if (!got) {
        OH_LOG_Print(LOG_APP, LOG_WARN, kDomain, kTag, "http wait failed: %{public}s", id.c_str());
    }
    return got;
}

void JsEngine::ResolveHttp(const std::string &id, const std::string &respJson) {
    std::lock_guard<std::mutex> lk(httpMu_);
    auto it = httpPending_.find(id);
    if (it == httpPending_.end()) return;
    HttpPending *slot = &it->second;
    {
        std::lock_guard<std::mutex> g(slot->mu);
        slot->resp = respJson;
        slot->ready = true;
    }
    slot->cv.notify_all();
}

// ---------------------------------------------------------------- VM 生命周期

void JsEngine::EnsureRuntime() {
    if (rt_ != nullptr) return;

    rt_ = JS_NewRuntime();
    if (rt_ == nullptr) {
        OH_LOG_Print(LOG_APP, LOG_ERROR, kDomain, kTag, "JS_NewRuntime failed");
        return;
    }
    // 128MB 上限：蜘蛛解析大 JSON 够用，同时避免劣质脚本拖垮进程
    JS_SetMemoryLimit(rt_, 128 * 1024 * 1024);
    // 1MB 栈：cheerio 递归解析深层 DOM 需要
    JS_SetMaxStackSize(rt_, 1024 * 1024);
    JS_SetInterruptHandler(rt_, JsInterruptHandler, &interrupted_);

    ctx_ = JS_NewContext(rt_);
    if (ctx_ == nullptr) {
        OH_LOG_Print(LOG_APP, LOG_ERROR, kDomain, kTag, "JS_NewContext failed");
        JS_FreeRuntime(rt_);
        rt_ = nullptr;
        return;
    }
    JS_SetContextOpaque(ctx_, this);

    // ---- 宿主全局函数 ----
    JSValue global = JS_GetGlobalObject(ctx_);
    JS_SetPropertyStr(ctx_, global, "__nativeReq",
                      JS_NewCFunction(ctx_, [](JSContext *c, JSValueConst, int argc, JSValueConst *argv) -> JSValue {
                          auto *eng = static_cast<JsEngine *>(JS_GetContextOpaque(c));
                          if (eng == nullptr || argc < 1) {
                              return JS_ThrowTypeError(c, "__nativeReq(reqJson) required");
                          }
                          const char *s = JS_ToCString(c, argv[0]);
                          if (s == nullptr) return JS_EXCEPTION;
                          std::string req(s);
                          JS_FreeCString(c, s);
                          std::string resp;
                          if (!eng->BlockingHttp(req, resp)) {
                              return JS_ThrowInternalError(c, "request failed or aborted");
                          }
                          return JS_NewString(c, resp.c_str());
                      }, "__nativeReq", 1));

    JS_SetPropertyStr(ctx_, global, "__nativeLog",
                      JS_NewCFunction(ctx_, [](JSContext *c, JSValueConst, int argc, JSValueConst *argv) -> JSValue {
                          auto *eng = static_cast<JsEngine *>(JS_GetContextOpaque(c));
                          if (eng == nullptr || argc < 2) return JS_UNDEFINED;
                          const char *lv = JS_ToCString(c, argv[0]);
                          const char *ms = JS_ToCString(c, argv[1]);
                          if (lv != nullptr && ms != nullptr) {
                              std::lock_guard<std::mutex> lk(eng->sinkMu_);
                              if (eng->logSink_) eng->logSink_(lv, ms);
                          }
                          if (lv) JS_FreeCString(c, lv);
                          if (ms) JS_FreeCString(c, ms);
                          return JS_UNDEFINED;
                      }, "__nativeLog", 2));

    JS_SetPropertyStr(ctx_, global, "__nativeReadFile",
                      JS_NewCFunction(ctx_, [](JSContext *c, JSValueConst, int argc, JSValueConst *argv) -> JSValue {
                          auto *eng = static_cast<JsEngine *>(JS_GetContextOpaque(c));
                          if (eng == nullptr || argc < 1) return JS_NULL;
                          const char *p = JS_ToCString(c, argv[0]);
                          if (p == nullptr) return JS_EXCEPTION;
                          std::string path(p);
                          JS_FreeCString(c, p);
                          std::string content;
                          if (!ReadFileToString(path, content)) return JS_NULL;
                          return JS_NewStringLen(c, content.data(), content.size());
                      }, "__nativeReadFile", 1));

    JS_SetPropertyStr(ctx_, global, "__nativeReadFileB64",
                      JS_NewCFunction(ctx_, [](JSContext *c, JSValueConst, int argc, JSValueConst *argv) -> JSValue {
                          auto *eng = static_cast<JsEngine *>(JS_GetContextOpaque(c));
                          if (eng == nullptr || argc < 1) return JS_NULL;
                          const char *p = JS_ToCString(c, argv[0]);
                          if (p == nullptr) return JS_EXCEPTION;
                          std::string path(p);
                          JS_FreeCString(c, p);
                          std::string content;
                          if (!ReadFileToString(path, content)) return JS_NULL;
                          std::string b64 = Base64Encode(reinterpret_cast<const uint8_t *>(content.data()),
                                                         content.size());
                          return JS_NewString(c, b64.c_str());
                      }, "__nativeReadFileB64", 1));

    JS_SetPropertyStr(ctx_, global, "__nativeWriteFile",
                      JS_NewCFunction(ctx_, [](JSContext *c, JSValueConst, int argc, JSValueConst *argv) -> JSValue {
                          if (argc < 2) return JS_FALSE;
                          const char *p = JS_ToCString(c, argv[0]);
                          size_t len = 0;
                          const char *d = JS_ToCStringLen(c, &len, argv[1]);
                          bool ok = false;
                          if (p != nullptr && d != nullptr) {
                              std::string dir(p);
                              size_t slash = dir.rfind('/');
                              if (slash != std::string::npos) mkdir(dir.substr(0, slash).c_str(), 0755);
                              std::ofstream f(p, std::ios::binary | std::ios::trunc);
                              if (f.good()) {
                                  f.write(d, (std::streamsize)len);
                                  ok = f.good();
                              }
                          }
                          if (p) JS_FreeCString(c, p);
                          if (d) JS_FreeCString(c, d);
                          return ok ? JS_TRUE : JS_FALSE;
                      }, "__nativeWriteFile", 2));

    JS_SetPropertyStr(ctx_, global, "__nativeFileExists",
                      JS_NewCFunction(ctx_, [](JSContext *c, JSValueConst, int argc, JSValueConst *argv) -> JSValue {
                          if (argc < 1) return JS_FALSE;
                          const char *p = JS_ToCString(c, argv[0]);
                          if (p == nullptr) return JS_EXCEPTION;
                          struct stat st;
                          bool ok = (stat(p, &st) == 0);
                          JS_FreeCString(c, p);
                          return ok ? JS_TRUE : JS_FALSE;
                      }, "__nativeFileExists", 1));

    JS_SetPropertyStr(ctx_, global, "__nativeTimeMs",
                      JS_NewCFunction(ctx_, [](JSContext *c, JSValueConst, int, JSValueConst *) -> JSValue {
                          auto now = std::chrono::system_clock::now().time_since_epoch();
                          double ms = (double)std::chrono::duration_cast<std::chrono::milliseconds>(now).count();
                          return JS_NewFloat64(c, ms);
                      }, "__nativeTimeMs", 0));

    JS_FreeValue(ctx_, global);

    // 模块加载器：支持 http(s):// / assets:// / 相对路径
    JS_SetModuleLoaderFunc(
        rt_,
        [](JSContext *c, const char *base, const char *name, void *) -> char * {
            std::string resolved = JoinUrl(base ? base : "", name ? name : "");
            return js_strdup(c, resolved.c_str());
        },
        [](JSContext *c, const char *moduleName, void *) -> JSModuleDef * {
            auto *eng = static_cast<JsEngine *>(JS_GetContextOpaque(c));
            if (eng == nullptr) return nullptr;
            std::string src;
            if (!eng->FetchModule(moduleName, src)) {
                JS_ThrowReferenceError(c, "cannot load module '%s'", moduleName);
                return nullptr;
            }
            JSValue v = JS_Eval(c, src.c_str(), src.size(), moduleName,
                                JS_EVAL_TYPE_MODULE | JS_EVAL_FLAG_COMPILE_ONLY);
            if (JS_IsException(v)) return nullptr;
            JSModuleDef *m = static_cast<JSModuleDef *>(JS_VALUE_GET_PTR(v));
            JS_FreeValue(c, v);
            return m;
        },
        this);

    OH_LOG_Print(LOG_APP, LOG_INFO, kDomain, kTag, "quickjs runtime ready");
}

void JsEngine::DisposeRuntime() {
    if (ctx_ != nullptr) {
        JS_FreeContext(ctx_);
        ctx_ = nullptr;
    }
    if (rt_ != nullptr) {
        JS_FreeRuntime(rt_);
        rt_ = nullptr;
    }
}

void JsEngine::DrainJobs() {
    if (rt_ == nullptr) return;
    JSContext *ctx = nullptr;
    int guard = 0;
    while (!interrupted_.load() && JS_ExecutePendingJob(rt_, &ctx) > 0) {
        if (++guard > 1000000) break;  // 病态脚本兜底
    }
}

// 调 host.js 的 __pumpTimers()：返回是否仍有未到期定时器
bool JsEngine::PumpTimers() {
    if (ctx_ == nullptr) return false;
    JSValue global = JS_GetGlobalObject(ctx_);
    JSValue fn = JS_GetPropertyStr(ctx_, global, "__pumpTimers");
    bool more = false;
    if (JS_IsFunction(ctx_, fn)) {
        JSValue r = JS_Call(ctx_, fn, global, 0, nullptr);
        if (JS_IsException(r)) {
            JS_FreeValue(ctx_, r);
        } else {
            more = JS_ToBool(ctx_, r) > 0;
            JS_FreeValue(ctx_, r);
        }
    }
    JS_FreeValue(ctx_, fn);
    JS_FreeValue(ctx_, global);
    return more;
}

// 排空 job 队列并按需驱动定时器：短延时定时器（限速/重试常见）能真正等到
void JsEngine::Settle() {
    const auto start = std::chrono::steady_clock::now();
    for (int round = 0; round < 200; round++) {
        DrainJobs();
        if (interrupted_.load()) return;
        if (!PumpTimers()) return;
        auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(
                           std::chrono::steady_clock::now() - start)
                           .count();
        if (elapsed > kTimerPumpBudgetMs) return;
        std::this_thread::sleep_for(std::chrono::milliseconds(20));
    }
}

std::string JsEngine::TakeException() {
    if (ctx_ == nullptr) return "no context";
    JSValue exc = JS_GetException(ctx_);
    std::string msg = "unknown error";
    const char *s = JS_ToCString(ctx_, exc);
    if (s != nullptr) {
        msg = s;
        JS_FreeCString(ctx_, s);
    }
    // 尽量附上堆栈，便于定位规则脚本问题
    JSValue stack = JS_GetPropertyStr(ctx_, exc, "stack");
    if (!JS_IsUndefined(stack) && !JS_IsNull(stack)) {
        const char *st = JS_ToCString(ctx_, stack);
        if (st != nullptr) {
            msg += "\n";
            msg += st;
            JS_FreeCString(ctx_, st);
        }
    }
    JS_FreeValue(ctx_, stack);
    JS_FreeValue(ctx_, exc);
    return msg;
}

EvalResult JsEngine::RunScript(const std::string &code, const std::string &filename) {
    EvalResult r;
    EnsureRuntime();
    if (ctx_ == nullptr) {
        r.error = "quickjs runtime unavailable";
        return r;
    }
    interrupted_.store(false);

    JSValue v = JS_Eval(ctx_, code.c_str(), code.size(), filename.c_str(), JS_EVAL_TYPE_GLOBAL);
    if (JS_IsException(v)) {
        r.error = TakeException();
        JS_FreeValue(ctx_, v);
        return r;
    }
    // 异步部分靠微任务/job 队列驱动；每个 await 点上的阻塞式 HTTP 调用会在 job 内同步完成
    Settle();

    // 结果约定：脚本（或我们的 prelude）把结果写入 __lastResult / __lastError。
    // 这样无需在 C++ 侧内省 Promise 状态，未决 promise 自然表现为"无结果"。
    JSValue global = JS_GetGlobalObject(ctx_);
    JSValue errVal = JS_GetPropertyStr(ctx_, global, "__lastError");
    JSValue resVal = JS_GetPropertyStr(ctx_, global, "__lastResult");
    if (!JS_IsUndefined(errVal) && !JS_IsNull(errVal)) {
        const char *s = JS_ToCString(ctx_, errVal);
        r.error = (s != nullptr) ? s : "unknown error";
        if (s) JS_FreeCString(ctx_, s);
        JS_FreeValue(ctx_, errVal);
        JS_FreeValue(ctx_, resVal);
        JS_FreeValue(ctx_, global);
        JS_FreeValue(ctx_, v);
        return r;
    }
    JS_FreeValue(ctx_, errVal);

    JSValue final = resVal;
    bool owned = true;
    if (JS_IsUndefined(resVal)) {
        // 没走约定：退回脚本返回值
        JS_FreeValue(ctx_, resVal);
        final = v;
        owned = false;
    }
    JS_FreeValue(ctx_, global);

    if (JS_IsUndefined(final)) {
        r.ok = true;
        r.valueJson = "null";
    } else {
        JSValue json = JS_JSONStringify(ctx_, final, JS_UNDEFINED, JS_UNDEFINED);
        if (JS_IsException(json) || JS_IsUndefined(json)) {
            JS_FreeValue(ctx_, json);
            const char *s = JS_ToCString(ctx_, final);
            r.ok = true;
            // 非 JSON 可序列化值：退化为字符串
            r.valueJson = "\"";
            if (s != nullptr) {
                for (const char *p = s; *p; ++p) {
                    char b[8];
                    switch (*p) {
                        case '"': r.valueJson += "\\\""; break;
                        case '\\': r.valueJson += "\\\\"; break;
                        case '\n': r.valueJson += "\\n"; break;
                        case '\r': r.valueJson += "\\r"; break;
                        case '\t': r.valueJson += "\\t"; break;
                        default:
                            if ((unsigned char)*p < 0x20) {
                                snprintf(b, sizeof(b), "\\u%04x", (unsigned char)*p);
                                r.valueJson += b;
                            } else {
                                r.valueJson.push_back(*p);
                            }
                    }
                }
                JS_FreeCString(ctx_, s);
            }
            r.valueJson += "\"";
        } else {
            const char *s = JS_ToCString(ctx_, json);
            r.ok = true;
            r.valueJson = (s != nullptr) ? s : "null";
            if (s) JS_FreeCString(ctx_, s);
        }
        JS_FreeValue(ctx_, json);
    }

    if (owned) JS_FreeValue(ctx_, final);
    JS_FreeValue(ctx_, v);
    return r;
}

// ---------------------------------------------------------------- 任务调度

void JsEngine::EnsureWorker() {
    if (worker_.joinable()) return;
    stop_.store(false);
    worker_ = std::thread([this] { WorkerLoop(); });
}

void JsEngine::WorkerLoop() {
    for (;;) {
        Task task;
        {
            std::unique_lock<std::mutex> lk(taskMu_);
            taskCv_.wait(lk, [this] { return stop_.load() || !tasks_.empty(); });
            if (stop_.load() && tasks_.empty()) return;
            task = std::move(tasks_.front());
            tasks_.pop();
        }
        if (resetRequested_.exchange(false)) {
            DisposeRuntime();
            OH_LOG_Print(LOG_APP, LOG_INFO, kDomain, kTag, "runtime reset");
        }
        EvalResult r = RunScript(task.code, task.filename);
        if (task.done) task.done(r);
    }
}

std::string JsEngine::EvalAsync(const std::string &code, const std::string &filename,
                                std::function<void(const EvalResult &)> done) {
    EnsureWorker();
    const std::string taskId = "s" + std::to_string(++httpSeq_);
    Task task;
    task.code = code;
    task.filename = filename;
    task.done = std::move(done);
    {
        std::lock_guard<std::mutex> lk(taskMu_);
        tasks_.push(std::move(task));
    }
    taskCv_.notify_one();
    return taskId;
}

void JsEngine::Interrupt() {
    interrupted_.store(true);
    // 唤醒所有正在等待 HTTP 的 JS 线程
    std::lock_guard<std::mutex> lk(httpMu_);
    for (auto &kv : httpPending_) {
        std::lock_guard<std::mutex> g(kv.second.mu);
        kv.second.cv.notify_all();
    }
}

void JsEngine::Reset() {
    resetRequested_.store(true);
    // 让当前正在跑的任务尽快退出
    Interrupt();
}

void JsEngine::Shutdown() {
    stop_.store(true);
    taskCv_.notify_all();
    if (worker_.joinable()) worker_.join();
    DisposeRuntime();
}

}  // namespace tvbox
