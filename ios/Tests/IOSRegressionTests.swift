import XCTest
@testable import RRVideo

final class IOSRegressionTests: XCTestCase {
    func testLegacyClipboardLinkResolution() {
        XCTAssertEqual(
            CompatClipboardTextResolver.resolve(
                urlString: "https://example.com/config.json",
                plainText: "ignored"
            ),
            "https://example.com/config.json"
        )
        XCTAssertEqual(
            CompatClipboardTextResolver.resolve(
                urlString: nil,
                plainText: "  https://example.com/plain.txt \n"
            ),
            "https://example.com/plain.txt"
        )
        XCTAssertNil(
            CompatClipboardTextResolver.resolve(urlString: nil, plainText: "  \n")
        )
    }

    @MainActor
    func testQuickConnectPersistsReachableSource() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("rrvideo-quick-connect-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            _ = try await NetworkClient.shared.fetchText(
                urlString: "http://127.0.0.1:8799/api.php/provide/vod/",
                timeout: 1
            )
        } catch {
            throw XCTSkip("需要先启动 ios/scripts/rrmock/server.py")
        }
        let store = AppStore(fileStore: AppFileStore(directory: directory))
        let path = "http://127.0.0.1:8799/onboarding/unit-\(UUID().uuidString)/tvbox.json"
        try await store.connectTVBox(urlString: path)

        let config = try XCTUnwrap(store.activeConfig)
        let site = try XCTUnwrap(store.activeSite)
        XCTAssertEqual(config.sourceURL, path)
        XCTAssertEqual(site.name, "本地测试片库")
        let page = try await store.sourceService.list(site: site, typeID: "", page: 1, fresh: true)
        XCTAssertEqual(page.list.first?.vodId, "h01")
        let reloaded = AppFileStore(directory: directory).load()
        XCTAssertEqual(reloaded.configs.first?.id, config.id)
        XCTAssertEqual(reloaded.activeSiteKey, site.key)
    }

    func testPosterWallIsDefaultAndExplicitClassicPreferenceSurvivesLoading() throws {
        let missing = Data("{}".utf8)
        let classic = Data(#"{"posterWallEnabled":false}"#.utf8)
        let decoder = JSONDecoder()

        XCTAssertTrue(AppSettings().posterWallEnabled)
        XCTAssertTrue(try decoder.decode(AppSettings.self, from: missing).posterWallEnabled)
        XCTAssertTrue(try decoder.decode(LooseSnapshot.LooseSettings.self, from: missing).settings.posterWallEnabled)
        XCTAssertFalse(try decoder.decode(AppSettings.self, from: classic).posterWallEnabled)
        XCTAssertFalse(try decoder.decode(LooseSnapshot.LooseSettings.self, from: classic).settings.posterWallEnabled)
    }

    @MainActor
    func testContinueWatchingUsesReliableResumeThresholds() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("rrvideo-continue-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppStore(fileStore: AppFileStore(directory: directory))

        func add(_ name: String, position: Double, duration: Double) {
            let movie = Movie(vodId: name, name: name, siteKey: "test")
            store.recordOpen(movie: movie, episodeIndex: 0, episodeName: "正片")
            store.updateProgress(movie: movie, episodeIndex: 0,
                                 position: position, duration: duration)
        }

        add("四秒不算", position: 4, duration: 100)
        add("刚好五秒", position: 5, duration: 100)
        add("只剩十秒", position: 5, duration: 15)
        add("仍有十秒以上", position: 5, duration: 15.01)
        add("接近结束", position: 96, duration: 100)

        XCTAssertEqual(Set(store.continueWatchingItems.map(\.movie.name)),
                       ["刚好五秒", "仍有十秒以上"])
    }

    @MainActor
    func testHidingContinueWatchingPreservesHistoryAndCanBeUndoneByPlayback() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("rrvideo-hide-continue-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppStore(fileStore: AppFileStore(directory: directory))
        let movie = Movie(vodId: "hide-test", name: "隐藏测试", siteKey: "test")
        store.recordOpen(movie: movie, episodeIndex: 1, episodeName: "第 2 集")
        store.updateProgress(movie: movie, episodeIndex: 1, position: 30, duration: 100)
        let item = try XCTUnwrap(store.continueWatchingItems.first)

        store.hideContinueWatching(item)
        XCTAssertTrue(store.continueWatchingItems.isEmpty)
        XCTAssertEqual(store.hiddenContinueWatchingItems.map(\.id), [item.id])
        XCTAssertEqual(store.history.count, 1)
        XCTAssertNotNil(store.resume(movie: movie, episodeIndex: 1))

        store.recordOpen(movie: movie, episodeIndex: 1, episodeName: "第 2 集")
        XCTAssertFalse(store.isContinueWatchingHidden(item))
        XCTAssertEqual(store.continueWatchingItems.map(\.id), [item.id])

        store.hideContinueWatching(item)
        store.updateProgress(movie: movie, episodeIndex: 1, position: 31, duration: 100)
        XCTAssertFalse(store.isContinueWatchingHidden(item),
                       "用户重新观看并产生新进度后，应重新出现在继续观看")
        XCTAssertEqual(store.continueWatchingItems.map(\.id), [item.id])
    }

    @MainActor
    func testRemovedHistoryRestoresResumeSpotsForUndo() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("rrvideo-undo-history-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppStore(fileStore: AppFileStore(directory: directory))
        let movie = Movie(vodId: "undo-test", name: "撤销测试", siteKey: "test")
        store.recordOpen(movie: movie, episodeIndex: 0, episodeName: "正片")
        store.updateProgress(movie: movie, episodeIndex: 0, position: 42, duration: 100)
        let history = try XCTUnwrap(store.history.first)

        let removed = store.removeHistory(history)
        XCTAssertTrue(store.history.isEmpty)
        XCTAssertTrue(store.resumes.isEmpty)
        XCTAssertFalse(removed.isEmpty)

        store.restoreHistory(history, resumes: removed)
        XCTAssertEqual(store.history.map(\.id), [history.id])
        XCTAssertEqual(store.resume(movie: movie, episodeIndex: 0)?.positionMs, 42_000)
    }

    func testHiddenResumeKeysDecodeBackwardCompatibly() throws {
        let decoder = JSONDecoder()
        XCTAssertTrue(try decoder.decode(AppSettings.self, from: Data("{}".utf8))
            .hiddenResumeKeys.isEmpty)
        let stored = Data(#"{"hiddenResumeKeys":["site_1_0","site_2_3"]}"#.utf8)
        XCTAssertEqual(try decoder.decode(AppSettings.self, from: stored).hiddenResumeKeys,
                       ["site_1_0", "site_2_3"])
    }

    private func work(_ name: String, _ id: String, year: Int? = 2025,
                      kind: CatalogKind = .movie) -> CatalogWork {
        CatalogMerger.single(CatalogRecord(source: .douban, sourceID: id, title: name,
                                           year: year, kind: kind))
    }

    func testReusedTitlesFollowHistoryYearTypeAndTranslation() {
        var cache = WatchIndex.TitleCache()
        var history = WatchHistoryStore()
        let watched = work("海上来信", "a")
        var foreign = work("Letters", "b")
        var translated = foreign
        translated.aliases = [watched.title]
        var renamed = foreign
        renamed.title = watched.title
        foreign.originalTitle = "Unrelated"
        let values = [foreign, translated, renamed, work("海上来信", "c", year: 2011),
                      work("海上来信", "d", year: nil), work("海上来信", "e", kind: .tv),
                      work("海上来信 第二季", "f"), work("Different", "a"), work("甲", "g")]
        for marked in [true, false, true] {
            if marked { history.mark(watched) } else { history.unmark(watched) }
            let index = WatchIndex(history)
            XCTAssertEqual(values.map { index.contains($0, cache: &cache) }, values.map { history.contains($0) })
        }
    }

    @MainActor func testOrderingPreservesFilterTiesAndDefaultOrder() {
        let model = PosterWallModel()
        var a = work("第一部样片", "a"), b = work("第二部样片", "b"), c = work("第三部样片", "c")
        a.rating = 8; b.rating = 8; c.rating = 9
        a.genres = ["剧情"]; b.genres = ["剧情"]; c.genres = ["科幻"]
        var profile = TasteProfile()
        XCTAssertEqual(model.applyTaste([b, a, c], profile: profile), [b, a, c])
        profile.genres = ["剧情"]
        XCTAssertEqual(model.applyTaste([b, c, a], profile: profile), [a, b, c])
        profile.blockedGenres = ["剧情"]
        XCTAssertEqual(model.applyTaste([a, b, c], profile: profile), [c])
    }

    func testIMDbRequestEncodesPaginationCursorAsGraphQLVariable() throws {
        let cursor = "opaque=cursor\"with\\escapes"
        let body = try IMDbProvider.requestBody(chart: "TOP_RATED_MOVIES", limit: 20, after: cursor)
        let request = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
        let variables = try XCTUnwrap(request["variables"] as? [String: Any])
        XCTAssertEqual(variables["first"] as? Int, 20)
        XCTAssertEqual(variables["after"] as? String, cursor)
        let query = try XCTUnwrap(request["query"] as? String)
        XCTAssertTrue(query.contains("after: $after"))
        XCTAssertFalse(query.contains(cursor))
    }

    @MainActor func testSnapshotChangesInvalidateSanitizedConfigAndSaveProgressOnce() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = AppFileStore(directory: directory)
        let key = UUID().uuidString
        let config = ConfigEntry(name: "测试配置", sites: [.cms(key: key, name: "旧名", api: "https://example.invalid/")])
        try files.save(AppSnapshot(configs: [config], activeConfigID: config.id, activeSiteKey: key))
        let store = AppStore(fileStore: files)
        let movie = Movie(vodId: "episode", name: "海上来信", year: "2025", siteKey: key)
        store.recordOpen(movie: movie, episodeIndex: 0, episodeName: "正片")
        store.updateSite(configID: config.id, siteKey: key, name: "新名", api: "", searchable: false)
        store.updateProgress(movie: movie, episodeIndex: 0, position: 95, duration: 100)
        XCTAssertFalse(store.isWatched(movie))
        store.updateProgress(movie: movie, episodeIndex: 0, position: 96, duration: 100)
        let current = files.load()
        XCTAssertEqual(current.configs.first?.sites.first?.name, "新名")
        XCTAssertEqual(current.configs.first?.sites.first?.searchable, false)
        XCTAssertEqual(current.history.first?.positionMs, 96000)
        XCTAssertTrue(current.watchHistory?.contains(movie) == true)
        let data = try Data(contentsOf: directory.appendingPathComponent("snapshot.bak"))
        let backup = try JSONDecoder().decode(AppSnapshot.self, from: data)
        XCTAssertEqual(backup.history.first?.positionMs, 95000, "一次进度事件只轮转一次备份")
    }

    @MainActor func testRefreshKeepsEditsAndPicksUpUpstreamRenames() {
        let repo = ConfigRepo(name: "本地测试", url: "https://example.invalid/")
        let original = ["a", "b", "c"].map { Site.cms(key: $0, name: $0, api: repo.url) }
        var current = ConfigEntry(sites: Array(original.prefix(2)), deletedKeys: ["c"])
        current.sites[0].name = "我的名字"
        var report = RepoImportReport(repo: repo, repoID: "test", finalURL: repo.url, sites: original)
        report.sites[1].name = "上游新名字"
        let updated = AppStore.refreshedSites(report, current: current, previous: original)
        XCTAssertEqual(updated.map(\.name), ["我的名字", "上游新名字"])
        XCTAssertEqual(updated.map(\.key), ["a", "b"])
    }

    @MainActor func testStaleMultiRepoRefreshDoesNotReplaceSites() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = AppFileStore(directory: directory)
        let first = ConfigRepo(name: "仓库一", url: "https://repo-one.example.invalid/config.json")
        let second = ConfigRepo(name: "仓库二", url: "https://repo-two.example.invalid/config.json")
        let staleURL = "https://stale-repo.example.invalid/config.json"
        var config = ConfigEntry(name: "我的多仓", kind: .tvbox,
                                 sourceURL: staleURL,
                                 sites: [.cms(key: "keep", name: "我的改名", api: first.url)],
                                 repos: [first, second], repoURL: staleURL,
                                 deletedKeys: ["keep"])
        config.activeRepoID = "missing-repo"
        try files.save(AppSnapshot(configs: [config], activeConfigID: config.id,
                                   activeSiteKey: nil))
        let store = AppStore(fileStore: files)
        let report = await store.refreshActiveRepo(configID: config.id)
        XCTAssertNotNil(report?.errorText)
        XCTAssertEqual(store.configs.first?.sites.map(\.key), ["keep"])
        XCTAssertEqual(store.configs.first?.sites.first?.name, "我的改名")
        XCTAssertEqual(store.configs.first?.deletedKeys, ["keep"])
        XCTAssertEqual(files.load().configs.first?.sites.map(\.key), ["keep"])
    }

    @MainActor func testBackupRoundTripKeepsWatchedAndResetClearsDiscoveryData() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = AppFileStore(directory: directory)
        let store = AppStore(fileStore: files)
        let target = work("备份样片", "backup-test")
        XCTAssertTrue(store.toggleWatched(target))
        store.toggleWatchlist(target)
        let playlist = CatalogPlaylist.makeCustom(id: "backup-list", title: "备份片单",
                                                  subtitle: "", source: .douban, items: 1)
        store.togglePlaylistBookmark(playlist)

        let data = try store.exportBackup(includeCredentials: false)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let package = try decoder.decode(AppStore.BackupPackage.self, from: data)
        XCTAssertTrue(package.snapshot.watchHistory?.contains(target) == true, "导出应保留已看过")

        let restoredFiles = AppFileStore(directory: directory.appendingPathComponent("restored"))
        let restored = AppStore(fileStore: restoredFiles)
        try restored.importBackup(data)
        XCTAssertTrue(restored.isWatched(target), "导入后已看过应恢复")
        XCTAssertEqual(restored.watchlist.map(\.work.title), [target.title])
        XCTAssertEqual(restored.playlistBookmarks.map(\.playlist.title), [playlist.title])

        restored.deleteAllLocalData()
        XCTAssertEqual(restored.watchlist.count, 0, "重置应清空想看")
        XCTAssertEqual(restored.playlistBookmarks.count, 0, "重置应清空片单收藏")
        XCTAssertFalse(restored.isWatched(target), "重置应清空已看过")
        let resetSnapshot = restoredFiles.load()
        XCTAssertTrue(resetSnapshot.watchlist.isEmpty, "重置后的磁盘快照也应清空想看")
        XCTAssertTrue(resetSnapshot.playlistBookmarks.isEmpty, "重置后的磁盘快照也应清空片单收藏")
        XCTAssertTrue(resetSnapshot.watchHistory?.entries.isEmpty != false, "重置后的磁盘快照也应清空已看过")
    }

    func testCancelledSearchDoesNotPenalizeSite() async {
        let site = Site.cms(key: UUID().uuidString, name: "取消测试", api: "https://example.invalid/")
        do {
            _ = try await Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try await SourceService().search(site: site, keyword: "样片")
            }.value
            XCTFail("已取消的搜索不能继续请求")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertNil(SourceHealthStore.shared.record(for: site.key))
    }

    func testResolverRankingForAliasesAndSeasons() async {
        var target = work("山海手记", "a", kind: .tv)
        target.aliases = ["Mountain Journal", "Mountain Journal"]
        let matches = await CatalogResolver.shared.scan([
            Movie(vodId: "s2", name: "山海手记 第二季", year: "2025", typeName: "剧集"),
            Movie(vodId: "alias", name: "Mountain Journal", year: "2025", typeName: "剧集"),
            Movie(vodId: "none", name: "无关条目"),
            Movie(vodId: "s1", name: "山海手记", year: "2025", typeName: "剧集")
        ], work: target)
        XCTAssertEqual(matches.map(\.movie.vodId), ["s1", "alias", "s2"])
        XCTAssertEqual(matches.map { Int(($0.score * 100).rounded()) }, [85, 75, 73])
    }

    func testDiskTrimmingKeepsNewestAndDifferentPoolBudgets() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        for (target, keep) in [(400, 4), (300, 3)] {
            for i in 0..<5 {
                let file = dir.appendingPathComponent(String(i))
                try Data(repeating: 1, count: 100).write(to: file)
                try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(1000 + i))],
                                     ofItemAtPath: file.path)
            }
            DiskTrimBatch.prune(directory: dir, limit: 400, target: target)
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path).sorted(), ((5-keep)..<5).map(String.init))
        }
    }

    func testTrimBatchesAreIndependentAndResetCancelsPendingBytes() {
        let a = DiskTrimBatch(), b = DiskTrimBatch(), queue = DispatchQueue(label: "cache.tests")
        let fired = expectation(description: "只触发达到阈值的缓存池")
        fired.assertForOverFulfill = true
        queue.sync {
            for _ in 0..<99 { a.didWrite(1, limit: 800, on: queue) { XCTFail("不应逐张扫描") } }
            b.didWrite(99, limit: 800, on: queue) { XCTFail("缓存池不能相互影响") }
            a.didWrite(1, limit: 800, on: queue) { fired.fulfill() }
            b.reset()
            b.didWrite(1, limit: 800, on: queue) { XCTFail("清空后不应保留旧计数") }
            b.reset()
        }
        wait(for: [fired], timeout: 1)
    }
}
