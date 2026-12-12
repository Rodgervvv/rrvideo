import Foundation

var failures = 0
func check(_ ok: Bool, _ name: String) {
    if ok { print("ok   \(name)") } else { failures += 1; print("FAIL \(name)") }
}

func work(_ title: String, year: Int? = nil, kind: CatalogKind = .movie,
          source: CatalogSource = .douban, sourceID: String = "", original: String = "",
          aliases: [String] = [], imdb: String? = nil) -> CatalogWork {
    let record = CatalogRecord(source: source, sourceID: sourceID.isEmpty ? title : sourceID,
                               title: title, originalTitle: original, aliases: aliases,
                               year: year, kind: kind, imdbID: imdb)
    return CatalogMerger.single(record)
}

func movie(_ name: String, year: String = "", type: String = "电影", siteKey: String = "sys") -> Movie {
    var m = Movie(); m.name = name; m.year = year; m.typeName = type; m.siteKey = siteKey
    m.vodId = name
    return m
}

// 1. 目录条目 ↔ 片源条目：同一部片，不同编号体系
var store = WatchHistoryStore()
store.mark(work("肖申克的救赎", year: 1994, sourceID: "1292052"))
check(store.contains(work("肖申克的救赎", year: 1994, sourceID: "1292052")), "同一目录条目命中")
check(store.contains(movie("肖申克的救赎", year: "1994")), "片源条目（同年份）命中")
check(store.contains(movie("肖申克的救赎 国语", year: "1994", type: "电影")), "带语言后缀的片源名也命中")
check(!store.contains(movie("肖申克的救赎", year: "2010", type: "电影")), "年份差太远不算同一部")

// 2. 形态：电影与剧集不互认
check(!store.contains(work("肖申克的救赎", year: 1994, kind: .tv)),
      "同名的剧集版本不会被误标")

// 3. 跨语言：英文名补进别名后仍能命中
let english = work("The Shawshank Redemption", year: 1994, source: .imdb,
                   sourceID: "tt0111161", original: "The Shawshank Redemption",
                   aliases: ["肖申克的救赎"], imdb: "tt0111161")
check(store.contains(english), "IMDb 英文条目凭别名命中")

// 4. 剧集按季：第 1 季看过 ≠ 第 2 季看过
var seasons = WatchHistoryStore()
seasons.mark(work("熊家餐馆 第一季", year: 2022, kind: .tv, sourceID: "s1"))
check(seasons.contains(work("熊家餐馆 第一季", year: 2022, kind: .tv, sourceID: "s1")), "第 1 季命中")
check(!seasons.contains(work("熊家餐馆 第二季", year: 2023, kind: .tv, sourceID: "s2")),
      "第 2 季不会被第 1 季的标记吞掉")
check(seasons.contains(movie("熊家餐馆 第二季", year: "2023", type: "欧美剧")) == false,
      "片源里的第 2 季同样不被吞")

// 5. 片源播放 → 目录条目反查（自动标记的方向）
var auto = WatchHistoryStore()
auto.mark(movie("奥本海默", year: "2023", type: "电影"))
check(auto.contains(work("奥本海默", year: 2023)), "看完片源条目后目录卡片显示已看过")

// 6. 取消标记
check(store.unmark(work("肖申克的救赎", year: 1994)), "取消标记成功")
check(!store.contains(movie("肖申克的救赎", year: "1994")), "取消后不再命中")

// 7. 重复标记不新增（自动标记每 12 秒一次，不能越积越多）
var repeatStore = WatchHistoryStore()
repeatStore.mark(movie("千与千寻", year: "2001"))
let again = repeatStore.mark(movie("千与千寻", year: "2001"))
check(again == false, "重复标记不新增条目（数量 \(repeatStore.entries.count)）")
check(repeatStore.entries.count == 1, "只有一个条目")

// 8. 裁剪上限
var many = WatchHistoryStore()
for index in 0..<(WatchHistoryStore.maxEntries + 20) {
    many.mark(movie("作品 \(index)", year: String(2000 + index % 20)))
}
check(many.entries.count <= WatchHistoryStore.maxEntries, "超出上限会被裁到 \(WatchHistoryStore.maxEntries)")

// 9. 编码往返（快照持久化）
var roundTrip = WatchHistoryStore()
roundTrip.mark(movie("霸王别姬", year: "1993"))
let data = try! JSONEncoder().encode(roundTrip)
let decoded = try! JSONDecoder().decode(WatchHistoryStore.self, from: data)
check(decoded.contains(movie("霸王别姬", year: "1993")), "编码往返后仍能命中")

// 10. CatalogWork.watched 不参与编解码（旧缓存不带上过期标记）
var flagged = work("测试片", year: 2020); flagged.watched = true
let payload = try! JSONEncoder().encode(flagged)
let text = String(data: payload, encoding: .utf8) ?? ""
check(!text.contains("watched"), "CatalogWork 的 watched 不写进缓存 JSON")
let restored = try! JSONDecoder().decode(CatalogWork.self, from: payload)
check(restored.watched == false, "解码后 watched 回到默认值")


// MARK: - 11. 完成度判定（与 AppStore.updateProgress 同一条线）

/// 和 `AppStore.updateProgress` 里一致的判定：duration > 0 且 position/duration > 0.95。
func isComplete(position: Double, duration: Double) -> Bool {
    duration > 0 && position / duration > 0.95
}
check(isComplete(position: 96, duration: 100), "96% 算看完")
check(!isComplete(position: 94, duration: 100), "94% 不算看完")
check(!isComplete(position: 950, duration: 1000), "恰好 95% 不算（要 >95%）")
check(!isComplete(position: 0, duration: 0), "duration 为 0 时不做判定")

// MARK: - 12. 推荐池剔除已看过（与 PosterWallModel.recommendedPool 同一规则）

let pool = [
    work("肖申克的救赎", year: 1994, sourceID: "1292052"),
    work("霸王别姬", year: 1993, sourceID: "1291546"),
    work("泰坦尼克号", year: 1997, sourceID: "1292722")
]
var watchedFilter = WatchHistoryStore()
watchedFilter.mark(pool[0])
let filtered = pool.filter { !watchedFilter.contains($0) }
let filteredTitles: [String] = filtered.map { $0.title }
check(filteredTitles == ["霸王别姬", "泰坦尼克号"],
      "推荐池剔除已看过（剩 \(filteredTitles.joined(separator: "、"))）")
check(!filtered.contains(where: { $0.title == "肖申克的救赎" }), "看过的不会进推荐")

print(failures == 0 ? "ALL PASS" : "\(failures) FAILURE(S)")
exit(failures == 0 ? 0 : 1)
