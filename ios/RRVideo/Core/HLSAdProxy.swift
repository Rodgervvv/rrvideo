import Foundation
import Network
import Darwin

/// 本机 HLS 广告过滤代理。
///
/// AVPlayer 只认「URL 里的那份清单」，无法在播放中替换分片列表，因此过滤必须在
/// 数据流上做：起播时把上游地址包一层 `http://127.0.0.1:<port>/p/<base64url(上游)>`，
/// 由本机服务去抓真实清单、交给 `AdFilter` 剔除广告块、再把每个分片地址改写成
/// `/s/<base64url(分片)>` 回给播放器。分片请求原样透传（含 Range），
/// 因此拖动进度、续播、切换清晰度都不受影响。
///
/// ## 为什么 iOS 敢用、HarmonyOS 不敢用
/// HarmonyOS 版对 `http://127.0.0.1` 回环媒体源实测必报
/// `CONTAINER_ERR-unsupport container format type`（同一地址关掉代理立刻正常），
/// 因此那边把代理层停用、只留运行时 seek 兜底。iOS 的 AVPlayer 走的是
/// AVFoundation HTTP 流媒体栈，本机回环 HLS 是大量商用 App 的标准做法，没有这个限制。
/// 即便如此，`PlaybackHost` 仍保留兜底 seek：代理这一层任何异常都不能让片子播不了。
///
/// ## ★与 AirPlay 的硬冲突
/// 代理地址是本机回环（127.0.0.1），AirPlay 接收端无法访问 —— 开着回环代理投屏必然失败。
/// `PlaybackHost` 监听 `isExternalPlaybackActive`：投送时切到**局域网模式**（绑所有 IPv4 接口、
/// 清单与分片地址统一用手机 Wi-Fi IP 重写），接收端因此能继续拉流、广告过滤保持生效；
/// 拿不到局域网 IP（未连 Wi-Fi / 路由器 AP 隔离）时自动退回上游直连。
/// 断投屏后换回回环代理续播。（旧的「投屏时关闭广告过滤」开关已删除：它是死代码，
/// 现在由局域网/直连自动降级，不再需要用户干预。）
///
/// ## 端口与生命周期
/// 单例，首个会话按需启动，端口随机（`.any`）并只绑 `127.0.0.1`（不暴露到局域网）。
/// 播放结束不销毁监听 —— 反复起停监听会拖慢下一集起播，监听本身几乎不占资源。
final class HLSAdProxy: @unchecked Sendable {

    static let shared = HLSAdProxy()

    struct Stats: Equatable {
        var playlists = 0
        var filteredPlaylists = 0
        var removedSegments = 0
        var segments = 0
        var lastAbort = ""
        var lastSummary = ""
    }

    /// 上游请求头（UA / Referer / Origin），每次起播由 `PlaybackHost` 覆写。
    private var upstreamHeaders: [String: String] = [:]
    private var listener: NWListener?
    private var port: UInt16 = 0
    private var starting = false
    /// ★2026-11-30 投屏用局域网代理（方案 C）：默认只绑回环；投屏时改绑 0.0.0.0，
    /// 让接收端（Apple TV）能用 `http://<手机局域网IP>:<port>` 拉到**已去广告**的清单。
    private var serveLAN = false
    /// 供清单重写使用的主机前缀（回环 or 局域网 IP）。必须在同一个监听生命周期内恒定，
    /// 否则子清单/分片地址会一半回环一半局域网，接收端必然拉不到。
    private var hostPrefix = "127.0.0.1"
    /// 局域网 IP 缓存（Wi-Fi 切换后由 `refreshLANAddress` 刷新）
    private var lanAddress = ""
    private var stats = Stats()
    private let lock = NSLock()
    private let listenerQueue = DispatchQueue(label: "com.rodger.rrvideo.hls.listener")
    private let session: URLSession

