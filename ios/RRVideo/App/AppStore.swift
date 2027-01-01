import Foundation
import Combine

@MainActor
final class AppStore: ObservableObject {
    /// 仅复用已脱敏的值快照。包括嵌套站点在内的配置写入都会触发 didSet。
    private var persistedConfigs: [ConfigEntry]?
    @Published private(set) var configs: [ConfigEntry] {
        didSet { persistedConfigs = nil }
    }
    @Published private(set) var activeConfigID: UUID?
    @Published private(set) var activeSiteKey: String?
    @Published private(set) var favorites: [SavedMovie]
    @Published private(set) var history: [HistoryItem]
    @Published private(set) var resumes: [String: ResumeSpot]
    @Published private(set) var watchlist: [WatchlistItem]
    @Published private(set) var playlistBookmarks: [PlaylistBookmark]
    /// 已看过（2026-12-13）：手动标记 + 播放完成度 >95% 自动标记。
    /// `@Published` 让海报墙（`PosterWallModel`）与卡片标记能随标记变化刷新。
    @Published private(set) var watchHistory: WatchHistoryStore
    @Published var settings: AppSettings
    @Published var lastError: String?
    /// 最近一次快捷接入的结果摘要；只描述已确认的事实，不把尚未探测的源说成失败。
    @Published private(set) var lastConnectionSummary: ConnectionSummary?

    struct ConnectionSummary: Equatable, Sendable {
        var configName: String
        var connectedSites: Int
        var uncheckedSites: Int
    }

    let sourceService = SourceService()
    private let fileStore: AppFileStore
    /// 源规划器：默认源 / 可搜索集 / 聚合集 / 换源候选的**唯一**推导入口。
    let planner = SourcePlanner()
    /// 上一次 load() 的快照修复诊断（诊断页可读）。
    private(set) var snapshotReport = SnapshotLoadReport()

    init(fileStore: AppFileStore? = nil) {
        #if DEBUG
        let testArgs = ProcessInfo.processInfo.arguments
        let onboardingTestID = testArgs.firstIndex(of: "-offlineOnboarding")
            .flatMap { testArgs.dropFirst($0 + 1).first }
            .flatMap(UUID.init(uuidString:))
        let isUITest = onboardingTestID != nil || testArgs.contains("-offlinePosterWall") || testArgs.contains("-offlineClassic")
        #else
        let isUITest = false
        #endif
        var storage = fileStore
        #if DEBUG
        // UI 回放不读、也不覆盖当前安装的订阅、观看历史和设置。
        let offlineWall = testArgs.contains("-offlinePosterWall")
        let offlineClassic = testArgs.contains("-offlineClassic")
        if isUITest {
            storage = AppFileStore(directory: FileManager.default.temporaryDirectory
                .appendingPathComponent((onboardingTestID ?? UUID()).uuidString))
        }
        #endif
        self.fileStore = storage ?? AppFileStore()
        var loaded = self.fileStore.load()
        for configIndex in loaded.configs.indices {
            for siteIndex in loaded.configs[configIndex].sites.indices {
                let key = loaded.configs[configIndex].sites[siteIndex].key
                let token = KeychainStore.load(key: KeychainStore.tokenKey(key))
                let password = KeychainStore.load(key: KeychainStore.passwordKey(key))
                if !token.isEmpty { loaded.configs[configIndex].sites[siteIndex].token = token }
                if !password.isEmpty { loaded.configs[configIndex].sites[siteIndex].pass = password }
            }
        }
        configs = loaded.configs
        let storedConfig = loaded.activeConfigID.flatMap { id in loaded.configs.first { $0.id == id } }
        let fallbackConfig = storedConfig ?? loaded.configs.first
        activeConfigID = fallbackConfig?.id
        if let siteKey = loaded.activeSiteKey,
           fallbackConfig?.sites.contains(where: { $0.key == siteKey }) == true {
            activeSiteKey = siteKey
        } else {
            activeSiteKey = fallbackConfig?.playableSites.first?.key ?? fallbackConfig?.sites.first?.key
        }
        favorites = loaded.favorites
        history = loaded.history
        resumes = loaded.resumes
        watchlist = loaded.watchlist
        playlistBookmarks = loaded.playlistBookmarks
        watchHistory = loaded.watchHistory ?? WatchHistoryStore()
        settings = loaded.settings
        // 启动时把并发上限交给调度器（以后由 saveSettings 持续同步）。
        let initialConcurrency = loaded.settings.searchConcurrency
        Task { await SourceScheduler.shared.setLimit(initialConcurrency) }
        // 到期解除：7 天前的降权自动恢复（每次启动做一次，不占额外成本）。
        SourceHealthStore.shared.expireDemotions()
        #if DEBUG
        // UI 测试用：每次启动清空播放历史/续播，避免上一个用例留下的进度改变播放起点。
        if ProcessInfo.processInfo.arguments.contains("-resetPlaybackHistory") {
            history = []
            resumes = [:]
            watchHistory = WatchHistoryStore()
        }
        // UI 回归只读临时快照；海报墙/经典首页与假源注入彼此独立。
        let args = ProcessInfo.processInfo.arguments
        if offlineWall || offlineClassic {
            settings.posterWallEnabled = offlineWall
        }
        if args.contains("-offlineMockSource") {
            let site = Site.cms(key: "ui-mock", name: "本地假源",
                                api: "http://127.0.0.1:8799/api.php/provide/vod/")
            let config = ConfigEntry(name: "本地假源", sites: [site])
            configs = [config]
            activeConfigID = config.id
            activeSiteKey = site.key
        } else if offlineClassic {
            let site = Site.cms(key: "ui-classic-empty", name: "空片源",
                                api: "http://127.0.0.1:8799/api.php/provide/vod/")
            let config = ConfigEntry(name: "空片源", sites: [site])
            configs = [config]
            activeConfigID = config.id
            activeSiteKey = site.key
        }
        if offlineWall, args.contains("-offlineSearch") {
            let sites = ["fast", "slow"].map { Site.cms(key: "ui-\($0)", name: $0, api: "https://\($0).invalid/") }
            let config = ConfigEntry(name: "搜索回放", sites: sites)
            configs = [config]
            activeConfigID = config.id
            activeSiteKey = sites[0].key
        } else if offlineWall, configs.isEmpty {
            let config = ConfigEntry(name: "目录回归", sites: [])
            configs = [config]
            activeConfigID = config.id
        }
        if !offlineWall, args.contains("-posterWallMock") {
            settings.posterWallEnabled = true
            if let index = args.firstIndex(of: "-tmdbToken"), args.indices.contains(index + 1) {
                let token = args[index + 1]
                TMDBProvider.Credentials.save(token)
            }
            if !configs.contains(where: { $0.sourceURL.contains("127.0.0.1:8799") }) {
                try? addCMSSource(name: "假源", apiURL: "http://127.0.0.1:8799/api.php/provide/vod/")
            }
        }
        #endif

        sourceService.emby.onTokenRefresh = { [weak self] siteKey, token, userId in
            Task { @MainActor [weak self] in
                self?.applyRefreshedEmbyCredentials(siteKey: siteKey, token: token, userId: userId)
            }
        }
        // Do this during startup, not from the first rendered screen: restored navigation
        // can bypass RootView's onAppear while the snapshot still needs migration.
        if storage == nil && !isUITest { bootstrapIfNeeded() }
    }

