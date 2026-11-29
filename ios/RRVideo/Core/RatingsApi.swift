import Foundation

/// 详情页多评分渠道（移植自鸿蒙 `api/RatingsApi.ets`，2026-11-13 版本）。
///
/// 全部走**直连公开数据**，不依赖任何内置源/第三方 SDK：
///   · 豆瓣   —— 复用 MetaService 的既有结果，由调用方把分数传进来（不重复请求）。
///   · IMDb   —— 联想接口按片名（中文亦可）拿 tt ID + 英文片名 + 年份，
///              再用站内 GraphQL 取 `ratingsSummary.aggregateRating`。
///   · 烂番茄 —— 用上一步拿到的英文片名搜站内搜索页 → 影片页内嵌 JSON 里的
///              criticsScore / audienceScore（影评人 / 观众两项）。
///   · Trakt  —— 官方 API 需要 client_id（可选凭据）。设置页填了才请求，没填则该渠道不显示。
///
/// 设计准则（与 CoverApi 一致）：
///   1. 任一渠道失败/超时/无条目 → 该项留空，UI 自动不渲染，绝不显示占位或猜测值；
///   2. 结果整体缓存 7 天（部分缺失时缩短到 6 小时，便于下次自愈）；
///   3. 所有网络异常吞掉，不影响详情页其它内容。
struct RatingsInfo: Codable, Sendable {
    var douban = ""
    var imdb = ""
    var trakt = ""
    var rtCritics = ""
    var rtAudience = ""
    var imdbId = ""
    var enTitle = ""
    var isTV = false
    var storedAt: Double = 0

    func hasAny() -> Bool {
        !douban.isEmpty || !imdb.isEmpty || !trakt.isEmpty
            || !rtCritics.isEmpty || !rtAudience.isEmpty
    }

    func isComplete() -> Bool {
        !douban.isEmpty && !imdb.isEmpty && !rtCritics.isEmpty && !rtAudience.isEmpty
    }
}

/// 学习到的标题身份（一次识别成功就长期记住，豆瓣限流也不受影响）
private struct LearnedIdentity: Codable {
    var imdbId = ""
    var enTitle = ""
    var isTV = false
    var year = 0
}

enum RatingsApi {
    private static let suggestURL = "https://v3.sg.media-imdb.com/suggests/{p}/{q}.json"
    private static let imdbGQL = "https://api.graphql.imdb.com/"
    private static let rtSearch = "https://www.rottentomatoes.com/search?search={q}"
    private static let traktRatings = "https://api.trakt.tv/{kind}/{id}/ratings"

    private static let desktopUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    private static let cachePrefix = "ratings_v1|"
    private static let ttlFull: TimeInterval = 7 * 24 * 3600
    private static let ttlPartial: TimeInterval = 30 * 60
    /// 全空结果的短 TTL：多半是临时限流/超时，存 6 小时会让「豆瓣软限流一次 → 这部片一整天没评分」
    private static let ttlEmpty: TimeInterval = 30 * 60

