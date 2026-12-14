import Foundation
import CommonCrypto
import CoreFoundation

struct HTTPResult: Sendable {
    var data: Data
    var status: Int
    var headers: [String: String]
    var finalURL: URL?

    var text: String {
        TextDecoder.decode(data)
    }

    var mimeType: String {
        headers.first { $0.key.lowercased() == "content-type" }?.value.lowercased() ?? ""
    }
}

enum TextDecoder {
    static func decode(_ data: Data) -> String {
        if let text = String(data: data, encoding: .utf8) {
            let replacedCount = text.replacingOccurrences(of: "\u{FFFD}", with: "").count
            let badCount = max(0, text.count - replacedCount)
            if badCount == 0 || badCount * 20 < max(1, text.count) {
                return text
            }
        }
        let gb = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        if let text = String(data: data, encoding: String.Encoding(rawValue: gb)) {
            return text
        }
        return String(data: data, encoding: .utf8) ?? ""
    }
}

final class NetworkClient: @unchecked Sendable {
    static let shared = NetworkClient()

    static let defaultUA = "Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36 RRVideo-iOS/1.0"

    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 35
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        session = URLSession(configuration: configuration)
    }

    func send(_ method: String, urlString: String, headers: [String: String] = [:],
              body: Data? = nil, timeout: TimeInterval = 20) async throws -> HTTPResult {
        // 收起搜索、找够来源或退出详情后，不再给已取消的任务创建请求（包括旧接口回退）。
        try Task.checkCancellation()
        guard let url = URL(string: urlString), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw RRVideoError.invalidURL(urlString)
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(Self.defaultUA, forHTTPHeaderField: "User-Agent")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        request.httpBody = body

        do {
            let (data, response) = try await session.data(for: request)
            let http = response as? HTTPURLResponse
            var mapped: [String: String] = [:]
            for (key, value) in http?.allHeaderFields ?? [:] {
                mapped["\(key)"] = "\(value)"
            }
            return HTTPResult(data: data, status: http?.statusCode ?? 0,
                              headers: mapped, finalURL: response.url)
        } catch let error as URLError {
            // ★保留 URLError.Code：健康层要区分「超时」（源慢）与「DNS/TLS」（源不可达），
            //   用一句 localizedDescription 没法归因。
            throw RRVideoError.transport(error.code.rawValue, error.localizedDescription)
        } catch {
            throw RRVideoError.transport(Int(NSURLErrorUnknown), error.localizedDescription)
        }
    }

    func fetchText(urlString: String, site: Site? = nil, timeout: TimeInterval? = nil) async throws -> String {
        let result = try await send("GET", urlString: urlString,
                                    headers: headers(for: site),
                                    timeout: timeout ?? browseTimeout(site))
        try validate(result)
        return result.text
    }

    func headers(for site: Site?) -> [String: String] {
        var headers = ["Accept": "application/json, text/plain, */*"]
        if let ua = site?.ua, !ua.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            headers["User-Agent"] = ua
        }
        return headers
    }

    func browseTimeout(_ site: Site?) -> TimeInterval {
        guard let ms = site?.timeoutMs, ms > 0 else { return 20 }
        return max(8, min(35, TimeInterval(ms) / 1000))
    }

    func validate(_ result: HTTPResult) throws {
        guard (200..<300).contains(result.status) else {
            let detail: String
            if let object = try? JSONCleaner.object(from: result.text) {
                detail = object.string("error", String(result.text.prefix(160)))
            } else {
                detail = String(result.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
            }
            throw RRVideoError.http(result.status, detail)
        }
        guard !result.data.isEmpty else { throw RRVideoError.emptyResponse }
    }
}