    private init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 25
        configuration.timeoutIntervalForResource = 90
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.httpShouldUsePipelining = true
        session = URLSession(configuration: configuration)
    }

    // MARK: - 对外接口

    var currentPort: UInt16 {
        lock.lock()
        defer { lock.unlock() }
        return port
    }

    var isRunning: Bool { currentPort != 0 }

    func snapshotStats() -> Stats {
        lock.lock()
        defer { lock.unlock() }
        return stats
    }

    func resetStats() {
        lock.lock()
        stats = Stats()
        lock.unlock()
    }

    /// 把上游播放地址包装成本机代理地址。失败返回 nil（调用方应退回直连）。
    /// - parameter lan: true 时监听 0.0.0.0 并返回局域网 IP（供 AirPlay 接收端拉流）；
    ///   拿不到局域网地址就返回 nil，调用方自动退回直连（AP 隔离/蜂窝网络下即如此）。
    func localURL(for remote: String, headers: [String: String], lan: Bool = false) -> String? {
        guard !remote.isEmpty, !remote.hasPrefix("http://127.0.0.1"), !remote.hasPrefix("http://localhost") else {
            return nil
        }
        guard let p = ensureStarted(lan: lan) else { return nil }
        lock.lock()
        upstreamHeaders = headers
        let host = hostPrefix
        lock.unlock()
        return "http://\(host):\(p)/p/\(Self.encode(remote))"
    }

    /// 预先切到局域网模式（投送前调用）。返回 false 表示拿不到局域网地址，调用方应退回直连。
    /// 注意：这里只做准备与地址探测，真正的监听在 `localURL(lan: true)` 里建立。
    func prepareLANMode() -> Bool {
        Self.detectLANAddress().isEmpty ? false : true
    }

    /// 局域网地址是否可用（投送前用它决定走局域网代理还是直连）。
    var lanReady: Bool {
        lock.lock()
        defer { lock.unlock() }
        return serveLAN && !lanAddress.isEmpty && port != 0
    }

    /// 枚举当前 Wi-Fi 的 IPv4 地址。拿不到就返回空串。
    /// 只认 `en0`（iPhone 的 Wi-Fi 接口）：蜂窝（pdp_ip*）与回环都不能给接收端用。
    private static func detectLANAddress() -> String {
        var address = ""
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return "" }
        defer { freeifaddrs(ifaddr) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let iface = ptr.pointee
            guard let addr = iface.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            guard String(cString: iface.ifa_name) == "en0" else { continue }
            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let rc = getnameinfo(addr, socklen_t(addr.pointee.sa_len),
                                 &hostname, socklen_t(hostname.count),
                                 nil, 0, NI_NUMERICHOST)
            guard rc == 0 else { continue }
            let text = String(cString: hostname)
            if !text.isEmpty, text != "0.0.0.0" { address = text }
        }
        return address
    }

    /// 该地址是否是本机代理生成的（回环地址）。
    /// ★AirPlay 接收端（Apple TV 等）访问不到本机 127.0.0.1 —— 带代理地址投屏必然失败，
    /// 投送前必须用 `PlaybackHost.handleExternalPlaybackChanged` 换回上游原始地址。
    static func isProxyURL(_ urlString: String) -> Bool {
        guard let url = URL(string: urlString) else { return false }
        guard let scheme = url.scheme?.lowercased(), scheme == "http" else { return false }
        let host = url.host?.lowercased()
        if host == "127.0.0.1" || host == "localhost" { return true }
        // 局域网代理地址：主机是本机 Wi-Fi IP 且路径是 /p/ 或 /s/。
        shared.lock.lock()
        let lanHost = shared.lanAddress
        shared.lock.unlock()
        guard !lanHost.isEmpty, host == lanHost.lowercased() else { return false }
        let path = url.path
        return path.hasPrefix("/p/") || path.hasPrefix("/s/")
    }

    func stop() {
        lock.lock()
        let l = listener
        listener = nil
        port = 0
        starting = false
        lock.unlock()
        l?.cancel()
    }

    // MARK: - 监听

    private func ensureStarted(lan: Bool = false) -> UInt16? {
        lock.lock()
        // 已有监听且模式一致 → 直接复用。
        if port != 0, serveLAN == lan {
            let p = port
            lock.unlock()
            return p
        }
        // 模式不一致（例如播放中投屏）→ 关掉旧监听重建，否则绑定地址与清单里的主机对不上。
        if port != 0, serveLAN != lan {
            let old = listener
            listener = nil
            port = 0
            lock.unlock()
            old?.cancel()
            lock.lock()
        }
        if starting {
            lock.unlock()
            return nil // 并发起播时让后到的那次走直连，避免等锁
        }
        starting = true
        let wantedLAN = lan
        let detected = lan ? Self.detectLANAddress() : ""
        if lan, detected.isEmpty {
            // 局域网模式但拿不到 IP（AP 隔离预兆/未连 Wi-Fi）→ 直接失败，调用方退回直连。
            starting = false
            lock.unlock()
            return nil
        }
        serveLAN = lan
        lanAddress = detected
        hostPrefix = lan ? detected : "127.0.0.1"
        lock.unlock()

        defer {
            lock.lock()
            starting = false
            lock.unlock()
        }

        do {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            if wantedLAN {
                // 投屏模式：绑所有 IPv4 接口，接收端才能连进来。
                parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.any), port: .any)
            } else {
                // 默认只绑回环：广告代理是进程内私有设施，不该在局域网可见。
                parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
            }
            let l = try NWListener(using: parameters)
            let sem = DispatchSemaphore(value: 0)
            var bound: UInt16 = 0
            l.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    bound = l.port?.rawValue ?? 0
                    sem.signal()
                case .failed, .cancelled:
                    sem.signal()
                default:
                    break
                }
            }
            l.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            l.start(queue: listenerQueue)
            _ = sem.wait(timeout: .now() + 4)
            guard bound != 0 else {
                l.cancel()
                return nil
            }
            lock.lock()
            listener = l
            port = bound
            lock.unlock()
            return bound
        } catch {
            return nil
        }
    }

    // MARK: - 连接处理

    private func accept(_ connection: NWConnection) {
        connection.stateUpdateHandler = { state in
            if case .failed = state { connection.cancel() }
            if case .cancelled = state { connection.cancel() }
        }
        connection.start(queue: listenerQueue)
        readRequest(connection, buffer: Data())
    }

    private func readRequest(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 32 * 1024) { [weak self] chunk, _, isComplete, error in
            guard let self else { return }
            if error != nil {
                connection.cancel()
                return
            }
            var data = buffer
            if let chunk { data.append(chunk) }
            // 请求头结束标记；HLS 客户端只会发 GET / HEAD，没有请求体
            if let range = data.range(of: Data("\r\n\r\n".utf8)) {
                let headData = data[data.startIndex..<range.lowerBound]
                let text = String(decoding: headData, as: UTF8.self)
                self.dispatch(requestText: text, connection: connection)
                return
            }
            if isComplete || data.count > 64 * 1024 {
                connection.cancel()
                return
            }
            self.readRequest(connection, buffer: data)
        }
    }

    private struct Request {
        var method = "GET"
        var path = ""
        var headers: [String: String] = [:]
    }

    private func dispatch(requestText: String, connection: NWConnection) {
        var lines = requestText.components(separatedBy: "\r\n")
        guard let first = lines.first else {
            respond(connection, status: 400, reason: "Bad Request", body: Data())
            return
        }
        let parts = first.split(separator: " ", maxSplits: 2).map(String.init)
        guard parts.count >= 2 else {
            respond(connection, status: 400, reason: "Bad Request", body: Data())
            return
        }
        var req = Request()
        req.method = parts[0].uppercased()
        req.path = parts[1]
        lines.removeFirst()
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[line.startIndex..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if !key.isEmpty { req.headers[key] = value }
        }

        let path = req.path
        guard let slash = path.dropFirst().firstIndex(of: "/") else {
            respond(connection, status: 404, reason: "Not Found", body: Data())
            return
        }
        let kind = String(path[path.index(path.startIndex, offsetBy: 1)..<slash])
        let token = String(path[path.index(after: slash)...])
        guard let target = Self.decode(token) else {
            respond(connection, status: 400, reason: "Bad Request", body: Data())
            return
        }

        switch kind {
        case "p":
            handlePlaylist(target: target, method: req.method, connection: connection)
        case "s":
            handleSegment(target: target, range: req.headers["range"], method: req.method, connection: connection)
        default:
            respond(connection, status: 404, reason: "Not Found", body: Data())
        }
    }

    // MARK: - 清单

    private func handlePlaylist(target: String, method: String, connection: NWConnection) {
        var request = URLRequest(url: URL(string: target) ?? URL(string: "about:blank")!)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 20
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        for (k, v) in originHeaders() { request.setValue(v, forHTTPHeaderField: k) }
        request.setValue("application/vnd.apple.mpegurl, application/x-mpegURL, */*", forHTTPHeaderField: "Accept")

        session.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }
            guard let data, error == nil, let http = response as? HTTPURLResponse else {
                self.respond(connection, status: 502, reason: "Bad Gateway", body: Data())
                return
            }
            guard (200..<300).contains(http.statusCode) else {
                self.respond(connection, status: http.statusCode, reason: "Upstream", body: data)
                return
            }
            let text = TextDecoder.decode(data)
            // 相对地址必须以**最终重定向地址**为基准解析，否则跳转过的源会算出错路径。
            let base = http.url?.absoluteString ?? target
            let result = AdFilter.filter(text, baseUrl: base)
            var out = result.changed ? result.text : text
            out = Self.rewrite(text: out, base: base, isMaster: result.isMaster)

            self.lock.lock()
            self.stats.playlists += 1
            self.stats.lastAbort = result.aborted ? result.abortReason : ""
            self.stats.lastSummary = result.summary
            if result.changed {
                self.stats.filteredPlaylists += 1
                self.stats.removedSegments += result.removedSegments
            }
            self.lock.unlock()

            if method == "HEAD" {
                self.respond(connection, status: 200, reason: "OK", body: nil,
                             contentType: "application/vnd.apple.mpegurl")
                return
            }
            self.respond(connection, status: 200, reason: "OK", body: Data(out.utf8),
                         contentType: "application/vnd.apple.mpegurl")
        }.resume()
    }

    /// 把清单里所有地址改写成代理地址。
    /// - 变体行（主清单）→ `/p/`，仍需过滤；
    /// - 分片行（媒体清单）→ `/s/`，原样透传；
    /// - 标签里的 `URI="..."` —— `.m3u8` 走 `/p/`（独立音轨/字幕轨本身就是清单），
    ///   其余（`EXT-X-KEY` 的密钥、`EXT-X-MAP` 的 init 段）走 `/s/`。
    private static func rewrite(text: String, base: String, isMaster: Bool) -> String {
        var out: [String] = []
        out.reserveCapacity(text.components(separatedBy: "\n").count + 8)
        for rawLine in text.components(separatedBy: "\n") {
            var ln = rawLine
            if ln.hasSuffix("\r") { ln.removeLast() }
            let t = ln.trimmingCharacters(in: .whitespaces)
            if t.isEmpty {
                out.append(ln)
                continue
            }
            if t.hasPrefix("#") {
                out.append(rewriteAttributes(ln, base: base))
                continue
            }
            let abs = AdFilter.resolveUri(t, base: base)
            out.append(localPath(for: abs, playlist: isMaster))
        }
        return out.joined(separator: "\n")
    }

    private static func rewriteAttributes(_ line: String, base: String) -> String {
        guard line.contains("URI=\"") else { return line }
        guard let regex = try? NSRegularExpression(pattern: "URI=\"([^\"]*)\"") else { return line }
        let ns = line as NSString
        var result = line
        // 从后往前替换，避免 range 偏移
        let matches = regex.matches(in: line, range: NSRange(location: 0, length: ns.length))
        for m in matches.reversed() {
            guard m.numberOfRanges > 1 else { continue }
            let uri = ns.substring(with: m.range(at: 1))
            if uri.isEmpty { continue }
            let abs = AdFilter.resolveUri(uri, base: base)
            let isPlaylist = AdFilter.looksHls(abs)
            let replacement = "URI=\"\(localPath(for: abs, playlist: isPlaylist))\""
            if let r = Range(m.range(at: 0), in: result) {
                result.replaceSubrange(r, with: replacement)
            }
        }
        return result
    }

    private static func localPath(for absolute: String, playlist: Bool) -> String {
        // ★主机与端口必须与本次监听的绑定模式一致：投屏时是局域网 IP，本机播放时是回环。
        //   一次加锁取两个值，避免 localPath 持锁后再调 currentPort（NSLock 非递归，会死锁）。
        shared.lock.lock()
        let host = shared.hostPrefix
        let port = shared.port
        shared.lock.unlock()
        return "http://\(host):\(port)/\(playlist ? "p" : "s")/\(encode(absolute))"
    }

    // MARK: - 分片

    private func handleSegment(target: String, range: String?, method: String, connection: NWConnection) {
        guard let url = URL(string: target) else {
            respond(connection, status: 400, reason: "Bad Request", body: Data())
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = method == "HEAD" ? "HEAD" : "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 30
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if let range, !range.isEmpty { request.setValue(range, forHTTPHeaderField: "Range") }
        for (k, v) in originHeaders() where k.lowercased() != "range" {
            request.setValue(v, forHTTPHeaderField: k)
        }

        session.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }
            guard let http = response as? HTTPURLResponse else {
                self.respond(connection, status: 502, reason: "Bad Gateway", body: Data())
                _ = error
                return
            }
            let body = method == "HEAD" ? nil : (data ?? Data())
            let type = http.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream"
            var extra: [String: String] = ["Accept-Ranges": "bytes"]
            if let contentRange = http.value(forHTTPHeaderField: "Content-Range") {
                extra["Content-Range"] = contentRange
            }
            if let cacheControl = http.value(forHTTPHeaderField: "Cache-Control") {
                extra["Cache-Control"] = cacheControl
            }
            if http.statusCode == 206 {
                self.respond(connection, status: 206, reason: "Partial Content", body: body,
                             contentType: type, extraHeaders: extra)
            } else if (200..<300).contains(http.statusCode) {
                self.respond(connection, status: 200, reason: "OK", body: body,
                             contentType: type, extraHeaders: extra)
            } else {
                self.respond(connection, status: http.statusCode, reason: "Upstream", body: body,
                             contentType: type)
            }
            self.lock.lock()
            self.stats.segments += 1
            self.lock.unlock()
        }.resume()
    }

    private func originHeaders() -> [String: String] {
        lock.lock()
        defer { lock.unlock() }
        return upstreamHeaders
    }

    // MARK: - 响应

    private func respond(_ connection: NWConnection, status: Int, reason: String,
                         body: Data?, contentType: String? = nil,
                         extraHeaders: [String: String] = [:]) {
        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        if let contentType { head += "Content-Type: \(contentType)\r\n" }
        head += "Content-Length: \(body?.count ?? 0)\r\n"
        head += "Connection: close\r\n"
        for (k, v) in extraHeaders { head += "\(k): \(v)\r\n" }
        head += "\r\n"
        var payload = Data(head.utf8)
        if let body { payload.append(body) }
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: - base64url

    static func encode(_ text: String) -> String {
        Data(text.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ token: String) -> String? {
        var t = token.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while t.count % 4 != 0 { t += "=" }
        guard let data = Data(base64Encoded: t) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