    var activeConfig: ConfigEntry? {
        configs.first { $0.id == activeConfigID }
    }

    var activeSites: [Site] {
        activeConfig?.sites ?? []
    }

    var activeSite: Site? {
        if let activeSiteKey, let site = activeSites.first(where: { $0.key == activeSiteKey }) {
            return site
        }
        return activeConfig?.playableSites.first ?? activeSites.first
    }

    var playableSites: [Site] {
        activeSites.filter(\.isPlayableSource)
    }

    /// 搜索用的源集：**统一走 SourcePlanner**（当前源置顶 + 健康优先 + 排除 blocked/banned，
    /// 默认排除 demoted，并受 `searchSiteLimit` 限制）。不要再在视图里自己 filter。
    var searchableSites: [Site] {
        planner.searchableSites(plannerInput)
    }

    /// 目录解析（新版首页「找片源」）用的源集：**不按 `searchSiteLimit` 截断**，
    /// 由 `CatalogResolver` 按并发数分批往下找。过滤与排序同 `searchableSites`。
    var resolveSites: [Site] {
        planner.resolveCandidates(plannerInput)
    }

    /// 换源面板与自动换源候选（按健康分排序）。
    var switchCandidates: [Site] {
        planner.switchCandidates(plannerInput)
    }

    var autoSwitchCandidates: [Site] {
        planner.autoSwitchCandidates(plannerInput)
    }

    /// 规划器的输入：把当前配置、当前源与设置打包成一次快照。
    var plannerInput: SourcePlanner.Input {
        SourcePlanner.Input(sites: activeSites,
                            activeSiteKey: activeSiteKey,
                            settings: settings,
                            activeStillHealthy: activeSiteKey.map {
                                SourceHealthStore.shared.state(for: $0).usable
                            } ?? false)
    }

    var hasSources: Bool { !playableSites.isEmpty }
    var favoriteCount: Int { favorites.count }
    var historyCount: Int { history.count }

    /// 按 siteKey 找回站点。
    ///
    /// ★解析顺序（2026-11-29 修）：
    ///   1) 当前配置里精确命中 → 用它
    ///   2) 其它配置里**唯一**命中 → 用它
    ///   3) **多处命中 → 返回 nil 并记一条歧义**：不能再按 configs 数组顺序取第一个，
    ///      否则会把 A 源的 api 配给 B 源的 vodId（跨仓同 key 时必然发生）。
    func site(for key: String) -> Site? {
        if let activeConfig, let site = activeConfig.sites.first(where: { $0.key == key }) {
            return site
        }
        let matches = configs.flatMap { $0.sites.filter { $0.key == key } }
        if matches.count == 1 { return matches[0] }
        if matches.count > 1 {
            lastError = "片源「\(key)」在多个配置里重名，已使用当前配置里的那一份"
            return matches.first
        }
        return nil
    }

    /// 精确解析：优先带配置上下文（`Movie.originConfigID`），拿不到再退回 key 查找。
    /// 用于「某部片的详情要拿它自己那个源的 parseRules」这种必须精确的场景。
    func resolveSite(for movie: Movie) -> Site? {
        if let originID = movie.originConfigID,
           let config = configs.first(where: { $0.id == originID }),
           let site = config.sites.first(where: { $0.key == movie.siteKey }) {
            return site
        }
        return site(for: movie.siteKey)
    }

    /// parseRules 同样要按「当前配置优先」解析 —— `Movie.originConfigID` 只救 Movie，
    /// 救不了规则；跨配置同 key 时按数组顺序取会拿 A 源规则解析 B 源。
    func parseRules(for site: Site) -> [ParseRule] {
        if let activeConfig, activeConfig.sites.contains(where: { $0.key == site.key }) {
            return activeConfig.parseRules ?? []
        }
        let owners = configs.filter { $0.sites.contains(where: { $0.key == site.key }) }
        if owners.count == 1 { return owners[0].parseRules ?? [] }
        return owners.first?.parseRules ?? []
    }

    func selectConfig(_ config: ConfigEntry) {
        activeConfigID = config.id
        if !config.sites.contains(where: { $0.key == activeSiteKey }) {
            // ★走规划器而不是 `playableSites.first`：滞后保护与健康排序统一在这里生效。
            let input = SourcePlanner.Input(sites: config.sites,
                                            activeSiteKey: nil,
                                            settings: settings,
                                            activeStillHealthy: false)
            activeSiteKey = planner.pickDefault(input).site?.key
                ?? config.playableSites.first?.key ?? config.sites.first?.key
        }
        persist()
    }

    /// - parameter force: 强行选用（2026-11-30 用户要求）：跳过「结构不可运行」的拦截，
    ///   让用户自己承担选了死源后首页加载失败的后果（首页有 加载失败+重试 出口）。
    func selectSite(_ site: Site, force: Bool = false) {
        guard force || site.isPlayableSource else {
            lastError = site.unsupported.isEmpty ? "该源当前不可用" : site.unsupported
            return
        }
        activeSiteKey = site.key
        persist()
    }

    func addTVBoxConfig(urlString: String, displayName: String) async throws {
        _ = try await importTVBox(urlString: urlString, displayName: displayName)
    }

    enum TVBoxImportResult: Sendable {
        case imported(String)
        /// 多仓导入完成：带逐仓报告（摘要 UI 展示「N 站 · M 可用 · K 排除」）。
        case multiRepo(name: String, reports: [RepoImportReport])
        case repos([ConfigRepo])
    }

    /// 多仓导入：抓全部仓 → 排序 → 只激活最优单仓 + 合并前 `mergeRepoLimit` 个。
    /// 只**构建**配置条目，不落库（导入与「编辑配置 → 换订阅地址」共用）。
    private func makeMultiRepoEntry(_ repos: [ConfigRepo], displayName: String,
                                    entryURL: String, probe: Bool) async throws -> (ConfigEntry, [RepoImportReport]) {
        let coordinator = ImportCoordinator()
        let outcome = await coordinator.importAll(repos: repos,
                                                  probe: probe,
                                                  mergeLimit: settings.mergeRepoLimit,
                                                  settings: settings)
        try Task.checkCancellation()
        guard let active = outcome.reports.first(where: { $0.isActive }) else {
            throw RRVideoError.unsupported("多仓里的仓库都不可用（共尝试 \(outcome.reports.count) 个）")
        }

        // 合并仓的站点：跨仓同 key 一律命名空间化，避免 deduplicateSites 静默丢站。
        var mergedSites: [Site] = []
        var mergedRules: [ParseRule] = []
        var seenKeys = Set<String>()
        for report in outcome.reports where report.isMerged {
            for var site in report.sites {
                if !seenKeys.insert(site.key).inserted {
                    let namespaced = SourceIdentity.namespacedKey(site.key, repoID: report.repoID)
                    site.key = namespaced
                    seenKeys.insert(namespaced)
                }
                mergedSites.append(site)
            }
            mergedRules.append(contentsOf: report.parseRules)
        }
        // 站点上限 600：按「可播优先」截断，避免一次导入把首页拖垮。
        if mergedSites.count > 600 {
            mergedSites.sort { lhs, rhs in
                let l = SourceCapabilityResolver.resolve(lhs).playable ? 1 : 0
                let r = SourceCapabilityResolver.resolve(rhs).playable ? 1 : 0
                return l > r
            }
            mergedSites = Array(mergedSites.prefix(600))
        }
        guard !mergedSites.isEmpty else {
            throw RRVideoError.unsupported("选中的仓库里没有可导入的源")
        }

        let name = displayName.trimmingCharacters(in: .whitespaces).isEmpty ? active.repo.name : displayName
        let entry = ConfigEntry(name: name,
                                kind: .tvbox,
                                sourceURL: active.finalURL,
                                sites: deduplicateSites(mergedSites),
                                parseRules: mergedRules.isEmpty ? nil : mergedRules,
                                repos: outcome.reports.map(\.repo),
                                repoURL: active.repo.url,
                                activeRepoID: active.repoID,
                                enabledRepoIDs: outcome.mergedRepoIDs)
        return (entry, outcome.reports)
    }

