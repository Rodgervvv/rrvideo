import Foundation

struct EmbyLoginResult: Sendable {
    var ok = false
    var token = ""
    var userId = ""
    var userName = ""
    var serverName = ""
    var version = ""
    var error = ""
}

actor EmbyRequestGate {
    private var lastRequestAt = Date.distantPast
    private let minimumGap: TimeInterval = 0.4

    func acquire() async {
        while true {
            // 取消后 sleep 会立即抛出，避免在节流窗口内空转。网络层在发送前也检查取消。
            if Task.isCancelled { return }
            let delay = minimumGap - Date().timeIntervalSince(lastRequestAt)
            if delay <= 0 {
                lastRequestAt = Date()
                return
            }
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
    }
}

final class EmbyService: @unchecked Sendable {
    private let network = NetworkClient.shared
    private let cache = DataCache()
    private let gate = EmbyRequestGate()
    private let clientName = "TVBoxHarmony"
    private let clientVersion = "1.0.0"
    private let listLimit = 30
    private let searchLimit = 20
    private let episodeLimit = 500
    private let listFields = "ProductionYear,CommunityRating,Genres,PrimaryImageAspectRatio"
    private let detailFields = "Overview,People,Genres,ProductionYear,CommunityRating,RunTimeTicks,MediaSources"
    private let episodeFields = "Overview,MediaSources"
    var onTokenRefresh: ((String, String, String) -> Void)?

    private func authHeader(_ deviceID: String) -> String {
        "MediaBrowser Client=\"\(clientName)\", Device=\"iOS\", DeviceId=\"\(deviceID)\", Version=\"\(clientVersion)\""
    }

    func login(host: String, account: String, pass: String, deviceID: String) async -> EmbyLoginResult {
        var output = EmbyLoginResult()
        let base = ConfigParser.normalizeHost(host)
        guard base.count >= 8, !account.trimmingCharacters(in: .whitespaces).isEmpty else {
            output.error = "请填写服务器地址与用户名"
            return output
        }
        let device = deviceID.trimmingCharacters(in: .whitespaces).isEmpty ? "tvboxharmony" : deviceID
        await gate.acquire()
        let body = try? JSONSerialization.data(withJSONObject: ["Username": account.trimmingCharacters(in: .whitespaces), "Pw": pass])
        let result: HTTPResult
        do {
            result = try await network.send("POST", urlString: "\(base)/Users/AuthenticateByName",
                                            headers: ["Content-Type": "application/json",
                                                      "X-Emby-Authorization": authHeader(device)],
                                            body: body, timeout: 20)
        } catch {
            output.error = "连接失败：\(error.localizedDescription)"
            return output
        }
        guard (200..<300).contains(result.status) else {
            output.error = explainLoginFailure(status: result.status, body: result.text)
            return output
        }
        guard let object = try? JSONSerialization.jsonObject(with: result.data) as? [String: Any] else {
            output.error = "登录响应解析失败"
            return output
        }
        output.token = object.string("AccessToken")
        if let user = object["User"] as? [String: Any] {
            output.userId = user.string("Id")
            output.userName = user.string("Name")
        }
        guard !output.token.isEmpty, !output.userId.isEmpty else {
            output.error = "登录响应缺少凭证（token/userId）"
            return output
        }

        await gate.acquire()
        if let info = try? await network.send("GET",
                                              urlString: "\(base)/System/Info?api_key=\(query(output.token))",
                                              timeout: 12),
           (200..<300).contains(info.status),
           let dict = try? JSONSerialization.jsonObject(with: info.data) as? [String: Any] {
            output.serverName = dict.string("ServerName")
            output.version = dict.string("Version")
        }
        output.ok = true
        return output
    }

    private func explainLoginFailure(status: Int, body: String) -> String {
        let detail: String
        if let object = try? JSONCleaner.object(from: body) {
            detail = object.string("error", String(body.prefix(120)))
        } else {
            detail = String(body.prefix(120))
        }
        let lowered = detail.lowercased()
        if lowered.contains("device limit") {
            return "该服务器已达到设备数量上限：请删除服务器后台不用的设备，或填入一个已注册的设备 ID"
        }
        if status == 401 { return "用户名或密码不正确" }
        if status == 403 { return detail.isEmpty ? "服务器拒绝登录（403，可能被网关拦截）" : "服务器拒绝登录（403）：\(detail)" }
        if status == 404 { return "地址不对：该服务器没有 Emby 接口" }
        return detail.isEmpty ? "服务器返回 HTTP \(status)" : "服务器返回 HTTP \(status)：\(detail)"
    }

    private func query(_ value: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private func urlOf(_ site: Site, _ path: String) -> String {
        let separator = path.contains("?") ? "&" : "?"
        return "\(site.api)\(path)\(separator)api_key=\(query(site.token))"
    }

    private func request(_ site: Site, _ path: String) async throws -> HTTPResult {
        await gate.acquire()
        return try await network.send("GET", urlString: urlOf(site, path), timeout: 20)
    }

    private func refreshToken(_ site: Site) async throws -> Site {
        let result = await login(host: site.api, account: site.account, pass: site.pass,
                                 deviceID: site.deviceId.isEmpty ? "tvboxharmony" : site.deviceId)
        guard result.ok else {
            throw RRVideoError.http(401, result.error.isEmpty ? "登录凭证已失效" : result.error)
        }
        var refreshed = site
        refreshed.token = result.token
        refreshed.userId = result.userId
        onTokenRefresh?(site.key, result.token, result.userId)
        return refreshed
    }

    private func getData(_ site: Site, path: String, ttl: TimeInterval) async throws -> Data {
        let key = "\(site.key)|\(path)"
        if ttl > 0, let cached = await cache.get(key, ttl: ttl) {
            return cached
        }
        var current = site
        var result = try await request(current, path)
        if result.status == 401 || result.status == 403 {
            current = try await refreshToken(site)
            result = try await request(current, path)
        }
        guard (200..<300).contains(result.status) else {
            let detail = String(result.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
            throw RRVideoError.http(result.status, detail)
        }
        if ttl > 0 {
            await cache.put(key, data: result.data)
        }
        return result.data
    }

    private func getObject(_ site: Site, path: String, ttl: TimeInterval) async throws -> [String: Any] {
        let data = try await getData(site, path: path, ttl: ttl)
        let value = try JSONSerialization.jsonObject(with: data)
        if let object = value as? [String: Any] { return object }
        // /Items/Latest returns a bare array; normalize it to the Items shape used by callers.
        if let array = value as? [[String: Any]] { return ["Items": array] }
        throw RRVideoError.parse("Emby 响应根节点格式不正确")
    }

    private func items(_ object: [String: Any]) -> [[String: Any]] {
        object.array("Items")
    }

    private func items(_ value: Any?) -> [[String: Any]] {
        if let array = value as? [[String: Any]] { return array }
        if let object = value as? [String: Any] { return object.array("Items") }
        return []
    }

    func fetchClasses(site: Site) async throws -> [TypeClass] {
        let object = try await getObject(site, path: "/Users/\(query(site.userId))/Views", ttl: CacheTTL.embyViews)
        var output = [TypeClass(typeId: "latest", typeName: "最近添加")]
        for item in items(object) {
            let id = item.string("Id")
            let name = item.string("Name")
            if !id.isEmpty, !name.isEmpty {
                output.append(TypeClass(typeId: id, typeName: name))
            }
        }
        return output
    }

    func list(site: Site, typeID: String, page: Int, filters: [String: String] = [:]) async throws -> VideoPage {
        if typeID.isEmpty || typeID == "latest" {
            let object = try await getObject(
                site,
                path: "/Users/\(query(site.userId))/Items/Latest?Limit=\(listLimit)&Fields=\(listFields)&ImageTypeLimit=1&EnableImageTypes=Primary",
                ttl: CacheTTL.embyList
            )
            var pageObject = VideoPage()
            let entries = object["Items"] as? [[String: Any]] ?? []
            pageObject.list = entries.map { itemToMovie(site: site, item: $0) }
            pageObject.total = pageObject.list.count
            return pageObject
        }
        let currentPage = max(1, page)
        let start = (currentPage - 1) * listLimit
        let filterQuery = filterQuery(filters)
        let path = "/Users/\(query(site.userId))/Items?ParentId=\(query(typeID))&Recursive=true"
            + "&IncludeItemTypes=Movie,Series&Fields=\(listFields)&ImageTypeLimit=1&EnableImageTypes=Primary"
            + filterQuery + "&StartIndex=\(start)&Limit=\(listLimit)"
        let object = try await getObject(site, path: path, ttl: CacheTTL.embyList)
        var output = VideoPage()
        output.list = items(object).map { itemToMovie(site: site, item: $0) }
        output.page = currentPage
        output.total = object.int("TotalRecordCount", output.list.count)
        output.pageCount = output.total > 0 ? Int(ceil(Double(output.total) / Double(listLimit))) : 1
        return output
    }

    private func filterQuery(_ filters: [String: String]) -> String {
        let sortKey = filters["by"] ?? ""
        var sortBy = "DateCreated"
        var order = sortKey == "name" ? "Ascending" : "Descending"
        switch sortKey {
        case "premiere": sortBy = "PremiereDate"
        case "rating": sortBy = "CommunityRating"
        case "name": sortBy = "SortName"
        case "year": sortBy = "ProductionYear"
        case "random": sortBy = "Random"
        default: break
        }
        if filters["dir"] == "asc" { order = "Ascending" }
        if filters["dir"] == "desc" { order = "Descending" }
        var output = "&SortBy=\(sortBy)&SortOrder=\(order)"
        if let genre = filters["genre"], !genre.isEmpty { output += "&Genres=\(query(genre))" }
        if let rate = filters["rate"], !rate.isEmpty { output += "&OfficialRatings=\(query(rate))" }
        if filters["watched"] == "played" { output += "&Filters=IsPlayed" }
        if filters["watched"] == "unplayed" { output += "&Filters=IsUnplayed" }
        return output
    }

    func fetchFilters(site: Site, parentID: String) async -> [FilterGroup] {
        guard !parentID.isEmpty else { return [] }
        let path = "/Items/Filters?UserId=\(query(site.userId))&ParentId=\(query(parentID))&IncludeItemTypes=Movie,Series"
        guard let object = try? await getObject(site, path: path, ttl: CacheTTL.embyViews) else { return [] }
        var groups: [FilterGroup] = []
        let genres = object.stringArray("Genres")
        if !genres.isEmpty {
            groups.append(FilterGroup(key: "genre", name: "类型",
                                      values: genres.prefix(24).map { FilterValue(v: $0, n: $0) }))
        }
        let ratings = object.stringArray("OfficialRatings")
        if !ratings.isEmpty {
            groups.append(FilterGroup(key: "rate", name: "分级",
                                      values: ratings.prefix(12).map { FilterValue(v: $0, n: $0) }))
        }
        return groups
    }

    func search(site: Site, keyword: String, page: Int = 1) async throws -> VideoPage {
        let currentPage = max(1, page)
        let start = (currentPage - 1) * searchLimit
        let path = "/Search/Hints?SearchTerm=\(query(keyword))&UserId=\(query(site.userId))"
            + "&IncludeItemTypes=Movie,Series&Limit=\(searchLimit)&StartIndex=\(start)"
        let object = try await getObject(site, path: path, ttl: CacheTTL.embySearch)
        var output = VideoPage()
        if let hints = object["SearchHints"] as? [[String: Any]] {
            output.list = hints.compactMap { hint -> Movie? in
                let movie = hintToMovie(site: site, hint: hint)
                return movie.vodId.isEmpty || movie.name.isEmpty ? nil : movie
            }
        }
        output.page = currentPage
        output.total = object.int("TotalRecordCount", output.list.count)
        output.pageCount = output.total > 0 ? Int(ceil(Double(output.total) / Double(searchLimit))) : 1
        return output
    }

    func detail(site: Site, id: String) async throws -> Movie? {
        let object = try await getObject(
            site,
            path: "/Users/\(query(site.userId))/Items/\(query(id))?Fields=\(detailFields)",
            ttl: CacheTTL.embyDetail
        )
        var movie = itemToMovie(site: site, item: object)
        guard !movie.name.isEmpty else { return nil }
        if let people = object["People"] as? [[String: Any]] {
            var actors: [String] = []
            var directors: [String] = []
            for person in people {
                let name = person.string("Name")
                guard !name.isEmpty else { continue }
                if person.string("Type") == "Director" {
                    directors.append(name)
                } else if person.string("Type") == "Actor", actors.count < 5 {
                    actors.append(name)
                }
            }
            movie.actor = actors.joined(separator: "、")
            movie.director = directors.joined(separator: "、")
        }
        var groups: [PlayGroup] = []
        if object.string("Type") == "Series" {
            let episodes = try await getObject(
                site,
                path: "/Shows/\(query(id))/Episodes?UserId=\(query(site.userId))&Fields=\(episodeFields)&Limit=\(episodeLimit)",
                ttl: CacheTTL.embyDetail
            )
            groups = groupEpisodes(site: site, items: items(episodes))
            let total = groups.reduce(0) { $0 + $1.episodes.count }
            if total > 0 { movie.remarks = "全 \(total) 集" }
        } else {
            groups = movieGroups(site: site, item: object)
        }
        if !groups.isEmpty {
            let encoded = PlayListParser.encode(groups)
            movie.playFrom = encoded.0
            movie.playUrl = encoded.1
        }
        return movie
    }

    private func itemToMovie(site: Site, item: [String: Any]) -> Movie {
        var movie = Movie()
        movie.siteKey = site.key
        movie.vodId = item.string("Id")
        movie.name = item.string("Name")
        movie.typeName = item.string("Type") == "Series" ? "电视剧" : "电影"
        movie.year = item.string("ProductionYear")
        movie.content = item.string("Overview")
        movie.pic = pictureURL(site: site, id: movie.vodId, tag: primaryTag(item))
        let genres = item.stringArray("Genres")
        if !genres.isEmpty {
            movie.remarks = genres.prefix(3).joined(separator: "·")
        } else if !movie.year.isEmpty {
            movie.remarks = "\(movie.year) 年"
        }
        movie.actor = ""
        movie.director = ""
        return movie
    }

    private func hintToMovie(site: Site, hint: [String: Any]) -> Movie {
        var movie = Movie()
        movie.siteKey = site.key
        movie.vodId = hint.string("ItemId")
        movie.name = hint.string("Name")
        movie.typeName = hint.string("Type") == "Series" ? "电视剧" : "电影"
        movie.year = hint.string("ProductionYear")
        movie.remarks = hint.string("Type") == "Series" ? "剧集" : "电影"
        movie.pic = pictureURL(site: site, id: movie.vodId, tag: primaryTag(hint))
        return movie
    }

    private func primaryTag(_ item: [String: Any]) -> String {
        let direct = item.string("PrimaryImageTag")
        if !direct.isEmpty { return direct }
        if let tags = item["ImageTags"] as? [String: Any] {
            return tags.string("Primary")
        }
        return ""
    }

    private func pictureURL(site: Site, id: String, tag: String) -> String {
        guard !id.isEmpty else { return "" }
        var url = "\(site.api)/Items/\(query(id))/Images/Primary?maxHeight=720&quality=90"
        if !tag.isEmpty { url += "&tag=\(query(tag))" }
        return "\(url)&api_key=\(query(site.token))"
    }

    private func absoluteURL(site: Site, path: String) -> String {
        guard !path.isEmpty else { return "" }
        if path.hasPrefix("http://") || path.hasPrefix("https://") { return path }
        return site.api + (path.hasPrefix("/") ? "" : "/") + path
    }

    private func directURL(site: Site, item: [String: Any]) -> String {
        guard let sources = item["MediaSources"] as? [[String: Any]] else { return "" }
        for source in sources {
            let value = source.string("DirectStreamUrl")
            if !value.isEmpty { return absoluteURL(site: site, path: value) }
        }
        return ""
    }

    private func movieGroups(site: Site, item: [String: Any]) -> [PlayGroup] {
        guard let sources = item["MediaSources"] as? [[String: Any]] else { return [] }
        var groups: [PlayGroup] = []
        for (index, source) in sources.enumerated() {
            let raw = source.string("DirectStreamUrl")
            guard !raw.isEmpty else { continue }
            let name: String
            if sources.count > 1 {
                let sourceName = source.string("Name")
                name = sourceName.isEmpty ? "版本\(index + 1)" : sourceName
            } else {
                name = "Emby"
            }
            groups.append(PlayGroup(from: name,
                                    episodes: [Episode(name: "正片", url: absoluteURL(site: site, path: raw))]))
        }
        return groups
    }

    private func groupEpisodes(site: Site, items: [[String: Any]]) -> [PlayGroup] {
        struct Entry {
            var season: Int
            var number: Int
            var episode: Episode
        }
        var entries: [Entry] = []
        for item in items {
            guard !directURL(site: site, item: item).isEmpty else { continue }
            let season = max(1, item.int("ParentIndexNumber", 1))
            let number = item.int("IndexNumber", entries.count + 1)
            let serverName = item.string("Name")
            let name = number > 0 ? "第\(number)集" : (serverName.isEmpty ? "第\(entries.count + 1)集" : serverName)
            let url = directURL(site: site, item: item)
            entries.append(Entry(season: season, number: number, episode: Episode(name: name, url: url)))
        }
        let seasons = Dictionary(grouping: entries, by: \.season).keys.sorted()
        return seasons.compactMap { season in
            let episodes = (Dictionary(grouping: entries, by: \.season)[season] ?? [])
                .sorted { $0.number < $1.number }
                .map(\.episode)
            guard !episodes.isEmpty else { return nil }
            return PlayGroup(from: seasons.count > 1 ? "第\(season)季" : "Emby", episodes: episodes)
        }
    }
}
