import Foundation

struct DoubanInfo: Sendable, Hashable {
    var id: String = ""
    var title: String = ""
    var foreignTitle: String = ""
    var year: String = ""
    var isTV: Bool = false
    var episodes: Int = 0
    var pubdate: String = ""
    var rating: Double = 0
    var ratingCount: Int = 0
    var cover: String = ""
    var intro: String = ""
    var directors: String = ""
    var actors: String = ""
    var matchLevel: Int = 1
}

struct BaikeInfo: Sendable, Hashable {
    var title: String = ""
    var desc: String = ""
    var abstract: String = ""
    var cover: String = ""
    var url: String = ""
    var confidence: Int = 1
}

struct MetaBundle: Sendable {
    var douban: DoubanInfo?
    var baike: BaikeInfo?

    var ratingText: String {
        guard let douban, douban.rating > 0 else { return "" }
        return String(format: "%.1f", douban.rating)
    }
}

/// 豆瓣 + 百度百科元数据。
/// 身份确认优先：标题归一化必须吻合、年份不能相差超过一年，否则宁可不展示。
actor MetaService {
    static let shared = MetaService()

    private var cache: [String: (bundle: MetaBundle, at: Date)] = [:]
    private var lastRequestAt = Date.distantPast
    private var limitedUntil = Date.distantPast
    private let minimumGap: TimeInterval = 0.38

    private let mobileUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 14
        config.httpAdditionalHeaders = ["Accept-Language": "zh-CN,zh;q=0.9"]
        return URLSession(configuration: config)
    }()

    func enrich(_ movie: Movie) async -> MetaBundle {
        let key = movie.identity
        if let entry = cache[key], Date().timeIntervalSince(entry.at) < 6 * 3600 {
            return entry.bundle
        }
        var bundle = MetaBundle()
        bundle.douban = await lookupDouban(movie)
        if bundle.douban == nil {
            bundle.baike = await lookupBaike(movie)
        }
        cache[key] = (bundle, Date())
        if cache.count > 300 { cache.removeAll() }
        return bundle
    }

    // MARK: - 豆瓣

    private func lookupDouban(_ movie: Movie) async -> DoubanInfo? {
        guard Date() >= limitedUntil else { return nil }
        let terms = searchNames(movie.name)
        var candidates: [[String: Any]] = []
        for name in terms {
            guard let encoded = queryEncoded(name) else { continue }
            let url = "https://movie.douban.com/j/subject_suggest?q=\(encoded)"
            guard let array = await fetchJSON(url, referer: "https://movie.douban.com/") as? [[String: Any]] else { return nil }
            candidates = array
            if !array.isEmpty { break }
        }
        guard !candidates.isEmpty else { return nil }

        let sourceYear = TitleMeta.year(movie)
        let target = TitleMeta.normalized(movie.name)
        var best: (object: [String: Any], score: Int)?
        for object in candidates {
            let title = (object["title"] as? String) ?? (object["sub_title"] as? String) ?? ""
            let candidateYear = Int((object["year"] as? String) ?? "") ?? 0
            let normalized = TitleMeta.normalized(title)
            var score = 0
            if normalized == target { score += 3 }
            else if !target.isEmpty && (normalized.contains(target) || target.contains(normalized)) { score += 2 }
            if sourceYear > 0 && candidateYear > 0 {
                if sourceYear == candidateYear { score += 3 }
                else if abs(sourceYear - candidateYear) == 1 { score += 1 }
                else if abs(sourceYear - candidateYear) > 2 { score -= 2 }
            }
            if score > (best?.score ?? 0) { best = (object, score) }
        }
        guard let best, best.score >= 3 else { return nil }
        let object = best.object
        let id = (object["id"] as? String) ?? ""
        guard !id.isEmpty else { return nil }

        var info = DoubanInfo()
        info.id = id
        info.title = (object["title"] as? String) ?? movie.name
        info.foreignTitle = (object["sub_title"] as? String) ?? ""
        info.year = (object["year"] as? String) ?? ""
        info.cover = (object["img"] as? String) ?? ""
        info.episodes = Int((object["episode"] as? String) ?? "") ?? 0
        info.matchLevel = best.score >= 6 ? 2 : 1

        // 详情页：字段更完整（评分/简介/导演/演员/外文名）
        if let detail = await fetchSubject(id: id, preferTV: info.episodes > 0) {
            info.title = (detail["title"] as? String) ?? info.title
            info.year = (detail["year"] as? String) ?? info.year
            info.intro = (detail["intro"] as? String) ?? ""
            info.cover = (detail["cover_url"] as? String) ?? info.cover
            info.isTV = (detail["is_tv"] as? Bool) ?? (info.episodes > 0)
            info.episodes = Int((detail["episodes_count"] as? String) ?? "") ?? info.episodes
            if let rating = detail["rating"] as? [String: Any] {
                info.rating = (rating["value"] as? Double) ?? 0
                info.ratingCount = (rating["count"] as? Int) ?? 0
            }
            info.directors = joinedNames(detail["directors"])
            info.actors = joinedNames(detail["actors"])
            if let aka = detail["aka"] as? [String], !aka.isEmpty {
                info.foreignTitle = aka.first(where: { !containsChinese($0) }) ?? aka.first ?? info.foreignTitle
            }
            if info.intro.isEmpty, let card = detail["card_subtitle"] as? String, !card.isEmpty {
                info.intro = card
            }
        }
        return info
    }

    private func fetchSubject(id: String, preferTV: Bool) async -> [String: Any]? {
        let kinds = preferTV ? ["tv", "movie"] : ["movie", "tv"]
        for kind in kinds {
            let url = "https://m.douban.com/rexxar/api/v2/\(kind)/\(id)"
            if let object = await fetchJSON(url, referer: "https://m.douban.com/") as? [String: Any],
               object["title"] != nil {
                return object
            }
        }
        return nil
    }

    private func joinedNames(_ value: Any?) -> String {
        guard let list = value as? [[String: Any]] else { return "" }
        return list.compactMap { $0["name"] as? String }.prefix(6).joined(separator: " / ")
    }

    // MARK: - 百科

    private func lookupBaike(_ movie: Movie) async -> BaikeInfo? {
        for name in searchNames(movie.name) {
            guard let encoded = queryEncoded(name) else { continue }
            let url = "https://baike.baidu.com/api/openapi/BaikeLemmaCardApi?scope=103&format=json&appid=379020&bk_length=1000&bk_key=\(encoded)"
            guard let object = await fetchJSON(url, referer: "https://baike.baidu.com/") as? [String: Any] else { return nil }
            let title = (object["title"] as? String) ?? ""
            let abstract = ((object["abstract"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let desc = (object["desc"] as? String) ?? ""
            guard !title.isEmpty, !abstract.isEmpty || !desc.isEmpty else { continue }
            let a = TitleMeta.normalized(title)
            let b = TitleMeta.normalized(movie.name)
            guard !a.isEmpty, !b.isEmpty, a == b || a.contains(b) || b.contains(a) else { continue }
            var info = BaikeInfo()
            info.title = title
            info.desc = desc
            info.abstract = abstract
            info.cover = largerBaikeCover((object["image"] as? String) ?? "")
            info.url = (object["url"] as? String) ?? ""
            info.confidence = a == b ? 2 : 1
            return info
        }
        return nil
    }

    private func largerBaikeCover(_ url: String) -> String {
        guard url.contains("bcebos.com"), !url.contains("x-bce-process") else { return url }
        return url + "?x-bce-process=image/resize,m_lfit,w_1080/format,f_auto"
    }

    // MARK: - 网络

    private func fetchJSON(_ urlString: String, referer: String) async -> Any? {
        guard Date() >= limitedUntil else { return nil }
        let gap = minimumGap - Date().timeIntervalSince(lastRequestAt)
        if gap > 0 {
            try? await Task.sleep(nanoseconds: UInt64(gap * 1_000_000_000))
        }
        lastRequestAt = Date()
        guard let url = URL(string: urlString) else { return nil }
        var request = URLRequest(url: url)
        request.setValue(mobileUA, forHTTPHeaderField: "User-Agent")
        request.setValue(referer, forHTTPHeaderField: "Referer")
        request.setValue("application/json, text/javascript, */*; q=0.01", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return nil }
            if http.statusCode == 403 || http.statusCode == 418 {
                limitedUntil = Date().addingTimeInterval(3 * 60)
                return nil
            }
            guard (200..<300).contains(http.statusCode) else { return nil }
            return try? JSONSerialization.jsonObject(with: data)
        } catch {
            return nil
        }
    }

    private func queryEncoded(_ value: String) -> String? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&?=#+")
        return value.addingPercentEncoding(withAllowedCharacters: allowed)
    }

    private func searchNames(_ name: String) -> [String] {        var values: [String] = []
        func push(_ value: String) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2, !values.contains(trimmed) else { return }
            values.append(trimmed)
        }
        push(name)
        let withoutBrackets = name.replacingOccurrences(of: #"[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        push(withoutBrackets)
        let series = name.replacingOccurrences(of: #"\s*第[一二三四五六七八九十百0-9]+季.*$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        push(series)
        return Array(values.prefix(3))
    }

    private func containsChinese(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
    }
}