    /// 导入 TVBox 配置。
    ///
    /// 多仓入口（`urls` / `storeHouse` / 顶层数组）：**抓全部仓库**（不再只试前 6 个），
    /// 逐仓落目录、按「可播数 + 协议结构 + 测速」排序，**默认只激活最优单仓**（用户 2026-11-29 定稿），
    /// 其余仓留在目录里可随时切换或合并。导入结果带逐仓报告，供摘要 UI 展示。
    @discardableResult
    func importTVBox(urlString: String, displayName: String) async throws -> TVBoxImportResult {
        let (entry, reports) = try await makeTVBoxEntry(urlString: urlString, displayName: displayName)
        addConfig(entry)
        if let reports {
            return .multiRepo(name: entry.name, reports: reports)
        }
        return .imported(entry.name)
    }

    func connectTVBox(urlString: String) async throws {
        let (entry, _) = try await makeTVBoxEntry(urlString: urlString, displayName: "", quick: true)
        try await connectAndSave(entry)
    }

    func connectCMS(urlString: String, name: String) async throws {
        try await connectAndSave(makeCMSEntry(name: name, apiURL: urlString))
    }

    private func connectAndSave(_ entry: ConfigEntry) async throws {
        let candidates = entry.playableSites.filter { SourceCapabilityResolver.resolve($0).playable }
        guard !candidates.isEmpty else { throw RRVideoError.unsupported("配置里没有支持的片源。") }
        let connected = await firstReachableLibrary(candidates)
        try Task.checkCancellation()
        guard let (site, page) = connected else {
            throw RRVideoError.unsupported("暂时读不到片库，请检查网络或更换配置链接。")
        }

        var updated = makeSnapshot()
        updated.configs.insert(entry, at: 0)
        updated.activeConfigID = entry.id
        updated.activeSiteKey = site.key
        try fileStore.save(updated)

        RLog.onboarding.info("Quick connect verified \(entry.id, privacy: .public), site \(site.key, privacy: .public), movies \(page.list.count, privacy: .public)")
        activateNewConfig(entry, siteKey: site.key)
        lastConnectionSummary = ConnectionSummary(configName: entry.name,
                                                  connectedSites: 1,
                                                  uncheckedSites: max(0, candidates.count - 1))
    }

    private enum LibraryCheck: Sendable {
        case response(Site, VideoPage)
        case unavailable
        case deadline
    }

    private func firstReachableLibrary(_ candidates: [Site]) async -> (Site, VideoPage)? {
        let service = sourceService
        let check: @Sendable (Site) async -> LibraryCheck = { site in
            guard let page = try? await service.list(site: site, typeID: "", page: 1, fresh: true) else {
                return .unavailable
            }
            if page.list.contains(where: { !$0.name.isEmpty }) {
                return .response(site, page)
            }
            if let category = page.classes.first(where: { !$0.typeId.isEmpty }),
               let categoryPage = try? await service.list(site: site, typeID: category.typeId, page: 1, fresh: true),
               categoryPage.list.contains(where: { !$0.name.isEmpty }) {
                return .response(site, categoryPage)
            }
            return .unavailable
        }

        return await withTaskGroup(of: LibraryCheck.self) { group in
            defer { group.cancelAll() }
            group.addTask {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                return .deadline
            }
            let concurrency = min(3, candidates.count)
            for site in candidates.prefix(concurrency) {
                group.addTask { await check(site) }
            }
            var remaining = concurrency
            var pending = candidates.dropFirst(concurrency).makeIterator()

            for await result in group {
                guard !Task.isCancelled else { return nil }
                switch result {
                case .deadline:
                    return nil
                case .response(let site, let page):
                    return (site, page)
                case .unavailable:
                    break
                }
                if let next = pending.next() {
                    group.addTask { await check(next) }
                } else {
                    remaining -= 1
                    if remaining == 0 { return nil }
                }
            }
            return nil
        }
    }

    /// 构建 TVBox 配置条目（不落库）。导入与「编辑配置」共用同一条解析链。
    private func makeTVBoxEntry(urlString: String, displayName: String,
                                quick: Bool = false) async throws -> (ConfigEntry, [RepoImportReport]?) {
        let normalized = normalizeHTTPURL(urlString)
        guard !normalized.isEmpty else { throw RRVideoError.invalidURL("请填写配置地址") }
        let text = try await NetworkClient.shared.fetchText(urlString: normalized, timeout: quick ? 12 : 25)
        if let repos = try? ConfigParser.extractRepos(text, baseURL: normalized), !repos.isEmpty {
            let (entry, reports) = try await makeMultiRepoEntry(repos, displayName: displayName,
                                                                entryURL: normalized,
                                                                probe: !quick && settings.sourceProbeOnImport)
            return (entry, reports)
        }
        if Self.looksLikeHTML(text) {
            throw RRVideoError.unsupported(SourceCapabilityCopy.copy(for: .htmlPage).detail)
        }
        let parsed = try ConfigParser.parse(text, configName: displayName, baseURL: normalized)
        guard parsed.sites.contains(where: \.isPlayableSource) else {
            throw RRVideoError.unsupported(SourceCapabilityCopy.copy(for: .emptyConfig).detail)
        }
        let uniqueSites = deduplicateSites(parsed.sites)
        let finalName = displayName.trimmingCharacters(in: .whitespaces).isEmpty ? parsed.configName : displayName
        let entry = ConfigEntry(name: finalName, kind: .tvbox, sourceURL: normalized,
                                sites: uniqueSites, parseRules: parsed.parseRules)
        return (entry, nil)
    }

    /// 抓取一个仓库并生成配置条目。
    /// - depth: 允许再展开一层「仓库本身又是多仓」的情况（很多合集就是这样套的）。
    private func makeRepoEntry(repo: ConfigRepo, allRepos: [ConfigRepo]?,
                               displayName: String, depth: Int = 0) async throws -> (ConfigEntry, [ConfigRepo]) {
        let text = try await NetworkClient.shared.fetchText(urlString: repo.url, timeout: 18)
        var repoList = allRepos
        var target = repo

        // 仓库又是多仓：展开它的仓库表，并把子仓库并进可切换列表（名字加前缀）。
        if depth < 2,
           let nested = try? ConfigParser.extractRepos(text, baseURL: repo.url),
           !nested.isEmpty {
            let prefixed = nested.map {
                ConfigRepo(name: "\(repo.name) / \($0.name)", url: $0.url)
            }
            repoList = (allRepos ?? []) + prefixed
            target = prefixed[0]
            return try await makeRepoEntry(repo: target, allRepos: repoList,
                                           displayName: displayName, depth: depth + 1)
        }

        if Self.looksLikeHTML(text) {
            throw RRVideoError.unsupported("仓库「\(repo.name)」返回的是网页，不是配置")
        }
        let name = displayName.trimmingCharacters(in: .whitespaces).isEmpty ? target.name : displayName
        let parsed = try ConfigParser.parse(text, configName: name, baseURL: target.url)
        guard parsed.sites.contains(where: \.isPlayableSource) else {
            throw RRVideoError.unsupported("仓库「\(target.name)」只包含当前版本不支持的源")
        }
        let entry = ConfigEntry(name: name, kind: .tvbox, sourceURL: target.url,
                                sites: deduplicateSites(parsed.sites),
                                parseRules: parsed.parseRules,
                                repos: repoList, repoURL: target.url)
        return (entry, repoList ?? [])
    }