enum ConfigParser {
    /// 把配置正文还原成「能被 JSONCleaner 直接解析的文本」。
    ///
    /// ★解码顺序是固定的，且**明文优先**（2026-11-29 修）：
    ///   旧实现看到 `-----` 就判 AES，于是像 `ok` 这种「首行 // 注释 + 正文里出现 -----」
    ///   的正常 JSON 被当成加密配置，报「配置地址缺少 key= 参数」，整仓 66 个可播源全丢。
    ///   现在的顺序：剥 BOM / 前导注释 → 明文 JSON（含根数组）→ 严格 Base64
    ///   → FongMi 专有围栏 → **最后才** AES（必须同时有 key= 且密文形态成立）。
    static func reveal(_ source: String, configURL: String = "") throws -> String {
        var text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        text = strippingLeadingNoise(text)
        if text.hasPrefix("{") || text.hasPrefix("[") {
            return text
        }

        // 严格 Base64：只认 base64 字母表、长度 %4 == 0。
        // 旧实现用 .ignoreUnknownCharacters，汉字注释会被当成「合法但坏」的输入。
        let compact = text.components(separatedBy: .whitespacesAndNewlines).joined()
        if isStrictBase64(compact),
           let data = Data(base64Encoded: compact),
           let decoded = String(data: data, encoding: .utf8) {
            let trimmed = strippingLeadingNoise(decoded.trimmingCharacters(in: .whitespacesAndNewlines))
            if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
                return trimmed
            }
        }

        // FongMi 的两种专有围栏：`[A-Za-z0-9]{8}**<base64>` 前缀，
        // 以及 `2423`/`2324` 开头的十六进制 CBC（key 与 iv 藏在密文里）。
        if let plain = fongmiUnwrap(text), !plain.isEmpty {
            return plain
        }

        // 最后才 AES：必须同时满足「地址带 key=」与「去掉 ----- 与空白后是像样的密文」。
        if text.contains("-----"), let key = keyParameter(configURL), !key.isEmpty {
            let cipherText = text.replacingOccurrences(of: "-----", with: "")
                .components(separatedBy: .whitespacesAndNewlines).joined()
            guard let cipher = Data(base64Encoded: cipherText, options: [.ignoreUnknownCharacters]),
                  let plain = aesECBDecrypt(cipher, key: Data(key.utf8)),
                  let json = String(data: plain, encoding: .utf8) else {
                throw RRVideoError.unsupported("AES 解密失败，请确认配置地址中的 key= 参数正确")
            }
            let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("{") || trimmed.hasPrefix("[") else {
                throw RRVideoError.unsupported("AES 解密结果不是有效 JSON")
            }
            return trimmed
        }

