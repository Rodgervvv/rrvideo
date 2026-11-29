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
        let pageNumber = max(1, page)
        var query = typeID.isEmpty ? "ac=videolist&pg=\(pageNumber)" : "ac=videolist&t=\(Self.encoded(typeID))&pg=\(pageNumber)"
        for key in filters.keys.sorted() where !(filters[key] ?? "").isEmpty {
            if key == "t" { continue }
            query += "&\(key)=\(Self.encoded(filters[key] ?? ""))"
        }

        let primary = Self.join(site.api, query)
        do {
            let result = try await getPage(url: primary, site: site, fresh: fresh)
            if !result.list.isEmpty || !result.classes.isEmpty { return result }
        } catch {
            // Fall through to legacy endpoint, matching the ArkTS client.
        }

        var legacyQuery = typeID.isEmpty ? "ac=list&pg=\(pageNumber)" : "ac=list&t=\(Self.encoded(typeID))&pg=\(pageNumber)"
        for key in filters.keys.sorted() where !(filters[key] ?? "").isEmpty {
            if key == "t" { continue }
            legacyQuery += "&\(key)=\(Self.encoded(filters[key] ?? ""))"
        }
        return try await getPage(url: Self.join(site.api, legacyQuery), site: site, fresh: fresh)
    }

    func detail(site: Site, id: String, fresh: Bool = false) async throws -> Movie? {
        let enc = Self.encoded(id)
        if let page = try? await getPage(url: Self.join(site.api, "ac=videolist&ids=\(enc)"),
                                         site: site, fresh: fresh), let movie = page.list.first {
            return movie
        }
        let page = try await getPage(url: Self.join(site.api, "ac=detail&ids=\(enc)"),
                                     site: site, fresh: true)
        return page.list.first
    }

    func search(site: Site, keyword: String, page: Int = 1) async throws -> VideoPage {
        let enc = Self.encoded(keyword)
        let pageNumber = max(1, page)
        do {
            let result = try await getPage(url: Self.join(site.api, "ac=videolist&wd=\(enc)&pg=\(pageNumber)"),
                                           site: site, fresh: true)
            if !result.list.isEmpty { return result }
        } catch {
            // Legacy fallback below.
        }
        return try await getPage(url: Self.join(site.api, "ac=list&wd=\(enc)&pg=\(pageNumber)"),
                                 site: site, fresh: true)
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
