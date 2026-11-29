import Foundation

struct DoubanInfo: Sendable, Hashable, Codable {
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

struct BaikeInfo: Sendable, Hashable, Codable {
    var title: String = ""
    var desc: String = ""
    var abstract: String = ""
    var cover: String = ""
    var url: String = ""
    var confidence: Int = 1
}

struct MetaBundle: Sendable, Codable {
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

    /// 一次豆瓣查询的可信度。**这个区分是必须的**：
    /// 豆瓣软限流时返回 `200 + []`，与「确认没有这部片」的响应一模一样（见下方金丝雀注释），
    /// 把两者混在一起就会出现「首页轮播把匿名配额打满 → 详情页豆瓣分一律消失」。
    private enum DoubanLookup {
        case hit(DoubanInfo)
        /// 确实搜过、确实没有 → 可以去查百科、可以写缓存
        case miss
        /// 限流或网络失败 → 结果不可信，**不写缓存**，下次还要重试
        case unavailable
    }

    private var cache: [String: (bundle: MetaBundle, at: Date)] = [:]
    private var limitedUntil = Date.distantPast
    /// 豆瓣匿名接口对请求节奏敏感；0.38s 连续十几部就会触发软限流。
    /// 放宽到 1.2s：详情页串行补元数据可接受，首页不会在这里联网。
    private let minimumGap: TimeInterval = 1.2

    // MARK: - 串行闸门
    //
    // ★豆瓣匿名配额是按 IP 算的，**并发**才是打爆它的主因：界面一次刷新会有
    //   首屏大图 + 详情页 + 海报升清同时来，几个请求同时睡完 0.38s 后一起发出去，
    //   比串行 5 次更容易触发。这里让所有豆瓣/百科请求排队，任意时刻只有 1 个在飞。
    private var gateLocked = false
    private var gateWaiters: [CheckedContinuation<Void, Never>] = []

    private func acquireGate() async {
        if !gateLocked {
            gateLocked = true
            return
        }
        await withCheckedContinuation { continuation in
            gateWaiters.append(continuation)
        }
    }

    private func releaseGate() {
        if gateWaiters.isEmpty {
            gateLocked = false
        } else {
            // 直接把锁交给队首，locked 保持 true
            gateWaiters.removeFirst().resume()
        }
    }

    private var lastRequestAt = Date.distantPast

    /// 只读缓存（不联网）。首页轮播用它：轮播每 5 秒换一张，如果每张都去查豆瓣，
    /// 十几张就把匿名配额打满，详情页的分就全没了（鸿蒙版同样处理：
    /// `HomeView` 只用 `cachedOnly`，只有详情页才做真正的匹配）。
    func cached(_ movie: Movie) -> MetaBundle? {
        let key = movie.identity
        if let entry = cache[key], Date().timeIntervalSince(entry.at) < 6 * 3600 {
            return entry.bundle
        }
        guard let stored = MetaCache.value("\(diskPrefix)\(key)", as: StoredBundle.self),
              Date().timeIntervalSince1970 - stored.at < stored.ttl else { return nil }
        cache[key] = (stored.bundle, Date(timeIntervalSince1970: stored.at))
        return stored.bundle
    }

    /// 当前是否处于豆瓣静默期（到达时间点自动恢复）。
    var isThrottled: Bool { Date() < limitedUntil }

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
        // 进程内内存缓存 → 落盘缓存（跨启动也要命中）。
        // ★落盘这一层是必须的：豆瓣匿名配额只有十几次，App 冷启一次就会把首页轮播
        //   那一屏重新问一遍；宿主机上实测连打 6 次就返回 `[]`（软限流），
        //   结果是「详情页豆瓣分时有时无」。命中过的身份必须跨进程复用。
        if let entry = cache[key], Date().timeIntervalSince(entry.at) < 6 * 3600 {
            return entry.bundle
        }
        if let stored = MetaCache.value("\(diskPrefix)\(key)", as: StoredBundle.self),
           Date().timeIntervalSince1970 - stored.at < stored.ttl {
            cache[key] = (stored.bundle, Date(timeIntervalSince1970: stored.at))
            return stored.bundle
        }
        var bundle = MetaBundle()
        var clean = true
        switch await lookupDouban(movie) {
        case .hit(let info):
            bundle.douban = info
            RLog.meta.info("douban hit \(movie.name, privacy: .public) -> \(info.title, privacy: .public) id=\(info.id, privacy: .public) rating=\(info.rating) lvl=\(info.matchLevel)")
        case .miss:
            RLog.meta.info("douban miss \(movie.name, privacy: .public) (clean empty)")
            bundle.baike = await lookupBaike(movie)
        case .unavailable:
            // 豆瓣这次不可信，但百科还能补简介/封面，所以照样查；
            // 区别只在于**不写缓存** —— 否则一次限流就能把某部片的信息锁 6 小时。
            clean = false
            RLog.meta.info("douban unavailable \(movie.name, privacy: .public) (throttled) -> skip cache")
            bundle.baike = await lookupBaike(movie)
        }
        if clean {
            cache[key] = (bundle, Date())
            if cache.count > 300 { cache.removeAll() }
            storeOnDisk(key: key, bundle: bundle)
        }
        return bundle
    }

    private struct StoredBundle: Codable {
        var bundle: MetaBundle
        var at: Double
        /// 命中（或已确认没有）的存 30 天；只有百科的存 6 小时（百科内容会变，且它是兜底）
        var ttl: Double
    }