    static func looksLikeHTML(_ text: String) -> Bool {
        let head = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return head.hasPrefix("<!doctype") || head.hasPrefix("<html") || head.hasPrefix("<?xml")
    }

    /// 在已有配置上切换多仓仓库：抓取新仓库并替换源，仓库表保持不变。
    func switchRepo(configID: UUID, repo: ConfigRepo) async throws {
        guard configs.contains(where: { $0.id == configID }) else {
            throw RRVideoError.unsupported("配置不存在")
        }
        let text = try await NetworkClient.shared.fetchText(urlString: repo.url, timeout: 25)
        if Self.looksLikeHTML(text) {
            throw RRVideoError.unsupported("仓库「\(repo.name)」返回的是网页（下载页/导航页），不是配置")
        }
        let parsed = try ConfigParser.parse(text, configName: repo.name, baseURL: repo.url)
        try applyRepo(parsed, repo: repo, configID: configID)
    }

    private func applyRepo(_ parsed: ParsedConfig, repo: ConfigRepo, configID: UUID) throws {
        guard let index = configs.firstIndex(where: { $0.id == configID }) else {
            throw RRVideoError.unsupported("配置不存在")
        }
        guard parsed.sites.contains(where: \.isPlayableSource) else {
            throw RRVideoError.unsupported("仓库「\(repo.name)」只包含当前版本不支持的源")
        }
        var config = configs[index]
        config.sourceURL = repo.url
        config.repoURL = repo.url
        config.activeRepoID = SourceIdentity.repoID(for: repo.url)
        config.sites = deduplicateSites(parsed.sites)
        config.parseRules = parsed.parseRules
        configs[index] = config
        if activeConfigID == configID {
            // ★走规划器（滞后保护 + 健康排序），不要直接取 playableSites.first。
            let input = SourcePlanner.Input(sites: config.sites, activeSiteKey: nil,
                                            settings: settings, activeStillHealthy: false)
            activeSiteKey = planner.pickDefault(input).site?.key
                ?? config.sites.first(where: \.isPlayableSource)?.key
                ?? config.sites.first?.key
        }
        persist()
    }

    /// 刷新当前仓：重新抓取并替换源，但保留用户的改名与删除（`deletedKeys`）。
    @discardableResult
    func refreshActiveRepo(configID: UUID) async -> RepoImportReport? {
        guard let index = configs.firstIndex(where: { $0.id == configID }) else { return nil }
        let config = configs[index]
        if let repos = config.repos, !repos.isEmpty {
            guard let repo = Self.activeRepo(for: config, in: repos) else {
                // 多仓目录仍在，但激活仓已丢失/失配：不能退回整表替换，
                // 否则 `applyRepo` 会覆盖用户改名并让 `deletedKeys` 里的源复活。
                var report = RepoImportReport(repo: repos[0],
                                               repoID: SourceIdentity.repoID(for: repos[0].url),
                                               finalURL: repos[0].url)
                report.errorText = "当前配置缺少有效的激活仓库，无法刷新。请先在「切换仓库」中重新选择一个仓库。"
                return report
            }
            return await refreshRepo(repo, configID: configID)
        } else {
            // 没有目录信息（老配置）：退化成按 repoURL 抓一次。
            guard let raw = config.repoURL ?? (config.sourceURL.isEmpty ? nil : config.sourceURL),
                  !raw.isEmpty
            else { return nil }
            let repo = ConfigRepo(name: config.name, url: raw)
            return await refreshRepo(repo, configID: configID)
        }
    }

    private static func activeRepo(for config: ConfigEntry, in repos: [ConfigRepo]) -> ConfigRepo? {
        if let activeID = config.activeRepoID,
           let repo = repos.first(where: { SourceIdentity.repoID(for: $0.url) == activeID }) {
            return repo
        }
        let candidates = [config.repoURL, config.sourceURL].compactMap { $0 }
        return repos.first { repo in
            candidates.contains(repo.url)
                || candidates.contains { SourceIdentity.repoID(for: $0) == SourceIdentity.repoID(for: repo.url) }
        }
    }

    private func refreshRepo(_ repo: ConfigRepo, configID: UUID) async -> RepoImportReport? {
        let activeID = SourceIdentity.repoID(for: repo.url)
        // fetchRepo 会更新目录；先保留旧名字，用来区分用户改名和上游改名。
        let previous = SourceCatalog.shared.repo(activeID)?.sites ?? []
        var report = await ImportCoordinator.fetchRepo(repo)
        guard !Task.isCancelled, let current = configs.first(where: { $0.id == configID }),
              current.repos?.contains(repo) != false else { return nil }
        guard report.errorText == nil else { return report }
        let sites = Self.refreshedSites(report, current: current, previous: previous)
        do {
            try applyRepo(ParsedConfig(sites: sites, parseRules: report.parseRules), repo: repo, configID: configID)
        } catch {
            report.errorText = error.localizedDescription
        }
        return report
    }

    static func refreshedSites(_ report: RepoImportReport, current: ConfigEntry, previous: [Site]) -> [Site] {
        let deleted = Set(current.deletedKeys ?? [])
        let upstream = Dictionary(previous.map { ($0.key, $0.name) }, uniquingKeysWith: { first, _ in first })
        let local = Dictionary(current.sites.compactMap { site -> (String, String)? in
            guard site.extras?.repoID == nil || site.extras?.repoID == report.repoID,
                  site.name != upstream[site.key] else { return nil }
            return (site.key, site.name)
        }, uniquingKeysWith: { first, _ in first })
        return report.sites.compactMap { site in
            guard !deleted.contains(site.key) else { return nil }
            var refreshed = site
            if let name = local[site.key] { refreshed.name = name }
            return refreshed
        }
    }

    /// 用户手动删除某个源：记进 `deletedKeys`，刷新/切仓都不会复活。
    func markSiteDeleted(configID: UUID, siteKey: String) {
        guard let index = configs.firstIndex(where: { $0.id == configID }) else { return }
        var deleted = configs[index].deletedKeys ?? []
        if !deleted.contains(siteKey) { deleted.append(siteKey) }
        configs[index].deletedKeys = deleted
        persist()
    }

    /// 恢复被删除的源（用户点「恢复此源」）。
    func unmarkSiteDeleted(configID: UUID, siteKey: String) {
        guard let index = configs.firstIndex(where: { $0.id == configID }) else { return }
        configs[index].deletedKeys?.removeAll { $0 == siteKey }
        persist()
    }

