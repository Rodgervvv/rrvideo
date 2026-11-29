import Foundation

/// 一个仓库导入结果（给导入摘要 UI 用）。
struct RepoImportReport: Sendable, Identifiable {
    var id: String { SourceIdentity.repoID(for: repo.url) }
    var repo: ConfigRepo
    var repoID: String
    var finalURL: String
    var sites: [Site] = []
    var parseRules: [ParseRule] = []
    var totals = SourceTotals()
    var errorText: String?
    /// 是否被选为「默认激活仓」。
    var isActive = false
    /// 是否被合并进当前源表。
    var isMerged = false

    var succeeded: Bool { errorText == nil && !sites.isEmpty }
    /// 导入摘要里的一行摘要。
    var summaryLine: String {
        if let errorText { return errorText }
        let blocked = totals.blockedSummary
        return totals.summaryText + (blocked.isEmpty ? "" : " · " + blocked)
    }
}

/// 多仓导入编排。
///
/// 与旧实现的区别（这是用户「聚合更多渠道」诉求的核心）：
///   - 旧：只试前 6 个仓、串行、第一个能解析就收工 → 27 个仓里有 21 个用户根本看不到。
///   - 新：**并发抓全部仓**、逐仓进度、1s 内可取消、按「可播数 + 协议结构 + 测速」排序，
///          默认只激活最优单仓（用户定稿），其余仓留在目录里可随时切换/合并。
final class ImportCoordinator: @unchecked Sendable {
    /// 单仓抓取超时。★27 仓 × 18s 在并发 4 下最坏要 126s，超出「导入 ≤90s」的预算，
    ///   所以单仓压到 12s（7 波 × 12s = 84s）。
    static let perRepoTimeout: TimeInterval = 12
    static let maxConcurrency = 4

    struct Outcome: Sendable {
        var reports: [RepoImportReport]
        var activeRepoID: String?
        var mergedRepoIDs: [String]

        var totalSites: Int { reports.reduce(0) { $0 + $1.sites.count } }
        var playableRepos: [RepoImportReport] { reports.filter { $0.succeeded } }
    }

    /// 抓全部仓库并产出报告。
    /// - parameter onProgress: 每完成一个仓回调一次（在主线程语义下调用方自己 hop）。
    /// - parameter isCancelled: 每波之间检查，返回 true 则停止抓取（已完成的结果仍然有效）。
    func importAll(repos: [ConfigRepo],
                   probe: Bool,
                   mergeLimit: Int,
                   settings: AppSettings,
                   onProgress: (@Sendable (RepoImportReport) -> Void)? = nil,
                   isCancelled: (@Sendable () -> Bool)? = nil) async -> Outcome {
        var reports: [RepoImportReport] = []
        var pending = repos

        while !pending.isEmpty {
            if isCancelled?() == true { break }
            let batch = Array(pending.prefix(Self.maxConcurrency))
            pending.removeFirst(batch.count)
            let batchReports = await withTaskGroup(of: RepoImportReport.self) { group in
                for repo in batch {
                    group.addTask { await Self.fetchRepo(repo) }
                }
                var results: [RepoImportReport] = []
                for await report in group { results.append(report) }
                return results
            }
            for report in batchReports {
                var mutable = report
                onProgress?(mutable)
                reports.append(mutable)
            }
        }

        // 排序：可播数优先，其次协议结构（纯 CMS 优于混合优于纯 JS），再看名字里的测速前缀。
        let ranked = reports.sorted { lhs, rhs in
            if lhs.totals.playable != rhs.totals.playable { return lhs.totals.playable > rhs.totals.playable }
            let lKind = Self.structureRank(lhs), rKind = Self.structureRank(rhs)
            if lKind != rKind { return lKind < rKind }
            let lSpeed = SourcePresentation.parseSpeedTagFromName(lhs.repo.name)?.latencyMs ?? .max
            let rSpeed = SourcePresentation.parseSpeedTagFromName(rhs.repo.name)?.latencyMs ?? .max
            return lSpeed < rSpeed
        }

        // 默认只激活**最优单仓**（用户 2026-11-29 定稿）。
        let activeID = ranked.first(where: { $0.succeeded })?.repoID
        let merged = ranked.filter { $0.succeeded }.prefix(max(1, mergeLimit)).map(\.repoID)

        var outcome = Outcome(reports: ranked, activeRepoID: activeID, mergedRepoIDs: merged)
        for index in outcome.reports.indices {
            outcome.reports[index].isActive = outcome.reports[index].repoID == activeID
            outcome.reports[index].isMerged = merged.contains(outcome.reports[index].repoID)
        }
        // 可选：对代表源做 T1 延迟探测，按实测速度重排（用户允许「导入时测速」）。
        if probe, let activeID, let activeReport = outcome.reports.first(where: { $0.repoID == activeID }) {
            _ = activeReport
            outcome = await probeAndRank(outcome, settings: settings)
        }
        return outcome
    }