    private let diskPrefix = "meta_v1|"

    private func storeOnDisk(key: String, bundle: MetaBundle) {
        let ttl: Double = bundle.douban != nil ? 30 * 24 * 3600 : 6 * 3600
        MetaCache.store("\(diskPrefix)\(key)",
                        StoredBundle(bundle: bundle, at: Date().timeIntervalSince1970, ttl: ttl))
        MetaCache.trim(prefix: diskPrefix, keep: 400)
    }

    /// 只有外文名（评分链路在豆瓣未匹配到、但联想需要英文名时用）
    func foreignTitle(of movie: Movie) async -> String {
        let bundle = await enrich(movie)
        return bundle.douban?.foreignTitle ?? ""
    }

    // MARK: - 豆瓣

    private func lookupDouban(_ movie: Movie) async -> DoubanLookup {
        guard Date() >= limitedUntil else { return .unavailable }
        let terms = searchNames(movie.name)
        var candidates: [[String: Any]] = []
        for name in terms {
            guard let encoded = queryEncoded(name) else { continue }
            let url = "https://movie.douban.com/j/subject_suggest?q=\(encoded)"
            guard let array = await fetchJSON(url, referer: "https://movie.douban.com/") as? [[String: Any]] else {
                return .unavailable   // 网络/限流：不可信，不能当"没有这部片"
            }
            candidates = array
            if !array.isEmpty { break }
        }
        if candidates.isEmpty {
            // ★金丝雀：豆瓣软限流是 `200 + []`，跟"确实没有这部片"从响应上完全一样。
            //   直接认定"没有"会写进否定缓存 → 整片信息被锁 6 小时（鸿蒙版 2026-10-16 踩过）。
            //   探测一个必定存在的长青剧，它也空 → 判定限流，进入静默期，本次结果不可信。
            let alive = await canaryAlive()
            if !alive {
                limitedUntil = Date().addingTimeInterval(5 * 60)
                RLog.meta.info("douban canary empty \(movie.name, privacy: .public) -> soft throttle, silence 5min")
                return .unavailable
            }
            return .miss
        }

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
        guard let best, best.score >= 3 else { return .miss }
        let object = best.object
        let id = (object["id"] as? String) ?? ""
        guard !id.isEmpty else { return .miss }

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
        return .hit(info)
    }

    /// 金丝雀探测：豆瓣必定存在的长青剧（庆余年）。
    /// 接口 `200 + []` 时它要是也空，就只能说明是软限流，不是"真的没有这部片"。
    private func canaryAlive() async -> Bool {
        guard let encoded = queryEncoded("庆余年") else { return false }
        let url = "https://movie.douban.com/j/subject_suggest?q=\(encoded)"
        guard let array = await fetchJSON(url, referer: "https://movie.douban.com/") as? [[String: Any]] else {
            return false
        }
        return !array.isEmpty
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
        MetaService.largerBaikeCover(url)
    }

    /// 百科图床升清：加 BCE 图像处理参数拿 1080 宽
    static func largerBaikeCover(_ url: String) -> String {
        guard url.contains("bcebos.com"), !url.contains("x-bce-process") else { return url }
        return url + "?x-bce-process=image/resize,m_lfit,w_1080/format,f_auto"
    }

    /// 豆瓣图床升清：s_/m_ 比例图换成 l_ratio（1080 宽）。
    /// 只对 doubanio 域名生效，其它域名原样返回。
    static func largerDoubanCover(_ url: String) -> String {
        guard url.contains("doubanio.com") else { return url }
        return url
            .replacingOccurrences(of: "/s_ratio_poster/", with: "/l_ratio_poster/")
            .replacingOccurrences(of: "/m_ratio_poster/", with: "/l_ratio_poster/")
    }

    // MARK: - 网络

    /// 所有豆瓣/百科请求的唯一出口。
    ///
    /// 两道保护都来自鸿蒙版的真机故障：
    ///   ① **串行闸门**：并发是匿名配额被打爆的主因（清缓存后首屏多张卡片同时匹配，
    ///      几秒内发出十几个请求 → 整站静默 3 分钟）。排队后最坏只是慢一点。
    ///   ② **最小间隔 0.38s**：串行也要留呼吸，否则队列只是把并发变密集。
    private func fetchJSON(_ urlString: String, referer: String) async -> Any? {
        guard Date() >= limitedUntil, let url = URL(string: urlString) else { return nil }
        await acquireGate()
        defer { releaseGate() }

        let gap = minimumGap - Date().timeIntervalSince(lastRequestAt)
        if gap > 0 {
            try? await Task.sleep(nanoseconds: UInt64(gap * 1_000_000_000))
        }
        lastRequestAt = Date()

        var request = URLRequest(url: url)
        request.setValue(mobileUA, forHTTPHeaderField: "User-Agent")
        request.setValue(referer, forHTTPHeaderField: "Referer")
        request.setValue("application/json, text/javascript, */*; q=0.01", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return nil }
            if http.statusCode == 403 || http.statusCode == 418 {
                limitedUntil = Date().addingTimeInterval(5 * 60)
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

    private func searchNames(_ name: String) -> [String] {
        var values: [String] = []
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
        // `S02 / Season 2 / 第二部` 等写法也要剥掉；季名检索漏主条目时用基名兜底。
        push(TitleKey.displayBase(name))
        return Array(values.prefix(4))
    }

    private func containsChinese(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
    }
}