    /// 从多仓中选择一个仓库并导入（旧入口，保留给外部调用/扫码流程）。
    @discardableResult
    func importRepo(_ repo: ConfigRepo, displayName: String = "") async throws -> String {
        let (entry, _) = try await makeRepoEntry(repo: repo, allRepos: nil, displayName: displayName)
        addConfig(entry)
        return entry.name
    }

    func addCMSSource(name: String, apiURL: String) throws {
        addConfig(try makeCMSEntry(name: name, apiURL: apiURL))
    }

    private func makeCMSEntry(name: String, apiURL: String) throws -> ConfigEntry {
        let normalized = normalizeHTTPURL(apiURL)
        guard let components = URLComponents(string: normalized), let host = components.host else {
            throw RRVideoError.invalidURL(apiURL)
        }
        let fallbackName = host.replacingOccurrences(of: "www.", with: "")
        let safePath = components.path.replacingOccurrences(of: #"[^A-Za-z0-9]+"#, with: "_", options: .regularExpression)
        let key = "cms_\(host.replacingOccurrences(of: ".", with: "_"))\(safePath)"
        let site = Site.cms(key: key,
                            name: name.trimmingCharacters(in: .whitespaces).isEmpty ? fallbackName : name,
                            api: normalized)
        return ConfigEntry(name: name.isEmpty ? fallbackName : name, kind: .cms,
                           sourceURL: normalized, sites: [site])
    }

    func addEmby(name: String, host: String, account: String, password: String,
                 deviceIDOverride: String) async throws {
        let normalized = ConfigParser.normalizeHost(host)
        guard normalized.count >= 8 else { throw RRVideoError.invalidURL(host) }
        guard !account.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw RRVideoError.unsupported("请填写 Emby 用户名")
        }
        let deviceID = embyDeviceID(host: normalized, account: account, override: deviceIDOverride)
        let result = await sourceService.emby.login(host: normalized, account: account,
                                                    pass: password, deviceID: deviceID)
        try Task.checkCancellation()
        guard result.ok else {
            throw RRVideoError.http(403, result.error.isEmpty ? "Emby 登录失败" : result.error)
        }
        let key = stableConfigKey(normalized)
        let displayName = name.trimmingCharacters(in: .whitespaces).isEmpty
            ? (result.serverName.isEmpty ? "Emby" : result.serverName)
            : name
        let site = Site.emby(key: key, name: displayName, host: normalized, token: result.token,
                             userId: result.userId, deviceId: deviceID, account: account, pass: password)
        let entry = ConfigEntry(name: displayName, kind: .emby, sourceURL: normalized, sites: [site])
        addConfig(entry)
    }

    private func deduplicateSites(_ sites: [Site]) -> [Site] {
        var seen = Set<String>()
        return sites.filter { seen.insert($0.key).inserted }
    }

