import Foundation

/// TMDB 目录 provider（双主源之一），2026-12-06 本机实测通过。
///
/// 凭据：只需一个 —— v3 API Key 或 v4 读访问令牌（自动识别格式）；存 Keychain 单槽位。
/// 统一 `language=zh-CN`，中文标题/简介/演员名直接可用，减少端侧翻译量。
struct TMDBProvider: CatalogProvider {
    let source: CatalogSource = .tmdb
    private let gate = RequestGate(minimumGap: 0.5)

    private static let base = "https://api.themoviedb.org/3"
    static let imageBase = "https://image.tmdb.org/t/p/"

    /// TMDB 只需要**一个**凭据：v3 API Key 与 v4 读访问令牌是同一种授权的两种写法
    /// （API Key 拼 `api_key=` 查询参数，读访问令牌放 `Authorization: Bearer` 头）。
    /// 所以 Keychain 只留一个槽位，用格式识别是哪一种。
    enum CredentialKind: String, Sendable {
        case bearer
        case apiKey
    }

    struct Credential: Sendable {
        var value: String
        var kind: CredentialKind

        var isEmpty: Bool { value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    enum Credentials {
        /// 单槽位：`tmdb.credential`。旧版本曾分 `tmdb.accessToken` / `tmdb.apiKey` 两槽，
        /// 读取时做一次迁移，成功后删掉旧键。
        static let key = "tmdb.credential"

        static var credential: Credential {
            let stored = KeychainStore.load(key: key)
            if !stored.isEmpty { return Credential(value: stored, kind: kind(of: stored)) }
            // 旧槽位迁移：优先读访问令牌，其次 API Key。
            for legacy in ["tmdb.accessToken", "tmdb.apiKey"] {
                let value = KeychainStore.load(key: legacy)
                if !value.isEmpty {
                    KeychainStore.save(value, key: key)
                    KeychainStore.delete(key: legacy)
                    return Credential(value: value, kind: kind(of: value))
                }
            }
            return Credential(value: "", kind: .bearer)
        }

        static var isConfigured: Bool { !credential.isEmpty }

        /// 保存前调用方已经做过在线校验；这里只做格式识别。
        static func save(_ raw: String) {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            KeychainStore.delete(key: key)
            KeychainStore.delete(key: "tmdb.accessToken")
            KeychainStore.delete(key: "tmdb.apiKey")
            guard !value.isEmpty else { return }
            KeychainStore.save(value, key: key)
        }

        /// v4 读访问令牌是 JWT（含 `.` 分隔段，且通常 > 100 字符）；v3 Key 是 32 位十六进制。
        static func kind(of value: String) -> CredentialKind {
            value.contains(".") ? .bearer : .apiKey
        }
    }

    private var headers: [String: String] {
        var headers = ["Accept": "application/json"]
        let credential = Self.Credentials.credential
        if credential.kind == .bearer, !credential.isEmpty {
            headers["Authorization"] = "Bearer \(credential.value)"
        }
        return headers
    }

    private func url(_ path: String, params: [String: String]) -> String {
        var items = [URLQueryItem(name: "language", value: "zh-CN"),
                     URLQueryItem(name: "include_adult", value: "false")]
        items.append(contentsOf: params.map { URLQueryItem(name: $0.key, value: $0.value) })
        let credential = Self.Credentials.credential
        if credential.kind == .apiKey, !credential.isEmpty {
            items.append(URLQueryItem(name: "api_key", value: credential.value))
        }
        let query = items.map { item -> String in
            let raw = item.value ?? ""
            let value = raw.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? raw
            return "\(item.name)=\(value)"
        }.joined(separator: "&")
        return Self.base + path + "?" + query
    }

    // MARK: - 入口

    func fetch(_ query: CatalogQuery, offset: Int, limit: Int) async throws -> CatalogPage {
        guard Self.Credentials.isConfigured else { throw CatalogError.notConfigured }
        let page = offset / max(1, limit) + 1

        if query.chartType != nil {
            throw CatalogError.notConfigured   // IMDb 榜单由 IMDbProvider 负责；TMDB 不走 chartTitles
        }
        if let kind = query.kind, query.yearFrom != nil || !query.genres.isEmpty || !query.regions.isEmpty {
            return try await discover(query, kind: kind, page: page)
        }
        if let kind = query.kind {
            return try await kindList(kind, page: page, sort: query.sort)
        }
        return try await discover(query, kind: .movie, page: page)
    }

    // MARK: - discover（类型 / 年代 / 地区）

    private func discover(_ query: CatalogQuery, kind: CatalogKind, page: Int) async throws -> CatalogPage {
        let path = Self.tmdbPath(kind)
        var params: [String: String] = [
            "page": "\(page)",
            "vote_count.gte": "200",
            "sort_by": tmdbSort(query.sort)
        ]
        if !query.genres.isEmpty {
            let ids = query.genres.compactMap { CatalogTaxonomy.genre(named: $0)?.tmdbID }
            if !ids.isEmpty { params["with_genres"] = ids.map(String.init).joined(separator: ", ") }
        }
        if let region = query.regions.first, let option = CatalogTaxonomy.region(named: region),
           !option.tmdbCodes.isEmpty {
            params["with_origin_country"] = option.tmdbCodes.joined(separator: "|")
        }
        if let from = query.yearFrom {
            if path == "tv" {
                params["first_air_date.gte"] = "\(from)-01-01"
                params["first_air_date.lte"] = "\(query.yearTo ?? from)-12-31"
            } else {
                params["primary_release_date.gte"] = "\(from)-01-01"
                params["primary_release_date.lte"] = "\(query.yearTo ?? from)-12-31"
            }
        }
        let json = try await CatalogHTTP.json(url("/discover/\(path)", params: params),
                                              headers: headers, gate: gate)
        guard let root = json as? [String: Any] else { throw CatalogError.badResponse }
        return makePage(from: root, kind: kind, pageNumber: page)
    }

    // MARK: - 榜单 / 趋势

    private func kindList(_ kind: CatalogKind, page: Int, sort: String) async throws -> CatalogPage {
        let path: String
        if sort == "trending" {
            path = "/trending/\(Self.tmdbPath(kind))/week"
        } else if Self.tmdbPath(kind) == "tv" {
            path = sort == "U" ? "/tv/popular" : "/tv/top_rated"
        } else {
            path = sort == "U" ? "/movie/popular" : "/movie/top_rated"
        }
        let json = try await CatalogHTTP.json(url(path, params: ["page": "\(page)"]),
                                              headers: headers, gate: gate)
        guard let root = json as? [String: Any] else { throw CatalogError.badResponse }
        return makePage(from: root, kind: kind, pageNumber: page)
    }

    /// 外部 ID 反查中文条目（IMDb `tt…`）。
    ///
    /// 用途（2026-12-13）：首页 IMDb 行要把英文条目换成中文展示。豆瓣搜索对纯英文标题
    /// 经常只返回同名外文条目，而 TMDB `/find` 按 IMDb ID 直查，命中率高且
    /// `language=zh-CN` 直接给中文名 —— 先走这一路，拿到中文标题再去豆瓣反查。
    /// 没有想像 MyAnimeList 的外部源：传 TVDB 编号会张冠李戴，所以只支持 `tt`。
    func findByExternalID(_ id: String) async throws -> CatalogRecord? {
        guard Self.Credentials.isConfigured, id.hasPrefix("tt") else { return nil }
        let json = try await CatalogHTTP.json(
            url("/find/\(id)", params: ["external_source": "imdb_id"]),
            headers: headers, gate: gate
        )
        guard let root = json as? [String: Any] else { return nil }
        if let movie = root.array("movie_results")?.first as? [String: Any] {
            return makeRecord(from: movie, kind: .movie)
        }
        if let tv = root.array("tv_results")?.first as? [String: Any] {
            return makeRecord(from: tv, kind: .tv)
        }
        return nil
    }

    // MARK: - 解析

    private func makePage(from root: [String: Any], kind: CatalogKind, pageNumber: Int) -> CatalogPage {
        let results = (root.array("results") ?? []).compactMap { item -> CatalogRecord? in
            guard let dict = item as? [String: Any] else { return nil }
            return makeRecord(from: dict, kind: kind)
        }
        let totalPages = root.int("total_pages") ?? 1
        return CatalogPage(works: results.map(CatalogMerger.single),
                           hasMore: pageNumber < totalPages,
                           total: root.int("total_results"))
    }

    private func makeRecord(from dict: [String: Any], kind: CatalogKind) -> CatalogRecord? {
        let title = dict.str("title").isEmpty ? dict.str("name") : dict.str("title")
        guard !title.isEmpty else { return nil }
        let original = dict.str("original_title").isEmpty ? dict.str("original_name") : dict.str("original_title")
        let date = dict.str("release_date").isEmpty ? dict.str("first_air_date") : dict.str("release_date")
        let year = date.count >= 4 ? Int(date.prefix(4)) : nil
        let posterPath = dict.str("poster_path")
        let imdbID: String? = nil // discover 不返回 imdb_id；按需在详情里补
        let genreNames: [String] = (dict.array("genre_ids") ?? []).compactMap { raw in
            guard let id = raw as? Int, let name = Self.genreName(id) else { return nil }
            return CatalogTaxonomy.normalizeTMDBGenre(name)
        }
        // ★`origin_country` 是 ISO 代码（US / CN / JP…），展示层要求中文，
        //   所以在解析时就统一换成中文地区名；认不出的代码保留原文。
        let regions = dict.strings("origin_country")
            .map(CatalogTaxonomy.regionName(isoCode:))
            .filter { !$0.isEmpty }
        return CatalogRecord(
            source: .tmdb,
            sourceID: "\(dict.int("id") ?? 0)",
            title: title,
            originalTitle: original,
            year: year,
            poster: posterPath.isEmpty ? "" : Self.imageBase + "w500" + posterPath,
            rating: (dict.double("vote_average") ?? 0) > 0 ? dict.double("vote_average") : nil,
            ratingCount: dict.int("vote_count"),
            kind: kind,
            genres: genreNames,
            regions: regions,
            intro: dict.str("overview"),
            imdbID: imdbID
        )
    }

    /// TMDB `zh-CN` genre id → 中文名（movie/tv 两套 id 在常用项上一致）。
    private static func genreName(_ id: Int) -> String? {
        switch id {
        case 28: return "动作"
        case 12: return "冒险"
        case 16: return "动画"
        case 35: return "喜剧"
        case 80: return "犯罪"
        case 99: return "纪录片"
        case 18: return "剧情"
        case 10751: return "家庭"
        case 14: return "奇幻"
        case 36: return "历史"
        case 27: return "恐怖"
        case 10402: return "音乐"
        case 9648: return "悬疑"
        case 10749: return "爱情"
        case 878: return "科幻"
        case 10770: return "电视电影"
        case 53: return "惊悚"
        case 10752: return "战争"
        case 37: return "西部"
        case 10759: return "动作冒险"
        case 10762: return "儿童"
        case 10763: return "新闻"
        case 10764: return "真人秀"
        case 10765: return "科幻奇幻"
        case 10766: return "肥皂剧"
        case 10767: return "脱口秀"
        case 10768: return "战争政治"
        default: return nil
        }
    }

    private static func tmdbPath(_ kind: CatalogKind) -> String {
        kind == .movie ? "movie" : "tv"
    }

    private func tmdbSort(_ sort: String) -> String {
        switch sort {
        case "U": return "popularity.desc"
        case "latest": return "primary_release_date.desc"
        case "rank": return "vote_count.desc"
        default: return "vote_average.desc"
        }
    }

    // MARK: - 详情

    func detail(_ input: CatalogRecord) async throws -> CatalogRecord {
        guard Self.Credentials.isConfigured else { throw CatalogError.notConfigured }
        let path = input.kind == .movie ? "/movie/\(input.sourceID)" : "/tv/\(input.sourceID)"
        let json = try await CatalogHTTP.json(
            url(path, params: ["append_to_response": "external_ids"]),
            headers: headers, gate: gate
        )
        guard let dict = json as? [String: Any] else { throw CatalogError.badResponse }
        guard let basic = makeRecord(from: dict, kind: input.kind) else { return input }
        var updated = basic
        updated.rating = updated.rating ?? input.rating
        updated.ratingCount = updated.ratingCount ?? input.ratingCount
        if let ext = dict.dict("external_ids") {
            updated.imdbID = ext.str("imdb_id").isEmpty ? input.imdbID : ext.str("imdb_id")
        }
        if let runtime = dict.int("runtime") ?? dict.array("episode_run_time")?.first as? Int {
            _ = runtime
        }
        return updated
    }
}
