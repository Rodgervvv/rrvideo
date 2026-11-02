/*
 * QuickJS 蜘蛛引擎：独立 JS 线程 + 阻塞式 HTTP 桥 + 远程/内置模块加载器。
 *
 * 线程模型（关键）：
 *   ArkTS 主线程                JS 线程（本引擎自有 pthread）
 *   --------------              ------------------------------
 *   EvalAsync(code)  ──队列──▶  取出任务 → 建 VM → JS_Eval
 *                                  └─ JS 调 __nativeReq()
 *                                       ├─ 登记 id，挂起等待（condvar）
 *                                       └─ httpSink_(id, req) ──▶ ArkTS 主线程发请求
 *   ResolveHttp(id, resp) ◀──────────── ArkTS 主线程回调，唤醒 JS 线程
 *   EvalDone 回调    ◀────────────────── 任务结束，回传 {ok, value|error}
 *
 * 之所以必须另起线程：JS 侧 req() 是同步语义，若跑在 ArkTS 主线程会与
 * net.http 的异步回调互锁死。
 */
#ifndef TVBOX_JS_ENGINE_H
#define TVBOX_JS_ENGINE_H

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <functional>
#include <map>
#include <mutex>
#include <queue>
#include <string>
#include <thread>
#include <vector>

struct JSRuntime;
struct JSContext;

namespace tvbox {

struct EvalResult {
    bool ok = false;
    std::string valueJson;  // 成功：结果值的 JSON 文本
    std::string error;      // 失败：错误信息（含堆栈）
};

class JsEngine {
public:
    static JsEngine &Get();

    void Configure(const std::string &filesDir, const std::string &cacheDir);

    using Sink = std::function<void(const std::string &, const std::string &)>;
    void SetHttpSink(Sink sink);  // sink(id, reqJson)
    void SetLogSink(Sink sink);   // sink(level, msg)

    // 入队执行，立即返回任务 id；结果经 done 回调（在 JS 线程上调用，由调用方转投主线程）
    std::string EvalAsync(const std::string &code, const std::string &filename,
                          std::function<void(const EvalResult &)> done);

    void ResolveHttp(const std::string &id, const std::string &respJson);
    void Interrupt();
    void Reset();  // 销毁并重建 VM（切配置源时清空蜘蛛状态）
    void Shutdown();

    // ---- 供 NAPI 层使用 ----
    const std::string &FilesDir() const { return filesDir_; }
    const std::string &CacheDir() const { return cacheDir_; }
    // 阻塞式取模块源码（http / assets / file 三种 scheme）
    bool FetchModule(const std::string &name, std::string &out);
    // 远程取不到时按文件名回退到内置 js/lib
    bool FetchBundledLib(const std::string &name, std::string &out);
    // JS 线程上执行一次请求，返回响应 JSON
    bool BlockingHttp(const std::string &reqJson, std::string &outJson);
    std::string NextHttpId() { return "h" + std::to_string(++httpSeq_); }

private:
    JsEngine() = default;
    ~JsEngine();
    JsEngine(const JsEngine &) = delete;
    JsEngine &operator=(const JsEngine &) = delete;

    struct Task {
        std::string code;
        std::string filename;
        std::function<void(const EvalResult &)> done;
    };

    struct HttpPending {
        std::mutex mu;
        std::condition_variable cv;
        bool ready = false;
        std::string resp;
    };

    void EnsureWorker();
    void WorkerLoop();
    void EnsureRuntime();
    void DisposeRuntime();
    EvalResult RunScript(const std::string &code, const std::string &filename);
    std::string TakeException();
    void DrainJobs();
    bool PumpTimers();
    void Settle();

    std::string filesDir_;
    std::string cacheDir_;

    std::thread worker_;
    std::mutex taskMu_;
    std::condition_variable taskCv_;
    std::queue<Task> tasks_;
    std::atomic<bool> stop_{false};
    std::atomic<bool> interrupted_{false};
    std::atomic<bool> resetRequested_{false};

    // VM（仅 JS 线程访问）
    JSRuntime *rt_ = nullptr;
    JSContext *ctx_ = nullptr;

    Sink httpSink_;
    Sink logSink_;
    std::mutex sinkMu_;

    std::mutex httpMu_;
    std::map<std::string, HttpPending> httpPending_;
    std::atomic<uint64_t> httpSeq_{0};
};

}  // namespace tvbox

#endif  // TVBOX_JS_ENGINE_H