    private func normalizeHTTPURL(_ input: String) -> String {
        var value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return "" }
        if !value.contains("://") { value = "https://\(value)" }
        guard let url = URL(string: value), url.host != nil,
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return "" }
        return value
    }

    private func addConfig(_ entry: ConfigEntry) {
        activateNewConfig(entry, siteKey: entry.playableSites.first?.key ?? entry.sites.first?.key)
        persist()
    }

    private func activateNewConfig(_ entry: ConfigEntry, siteKey: String?) {
        configs.insert(entry, at: 0)
        activeConfigID = entry.id
        activeSiteKey = siteKey
    }

    private func addConfig(_ entry: ConfigEntry, repos: [ConfigRepo]) {
        var entry = entry
        entry.repos = repos.isEmpty ? nil : repos
        addConfig(entry)
    }

    /// 重命名配置。只改显示名 —— `sites` / `sourceURL` / `repoURL` 全不动，
    /// 所以收藏、历史与续播（按 `siteKey` 关联）完全不受影响。
    func renameConfig(_ id: UUID, to name: String) {
        guard let index = configs.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != configs[index].name else { return }
        configs[index].name = trimmed
        persist()
    }

    // MARK: - 编辑配置（2026-12-01）

    /// 一个配置是否内置源（地址不可改，只能改名）。
    func isBuiltinConfig(_ config: ConfigEntry) -> Bool {
        config.sourceURL.lowercased().hasPrefix("builtin://")
    }

    /// 编辑 TVBox 配置：改名 + 换订阅地址。
    /// 换地址时按导入同一套解析链重建源表；配置 id / createdAt 保持不变，
    /// 收藏、历史与续播按 `siteKey` 关联，key 没变的源天然保留。
    @discardableResult
    func updateTVBoxConfig(id: UUID, name: String, urlString: String) async throws -> TVBoxImportResult? {
        guard let index = configs.firstIndex(where: { $0.id == id }) else {
            throw RRVideoError.unsupported("配置不存在")
        }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let old = configs[index]
        let oldURL = normalizeHTTPURL(old.repoURL ?? old.sourceURL)
        let newURL = normalizeHTTPURL(urlString)
        // 地址没填 / 没变：只改名。
        if newURL.isEmpty || newURL == oldURL {
            if !trimmedName.isEmpty, trimmedName != old.name {
                configs[index].name = trimmedName
                persist()
            }
            return nil
        }
        let (fresh, reports) = try await makeTVBoxEntry(
            urlString: newURL,
            displayName: trimmedName.isEmpty ? old.name : trimmedName
        )
        var entry = fresh
        entry.id = old.id
        entry.createdAt = old.createdAt
        if trimmedName.isEmpty { entry.name = old.name }
        // 用户删过的源仍然不复活。
        entry.deletedKeys = old.deletedKeys
        configs[index] = entry
        if activeConfigID == entry.id {
            let input = SourcePlanner.Input(sites: entry.sites,
                                            activeSiteKey: activeSiteKey,
                                            settings: settings,
                                            activeStillHealthy: false)
            activeSiteKey = planner.pickDefault(input).site?.key
                ?? entry.playableSites.first?.key
                ?? entry.sites.first?.key
        }
        persist()
        if let reports {
            return .multiRepo(name: entry.name, reports: reports)
        }
        return .imported(entry.name)
    }

    /// 编辑 CMS 配置：改名 + 改接口地址。`siteKey` 不动（收藏/历史/健康记录都按它关联）。
    func updateCMSConfig(id: UUID, name: String, apiURL: String) {
        guard let index = configs.firstIndex(where: { $0.id == id }) else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = normalizeHTTPURL(apiURL)
        if !trimmedName.isEmpty { configs[index].name = trimmedName }
        // 只改配置的接口地址；站点显示名保持独立（可在「查看片源列表」里单独改）。
        if !normalized.isEmpty, normalized != configs[index].sourceURL {
            configs[index].sourceURL = normalized
            if !configs[index].sites.isEmpty {
                configs[index].sites[0].api = normalized
            }
        }
        persist()
    }

    /// 编辑 Emby 配置：改名 + 服务器 / 账号 / 密码 / 设备 ID，保存时重新登录换 token。
    /// 密码留空表示沿用旧密码。
    func updateEmbyConfig(id: UUID, name: String, host: String, account: String,
                          password: String, deviceIDOverride: String) async throws {
        guard let index = configs.firstIndex(where: { $0.id == id }),
              let siteIndex = configs[index].sites.firstIndex(where: { $0.isEmby })
                ?? configs[index].sites.indices.first
        else { throw RRVideoError.unsupported("配置不存在") }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = ConfigParser.normalizeHost(host)
        guard normalized.count >= 8 else { throw RRVideoError.invalidURL(host) }
        let trimmedAccount = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAccount.isEmpty else {
            throw RRVideoError.unsupported("请填写 Emby 用户名")
        }
        let old = configs[index].sites[siteIndex]
        let deviceID = embyDeviceID(host: normalized, account: trimmedAccount,
                                    override: deviceIDOverride.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                        ? old.deviceId : deviceIDOverride)
        let pass = password.isEmpty ? old.pass : password
        let result = await sourceService.emby.login(host: normalized, account: trimmedAccount,
                                                    pass: pass, deviceID: deviceID)
        guard result.ok else {
            throw RRVideoError.http(403, result.error.isEmpty ? "Emby 登录失败" : result.error)
        }
        var site = old
        site.api = normalized
        site.token = result.token
        site.userId = result.userId
        site.deviceId = deviceID
        site.account = trimmedAccount
        site.pass = pass
        configs[index].sites[siteIndex] = site
        configs[index].sourceURL = normalized
        if !trimmedName.isEmpty { configs[index].name = trimmedName }
        persist()
    }

    func removeConfig(_ entry: ConfigEntry) {
        for site in entry.sites {
            KeychainStore.delete(key: KeychainStore.tokenKey(site.key))
            KeychainStore.delete(key: KeychainStore.passwordKey(site.key))
        }
        configs.removeAll { $0.id == entry.id }
        if activeConfigID == entry.id {
            activeConfigID = configs.first?.id
            activeSiteKey = activeConfig?.playableSites.first?.key ?? activeConfig?.sites.first?.key
        }
        persist()
    }

    // MARK: - 单个片源（内置源也要能改、能删）

    /// 改名称 / 接口地址 / 是否参与搜索。
    /// `key` 一律不动：收藏、历史、续播点、Keychain 凭据全用它做关联，改 key 等于把旧数据全变成孤儿。
    func updateSite(configID: UUID, siteKey: String, name: String, api: String, searchable: Bool) {
        guard let ci = configs.firstIndex(where: { $0.id == configID }),
              let si = configs[ci].sites.firstIndex(where: { $0.key == siteKey }) else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAPI = api.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty { configs[ci].sites[si].name = trimmedName }
        // Emby 的 api 是登录后生成的服务器地址，手改必然失效，直接忽略。
        if !configs[ci].sites[si].isEmby, !trimmedAPI.isEmpty {
            configs[ci].sites[si].api = trimmedAPI
        }
        configs[ci].sites[si].searchable = searchable
        persist()
    }

    func removeSite(configID: UUID, siteKey: String) {
        guard let ci = configs.firstIndex(where: { $0.id == configID }),
              configs[ci].sites.contains(where: { $0.key == siteKey }) else { return }
        configs[ci].sites.removeAll { $0.key == siteKey }
        // ★记进 deletedKeys：刷新仓库 / 切换仓库时不能把它复活（用户删了就是删了）。
        var deleted = configs[ci].deletedKeys ?? []
        if !deleted.contains(siteKey) {
            deleted.append(siteKey)
            configs[ci].deletedKeys = deleted
        }
        KeychainStore.delete(key: KeychainStore.tokenKey(siteKey))
        KeychainStore.delete(key: KeychainStore.passwordKey(siteKey))
        if activeSiteKey == siteKey {
            let input = SourcePlanner.Input(sites: configs[ci].sites,
                                            activeSiteKey: nil,
                                            settings: settings,
                                            activeStillHealthy: false)
            activeSiteKey = planner.pickDefault(input).site?.key
                ?? configs[ci].playableSites.first?.key
                ?? configs[ci].sites.first?.key
        }
        // ★即使删空了也**保留这个空配置**：一旦整体消失，下次启动 `bootstrapIfNeeded`
        //   看到 configs 为空又会把内置源整套灌回来，用户会以为删除没生效。
        persist()
    }

    /// 从随包的 BuiltinSources.json 重新灌一遍内置源（用户主动点「恢复内置源」时才调用）。
    /// - Returns: 恢复出来的片源数量；0 表示包里没有内置源。
    @discardableResult
    func restoreBuiltinSources() -> Int {
        for name in ["BuiltinSources", "sources.local"] {
            guard let url = Bundle.main.url(forResource: name, withExtension: "json"),
                  let text = try? String(contentsOf: url, encoding: .utf8),
                  let parsed = try? ConfigParser.parse(text, configName: "内置片源", baseURL: "") else {
                bootLog("restore: \(name).json missing or unparsable")
                continue
            }
            let unique = deduplicateSites(parsed.sites)
            guard !unique.isEmpty else { continue }
            let marker = "builtin://\(name).json"
            if let index = configs.firstIndex(where: { config in
                config.sourceURL.lowercased().hasPrefix("builtin://")
                    || (config.sourceURL.isEmpty && (config.name == "内置源" || config.name == "内置片源"))
            }) {
                configs[index].name = parsed.configName
                configs[index].sourceURL = marker
                configs[index].sites = unique
                configs[index].parseRules = parsed.parseRules
                if activeConfigID == configs[index].id {
                    activeSiteKey = unique.first(where: \.isPlayableSource)?.key
                }
                persist()
            } else {
                addConfig(ConfigEntry(name: parsed.configName, kind: .tvbox, sourceURL: marker,
                                      sites: unique, parseRules: parsed.parseRules))
            }
            return unique.count
        }
        return 0
    }

    func deleteAllLocalData() {
        for config in configs {
            for site in config.sites {
                KeychainStore.delete(key: KeychainStore.tokenKey(site.key))
                KeychainStore.delete(key: KeychainStore.passwordKey(site.key))
            }
        }
        configs = []
        activeConfigID = nil
        activeSiteKey = nil
        favorites = []
        history = []
        resumes = [:]
        watchHistory = WatchHistoryStore()
        watchlist = []
        playlistBookmarks = []
        settings = AppSettings()
        persist()
    }

    func isFavorite(_ movie: Movie) -> Bool {
        favorites.contains { $0.movie.identity == movie.identity }
    }

    func toggleFavorite(_ movie: Movie) {
        if let index = favorites.firstIndex(where: { $0.movie.identity == movie.identity }) {
            favorites.remove(at: index)
        } else {
            favorites.insert(SavedMovie(movie: movie, savedAt: Date()), at: 0)
        }
        persist()
    }

    func resumeKey(movie: Movie, episodeIndex: Int) -> String {
        "\(movie.siteKey)_\(movie.vodId)_\(episodeIndex)"
    }

    func resume(movie: Movie, episodeIndex: Int) -> ResumeSpot? {
        resumes[resumeKey(movie: movie, episodeIndex: episodeIndex)]
    }

    func recordOpen(movie: Movie, episodeIndex: Int, episodeName: String) {
        let id = movie.identity
        let key = resumeKey(movie: movie, episodeIndex: episodeIndex)
        if settings.hiddenResumeKeys.contains(key) {
            var copy = settings
            copy.hiddenResumeKeys.removeAll { $0 == key }
            settings = copy
        }
        let existing = history.first { $0.movie.identity == id }
        let sameEpisode = existing?.episodeIndex == episodeIndex ? existing : nil
        let item = HistoryItem(movie: movie, episodeIndex: episodeIndex,
                               episodeName: episodeName, updatedAt: Date(),
                               positionMs: sameEpisode?.positionMs ?? 0,
                               durationMs: sameEpisode?.durationMs ?? 0)
        history.removeAll { $0.movie.identity == id }
        history.insert(item, at: 0)
        if history.count > 200 { history = Array(history.prefix(200)) }
        persist()
    }

    func updateProgress(movie: Movie, episodeIndex: Int, position: Double, duration: Double) {
        guard position.isFinite, duration.isFinite else { return }
        let key = resumeKey(movie: movie, episodeIndex: episodeIndex)
        if position >= 5, duration > 0, settings.hiddenResumeKeys.contains(key) {
            var copy = settings
            copy.hiddenResumeKeys.removeAll { $0 == key }
            settings = copy
        }
        if position >= 5, duration > 0, duration - position > 10 {
            resumes[key] = ResumeSpot(episodeIndex: episodeIndex, positionMs: position * 1000,
                                      durationMs: duration * 1000, updatedAt: Date())
            if resumes.count > 200 {
                let ordered = resumes.sorted { $0.value.updatedAt > $1.value.updatedAt }.prefix(200)
                resumes = Dictionary(uniqueKeysWithValues: ordered.map { ($0.key, $0.value) })
            }
        } else if position >= 5 || (duration > 0 && duration - position <= 10) {
            resumes.removeValue(forKey: key)
        }
        if let index = history.firstIndex(where: { $0.movie.identity == movie.identity }) {
            // 四个字段属于同一个进度事件，只发布完整的新值。
            var item = history[index]
            item.episodeIndex = episodeIndex
            item.positionMs = position * 1000
            item.durationMs = duration * 1000
            item.updatedAt = Date()
            history[index] = item
        }
        // 完成度 >95%：自动标记「已看过」。播完一集（或一部电影）就是看过了，
        // 不需要用户再手动点一次；被标记后推荐池会把它排除。
        if duration > 0, position / duration > 0.95 {
            markWatched(movie, progress: min(1, position / duration))
        }
        persist()
    }

    // MARK: - 已看过

    func isWatched(_ work: CatalogWork) -> Bool {
        watchHistory.contains(work)
    }

    /// 翻页和历史变更都只为这一批卡片构建一次索引；不把展示态存进目录缓存。
    func stampWatched(_ list: [CatalogWork]) -> [CatalogWork] {
        let index = WatchIndex(watchHistory)
        return list.map { work in
            var copy = work
            copy.watched = !watchHistory.entries.isEmpty && index.contains(work)
            return copy
        }
    }

    func isWatched(_ movie: Movie) -> Bool {
        watchHistory.contains(movie)
    }

    /// 手动标记 / 取消标记（卡片长按菜单、详情页按钮）。
    ///
    /// ★不要直接原地改 `watchHistory` 再 `persist()`：`@Published` 是 struct，
    ///   原地改不触发 `objectWillChange`，海报墙的卡片标记不会刷新。先拷一份改完再赋值。
    @discardableResult
    func toggleWatched(_ work: CatalogWork) -> Bool {
        var copy = watchHistory
        let nowWatched: Bool
        if copy.contains(work) {
            copy.unmark(work)
            nowWatched = false
        } else {
            copy.mark(work)
            nowWatched = true
        }
        watchHistory = copy
        persist()
        return nowWatched
    }

    @discardableResult
    func toggleWatched(_ movie: Movie) -> Bool {
        var copy = watchHistory
        let nowWatched: Bool
        if copy.contains(movie) {
            copy.unmark(movie)
            nowWatched = false
        } else {
            copy.mark(movie)
            nowWatched = true
        }
        watchHistory = copy
        persist()
        return nowWatched
    }

    /// 仅在新增标记时发布；由 updateProgress 与进度一起保存，避免重复轮转备份。
    private func markWatched(_ movie: Movie, progress: Double) {
        guard !watchHistory.contains(movie) else { return }
        var copy = watchHistory
        guard copy.mark(movie, progress: progress) else { return }
        watchHistory = copy
    }

    // MARK: - 海报墙：想看 / 收藏片单

    func isInWatchlist(_ work: CatalogWork) -> Bool {
        watchlist.contains { $0.id == work.id }
    }

    func toggleWatchlist(_ work: CatalogWork) {
        if let index = watchlist.firstIndex(where: { $0.id == work.id }) {
            watchlist.remove(at: index)
        } else {
            watchlist.insert(WatchlistItem(work: work, savedAt: Date()), at: 0)
            if watchlist.count > 200 { watchlist.removeLast() }
        }
        persist()
    }

    func removeWatchlist(_ item: WatchlistItem) {
        watchlist.removeAll { $0.id == item.id }
        persist()
    }

    func isBookmarked(_ playlist: CatalogPlaylist) -> Bool {
        playlistBookmarks.contains { $0.id == playlist.id }
    }

    func togglePlaylistBookmark(_ playlist: CatalogPlaylist) {
        if let index = playlistBookmarks.firstIndex(where: { $0.id == playlist.id }) {
            playlistBookmarks.remove(at: index)
        } else {
            playlistBookmarks.insert(PlaylistBookmark(playlist: playlist, savedAt: Date()), at: 0)
        }
        persist()
    }

    @discardableResult
    func removeHistory(_ item: HistoryItem) -> [String: ResumeSpot] {
        let prefix = "\(item.movie.siteKey)_\(item.movie.vodId)_"
        let removed = resumes.filter { $0.key.hasPrefix(prefix) }
        history.removeAll { $0.movie.identity == item.movie.identity }
        resumes = resumes.filter { !$0.key.hasPrefix(prefix) }
        persist()
        return removed
    }

    func restoreHistory(_ item: HistoryItem, resumes restored: [String: ResumeSpot]) {
        guard !history.contains(where: { $0.movie.identity == item.movie.identity }) else { return }
        history.insert(item, at: 0)
        history.sort { $0.updatedAt > $1.updatedAt }
        for (key, value) in restored { resumes[key] = value }
        persist()
    }

    func clearHistory() {
        history = []
        resumes = [:]
        if !settings.hiddenResumeKeys.isEmpty {
            var copy = settings
            copy.hiddenResumeKeys = []
            settings = copy
        }
        persist()
    }

    func clearFavorites() {
        favorites = []
        persist()
    }

    func recordSiteFailure(_ message: String) {
        lastError = message
    }

    private func applyRefreshedEmbyCredentials(siteKey: String, token: String, userId: String) {
        var changed = false
        for configIndex in configs.indices {
            for siteIndex in configs[configIndex].sites.indices
            where configs[configIndex].sites[siteIndex].key == siteKey {
                configs[configIndex].sites[siteIndex].token = token
                configs[configIndex].sites[siteIndex].userId = userId
                changed = true
            }
        }
        if changed { persist() }
    }

    private func snapshotConfigs() -> [ConfigEntry] {
        if let persistedConfigs { return persistedConfigs }
        // 写入失败不能缓存成功状态：即使设备暂时锁定，下一次保存仍会重试。
        var credentialsSaved = true
        var sanitizedConfigs = configs
        for (i, config) in configs.enumerated() {
            for (j, site) in config.sites.enumerated() {
                if !site.token.isEmpty {
                    if !KeychainStore.save(site.token, key: KeychainStore.tokenKey(site.key)) { credentialsSaved = false }
                    sanitizedConfigs[i].sites[j].token = ""
                }
                if !site.pass.isEmpty {
                    if !KeychainStore.save(site.pass, key: KeychainStore.passwordKey(site.key)) { credentialsSaved = false }
                    sanitizedConfigs[i].sites[j].pass = ""
                }
            }
        }
        if credentialsSaved { persistedConfigs = sanitizedConfigs }
        return sanitizedConfigs
    }

    private func makeSnapshot() -> AppSnapshot {
        AppSnapshot(configs: snapshotConfigs(), activeConfigID: activeConfigID,
                    activeSiteKey: activeSiteKey, favorites: favorites,
                    history: history, resumes: resumes, settings: settings,
                    watchlist: watchlist, playlistBookmarks: playlistBookmarks,
                    watchHistory: watchHistory)
    }

    private func persist() {
        do {
            try fileStore.save(makeSnapshot())
        } catch {
            lastError = "本地数据保存失败：\(error.localizedDescription)"
        }
    }

    func saveSettings() {
        // ★把并发上限同步进调度器：`searchConcurrency` 以前是个死字段（全项目零读取），
        //   现在由 SourceScheduler 真正消费。这里每次保存都推一次，钳位在调度器内部做。
        Task { await SourceScheduler.shared.setLimit(settings.searchConcurrency) }
        persist()
    }

    /// 内置源导入只在启动时跑一次，线上出问题很难回溯；日志只留在 Debug 构建。
    private func bootLog(_ message: @autoclosure () -> String) {
        #if DEBUG
        print("[boot] \(message())")
        #endif
    }

    /// 迁移本机已有的内置片源配置。
    func bootstrapIfNeeded() {
        guard !configs.isEmpty else { return }
        let candidates = ["BuiltinSources", "sources.local"]
        for name in candidates {
            guard let url = Bundle.main.url(forResource: name, withExtension: "json") else {
                bootLog("\(name).json not in bundle")
                continue
            }
            guard let text = try? String(contentsOf: url, encoding: .utf8) else {
                bootLog("\(name) read failed at \(url.path)")
                continue
            }
            let parsed: ParsedConfig
            do {
                parsed = try ConfigParser.parse(text, configName: "内置片源", baseURL: "")
            } catch {
                bootLog("\(name) parse error: \(error)")
                continue
            }
            bootLog("\(name) parsed sites=\(parsed.sites.count) bytes=\(text.count)")
            guard !parsed.sites.isEmpty else { continue }
            let unique = deduplicateSites(parsed.sites)
            bootLog("\(name) unique=\(unique.count) playable=\(unique.filter(\.isPlayableSource).count)")
            guard unique.contains(where: \.isPlayableSource) else { continue }
            let marker = "builtin://\(name).json"
            let existingIndex = configs.firstIndex { config in
                config.kind == .tvbox && (
                    config.sourceURL.lowercased().hasPrefix("builtin://")
                    || (config.sourceURL.isEmpty
                        && (config.name == "内置源" || config.name == "内置片源"))
                )
            }
            if let existingIndex {
                // ★2026-11-26：配置已存在就**一律不覆盖 sites**。
                //   用户可以在「片源列表」里改名、删源、换接口；启动时再按 bundle 重写一遍
                //   会把这些修改全部冲掉（旧实现就是这样，表现为「删掉的内置源下次启动又回来了」）。
                //   要重新同步内置源，走 `restoreBuiltinSources()`，那是一次明确的用户动作。
                var entry = configs[existingIndex]
                var touched = false
                // 旧版本写的是「内置源」配置：只补标记与标准名，不动 sites。
                if entry.name == "内置源" || !entry.sourceURL.lowercased().hasPrefix("builtin://") {
                    entry.name = parsed.configName
                    entry.sourceURL = marker
                    configs[existingIndex] = entry
                    touched = true
                }
                if activeConfigID == entry.id,
                   activeSiteKey == nil
                    || !entry.sites.contains(where: { $0.key == activeSiteKey && $0.isPlayableSource }) {
                    activeSiteKey = entry.playableSites.first?.key
                    touched = true
                }
                if touched { persist() }
            }
            return
        }
    }

    // MARK: - 备份导出 / 导入

    /// 备份包外壳。多包一层而不是直接存 `AppSnapshot`，是为了将来能从 `version` 判断兼容性，
    /// 也便于导入时先校验「这确实是本应用的备份」再动手。
    struct BackupPackage: Codable, Sendable {
        var app = "RRVideo"
        var platform = "ios"
        var version = 1
        var exportedAt = Date()
        var includesCredentials = false
        var snapshot = AppSnapshot()
    }

    /// 导出为 JSON 数据。
    /// - Parameter includeCredentials: 是否连 Emby 的 token / 密码 / 账号一起导出。
    ///   不含时仍能完整恢复片源与收藏，只是 Emby 需要重新登录。
    func exportBackup(includeCredentials: Bool) throws -> Data {
        var exported = configs
        if !includeCredentials {
            for configIndex in exported.indices {
                for siteIndex in exported[configIndex].sites.indices {
                    exported[configIndex].sites[siteIndex].token = ""
                    exported[configIndex].sites[siteIndex].pass = ""
                    exported[configIndex].sites[siteIndex].account = ""
                }
            }
        }
        let snapshot = AppSnapshot(configs: exported, activeConfigID: activeConfigID,
                                   activeSiteKey: activeSiteKey, favorites: favorites,
                                   history: history, resumes: resumes, settings: settings,
                                   watchlist: watchlist, playlistBookmarks: playlistBookmarks,
                                   watchHistory: watchHistory)
        var package = BackupPackage()
        package.includesCredentials = includeCredentials
        package.snapshot = snapshot
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(package)
    }

    struct ImportSummary: Sendable {
        var configs = 0
        var favorites = 0
        var history = 0
        var includesCredentials = false
    }

    /// 从备份数据恢复。失败时抛出可读错误，且**不会**改动现有数据。
    @discardableResult
    func importBackup(_ data: Data) throws -> ImportSummary {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var package: BackupPackage?
        if let decoded = try? decoder.decode(BackupPackage.self, from: data) {
            package = decoded
        } else if let snapshot = try? decoder.decode(AppSnapshot.self, from: data) {
            // 兼容「直接导出 AppSnapshot」的旧文件
            var fallback = BackupPackage()
            fallback.snapshot = snapshot
            package = fallback
        }
        guard let package else { throw RRVideoError.invalidURL("这不是 RR影视 的备份文件") }
        guard package.app == "RRVideo" else { throw RRVideoError.invalidURL("备份来自其它应用：\(package.app)") }

        let snapshot = package.snapshot
        configs = snapshot.configs
        activeConfigID = snapshot.activeConfigID
        activeSiteKey = snapshot.activeSiteKey
        favorites = snapshot.favorites
        history = snapshot.history
        resumes = snapshot.resumes
        watchlist = snapshot.watchlist
        playlistBookmarks = snapshot.playlistBookmarks
        watchHistory = snapshot.watchHistory ?? WatchHistoryStore()
        settings = snapshot.settings
        // persist() 会把带回来的 token/password 重新写进 Keychain
        persist()
        var summary = ImportSummary()
        summary.configs = configs.count
        summary.favorites = favorites.count
        summary.history = history.count
        summary.includesCredentials = package.includesCredentials
        return summary
    }
}