        // 到这里还没解出 JSON：如果正文里确实有 ----- 围栏，说明加密但没给 key，
        // 给出「缺 key」而不是让它后面报笼统的「JSON 根节点不是对象」。
        if text.contains("-----"), hasEnvelopeShape(text) {
            throw RRVideoError.unsupported("该配置已加密，但配置地址缺少 key= 参数")
        }
        return text
    }

    /// 剥掉 JSON 之前的注释行与 BOM 残余：
    /// `//以下内容为互联网收集，只为自用。` 这类首行注释，以及 `#` 开头的行。
    /// 只剥「连续的前导行」，一旦看到 JSON 起始符就停 —— 不能碰正文里的字符串。
    static func strippingLeadingNoise(_ text: String) -> String {
        var lines = text.components(separatedBy: .newlines)
        while let first = lines.first {
            let trimmed = first.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                lines.removeFirst()
                continue
            }
            if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
                // 找到 JSON 起点，但这一行可能是 `{   "sites": [` 之类，保留原样。
                lines[0] = trimmed
                return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if trimmed.hasPrefix("//") || trimmed.hasPrefix("#") {
                lines.removeFirst()
                continue
            }
            break
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isStrictBase64(_ text: String) -> Bool {
        guard !text.isEmpty, text.count % 4 == 0 else { return false }
        let allowed = CharacterSet(charactersIn:
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=")
        return text.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    /// 判断一段文本「是不是信封形态的密文」：去掉 ----- 与空白后是一长串 Base64。
    /// 用来区分「真的是加密配置」与「正文里恰好出现 ----- 的普通 JSON」。
    static func hasEnvelopeShape(_ text: String) -> Bool {
        let body = text.replacingOccurrences(of: "-----", with: "")
            .components(separatedBy: .whitespacesAndNewlines).joined()
        guard body.count >= 64, isStrictBase64(body) else { return false }
        // 真密文解出来不会是 JSON；能解出 JSON 的就不算信封。
        if let data = Data(base64Encoded: body),
           let decoded = String(data: data, encoding: .utf8) {
            let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") { return false }
        }
        return true
    }

    /// FongMi 的两种专有围栏：
    ///  1) `[A-Za-z0-9]{8}**<base64>` —— 前 8 位是随机前缀，其后才是正文；
    ///  2) `2423` / `2324` 开头的十六进制 CBC —— key 与 iv 藏在明文串里（`$#key#` 与末 13 位）。
    /// 解不出来就返回 nil，交给后面的 AES 分支。
    static func fongmiUnwrap(_ text: String) -> String? {
        let compact = text.components(separatedBy: .whitespacesAndNewlines).joined()
        // 形态 1：8 位前缀 + **
        if let range = compact.range(of: "**") {
            let prefix = compact[compact.startIndex..<range.lowerBound]
            if prefix.count >= 8, prefix.count <= 16,
               prefix.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) }) {
                let body = String(compact[range.upperBound...])
                if let data = Data(base64Encoded: body, options: [.ignoreUnknownCharacters]),
                   let decoded = String(data: data, encoding: .utf8) {
                    let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") { return trimmed }
                }
            }
        }
        // 形态 2：十六进制 CBC。只在整段都是十六进制时尝试，避免误伤普通文本。
        if compact.hasPrefix("2423") || compact.hasPrefix("2324") {
            if let plain = fongmiCBC(compact) { return plain }
        }
        return nil
    }

    /// 复刻 FongMi `Decoder.cbc()`：
    ///   1) 先把整段 hex 解成字节再转 UTF-8 文本（称 `decode`），key 与 iv 藏在**这段文本**里；
    ///   2) key = `decode` 里 `$#` 与 `#$` 之间的片段，iv = `decode` 末尾 13 个字符，两者都右补 0 到 16 位；
    ///   3) 密文 = **原始 hex** 从 `2324` 之后第 4 位开始、去掉末尾 26 个十六进制字符；
    ///   4) AES-CBC 解出 JSON。
    private static func fongmiCBC(_ hex: String) -> String? {
        guard hex.count > 64,
              // hex 必须全是十六进制字符，否则 hex2byte 会得到垃圾。
              hex.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "0123456789abcdefABCDEF").contains($0) })
        else { return nil }
        guard let raw = bytesFromHex(hex),
              let decoded = String(data: raw, encoding: .utf8) else { return nil }
        let lowered = decoded.lowercased()
        guard let keyStart = lowered.range(of: "$#"),
              let keyEnd = lowered.range(of: "#$", range: keyStart.upperBound..<lowered.endIndex),
              lowered.count >= 13 else { return nil }
        var key = String(lowered[keyStart.upperBound..<keyEnd.lowerBound])
        var iv = String(lowered.suffix(13))
        let pad = "0000000000000000"
        if key.count < 16 { key += String(pad.prefix(16 - key.count)) }
        if iv.count < 16 { iv += String(pad.prefix(16 - iv.count)) }

        // 密文段在**原始 hex** 上截取：从 2324 之后 4 位起，末尾去掉 26 个 hex 字符。
        let lower = hex.lowercased()
        guard let marker = lower.range(of: "2324") else { return nil }
        let start = lower.index(marker.upperBound, offsetBy: 4, limitedBy: lower.endIndex) ?? marker.upperBound
        let end = lower.index(lower.endIndex, offsetBy: -26, limitedBy: start) ?? start
        guard start < end, let cipher = bytesFromHex(String(lower[start..<end])) else { return nil }

        guard let plain = aesCBCDecrypt(cipher, key: Data(key.utf8), iv: Data(iv.utf8)),
              let json = String(data: plain, encoding: .utf8) else { return nil }
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("{") || trimmed.hasPrefix("[") ? trimmed : nil
    }

    private static func bytesFromHex(_ hex: String) -> Data? {
        guard hex.count % 2 == 0 else { return nil }
        var data = Data(capacity: hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        return data
    }

    private static func aesCBCDecrypt(_ cipher: Data, key: Data, iv: Data) -> Data? {
        guard [16, 24, 32].contains(key.count), iv.count == 16, !cipher.isEmpty else { return nil }
        let bufferSize = cipher.count + kCCBlockSizeAES128
        var output = Data(count: bufferSize)
        var moved = 0
        let status = output.withUnsafeMutableBytes { outBytes -> CCCryptorStatus in
            guard let outBase = outBytes.baseAddress else { return CCCryptorStatus(kCCMemoryFailure) }
            return cipher.withUnsafeBytes { inBytes -> CCCryptorStatus in
                guard let inBase = inBytes.baseAddress else { return CCCryptorStatus(kCCMemoryFailure) }
                return key.withUnsafeBytes { keyBytes -> CCCryptorStatus in
                    guard let keyBase = keyBytes.baseAddress else { return CCCryptorStatus(kCCMemoryFailure) }
                    return iv.withUnsafeBytes { ivBytes -> CCCryptorStatus in
                        guard let ivBase = ivBytes.baseAddress else { return CCCryptorStatus(kCCMemoryFailure) }
                        return CCCrypt(CCOperation(kCCDecrypt),
                                       CCAlgorithm(kCCAlgorithmAES),
                                       CCOptions(kCCOptionPKCS7Padding),
                                       keyBase, key.count, ivBase,
                                       inBase, cipher.count,
                                       outBase, bufferSize, &moved)
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return output.prefix(moved)
    }

    static func keyParameter(_ url: String) -> String? {
        guard let components = URLComponents(string: url) else { return nil }
        return components.queryItems?.first(where: { $0.name == "key" })?.value
    }

    private static func aesECBDecrypt(_ cipher: Data, key: Data) -> Data? {
        let keyLength = key.count
        guard [16, 24, 32].contains(keyLength), !cipher.isEmpty else { return nil }
        let bufferSize = cipher.count + kCCBlockSizeAES128
        var output = Data(count: bufferSize)
        var moved = 0
        let status = output.withUnsafeMutableBytes { outBytes -> CCCryptorStatus in
            guard let outBase = outBytes.baseAddress else { return CCCryptorStatus(kCCMemoryFailure) }
            return cipher.withUnsafeBytes { inBytes -> CCCryptorStatus in
                guard let inBase = inBytes.baseAddress else { return CCCryptorStatus(kCCMemoryFailure) }
                return key.withUnsafeBytes { keyBytes -> CCCryptorStatus in
                    guard let keyBase = keyBytes.baseAddress else { return CCCryptorStatus(kCCMemoryFailure) }
                    return CCCrypt(CCOperation(kCCDecrypt),
                                   CCAlgorithm(kCCAlgorithmAES),
                                   CCOptions(kCCOptionECBMode | kCCOptionPKCS7Padding),
                                   keyBase, keyLength, nil,
                                   inBase, cipher.count,
                                   outBase, bufferSize, &moved)
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return output.prefix(moved)
    }

    /// 解析 TVBox 多仓容器；非多仓返回 nil。
    ///
    /// 认三种形态（2026-11-29 补，对齐鸿蒙 `MultiRepoParser`）：
    ///   1) `{"urls":[{"name","url"}]}` —— 影视仓 / FongMi 常见
    ///   2) `{"storeHouse":[{"sourceName","sourceUrl"}]}` —— 目标源 tvyuan 用的就是这种
    ///   3) 顶层数组 `[{"sourceName","sourceUrl"}]`
    static func extractRepos(_ source: String, baseURL: String = "") throws -> [ConfigRepo]? {
        let revealed = try reveal(source, configURL: baseURL)
        // 顶层数组：JSONCleaner.object 只接受对象，这里先单独处理。
        if let array = try? JSONCleaner.array(from: revealed) {
            let repos = parseRepoEntries(array, baseURL: baseURL)
            return repos.isEmpty ? nil : repos
        }
        let root = try JSONCleaner.object(from: revealed)
        if let repos = root["urls"] as? [[String: Any]], !repos.isEmpty {
            let parsed = parseRepoEntries(repos, baseURL: baseURL)
            return parsed.isEmpty ? nil : parsed
        }
        if let house = root["storeHouse"] as? [[String: Any]], !house.isEmpty {
            let parsed = parseRepoEntries(house, baseURL: baseURL)
            return parsed.isEmpty ? nil : parsed
        }
        return nil
    }

    /// 从一组仓库对象里抽出 `[ConfigRepo]`。同时兼容 `name/url` 与 `sourceName/sourceUrl`。
    private static func parseRepoEntries(_ entries: [[String: Any]], baseURL: String) -> [ConfigRepo] {
        entries.compactMap { object in
            let rawURL = object.string("url", object.string("sourceUrl"))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawURL.isEmpty else { return nil }
            var name = object.string("name", object.string("sourceName"))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty { name = URL(string: rawURL)?.host ?? "仓库" }
            return ConfigRepo(name: name, url: resolveAPI(rawURL, baseURL: baseURL))
        }
    }

    static func parse(_ source: String, configName: String = "", baseURL: String = "") throws -> ParsedConfig {
        let revealed = try reveal(source, configURL: baseURL)
        let root = try JSONCleaner.object(from: revealed)
        let hasRepos = (root["urls"] as? [[String: Any]])?.isEmpty == false
            || (root["storeHouse"] as? [[String: Any]])?.isEmpty == false
        if hasRepos, (root["sites"] as? [[String: Any]])?.isEmpty ?? true {
            throw RRVideoError.unsupported("这是 TVBox 多仓入口，请重新添加并选择其中一个仓库")
        }
        var result: [Site] = []
        let spiderURL = resolveSpider(root.string("spider"), baseURL: baseURL)
        // ★type3 的相对驱动基准必须是**配置自身地址**，不是 spider 的地址（2026-11-29 实测）：
        //   目标源 75 个 `./lib/drpy2.min.js` 按配置地址命中 71 个，按 spider 地址命中 0 个。
        //   spider 只承载「顶层模块」与 api 缺省，不能拿来 join 站点 api。
        let type3Base = baseURL.isEmpty ? spiderURL : baseURL
        if let rawSites = root["sites"] as? [[String: Any]] {
            for (index, object) in rawSites.enumerated() {
                let rawType = object.int("type", -1)
                // ★不再静默丢弃 type2/type4/未知：它们要进 Site 并带能力原因，
                //   否则导入摘要里「导入成功」与「实际可用」对不上（LOS 76 个 type4 会凭空消失）。
                guard rawType >= 0 else { continue }
                let rawAPI = object.string("api").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rawAPI.isEmpty else { continue }
                let key = object.string("key", "site_\(index)")
                let name = object.string("name", key.isEmpty ? "site_\(index)" : key)
                var site = Site()
                site.key = key.isEmpty ? "site_\(index)" : key
                site.name = name.isEmpty ? site.key : name
                site.type = rawType
                site.searchable = object.boolInt("searchable", true)
                // ★timeout 在 TVBox 生态里是**秒**（FongMi: SECONDS.toMillis(max(timeout,1))）。
                //   旧实现原样存进 timeoutMs，于是 10 被当成 10ms、再被 max(8s) 夹到 8s。
                let rawTimeout = object.int("timeout", 0)
                site.timeoutMs = rawTimeout > 0 ? rawTimeout * 1000 : 0
                site.ua = object.string("ua")
                site.extras = extras(from: object, rawType: rawType)
                if rawType == 3 {
                    configureJSSite(site: &site, rawAPI: rawAPI, baseURL: type3Base, object: object)
                } else if rawType == 0 || rawType == 1 || rawType == 4 {
                    // ★type4 修复（2026-11-30）：TVBox 配置里 type4 多数只是普通 CMS 接口（老式 json），
                    //   之前一刀切判不可运行 + 错误显示「Emby 凭据」，现在按 type0/1 同路径解析 http 地址。
                    //   protocolClass 保留 cmsJSONLegacy 用于标识来源。
                    let api = resolveAPI(rawAPI, baseURL: baseURL)
                    guard api.hasPrefix("http://") || api.hasPrefix("https://") else {
                        site.api = rawAPI
                        site.runnable = false
                        site.unsupported = rawType == 4
                            ? "type4 源的接口地址无法解析"
                            : "当前版本不支持该接口类型（type \(rawType)）"
                        continue
                    }
                    site.api = api
                    site.runnable = true
                } else {
                    // type2 / 未知：保留条目，但**不可运行**。
                    site.api = rawAPI
                    site.runnable = false
                    site.unsupported = "当前版本不支持该接口类型（type \(rawType)）"
                }
                result.append(site)
            }
        }
        if result.isEmpty {
            throw RRVideoError.parse("配置中没有可导入的 type 0/1/3 源")
        }
        var parseRules: [ParseRule] = []
        for (index, object) in (root["parses"] as? [[String: Any]] ?? []).enumerated() {
            let url = resolveAPI(object.string("url").trimmingCharacters(in: .whitespacesAndNewlines),
                                 baseURL: baseURL)
            guard !url.isEmpty else { continue }
            let name = object.string("name", "parse_\(index)")
            parseRules.append(ParseRule(name: name, type: object.int("type", 1), url: url))
        }
        let fallbackName = root.string("name", configName)
        return ParsedConfig(sites: result,
                            configName: fallbackName.isEmpty ? "TVBox 配置" : fallbackName,
                            parseRules: parseRules)
    }

    private static func configureJSSite(site: inout Site, rawAPI: String, baseURL: String,
                                        object: [String: Any]) {
        site.api = rawAPI
        site.base = baseURL
        // ★ext 的基准同样是配置地址（type3Base），不是 spider。见 parse() 里的注释。
        site.ext = resolveJSExt(object["ext"], baseURL: baseURL)

        var driver = rawAPI.trimmingCharacters(in: .whitespacesAndNewlines)
        if let marker = driver.range(of: ";md5;") {
            driver = String(driver[..<marker.lowerBound])
        }
        guard driver.lowercased().contains(".js"), !driver.contains(" ") else {
            site.runnable = false
            if rawAPI.hasPrefix("csp_") {
                site.unsupported = "该源由 Java 类实现（需 JAR/dex），iOS 版无法运行"
                site.extras?.protocolClass = "cspJava"
            } else if rawAPI.lowercased().hasPrefix("py_") {
                site.unsupported = "该源由 Python 脚本实现，iOS 版无法运行"
                site.extras?.protocolClass = "python"
            } else {
                site.unsupported = "无法识别的 JS 源类型（api 不是 .js 文件）"
            }
            return
        }
        let resolved = resolveAPI(driver, baseURL: baseURL)
        guard ["http://", "https://", "assets://", "file://"].contains(where: {
            resolved.hasPrefix($0)
        }) else {
            site.runnable = false
            site.unsupported = "JS 驱动地址无法解析"
            return
        }
        site.driver = resolved
        site.runnable = true
        site.unsupported = ""
    }

    /// 站点级「会影响播放/搜索/排序」的原始字段。全部 Optional（见 `SiteExtras`）。
    static func extras(from object: [String: Any], rawType: Int) -> SiteExtras {
        var extras = SiteExtras()
        extras.rawType = rawType
        if let header = object["header"] as? [String: Any], !header.isEmpty {
            extras.header = header.compactMapValues { $0 as? String }
        }
        if object["quickSearch"] != nil { extras.quickSearch = object.boolInt("quickSearch", true) }
        if object["filterable"] != nil { extras.filterable = object.boolInt("filterable", true) }
        if object["changeable"] != nil { extras.changeable = object.boolInt("changeable", true) }
        if object["hide"] != nil { extras.hide = object.boolInt("hide", false) }
        let jar = object.string("jar").trimmingCharacters(in: .whitespacesAndNewlines)
        if !jar.isEmpty { extras.jar = jar }
        let playUrl = object.string("playUrl", object.string("playurl"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !playUrl.isEmpty { extras.playUrl = playUrl }
        if object["playerType"] != nil { extras.playerType = object.int("playerType", 0) }
        let click = object.string("click").trimmingCharacters(in: .whitespacesAndNewlines)
        if !click.isEmpty { extras.click = click }
        let homePage = object.string("homePage").trimmingCharacters(in: .whitespacesAndNewlines)
        if !homePage.isEmpty { extras.homePage = homePage }
        extras.protocolClass = protocolClass(rawType: rawType, api: object.string("api"), extras: extras)
        return extras
    }

    /// 能力判定用「协议分类」而不是 raw type。
    /// csp_ / jar / py_ 是永久不可运行；声明的播放器字段只影响可用性文案，不改判可运行。
    static func protocolClass(rawType: Int, api: String, extras: SiteExtras) -> String {
        let lower = api.lowercased()
        if lower.hasPrefix("csp_") { return "cspJava" }
        if rawType == 3 {
            if lower.hasPrefix("py_") || lower.hasSuffix(".py") { return "python" }
            if lower.contains("drpy2") { return "drpy2" }
            if extras.jar?.isEmpty == false, lower.hasSuffix(".jar") { return "jarDex" }
            return "jsClass"
        }
        if rawType == 4 { return "cmsJSONLegacy" }
        if rawType == 1 { return "cmsXML" }
        if rawType == 2 { return "unsupported" }
        return "cmsJSON"
    }

    private static func resolveJSExt(_ value: Any?, baseURL: String) -> String {
        guard let value, !(value is NSNull) else { return "" }
        if let text = value as? String {
            let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty { return "" }
            if raw.hasPrefix("{") || raw.hasPrefix("[") { return raw }
            // ★`ext:"proxy"` / `AppV7Fz` 这类是**标识串**，不是路径。旧实现无条件 URL join，
            //   会把标识串拼成 `https://host/.../proxy` 这种垃圾地址。
            //   判据：不以 ./ ../ / // http(s) assets file builtin 开头，且看起来不像文件路径
            //   （既没有扩展名、也没有斜杠 且不含 % 编码）→ 原样保留。
            let looksLikePath = raw.hasPrefix("./") || raw.hasPrefix("../") || raw.hasPrefix("/")
                || raw.hasPrefix("//") || raw.contains("://")
                || raw.lowercased().hasSuffix(".js") || raw.lowercased().hasSuffix(".json")
                || raw.lowercased().hasSuffix(".txt") || raw.contains("/")
            if !looksLikePath { return raw }
            return resolveAPI(raw, baseURL: baseURL)
        }
        if JSONSerialization.isValidJSONObject(value),
           let data = try? JSONSerialization.data(withJSONObject: value),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return ""
    }

    /// 顶层 spider 是 type3 相对路径的基准；兼容 `<url>;md5;<hash>`。
    static func resolveSpider(_ raw: String, baseURL: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let marker = text.range(of: ";md5;") {
            text = String(text[..<marker.lowerBound])
        }
        if let semicolon = text.firstIndex(of: ";") {
            text = String(text[..<semicolon])
        }
        return text.isEmpty ? "" : resolveAPI(text, baseURL: baseURL)
    }

    static func resolveAPI(_ api: String, baseURL: String) -> String {
        let raw = api.trimmingCharacters(in: .whitespacesAndNewlines)
        if hasSupportedScheme(raw) {
            return raw
        }
        guard !baseURL.isEmpty, var components = URLComponents(string: baseURL) else { return raw }
        if raw.hasPrefix("//") { return "http:\(raw)" }
        if raw.hasPrefix("/") {
            return "\(components.scheme ?? "https")://\(components.host ?? "")\(components.port.map { ":\($0)" } ?? "")\(raw)"
        }
        components.query = nil
        let path = components.path
        let directory = path.contains("/") ? String(path[..<path.lastIndex(of: "/")!]) + "/" : "/"
        components.path = normalizedJoinedPath(directory + raw)
        return components.url?.absoluteString ?? raw
    }

    private static func normalizedJoinedPath(_ path: String) -> String {
        let leadingSlash = path.hasPrefix("/")
        var parts: [String] = []
        for segment in path.split(separator: "/", omittingEmptySubsequences: false) {
            if segment == "." || segment == "" { continue }
            if segment == ".." {
                if !parts.isEmpty { parts.removeLast() }
            } else {
                parts.append(String(segment))
            }
        }
        let suffix = parts.joined(separator: "/")
        if leadingSlash { return "/" + suffix }
        return suffix
    }

    private static func hasSupportedScheme(_ value: String) -> Bool {
        ["http://", "https://", "assets://", "file://", "builtin://"]
            .contains { value.hasPrefix($0) }
    }

    static func normalizeHost(_ input: String) -> String {
        var value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasSuffix("/") { value.removeLast() }
        if !value.isEmpty && !value.contains("://") { value = "https://\(value)" }
        return value
    }

    static func buildEmbyHost(https: Bool, host: String, port: String, path: String) -> String {
        let scheme = https ? "https" : "http"
        var cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        cleanHost = cleanHost.replacingOccurrences(of: #"^https?://"#, with: "", options: .regularExpression)
        cleanHost = String(cleanHost.split(separator: "/").first ?? "")
        guard !cleanHost.isEmpty else { return "" }
        var cleanPort = port.trimmingCharacters(in: .whitespaces)
        if (https && cleanPort == "443") || (!https && cleanPort == "80") { cleanPort = "" }
        var value = "\(scheme)://\(cleanHost)\(cleanPort.isEmpty ? "" : ":\(cleanPort)")"
        var cleanPath = path.trimmingCharacters(in: .whitespaces)
        if !cleanPath.isEmpty {
            if !cleanPath.hasPrefix("/") { cleanPath = "/\(cleanPath)" }
            while cleanPath.hasSuffix("/") { cleanPath.removeLast() }
            value += cleanPath
        }
        return value
    }
}
