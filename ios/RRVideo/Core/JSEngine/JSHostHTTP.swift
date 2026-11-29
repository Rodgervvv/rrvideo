import Foundation
import CommonCrypto

/// JS 侧 `req()` 的宿主实现。
///
/// host.js 的 `req()` 是**同步** API，所以这里用信号量把 URLSession 的异步回调
/// 拉回同步。阻塞只发生在 JS 执行线程（`JSEngine.queue`）上，不会卡主线程 ——
/// 前提是调用方遵守「eval 不在主线程跑」的约定。
///
/// 响应契约（与 HarmonyOS 版一致）：
/// ```json
/// {"ok":true,"status":200,"headers":{...},"body":"<base64>","url":"最终地址"}
/// {"ok":false,"status":0,"headers":{},"body":"","url":"","error":"..."}
/// ```
final class JSHostHTTP: @unchecked Sendable {

    static let shared = JSHostHTTP()

    /// 是否把 JS 日志转发到系统日志（设置页「详细日志」）
    var verbose = false

    private let session: URLSession
    private let sandboxRoot: URL

    /// 当前站点的 UA 与自定义请求头。
    ///
    /// ★为什么放在 Swift 侧而不是往 host.js 注入全局：`host.js` 的 `http()` 只读
    ///   `options.headers`，全仓并不存在 `__siteUA` / `__siteHeaders` 这类符号，
    ///   单纯设全局是无效的（2026-11-29 核证）。而 `host.js` 是外部资产不能改（§5.7），
    ///   所以只能在真正发请求的位置——这里——合并。
    ///   优先级：JS 显式传入的 headers > 站点 header > 默认 UA。
    private var siteHeaders: [String: String] = [:]
    private let siteHeadersLock = NSLock()

    /// JS 每次 eval 前由 JSSpider 设置，eval 结束清空。
    func setSiteContext(headers: [String: String]) {
        siteHeadersLock.lock()
        siteHeaders = headers
        siteHeadersLock.unlock()
    }

    private func currentSiteHeaders() -> [String: String] {
        siteHeadersLock.lock()
        defer { siteHeadersLock.unlock() }
        return siteHeaders
    }

