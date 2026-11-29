import Foundation

/// QuickJS 运行时（type3 JS 源的执行环境）。
///
/// 分工：C 侧（`rr_qjs.c`）只做「执行 + 六个原语」，业务全部回到 Swift ——
/// 这样 JS 引擎两侧行为一致，也便于在宿主侧复用现成的网络/缓存实现。
///
/// ## 线程模型
/// 引擎**不是线程安全的**，固定由 `JSEngine.queue`（串行）独占。
/// `__nativeReq` 是同步阻塞调用（host.js 的 `req()` 就是同步 API），
/// 阻塞发生在 JS 线程上，因此绝不能从主线程调 `eval`。
/// 网络请求本身用信号量等待 URLSession 的异步回调，主线程不受影响。
final class JSEngine: @unchecked Sendable {

    struct EvalResult: Sendable {
        var ok: Bool
        var value: String
        var error: String
        var elapsedMs: Int
    }

    static let shared = JSEngine()

    private static let queue = DispatchQueue(label: "com.rodger.rrvideo.jsengine")
    private static let engineTag = "rrvideo.jsengine"

    private var handle: UnsafeMutableRawPointer?
    private var installed = false
    /// JS 侧拿到的「本地存储」根目录（`local.*` 写文件用）
    private let sandbox: URL

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        sandbox = base.appendingPathComponent("RRVideo/jsdata", isDirectory: true)
        try? FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
    }

    // MARK: - 自检

    /// 引擎自检：跑一段真实脚本，覆盖字符串/JSON/正则/定时器/模块外的基本能力。
    /// 诊断页的「QuickJS 引擎自检」调它。
    func selfTest() -> EvalResult {
        Self.queue.sync {
            guard ensureReady() else {
                return EvalResult(ok: false, value: "", error: "引擎初始化失败", elapsedMs: 0)
            }
            let script = """
            (function () {
              var out = {};
              out.engine = 'quickjs';
              out.jsonRoundTrip = JSON.parse(JSON.stringify({a: [1, 2, 3]})).a.length === 3;
              out.regex = /(\\d{4})-(\\d{2})/.exec('2026-11-23')[1] === '2026';
              out.joinUrl = globalThis.joinUrl('https://a.com/x/y.m3u8', '../z.ts') === 'https://a.com/z.ts';
              out.base64 = globalThis.btoa('rr') === 'cnI=';
              out.hasPdfh = typeof globalThis.pdfh === 'function';
              out.timerPumped = 0;
              setTimeout(function () { globalThis.__selfTestTimer = 1; }, 0);
              out.version = typeof __nativeTimeMs === 'function' ? 'ok' : 'missing';
              return JSON.stringify(out);
            })()
            """
            return evalLocked(script, filename: "<selftest>", timeoutMs: 5000)
        }
    }

    // MARK: - 执行

    /// 在串行队列上执行脚本。**不要从主线程直接调用**重活版本（`evalAsync` 已包好）。
    func eval(_ code: String, filename: String, timeoutMs: Int) -> EvalResult {
        Self.queue.sync {
            guard ensureReady() else {
                return EvalResult(ok: false, value: "", error: "引擎初始化失败", elapsedMs: 0)
            }
            return evalLocked(code, filename: filename, timeoutMs: timeoutMs)
        }
    }

    /// 从任意线程安全地执行（内部切到 JS 队列，完成后回主线程回调）。
    func evalAsync(_ code: String, filename: String, timeoutMs: Int,
                   completion: @escaping @Sendable (EvalResult) -> Void) {
        Self.queue.async { [weak self] in
            guard let self else { return }
            let result: EvalResult
            if self.ensureReady() {
                result = self.evalLocked(code, filename: filename, timeoutMs: timeoutMs)
            } else {
                result = EvalResult(ok: false, value: "", error: "引擎初始化失败", elapsedMs: 0)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// 丢弃引擎（换源/退出时释放内存）。
    func shutdown() {
        Self.queue.sync {
            if let handle {
                rr_qjs_destroy(handle)
                self.handle = nil
            }
        }
    }

    // MARK: - 内部

    private func ensureReady() -> Bool {
        if handle != nil { return true }
        if !installed {
            rr_qjs_set_host(jsHostHTTP, jsHostLog, jsHostRead, jsHostWrite, jsHostExists, jsHostNow)
            installed = true
        }
        guard let hostJS = JSResources.hostScript() else { return false }
        // ★files_dir 必须在求值 host.js 之前交到 C 层（host.js 的 IIFE 里就要读它）。
        handle = hostJS.withCString { hostPtr in
            sandbox.path.withCString { pathPtr in
                rr_qjs_create(hostPtr, pathPtr)
            }
        }
        return handle != nil
    }

    private func evalLocked(_ code: String, filename: String, timeoutMs: Int) -> EvalResult {
        guard let handle else {
            return EvalResult(ok: false, value: "", error: "引擎未就绪", elapsedMs: 0)
        }
        let raw = code.withCString { codePtr in
            filename.withCString { namePtr in
                rr_qjs_eval(handle, codePtr, namePtr, Int32(timeoutMs))
            }
        }
        guard let raw else {
            return EvalResult(ok: false, value: "", error: "无返回", elapsedMs: 0)
        }
        defer { rr_qjs_free(raw) }
        let text = String(cString: raw)
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return EvalResult(ok: false, value: "", error: "结果解析失败", elapsedMs: 0)
        }
        return EvalResult(ok: object["ok"] as? Bool ?? false,
                          value: object["value"] as? String ?? "",
                          error: object["error"] as? String ?? "",
                          elapsedMs: object["ms"] as? Int ?? 0)
    }
}

// MARK: - JS 资源

enum JSResources {
    /// 把 `assets://js/lib/cat.js` 这类虚拟路径映射到随包文件（`js` 目录以 folder 引用随包，
    /// 因此 `js/lib/cat.js` 在 bundle 里仍是 `js/lib/cat.js`）。
    /// 找不到返回 nil —— 调用方（C 侧模块加载器）会转成明确的 JS 错误。
    static func localizedPath(for path: String) -> URL? {
        var relative = path
        if relative.hasPrefix("file://") { return URL(string: relative) }
        if relative.hasPrefix("assets://") {
            relative = String(relative.dropFirst("assets://".count))
        }
        relative = relative.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        // 只允许 js/ 目录下的资源，避免脚本读到任意随包文件
        guard relative.hasPrefix("js/") else { return nil }
        let inner = String(relative.dropFirst(3))
        let directory = (inner as NSString).deletingLastPathComponent
        let file = (inner as NSString).lastPathComponent
        let name = (file as NSString).deletingPathExtension
        let ext = (file as NSString).pathExtension
        guard !name.isEmpty else { return nil }
        let subdirectory = directory.isEmpty ? "js" : "js/\(directory)"
        return Bundle.main.url(forResource: name, withExtension: ext.isEmpty ? "js" : ext,
                               subdirectory: subdirectory)
    }

    static func hostScript() -> String? {
        guard let url = Bundle.main.url(forResource: "host", withExtension: "js", subdirectory: "js")
            ?? Bundle.main.url(forResource: "host", withExtension: "js") else {
            return nil
        }
        return try? String(contentsOf: url, encoding: .utf8)
    }
}

// MARK: - C 回调（无捕获，才能取到 C 函数指针）

private func jsHostLog(_ level: Int32, _ message: UnsafePointer<CChar>?) {
    guard let message else { return }
    let text = String(cString: message)
    guard JSHostHTTP.shared.verbose else { return }
    NSLog("[JS][\(level)] %@", text)
}

private func jsHostNow() -> Double {
    // 与 Date.now() 语义一致：毫秒时间戳
    Date().timeIntervalSince1970 * 1000
}

private func jsHostHTTP(_ request: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>? {
    guard let request else { return nil }
    let json = String(cString: request)
    let response = JSHostHTTP.shared.perform(json)
    return strdup(response)
}

private func jsHostRead(_ path: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>? {
    guard let path else { return nil }
    let name = String(cString: path)
    if name.hasPrefix("http://") || name.hasPrefix("https://") {
        guard let text = JSHostHTTP.shared.moduleSource(urlString: name) else { return nil }
        return strdup(text)
    }
    if let url = JSResources.localizedPath(for: name), let text = try? String(contentsOf: url, encoding: .utf8) {
        return strdup(text)
    }
    guard let url = JSHostHTTP.shared.sandboxURL(for: name, createParent: false),
          let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
    return strdup(text)
}

private func jsHostWrite(_ path: UnsafePointer<CChar>?, _ text: UnsafePointer<CChar>?) -> Int32 {
    guard let path, let text else { return 0 }
    let name = String(cString: path)
    guard let url = JSHostHTTP.shared.sandboxURL(for: name, createParent: true) else { return 0 }
    do {
        try String(cString: text).write(to: url, atomically: true, encoding: .utf8)
        return 1
    } catch {
        return 0
    }
}

private func jsHostExists(_ path: UnsafePointer<CChar>?) -> Int32 {
    guard let path else { return 0 }
    let name = String(cString: path)
    if JSResources.localizedPath(for: name) != nil { return 1 }
    guard let url = JSHostHTTP.shared.sandboxURL(for: name, createParent: false) else { return 0 }
    return FileManager.default.fileExists(atPath: url.path) ? 1 : 0
}
