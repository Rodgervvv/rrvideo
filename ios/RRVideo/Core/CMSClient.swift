import Foundation

final class CMSClient: @unchecked Sendable {
    private let network = NetworkClient.shared
    private let cache = TextCache()

    static func join(_ api: String, _ query: String) -> String {
        api.contains("?") ? "\(api)&\(query)" : "\(api)?\(query)"
    }

    static func encoded(_ value: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    func fetchClasses(site: Site, fresh: Bool = false) async -> [TypeClass] {
        guard site.kind != .jsSpider, site.kind != .emby else { return [] }
        let url = Self.join(site.api, "ac=list")
        do {
            let text = try await getText(url: url, site: site, ttl: CacheTTL.list, fresh: fresh)
            let parsed = try parseClasses(text)
            if !parsed.isEmpty { return parsed }
            // 有的源 `ac=list` 只回列表不带 class：退回 videolist 响应里的 class 表，
            // 否则首页「媒体类型」整块不显示（分类表为空时我们不再退回写死清单）。
            if let page = try? await getPage(url: Self.join(site.api, "ac=videolist&pg=1"),
                                            site: site, fresh: fresh), !page.classes.isEmpty {
                return page.classes
            }
            return []
        } catch {
            return []
        }
    }

    func list(site: Site, typeID: String, page: Int, filters: [String: String] = [:],
              fresh: Bool = false) async throws -> VideoPage {
        guard site.kind != .jsSpider, site.kind != .emby else {
            throw RRVideoError.unsupported("该源不是 CMS 源")
        }
        var query = typeID.isEmpty ? "" : "&t=\(Self.encoded(typeID))"
        query += "&pg=\(max(1, page))"
        for key in filters.keys.sorted() where key != "t" {
            guard let value = filters[key], !value.isEmpty else { continue }
            query += "&\(key)=\(Self.encoded(value))"
        }
        return try await pageWithFallback(site, query: query, fresh: fresh) {
            !$0.list.isEmpty || !$0.classes.isEmpty
        }
    }

    func detail(site: Site, id: String, fresh: Bool = false) async throws -> Movie? {
        let page = try await pageWithFallback(site, query: "&ids=\(Self.encoded(id))",
                                              fresh: fresh, legacy: "detail") { !$0.list.isEmpty }
        return page.list.first
    }

    func search(site: Site, keyword: String, page: Int = 1) async throws -> VideoPage {
        try await pageWithFallback(site, query: "&wd=\(Self.encoded(keyword))&pg=\(max(1, page))",
                                   fresh: true) { !$0.list.isEmpty }
    }

    /// 三种取数复用同一组参数；详情回退始终拉新，列表可接受只有分类的响应。
    private func pageWithFallback(_ site: Site, query: String, fresh: Bool, legacy: String = "list",
                                  accepts: (VideoPage) -> Bool) async throws -> VideoPage {
        if let page = try? await getPage(url: Self.join(site.api, "ac=videolist" + query),
                                         site: site, fresh: fresh), accepts(page) { return page }
        try Task.checkCancellation()
        return try await getPage(url: Self.join(site.api, "ac=\(legacy)" + query),
                                 site: site, fresh: fresh || legacy == "detail")
    }

    func filters(site: Site, typeID: String) async -> [FilterGroup] {
        guard !typeID.isEmpty else { return [] }
        let urls = [
            Self.join(site.api, "ac=list&t=\(Self.encoded(typeID))"),
            Self.join(site.api, "ac=videolist&t=\(Self.encoded(typeID))&pg=1")
        ]
        for url in urls {
            if let text = try? await network.fetchText(urlString: url, site: site, timeout: 13),
               !text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<"),
               let groups = try? CMSJSONParser.filters(from: text), !groups.isEmpty {
                return groups
            }
        }
        return []
    }

    private func getText(url: String, site: Site, ttl: TimeInterval, fresh: Bool) async throws -> String {
        let cacheKey = "\(site.key)|\(url)"
        if !fresh, let cached = await cache.get(cacheKey, ttl: ttl) {
            return cached
        }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-offlineSearch"),
           site.key == "ui-fast" || site.key == "ui-slow" {
            // 慢站只响应旧接口。两站同季应合并，慢站独有的第二季另成一组。
            let slow = site.key == "ui-slow"
            if slow, url.contains("ac=videolist") { return #"{"list":[]}"# }
            if slow { try await Task.sleep(nanoseconds: 5_000_000_000) }
            let titles = ["山海手记 第一季"] + (slow ? ["山海手记 第二季"] : [])
                + (1...12).map { "离线剧场第\($0)号" }
            let list = titles.enumerated().map { ["vod_id": String($0.offset), "vod_name": $0.element] }
            return String(decoding: try JSONSerialization.data(withJSONObject: ["list": list]), as: UTF8.self)
        }
        #endif
        let text = try await network.fetchText(urlString: url, site: site)
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            await cache.put(cacheKey, text: text)
        }
        return text
    }


    private func getPage(url: String, site: Site, fresh: Bool) async throws -> VideoPage {
        let text = try await getText(url: url, site: site, ttl: CacheTTL.list, fresh: fresh)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw RRVideoError.emptyResponse }
        let page: VideoPage
        if trimmed.hasPrefix("<") {
            page = try CMSXMLParser.parse(trimmed, siteKey: site.key)
        } else {
            page = try CMSJSONParser.parse(trimmed, siteKey: site.key)
        }
        return page
    }

    private func parseClasses(_ text: String) throws -> [TypeClass] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if trimmed.hasPrefix("<") {
            return try CMSXMLParser.parseClasses(trimmed)
        }
        let root = try JSONCleaner.object(from: trimmed)
        return root.array("class").compactMap { object in
            let id = object.string("type_id")
            let name = object.string("type_name")
            guard !id.isEmpty, !name.isEmpty else { return nil }
            return TypeClass(typeId: id, typeName: name, typePid: object.string("type_pid", ""))
        }
    }
}