    private init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 45
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        session = URLSession(configuration: configuration)

        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        sandboxRoot = base.appendingPathComponent("RRVideo/jsdata", isDirectory: true)
        try? FileManager.default.createDirectory(at: sandboxRoot, withIntermediateDirectories: true)
        // 底层 JS 脚本会自己设 UA；这里只兜一个默认值，避免被部分站点按空 UA 拦掉
        configuration.httpAdditionalHeaders = nil
    }

    // MARK: - 本地存储路径

    /// JS 侧 `local.*` 的文件路径。只允许落在沙箱目录内（拒绝 `..` 穿越）。
    func sandboxURL(for name: String, createParent: Bool) -> URL? {
        var relative = name
        if relative.hasPrefix("file://") {
            guard let url = URL(string: relative) else { return nil }
            relative = url.path
        }
        if relative.hasPrefix("/") {
            // 绝对路径只在沙箱内放行
            guard relative.hasPrefix(sandboxRoot.path) else { return nil }
            return URL(fileURLWithPath: relative)
        }
        guard !relative.contains("..") else { return nil }
        let url = sandboxRoot.appendingPathComponent(relative)
        if createParent {
            let parent = url.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        return url
    }

    /// QuickJS 的 ES module loader 是同步接口。远程驱动和它引用的 `./lib/*.js`
    /// 都在 JS 队列上阻塞读取，并落到本地缓存，避免每次切源重复下载。
    func moduleSource(urlString: String) -> String? {
        guard let url = URL(string: urlString), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        let directory = sandboxRoot.appendingPathComponent("modules", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let digest = sha256(urlString)
        let cacheURL = directory.appendingPathComponent(digest + ".js")
        let cachedText = try? String(contentsOf: cacheURL, encoding: .utf8)

        if let values = try? cacheURL.resourceValues(forKeys: [.contentModificationDateKey]),
           let modified = values.contentModificationDate,
           Date().timeIntervalSince(modified) < 6 * 3600, let cachedText {
            return cachedText
        }

        let payload: [String: Any] = [
            "url": urlString,
            "method": "GET",
            "headers": ["Accept": "application/javascript, text/javascript, */*"],
            "timeout": 20000,
        ]
        guard let requestData = try? JSONSerialization.data(withJSONObject: payload),
              let requestJSON = String(data: requestData, encoding: .utf8),
              let responseData = perform(requestJSON).data(using: .utf8),
              let response = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any],
              response["ok"] as? Bool == true,
              let body = response["body"] as? String,
              let bytes = Data(base64Encoded: body) else {
            return cachedText
        }
        let text = TextDecoder.decode(bytes)
        if !text.isEmpty {
            try? bytes.write(to: cacheURL, options: .atomic)
        }
        return text
    }

    // MARK: - 执行请求

    func perform(_ requestJSON: String) -> String {
        guard let data = requestJSON.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let urlString = object["url"] as? String,
              let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return Self.failure("无效的请求地址", url: "")
        }
        let method = (object["method"] as? String)?.uppercased() ?? "GET"
        let timeout = (object["timeout"] as? Double ?? 15000) / 1000
        let headers = object["headers"] as? [String: String] ?? [:]

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = max(5, min(60, timeout))
        request.cachePolicy = .reloadIgnoringLocalCacheData
        // 站点级 header 先铺底，JS 显式传入的覆盖它（JS 更了解这次请求要什么）。
        for (key, value) in currentSiteHeaders() where headers[key] == nil {
            request.setValue(value, forHTTPHeaderField: key)
        }
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        if request.value(forHTTPHeaderField: "User-Agent") == nil {
            request.setValue(NetworkClient.defaultUA, forHTTPHeaderField: "User-Agent")
        }
        // 让响应体是原始字节：JS 侧自己决定 UTF-8 / GBK 解码
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if let body = object["body"] as? String, !body.isEmpty {
            request.httpBody = body.data(using: .utf8)
            if request.value(forHTTPHeaderField: "Content-Type") == nil {
                request.setValue("application/x-www-form-urlencoded; charset=UTF-8",
                                 forHTTPHeaderField: "Content-Type")
            }
        }

        var responseData: Data?
        var responseStatus = 0
        var responseHeaders: [String: String] = [:]
        var finalURL = urlString
        var failure: String?

        let semaphore = DispatchSemaphore(value: 0)
        let task = session.dataTask(with: request) { data, response, error in
            if let error {
                failure = error.localizedDescription
            } else if let http = response as? HTTPURLResponse {
                responseStatus = http.statusCode
                for (key, value) in http.allHeaderFields {
                    responseHeaders["\(key)"] = "\(value)"
                }
                responseData = data
                if let resolved = http.url?.absoluteString { finalURL = resolved }
            } else {
                responseData = data
                responseStatus = 200
            }
            semaphore.signal()
        }
        task.resume()
        // 兜底超时：URLSession 自己也会超时，这里防它偶发不回调
        if semaphore.wait(timeout: .now() + request.timeoutInterval + 10) == .timedOut {
            task.cancel()
            return Self.failure("请求超时", url: urlString)
        }
        if let failure {
            return Self.failure(failure, url: urlString)
        }
        let body = (responseData ?? Data()).base64EncodedString()
        let payload: [String: Any] = [
            "ok": (200..<400).contains(responseStatus),
            "status": responseStatus,
            "headers": responseHeaders,
            "body": body,
            "url": finalURL,
        ]
        guard let encoded = try? JSONSerialization.data(withJSONObject: payload),
              let text = String(data: encoded, encoding: .utf8) else {
            return Self.failure("响应编码失败", url: urlString)
        }
        return text
    }

    private func sha256(_ text: String) -> String {
        guard let data = text.data(using: .utf8) else { return "" }
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        data.withUnsafeBytes { bytes in
            _ = CC_SHA256(bytes.baseAddress, CC_LONG(data.count), &digest)
        }
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func failure(_ message: String, url: String) -> String {
        let payload: [String: Any] = [
            "ok": false,
            "status": 0,
            "headers": [String: String](),
            "body": "",
            "url": url,
            "error": message,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let text = String(data: data, encoding: .utf8) else {
            return "{\"ok\":false,\"status\":0,\"body\":\"\",\"url\":\"\",\"headers\":{},\"error\":\"failed\"}"
        }
        return text
    }
}