    private static var session: URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 9
        config.timeoutIntervalForResource = 14
        return URLSession(configuration: config)
    }

    // MARK: - 入口

    /// - Parameter traktClientId: 空字符串 = 不请求 Trakt（该渠道不显示）。
    ///   从 `AppSettings.traktClientId` 传进来，Core 层不依赖 AppStore。
    static func lookup(_ movie: Movie, douban: DoubanInfo?,
                       traktClientId: String = "") async -> RatingsInfo {
        let key = "\(cachePrefix)\(movie.siteKey)|\(movie.vodId)"

        if var hit = MetaCache.value(key, as: RatingsInfo.self),
           Date().timeIntervalSince1970 - hit.storedAt < ttl(for: hit) {
            // 豆瓣由既有链路提供；有新的就覆盖，没有就保留缓存里的旧值。
            if let douban, douban.rating > 0 {
                hit.douban = doubanText(douban)
                MetaCache.store(key, hit)
            }
            // ★缓存命中就直接用，不在每次打开详情时重查缺失渠道。
            //   部分结果 30 分钟内有效；到期后自然重试，避免「一进详情就全渠道再打一遍」。
            return hit
        }

        var out = RatingsInfo()
        out.douban = doubanText(douban)
        if let douban, douban.rating > 0 {
            out.douban = doubanText(douban)
        }

        // ★身份识别三层兜底：
        //   ① 上次缓存里已经有 tt ID + 英文名（最容易、零网络）
        //   ② 片名元数据学习缓存（一次识别过就长期记住）
        //   ③ 源站标题直连 IMDb 联想（欧美片源名常为英文，此步即命中）
        //   ④ 豆瓣外文名
        var hit: ImdbHit?
        if let learned = learnedIdentity(movie), !learned.imdbId.isEmpty {
            hit = ImdbHit(id: learned.imdbId, title: learned.enTitle,
                          year: learned.year, isTV: learned.isTV)
        }
        if hit == nil { hit = await trySuggest(movie, movie.name) }
        if hit == nil {
            var foreign = douban?.foreignTitle ?? ""
            if foreign.isEmpty {
                foreign = await MetaService.shared.foreignTitle(of: movie)
            }
            if !foreign.isEmpty { hit = await trySuggest(movie, foreign) }
        }
        // TVmaze 只有剧集，且有稳定的英文主名；中文片名 IMDb 联想失手时用它再试一次。
        if hit == nil, TitleCleaner.kindHint(movie.typeName) == .tv,
           let show = await TvmazeApi.match(movie), !show.name.isEmpty {
            hit = await trySuggest(movie, show.name)
        }

        if let hit {
            if out.imdbId.isEmpty {
                out.imdbId = hit.id
                out.enTitle = hit.title
                out.isTV = hit.isTV
            } else if out.enTitle.isEmpty {
                out.enTitle = hit.title
                out.isTV = hit.isTV
            }
            learn(movie, hit)
            // ★2026-11-26 六改：部分缓存不再直接返回，三条链路都补一遍。
            //   旧实现只要缓存存在就直接 return，缺 IMDb/RT 的条目永远补不齐。
            async let imdbScore = fetchImdb(hit)
            async let rotten = fetchRotten(hit, movie)
            async let traktScore = fetchTrakt(hit, clientId: traktClientId)
            let (imdbValue, rottenValue, traktValue) = await (imdbScore, rotten, traktScore)
            if let value = imdbValue, !value.isEmpty { out.imdb = value }
            if let value = rottenValue.0, !value.isEmpty { out.rtCritics = value }
            if let value = rottenValue.1, !value.isEmpty { out.rtAudience = value }
            if let value = traktValue, !value.isEmpty { out.trakt = value }
        }

        out.storedAt = Date().timeIntervalSince1970
        MetaCache.store(key, out)
        MetaCache.trim(prefix: cachePrefix, keep: 200)
        return out
    }

    /// 全渠道 7 天；部分缺失 30 分钟；全空 30 分钟。
    /// internal 而不是 private：回归脚本 `scripts/ratings-probe` 要直接断言这三个值。
    static func ttl(for info: RatingsInfo) -> TimeInterval {
        if info.isComplete() { return ttlFull }
        return info.hasAny() ? ttlPartial : ttlEmpty
    }

    private static func doubanText(_ info: DoubanInfo?) -> String {
        guard let info, info.rating > 0 else { return "" }
        return String(format: "%.1f", info.rating)
    }

    // MARK: - ① IMDb 联想：拿 tt ID + 英文片名 + 年份

    private struct ImdbHit {
        var id = ""
        var title = ""
        var year = 0
        var isTV = false
    }

    private static func trySuggest(_ movie: Movie, _ rawName: String) async -> ImdbHit? {
        let query = TitleCleaner.searchName(rawName)
        guard !query.isEmpty else { return nil }
        let lower = query.lowercased()
        let first = String(lower.prefix(1))
        // 非拉丁首字符统一走 q 桶（实测中文片名可命中，服务端按 query 检索）
        let bucket = first.range(of: "^[a-z0-9]$", options: .regularExpression) != nil ? first : "q"
        guard let encoded = lower.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return nil }
        let urlString = suggestURL
            .replacingOccurrences(of: "{p}", with: bucket)
            .replacingOccurrences(of: "{q}", with: encoded)
        guard let url = URL(string: urlString) else { return nil }

        var request = URLRequest(url: url)
        request.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
        guard let text = await fetchText(request) else { return nil }

        // 返回是 JSONP：imdb$xxx({...}) → 剥壳再解析（非 JSONP 直接判不可用，绝不猜）
        guard let json = RatingsParsing.jsonpBody(text),
              let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["d"] as? [[String: Any]] else { return nil }

        let wantYear = TitleMeta.year(movie)
        // 类型已知时作硬护栏：类型不符宁可不显示，绝不显示错分。
        // 这里用 `TitleCleaner.kindHint` 而不是 `MediaKind`：评分链路要能在 macOS 上直跑回归脚本，
        // 不能依赖 SwiftUI / AppTheme（UI 层的东西一旦进来，探针就编不过）。
        var srcIsTVKnown = false
        var srcIsTV = false
        switch TitleCleaner.kindHint(movie.typeName) {
        case .movie: srcIsTVKnown = true
        case .tv: srcIsTVKnown = true; srcIsTV = true
        case .other: break
        }
        let normalizedQuery = lower.filter { $0.isLetter || $0.isNumber }

        var best: ImdbHit?
        var bestScore = -100
        for (index, item) in list.prefix(8).enumerated() {
            guard let id = item["id"] as? String, id.hasPrefix("tt"),
                  let title = item["l"] as? String, !title.isEmpty else { continue }
            let year = item["y"] as? Int ?? 0
            let qid = item["qid"] as? String ?? ""
            let isTV = qid == "tvSeries" || qid == "tvMiniSeries"
            if srcIsTVKnown && isTV != srcIsTV { continue }
            // 年份硬护栏：源站年份有效且与候选差 >1 年就跳过（同名/翻拍多）。
            // ★电视剧例外：季条目的 vod_year 往往是「本季年份」，而 IMDb 的 y 是剧集开播年，
            //   纸牌屋第 5 季 vs 2013 首播会被误杀。类型已知为剧时不做硬拒绝，交给下面的标题/排序。
            if wantYear > 1900 && year > 1900 && abs(wantYear - year) > 1 {
                if !(srcIsTVKnown && srcIsTV) { continue }
            }
            var score = index == 0 ? 1 : 0
            if wantYear > 1900 && year > 1900 {
                score += abs(wantYear - year) == 0 ? 3 : 1
            }
            let normalizedTitle = title.lowercased().filter { $0.isLetter || $0.isNumber }
            if !normalizedTitle.isEmpty && normalizedTitle == normalizedQuery { score += 1 }
            if score > bestScore {
                bestScore = score
                best = ImdbHit(id: id, title: title, year: year, isTV: isTV)
            }
        }
        return best
    }

    // MARK: - ② IMDb 评分

    private static func fetchImdb(_ hit: ImdbHit) async -> String? {
        // ★query 里 `title(id: "tt…")` 的引号必须在 JSON 字符串里转义成 `\"`，
        //   写成裸引号会让请求体变成非法 JSON，服务端直接 400（症状是「联想命中但永远没分」）。
        //   在 raw string `#"…"#` 里 `\` 不是转义符，所以这里写 `\"` 得到的就是两个字符 `\"`。
        let body = #"{"query":"query { title(id: \"\#(hit.id)\") { ratingsSummary { aggregateRating } } }"}"#
        guard let url = URL(string: imdbGQL), let data = body.data(using: .utf8) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = data
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://www.imdb.com", forHTTPHeaderField: "Origin")
        request.setValue("imdb-web-next", forHTTPHeaderField: "x-imdb-client-name")
        request.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
        guard let text = await fetchText(request),
              let payload = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let dataNode = root["data"] as? [String: Any],
              let title = dataNode["title"] as? [String: Any],
              let summary = title["ratingsSummary"] as? [String: Any],
              let value = summary["aggregateRating"] as? Double, value > 0 else { return nil }
        return String(format: "%.1f", value)
    }

    // MARK: - ③ 烂番茄：影评人新鲜度 + 观众爆米花

    private static func fetchRotten(_ hit: ImdbHit, _ movie: Movie) async -> (String?, String?) {
        guard let encoded = hit.title.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return (nil, nil) }
        let urlString = rtSearch.replacingOccurrences(of: "{q}", with: encoded)
        guard let url = URL(string: urlString) else { return (nil, nil) }
        var request = URLRequest(url: url)
        request.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        guard let html = await fetchText(request) else { return (nil, nil) }

        // 搜索页列出多个同名条目：全部收集（去重、上限 12），类型匹配（剧→/tv/、电影→/m/）排前，
        // 再逐个用年份护栏筛，最多试 3 个页面。
        // 背景：搜 MobLand 首个链接是 2023 年同名电影，被年份拒绝后旧逻辑直接放弃，
        // 而正确的 2026 剧集页其实排在后面。
        let linkPattern = #"https://www\.rottentomatoes\.com/(m|tv)/[a-z0-9_]+"#
        let regex = try? NSRegularExpression(pattern: linkPattern)
        let ns = html as NSString
        var links: [String] = []
        regex?.enumerateMatches(in: html, range: NSRange(location: 0, length: ns.length)) { match, _, stop in
            guard let match, links.count < 12 else { return }
            let value = ns.substring(with: match.range)
            if !links.contains(value) { links.append(value) }
            if links.count >= 12 { stop.pointee = true }
        }
        guard !links.isEmpty else { return (nil, nil) }

        let wantKind = hit.isTV ? "/tv/" : "/m/"
        let ordered = links.filter { $0.contains(wantKind) } + links.filter { !$0.contains(wantKind) }

        let wantYear = TitleMeta.year(movie)
        for link in ordered.prefix(3) {
            guard let pageURL = URL(string: link) else { continue }
            var pageRequest = URLRequest(url: pageURL)
            pageRequest.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
            pageRequest.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
            guard let page = await fetchText(pageRequest) else { continue }

            // 实测页面有两种年份字段："dateCreated":"2026-02-06" 与 "releaseYear":"2010"。
            // ★dateCreated 后面紧跟 "-"，所以**不能**写成 ([0-9]{4})" —— 那样永远匹配不到，
            //   年份护栏形同虚设，同名翻拍的分数会被错配（已由 ratings-probe 断言兜住）。
            let pageYear = firstCapture(page, pattern: #""dateCreated":"([0-9]{4})"#)
                ?? firstCapture(page, pattern: #""releaseYear":"([0-9]{4})""#)
            if wantYear > 1900, let pageYear, let value = Int(pageYear), abs(wantYear - value) > 2,
               !hit.isTV {
                // 电影：同名/翻拍很多，年份是最有效的错片护栏；差 >2 年宁可不显示也不显示错片。
                // 剧集：RT 页面年份是开播年，源站季条目是当季年份，不能拿来做硬拒绝。
                continue
            }
            let critics = firstCapture(page, pattern: #""criticsScore":\{[^}]*?"scorePercent":"([0-9]+)%""#)
            let audience = firstCapture(page, pattern: #""audienceScore":\{[^}]*?"scorePercent":"([0-9]+)%""#)
            return (critics.map { $0 + "%" }, audience.map { $0 + "%" })
        }
        return (nil, nil)
    }

    // MARK: - ④ Trakt（可选凭据）

    /// 官方 API `GET /{movies|shows}/{tt…}/ratings`，需要 `trakt-api-key` 头。
    /// 没配 client_id 直接返回 nil（**不请求**，避免无意义的 401）。
    private static func fetchTrakt(_ hit: ImdbHit, clientId: String) async -> String? {
        let cid = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cid.isEmpty else { return nil }
        let kind = hit.isTV ? "shows" : "movies"
        let urlString = traktRatings
            .replacingOccurrences(of: "{kind}", with: kind)
            .replacingOccurrences(of: "{id}", with: hit.id)
        guard let url = URL(string: urlString) else { return nil }
        var request = URLRequest(url: url)
        request.setValue(cid, forHTTPHeaderField: "trakt-api-key")
        request.setValue("2", forHTTPHeaderField: "trakt-api-version")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
        guard let text = await fetchText(request),
              let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let value = root["rating"] as? Double, value > 0 else { return nil }
        return String(format: "%.1f", value)
    }

    /// 回归脚本用的探针入口：直接暴露「有没有 client_id」这一层的可断言行为。
    /// 真正需要断的是**没配凭据就绝不发请求**（否则会白吃 401，还可能被 Trakt 记风控）。
    static func traktScoreForProbe(hitId: String, isTV: Bool, clientId: String) async -> String? {
        let hit = ImdbHit(id: hitId, title: "", year: 0, isTV: isTV)
        return await fetchTrakt(hit, clientId: clientId)
    }

    // MARK: - 网络

    private static func fetchText(_ request: URLRequest) async -> String? {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
            if let text = String(data: data, encoding: .utf8) { return text }
            return String(data: data, encoding: .isoLatin1)
        } catch {
            return nil
        }
    }

    private static func firstCapture(_ text: String, pattern: String) -> String? {
        RatingsParsing.firstCapture(text, pattern)
    }

    // MARK: - 身份学习

    private static func learnedIdentity(_ movie: Movie) -> LearnedIdentity? {
        MetaCache.value("titlemeta|\(movie.siteKey)|\(movie.vodId)", as: LearnedIdentity.self)
    }

    private static func learn(_ movie: Movie, _ hit: ImdbHit) {
        let value = LearnedIdentity(imdbId: hit.id, enTitle: hit.title, isTV: hit.isTV, year: hit.year)
        MetaCache.store("titlemeta|\(movie.siteKey)|\(movie.vodId)", value)
        MetaCache.trim(prefix: "titlemeta|", keep: 400)
    }
}

/// 纯解析工具（无副作用、无网络）。
/// 单独抽出来是为了让 `scripts/ratings-probe` 能在 macOS 上直接断言正则行为 ——
/// 这两条正则错了不会崩，只会**静默显示错分**，必须能跑回归。
enum RatingsParsing {
    static func firstCapture(_ text: String, _ pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > 1 else { return nil }
        return ns.substring(with: match.range(at: 1))
    }

    /// IMDb 联想返回是 JSONP：`imdb$xxx({...})` → 剥壳。
    /// 非 JSONP（直接返回 JSON）返回 nil，调用方据此判为「不可用」，绝不猜。
    static func jsonpBody(_ text: String) -> String? {
        guard text.hasPrefix("imdb$"),
              let left = text.firstIndex(of: "("),
              let right = text.lastIndex(of: ")"),
              left < right else { return nil }
        return String(text[text.index(after: left)..<right])
    }
}
