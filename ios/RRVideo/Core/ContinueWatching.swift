import Foundation

/// 首页、片库与历史列表共用的一条续播记录。
struct ContinueWatchingItem: Identifiable, Hashable, Sendable {
    var movie: Movie
    var episodeIndex: Int
    var episodeName: String
    var positionMs: Double
    var durationMs: Double
    var updatedAt: Date
    var resumeKey: String

    var id: String { resumeKey }

    var progress: Double {
        guard durationMs > 0 else { return 0 }
        return min(1, max(0, positionMs / durationMs))
    }

    var remainingSeconds: Double {
        max(0, (durationMs - positionMs) / 1000)
    }

    var episodeLabel: String {
        let name = episodeName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name.uppercased() == "HD" || name == "正片" {
            return "第 \(episodeIndex + 1) 集"
        }
        return name
    }
}

extension AppStore {
    /// 只把“可靠、尚未看完、未被隐藏”的断点作为续播候选。
    var continueWatchingItems: [ContinueWatchingItem] {
        history.compactMap { item in
            let key = resumeKey(movie: item.movie, episodeIndex: item.episodeIndex)
            guard !settings.hiddenResumeKeys.contains(key) else { return nil }
            return Self.makeContinueItem(item: item, spot: resumes[key], key: key)
        }
        .sorted { $0.updatedAt > $1.updatedAt }
    }

    /// 片库的续播管理页用：包含用户主动隐藏、但历史和断点仍保留的条目。
    var hiddenContinueWatchingItems: [ContinueWatchingItem] {
        history.compactMap { item in
            let key = resumeKey(movie: item.movie, episodeIndex: item.episodeIndex)
            guard settings.hiddenResumeKeys.contains(key) else { return nil }
            return Self.makeContinueItem(item: item, spot: resumes[key], key: key)
        }
        .sorted { $0.updatedAt > $1.updatedAt }
    }

    func isContinueWatchingHidden(_ item: ContinueWatchingItem) -> Bool {
        settings.hiddenResumeKeys.contains(item.resumeKey)
    }

    func hideContinueWatching(_ item: ContinueWatchingItem) {
        guard !settings.hiddenResumeKeys.contains(item.resumeKey) else { return }
        var copy = settings
        copy.hiddenResumeKeys.append(item.resumeKey)
        settings = copy
        saveSettings()
    }

    func showContinueWatching(_ item: ContinueWatchingItem) {
        guard settings.hiddenResumeKeys.contains(item.resumeKey) else { return }
        var copy = settings
        copy.hiddenResumeKeys.removeAll { $0 == item.resumeKey }
        settings = copy
        saveSettings()
    }

    private static func makeContinueItem(item: HistoryItem, spot: ResumeSpot?,
                                         key: String) -> ContinueWatchingItem? {
        let source = spot ?? ResumeSpot(episodeIndex: item.episodeIndex,
                                        positionMs: item.positionMs,
                                        durationMs: item.durationMs,
                                        updatedAt: item.updatedAt)
        guard source.positionMs >= 5_000,
              source.durationMs > 0,
              source.durationMs - source.positionMs > 10_000 else { return nil }
        return ContinueWatchingItem(movie: item.movie,
                                    episodeIndex: item.episodeIndex,
                                    episodeName: item.episodeName,
                                    positionMs: source.positionMs,
                                    durationMs: source.durationMs,
                                    updatedAt: max(source.updatedAt, item.updatedAt),
                                    resumeKey: key)
    }
}
