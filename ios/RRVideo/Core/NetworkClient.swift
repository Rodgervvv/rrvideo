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
            throw RRVideoError.http(0, error.localizedDescription)
        } catch {
            throw RRVideoError.http(0, error.localizedDescription)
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
    static func reveal(_ source: String, configURL: String = "") throws -> String {
        var text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        if text.hasPrefix("{") || text.hasPrefix("[") {
            return text
        }
        let compact = text.components(separatedBy: .whitespacesAndNewlines).joined()
        if let data = Data(base64Encoded: compact, options: [.ignoreUnknownCharacters]),
           let decoded = String(data: data, encoding: .utf8) {
            let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
                return trimmed
            }
        }
        if text.contains("-----") {
            guard let key = keyParameter(configURL), !key.isEmpty else {
                throw RRVideoError.unsupported("该配置已加密，但配置地址缺少 key= 参数")
            }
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
        return text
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

    /// 解析 TVBox 多仓的 urls 列表；非多仓返回 nil。
    static func extractRepos(_ source: String, baseURL: String = "") throws -> [ConfigRepo]? {
        let revealed = try reveal(source, configURL: baseURL)
        let root = try JSONCleaner.object(from: revealed)
        guard let repos = root["urls"] as? [[String: Any]], !repos.isEmpty else { return nil }
        return repos.compactMap { object in
            let url = object.string("url").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !url.isEmpty else { return nil }
            let resolved = resolveAPI(url, baseURL: baseURL)
            return ConfigRepo(name: object.string("name", "仓库"), url: resolved)
        }
    }

    static func parse(_ source: String, configName: String = "", baseURL: String = "") throws -> ParsedConfig {
        let revealed = try reveal(source, configURL: baseURL)
        let root = try JSONCleaner.object(from: revealed)
        if let repos = root["urls"] as? [[String: Any]], !repos.isEmpty,
           (root["sites"] as? [[String: Any]])?.isEmpty ?? true {
            throw RRVideoError.unsupported("这是 TVBox 多仓入口，请重新添加并选择其中一个仓库")
        }
        var result: [Site] = []
        let spiderURL = resolveSpider(root.string("spider"), baseURL: baseURL)
        let type3Base = spiderURL.isEmpty ? baseURL : spiderURL
        if let rawSites = root["sites"] as? [[String: Any]] {
            for (index, object) in rawSites.enumerated() {
                let rawType = object.int("type", -1)
                guard rawType == 0 || rawType == 1 || rawType == 3 else { continue }
                let rawAPI = object.string("api").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rawAPI.isEmpty else { continue }
                let key = object.string("key", "site_\(index)")
                let name = object.string("name", key.isEmpty ? "site_\(index)" : key)
                var site = Site()
                site.key = key.isEmpty ? "site_\(index)" : key
                site.name = name.isEmpty ? site.key : name
                site.type = rawType
                site.searchable = object.boolInt("searchable", true)
                site.timeoutMs = object.int("timeout", 0)
                site.ua = object.string("ua")
                if rawType == 3 {
                    configureJSSite(site: &site, rawAPI: rawAPI, baseURL: type3Base, object: object)
                } else {
                    let api = resolveAPI(rawAPI, baseURL: baseURL)
                    guard api.hasPrefix("http://") || api.hasPrefix("https://") else { continue }
                    site.api = api
                    site.runnable = true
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
        site.ext = resolveJSExt(object["ext"], baseURL: baseURL)

        var driver = rawAPI.trimmingCharacters(in: .whitespacesAndNewlines)
        if let marker = driver.range(of: ";md5;") {
            driver = String(driver[..<marker.lowerBound])
        }
        guard driver.lowercased().contains(".js"), !driver.contains(" ") else {
            site.runnable = false
            site.unsupported = rawAPI.hasPrefix("csp_")
                ? "该源由 Java 类实现（XBPQ），当前 iOS 版本不支持"
                : "无法识别的 JS 源类型"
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

    private static func resolveJSExt(_ value: Any?, baseURL: String) -> String {
        guard let value, !(value is NSNull) else { return "" }
        if let text = value as? String {
            let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty { return "" }
            if raw.hasPrefix("{") || raw.hasPrefix("[") { return raw }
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