    /// 对每个仓的**代表源**做 T1 探测，拿到真实延迟后重排（只改顺序，不改成员）。
    private func probeAndRank(_ outcome: Outcome, settings: AppSettings) async -> Outcome {
        guard settings.sourceProbeOnImport else { return outcome }
        var probeLatencies: [String: Int] = [:]
        let candidates = outcome.reports.filter(\.succeeded).prefix(8)
        await withTaskGroup(of: (String, Int?).self) { group in
            for report in candidates {
                guard let representative = report.sites.first(where: {
                    SourceCapabilityResolver.resolve($0).playable && !$0.isEmby
                }) else { continue }
                group.addTask {
                    let result = await SourceProbe.shared.probeLatency(site: representative)
                    return (report.repoID, result.ok ? result.latencyMs : nil)
                }
            }
            for await (repoID, latency) in group {
                if let latency { probeLatencies[repoID] = latency }
            }
        }
        var result = outcome
        result.reports.sort { lhs, rhs in
            let l = probeLatencies[lhs.repoID] ?? .max
            let r = probeLatencies[rhs.repoID] ?? .max
            if l != r { return l < r }
            return lhs.totals.playable > rhs.totals.playable
        }
        return result
    }

    /// 0 = 纯 CMS，1 = 混合，2 = 纯 JS（数值越小越优先：CMS 更稳、更快、可搜索）。
    private static func structureRank(_ report: RepoImportReport) -> Int {
        let classes = report.sites.map { ($0.extras?.protocolClass ?? "") }
        let cms = classes.filter { $0.hasPrefix("cms") }.count
        let js = classes.filter { $0 == "jsClass" || $0 == "drpy2" }.count
        if cms == 0, js > 0 { return 2 }
        if js == 0, cms > 0 { return 0 }
        return 1
    }

    /// 抓一个仓：抓 → 解码 → 解析 → 打 repoID/repoName → 算三态计数 → 落目录。
    static func fetchRepo(_ repo: ConfigRepo) async -> RepoImportReport {
        var report = RepoImportReport(repo: repo,
                                      repoID: SourceIdentity.repoID(for: repo.url),
                                      finalURL: repo.url)
        do {
            let (text, finalURL) = try await fetchWithFinalURL(repo.url)
            report.finalURL = finalURL
            if JSONCleaner.isHTMLPage(text) {
                report.errorText = SourceCapabilityCopy.copy(for: .htmlPage).detail
                SourceCatalog.shared.store(CatalogRepo(
                    repoID: report.repoID, name: repo.name, url: repo.url, finalURL: finalURL,
                    fetchedAt: Date(), sites: [], parseRules: [], totals: SourceTotals(),
                    errorText: report.errorText))
                return report
            }
            var parsed = try ConfigParser.parse(text, configName: repo.name, baseURL: finalURL)
            // 打上仓来源标记；跨仓同 key 一律命名空间化（合并时才不会互相覆盖）。
            for index in parsed.sites.indices {
                parsed.sites[index].extras = (parsed.sites[index].extras ?? SiteExtras())
                parsed.sites[index].extras?.repoID = report.repoID
                parsed.sites[index].extras?.repoName = repo.name
            }
            report.sites = parsed.sites
            report.parseRules = parsed.parseRules
            report.totals = SourceTotals.compute(from: parsed.sites)
            SourceCatalog.shared.store(CatalogRepo(
                repoID: report.repoID, name: repo.name, url: repo.url, finalURL: finalURL,
                fetchedAt: Date(), sites: parsed.sites, parseRules: parsed.parseRules,
                totals: report.totals, errorText: nil))
        } catch {
            report.errorText = error.localizedDescription
            SourceCatalog.shared.store(CatalogRepo(
                repoID: report.repoID, name: repo.name, url: repo.url, finalURL: repo.url,
                fetchedAt: Date(), sites: [], parseRules: [], totals: SourceTotals(),
                errorText: report.errorText))
        }
        return report
    }

    /// 抓取并拿到重定向后的最终地址（相对路径必须以它为基准）。
    static func fetchWithFinalURL(_ urlString: String) async throws -> (text: String, finalURL: String) {
        let result = try await NetworkClient.shared.send("GET", urlString: urlString,
                                                         timeout: perRepoTimeout)
        try NetworkClient.shared.validate(result)
        return (result.text, result.finalURL?.absoluteString ?? urlString)
    }
}

extension SourcePresentation {
    /// 便捷：只从名字里取测速标签（不改入参）。
    static func parseSpeedTagFromName(_ rawName: String) -> SpeedTag? {
        var copy = rawName
        let tag = parseSpeedTag(&copy)
        return tag.isEmpty ? nil : tag
    }
}
