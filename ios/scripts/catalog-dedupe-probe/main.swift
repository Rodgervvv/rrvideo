import Foundation

var failures = 0
func check(_ ok: Bool, _ name: String) {
    if ok {
        print("ok   \(name)")
    } else {
        failures += 1
        print("FAIL \(name)")
    }
}

func work(_ title: String, year: Int? = nil, original: String = "",
          aliases: [String] = [], kind: CatalogKind = .movie,
          source: CatalogSource = .douban, sourceID: String = "",
          imdbID: String? = nil) -> CatalogWork {
    let record = CatalogRecord(source: source,
                               sourceID: sourceID.isEmpty ? title : sourceID,
                               title: title, originalTitle: original, aliases: aliases,
                               year: year, kind: kind, imdbID: imdbID)
    return CatalogMerger.single(record)
}

// MARK: - 1. 归一化：同一部片的不同写法

let t1 = CatalogIdentity.title("肖申克的救赎")
let t2 = CatalogIdentity.title("肖申克的救赎（1994）")
let t3 = CatalogIdentity.title("肖申克的救赎【蓝光1080P】")
check(t1.base == t2.base && t2.base == t3.base, "括号里的年份/画质不进入归一标题（\(t1.base)）")
check(t1.season == 0, "无季标记 → season 0")

// 季标记：第N季 / 第N部 / 第N辑 / Season N / S N 都要归一成数字
check(CatalogIdentity.title("熊家餐馆 第一季").season == 1, "第一季 → 1")
check(CatalogIdentity.title("熊家餐馆 第二季").season == 2, "第二季 → 2")
check(CatalogIdentity.title("熊家餐馆 Season 2").season == 2, "Season 2 → 2")
check(CatalogIdentity.title("熊家餐馆 S02").season == 2, "S02 → 2")
check(CatalogIdentity.title("熊家餐馆 第2部").season == 2, "第2部 → 2")
check(CatalogIdentity.title("熊家餐馆（第二季）").season == 2, "括号里的季标记也要认出来")
check(CatalogIdentity.title("熊家餐馆 第一季").base ==
      CatalogIdentity.title("熊家餐馆 第二季").base, "不同季的基名相同（靠 season 区分）")
check(CatalogIdentity.title("熊家餐馆 第一季").seasonBucket ==
      CatalogIdentity.title("熊家餐馆").seasonBucket, "第 1 季与无季标记同档")

// 片名本身就是年份：不能被剥空
check(CatalogIdentity.title("2012").base == "2012", "《2012》归一后仍是 2012")
check(CatalogIdentity.title("1917").base == "1917", "《1917》归一后仍是 1917")
check(CatalogIdentity.title("千与千寻 2001").base == "千与千寻", "结尾年份会被剥掉")

// 全角 / 标点
check(CatalogIdentity.title("蝙蝠侠：黑暗骑士").base ==
      CatalogIdentity.title("蝙蝠侠:黑暗骑士").base, "全角冒号与半角冒号等价")
check(CatalogIdentity.title("鬼灭之刃 劇場版").season == 0, "「劇場版」不是季标记")

// 过短标题
check(!CatalogIdentity.title("A").isValid, "单字标题不参与去重")

// MARK: - 2. 跨源同一部片：不同语言 / 不同 id

let doubanWork = work("肖申克的救赎", year: 1994,
                      original: "The Shawshank Redemption",
                      aliases: ["The Shawshank Redemption"], sourceID: "1292052")
let imdbWork = work("The Shawshank Redemption", year: 1994, kind: .movie,
                    source: .imdb, sourceID: "tt0111161", imdbID: "tt0111161")
check(CatalogIdentity.same(doubanWork, imdbWork), "豆瓣中文名与 IMDb 英文名同年 → 同一部")

let tmdbWork = work("肖申克的救赎", year: 1994, original: "The Shawshank Redemption",
                    source: .tmdb, sourceID: "278")
check(CatalogIdentity.same(tmdbWork, doubanWork), "TMDB 中文名与豆瓣同名同年 → 同一部")

let equalIMDb = work("肖申克的救赎", year: 1994, source: .imdb,
                     sourceID: "tt0111161", imdbID: "tt0111161")
check(CatalogIdentity.same(equalIMDb, doubanWork), "IMDb ID 相同即同一部（标题语言无关）")

// 推荐池的中英文防线：只有英文名、没有桥接到中文条目的作品不进池；
// 有中文名 / 中文别名 / 翻译后的中文标题才放行。
let englishOnly = work("The Last of Us", year: 2023, kind: .tv,
                       source: .imdb, sourceID: "tt3581920")
let bridgedChinese = work("最后生还者", year: 2023,
                          aliases: ["The Last of Us"], kind: .tv,
                          source: .douban, sourceID: "34944644")
check(!CatalogIdentity.hasChineseTitle(englishOnly), "只有英文名的条目不进入中文推荐池")
check(CatalogIdentity.hasChineseTitle(bridgedChinese), "中文名/别名可进入推荐池")

// MARK: - 3. 不能错并的情况

let sequel = work("熊家餐馆 第二季", year: 2023, kind: .tv, sourceID: "season2")
let firstSeason = work("熊家餐馆 第一季", year: 2022, kind: .tv, sourceID: "season1")
check(!CatalogIdentity.same(sequel, firstSeason), "第 2 季不能并进第 1 季")

let movieVersion = work("蝙蝠侠", year: 1989, sourceID: "movie1989")
let tvVersion = work("蝙蝠侠", year: 1989, kind: .tv, sourceID: "tv1989")
check(!CatalogIdentity.same(movieVersion, tvVersion), "同名的电影版与剧版不合并")

let farYear = work("海贼王", year: 1999, kind: .tv, sourceID: "one-piece-tv")
let movieFarYear = work("海贼王", year: 2023, sourceID: "one-piece-2023")
check(!CatalogIdentity.same(farYear, movieFarYear), "年份相差超过 1 年不合并")

// 短名包含：允许，但要求中文且短名 ≥4 字
let longCN = work("蝙蝠侠：黑暗骑士", year: 2008)
let shortCN = work("黑暗骑士", year: 2008)
check(CatalogIdentity.same(longCN, shortCN), "「黑暗骑士」是「蝙蝠侠：黑暗骑士」的别名形式")
let unrelated = work("绿骑士", year: 2008)
check(!CatalogIdentity.same(longCN, unrelated), "「绿骑士」与「黑暗骑士」不合并（长度差 >3）")

// MARK: - 4. 去重索引：跨行不重复、行内不重复

// 首页的跨语言去重靠「中文桥接」：IMDb / AniList 条目被豆瓣反查命中后整条换成
// 豆瓣记录，两条记录共享同一个豆瓣 subject ID —— 下面模拟桥接后的形状。
let rowA = [
    work("肖申克的救赎", year: 1994, sourceID: "1292052"),
    work("霸王别姬", year: 1993, sourceID: "1291546"),
    work("泰坦尼克号", year: 1997, sourceID: "1292722")
]
let bridgedShawshank = CatalogMerger.build([
    CatalogRecord(source: .imdb, sourceID: "tt0111161", title: "The Shawshank Redemption",
                  year: 1994, kind: .movie, imdbID: "tt0111161"),
    CatalogRecord(source: .douban, sourceID: "1292052", title: "肖申克的救赎",
                  originalTitle: "The Shawshank Redemption", year: 1994, kind: .movie)
])
let rowB = [
    bridgedShawshank,
    work("阿甘正传", year: 1994, sourceID: "1292720")
]
var index = CatalogIdentity.DedupeIndex(rowA)
let keptB = rowB.filter { index.insert($0) }
check(keptB.count == 1 && keptB[0].title == "阿甘正传",
      "跨行去重：桥接后的 IMDb 条目与豆瓣行共用 subject ID（剩 \(keptB.map(\.title))）")

// 行内：同一部片两种语言各一条，但其中一条带英文原名（豆瓣详情会补）
var rowIndex = CatalogIdentity.DedupeIndex()
let first = work("千与千寻", year: 2001, original: "Spirited Away",
                 aliases: ["Spirited Away"], sourceID: "1291561")
let second = work("Spirited Away", year: 2001, original: "千と千尋の神隠し",
                  aliases: ["Spirited Away"], source: .anilist, sourceID: "199")
check(rowIndex.insert(first), "行内第一条保留")
check(!rowIndex.insert(second), "行内第二条（英文原名对上了）被去重")
check(!rowIndex.insert(work("千与千寻", year: 2001, sourceID: "1291561")),
      "同一 subject 重复抓取被去重")
// 没有任何共同写法的跨语言条目不能凭「同期」猜：宁可留两张卡（由桥接兜底）。
check(rowIndex.insert(work("千と千尋の神隠し", year: 2001, source: .anilist,
                           sourceID: "199b")),
      "只有日文原名的条目不会被硬猜成重复")

// 系列不同季都要保留
var seriesIndex = CatalogIdentity.DedupeIndex()
let s1 = work("熊家餐馆 第一季", year: 2022, kind: .tv, sourceID: "1")
let s2 = work("熊家餐馆 第二季", year: 2023, kind: .tv, sourceID: "2")
let s3 = work("The Bear Season 3", year: 2025, kind: .tv, source: .tmdb, sourceID: "3")
check(seriesIndex.insert(s1), "第一季保留")
check(seriesIndex.insert(s2), "第二季也保留（不同季不是重复）")
check(seriesIndex.insert(s3), "第三季（英文名）也保留")

// 缺年份时按标题判断（与合并器同一纪律）
var noYearIndex = CatalogIdentity.DedupeIndex()
check(noYearIndex.insert(work("奥本海默", year: nil, sourceID: "35593344")), "无年份条目先保留")
check(!noYearIndex.insert(work("奥本海默", year: 2023, sourceID: "35593344")),
      "同 id 的无年份条目与有年份条目视为同一部")

// MARK: - 5. 真实首页重叠样本（抓包数据）

// 豆瓣 Top 250 与「剧情片」「九十年代」大量重叠：同一 subject（同 id）必须被吃掉；
// 但「万物生灵 2021 圣诞特别集」与「2024 圣诞特别集」是两部独立作品，必须都保留。
var realIndex = CatalogIdentity.DedupeIndex()
let realWorks = [
    work("肖申克的救赎", year: 1994, sourceID: "1292052"),
    work("霸王别姬", year: 1993, sourceID: "1291546"),
    work("美丽人生", year: 1997, sourceID: "1292063"),
    work("控方证人", year: 1957, sourceID: "1296141"),
    work("万物生灵：2021圣诞特别集", year: 2021, sourceID: "35432352"),
    work("万物生灵：2024圣诞特别集", year: 2024, sourceID: "3650"),
    work("夏目友人帐 第五季 特别篇 一夜酒杯", year: 2016, sourceID: "2690"),
    work("夏目友人帐 第六季 特别篇 铃响的残株", year: 2017, sourceID: "2705")
]
let survivors = realWorks.filter { realIndex.insert($0) }
check(survivors.count == realWorks.count, "不同圣诞特别集 / 夏目特别篇都各自保留")
let duplicateTop250 = work("肖申克的救赎", year: 1994, sourceID: "1292052")
check(!realIndex.insert(duplicateTop250), "Top 250 的《肖申克的救赎》不会在剧情片行再出现")

// MARK: - 6. 真实首页快照：按 App 的栏目顺序整页去重

// fixture 是 2026-12-13 抓下来的真实豆瓣首页（17 个栏目、323 条），
// 用 App 里同一套「行内去重 → 跨行去重（保留先到的栏目）」流程跑一遍。
// 目录由 run.sh 以 `--fixture <path>` 传入（探针在临时目录里编译，不能按 `#file` 推路径）。
var fixturePath = ""
if let index = CommandLine.arguments.firstIndex(of: "--fixture"),
   index + 1 < CommandLine.arguments.count {
    fixturePath = CommandLine.arguments[index + 1]
}
if let data = try? Data(contentsOf: URL(fileURLWithPath: fixturePath)),
   let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
    var cross = CatalogIdentity.DedupeIndex()
    var keptTotal = 0
    var rawTotal = 0
    var perRow: [String] = []
    for row in rows {
        guard let id = row["id"] as? String,
              let items = row["items"] as? [[String: Any]] else { continue }
        rawTotal += items.count
        var rowIndex = CatalogIdentity.DedupeIndex()
        var kept = 0
        for item in items {
            guard let title = item["title"] as? String,
                  let idValue = item["id"] as? String else { continue }
            let year = (item["year"] as? NSNumber)?.intValue
            let kind = CatalogKind(rawValue: item["kind"] as? String ?? "movie") ?? .movie
            let original = item["original"] as? String ?? ""
            let record = CatalogRecord(source: .douban, sourceID: idValue, title: title,
                                       originalTitle: original, year: year, kind: kind)
            let work = CatalogMerger.single(record)
            let titles = CatalogIdentity.titles(work)
            guard rowIndex.insert(work, titles: titles) else { continue }
            guard cross.insert(work, titles: titles) else { continue }
            kept += 1
        }
        keptTotal += kept
        perRow.append("\(id)=\(kept)/\(items.count)")
    }
    let dropped = rawTotal - keptTotal
    print("     整页：原始 \(rawTotal) 条，去重后 \(keptTotal) 条（删掉 \(dropped) 条重复）")
    check(dropped > 0, "真实数据里确实存在跨栏目重复，去重有实际效果")
    check(keptTotal > rawTotal * 3 / 4, "去重没有过度删除（保留 > 75%：\(keptTotal)/\(rawTotal)）")
    // 最关键的一条：同一部片不会在两个栏目里各出现一次。
    // 用**同一个去重索引**逐条重放，能插进去的才计入「保留」。
    var replay = CatalogIdentity.DedupeIndex()
    var survivorsByRow: [String: [CatalogWork]] = [:]
    for row in rows {
        guard let id = row["id"] as? String,
              let items = row["items"] as? [[String: Any]] else { continue }
        var rowIndex2 = CatalogIdentity.DedupeIndex()
        var survivors: [CatalogWork] = []
        for item in items {
            guard let title = item["title"] as? String,
                  let idValue = item["id"] as? String else { continue }
            let year = (item["year"] as? NSNumber)?.intValue
            let kind = CatalogKind(rawValue: item["kind"] as? String ?? "movie") ?? .movie
            let record = CatalogRecord(source: .douban, sourceID: idValue, title: title,
                                       year: year, kind: kind)
            let work = CatalogMerger.single(record)
            guard rowIndex2.insert(work), replay.insert(work) else { continue }
            survivors.append(work)
        }
        survivorsByRow[id] = survivors
    }
    var duplicatesAcrossRows = 0
    let rowIDs = survivorsByRow.keys.sorted()
    for i in 0..<rowIDs.count {
        for j in (i + 1)..<rowIDs.count {
            let a = survivorsByRow[rowIDs[i]] ?? []
            let b = survivorsByRow[rowIDs[j]] ?? []
            for left in a {
                for right in b where CatalogIdentity.same(left, right) {
                    duplicatesAcrossRows += 1
                    print("     重复：\(rowIDs[i]) & \(rowIDs[j]) → \(left.title)")
                }
            }
        }
    }
    print("     去重后仍跨栏目重复的条目对数：\(duplicatesAcrossRows)")
    check(duplicatesAcrossRows == 0, "整页去重后不存在「同一部片在两个栏目重复」")
    // 反例样本：「万物生灵」2021 / 2024 两个圣诞特别集是不同作品，必须各自保留。
    let specials = survivorsByRow.values.flatMap { $0 }.filter { $0.title.contains("万物生灵") }
    check(specials.count >= 2, "不同年份的特别集各自保留（\(specials.map(\.title))）")
} else {
    check(false, "读取真实首页快照失败（\(fixturePath)）")
}

// MARK: - 7. 中文桥接闸门（DoubanBridge）

// 闸门是「英文/日文条目 → 中文条目」的唯一安全边界，宁可漏接也不能错接。
let shawshankCandidates = [
    CatalogRecord(source: .douban, sourceID: "1292052", title: "肖申克的救赎",
                  originalTitle: "The Shawshank Redemption", year: 1994, kind: .movie)
]
check(DoubanBridge.pick(shawshankCandidates, kind: .movie, year: 1994, season: 0,
                        queries: ["The Shawshank Redemption"])?.title == "肖申克的救赎",
      "原名查询《The Shawshank Redemption》命中豆瓣中文条目")

let frierenCandidates = [
    CatalogRecord(source: .douban, sourceID: "36093351", title: "葬送的芙莉莲",
                  originalTitle: "葬送のフリーレン", year: 2023, kind: .tv)
]
check(DoubanBridge.pick(frierenCandidates, kind: .anime, year: 2023, season: 0,
                        queries: DoubanBridge.queries("Frieren: Beyond Journey's End"),
                        allowUniquePrefixHit: true)?.title == "葬送的芙莉莲",
      "「Frieren: …」拆出主标题后命中《葬送的芙莉莲》")

// 季号：查第 3 季时只接第 3 季；查第 1 季（或无季标记）时不能接到第 3 季。
let seasons = [
    CatalogRecord(source: .douban, sourceID: "36093351", title: "葬送的芙莉莲",
                  year: 2023, kind: .tv),
    CatalogRecord(source: .douban, sourceID: "38399537", title: "葬送的芙莉莲 第三季 黄金乡篇",
                  year: 2027, kind: .tv)
]
check(DoubanBridge.pick(seasons, kind: .anime, year: 2027, season: 3,
                        queries: ["葬送的芙莉莲 第三季"])?.sourceID == "38399537",
      "第 3 季查询接到第 3 季条目")
check(DoubanBridge.pick(seasons, kind: .anime, year: 2027, season: 0,
                        queries: ["葬送的芙莉莲"]) == nil,
      "没有季号的查询不能接到第 3 季（宁可留原文）")

// 年份闸门：查询 2023 不能接 1980 的同名剧（《奥本海默》的经典误并）。
let oppenheimer1980 = [
    CatalogRecord(source: .douban, sourceID: "35593344", title: "奥本海默", year: 2023, kind: .movie),
    CatalogRecord(source: .douban, sourceID: "5052332", title: "奥本海默", year: 1980, kind: .tv)
]
check(DoubanBridge.pick(oppenheimer1980, kind: .movie, year: 2023, season: 0,
                        queries: ["Oppenheimer"], allowUniquePrefixHit: true)?.sourceID == "35593344",
      "同名不同年不同版本：按年份+形态只接 2023 年电影版")
check(DoubanBridge.pick(oppenheimer1980, kind: .tv, year: 1980, season: 0,
                        queries: ["Oppenheimer"], allowUniquePrefixHit: true)?.sourceID == "5052332",
      "1980 年的剧集查询接到剧版")

// 同名同年多版本（同年）：分不清时一个都不接。
let ambiguous = [
    CatalogRecord(source: .douban, sourceID: "a", title: "万物生灵", year: 2022, kind: .tv),
    CatalogRecord(source: .douban, sourceID: "b", title: "万物生灵", year: 2022, kind: .tv)
]
check(DoubanBridge.pick(ambiguous, kind: .tv, year: 2022, season: 0,
                        queries: ["All Creatures Great and Small"]) == nil,
      "同名同年多版本时宁可不桥接（仅名字相等规则）")

// 跨语言搜索：候选只有中文名，与英文查询词对不上，但「第一条通过闸门」可以接。
let oppenheimerSearch = [
    CatalogRecord(source: .douban, sourceID: "35593344", title: "奥本海默", year: 2023, kind: .movie),
    CatalogRecord(source: .douban, sourceID: "5052332", title: "奥本海默", year: 1980, kind: .tv),
    CatalogRecord(source: .douban, sourceID: "36700269", title: "The Real Oppenheimer", year: 2023, kind: .movie)
]
check(DoubanBridge.pick(oppenheimerSearch, kind: .movie, year: 2023, season: 0,
                        queries: ["Oppenheimer"], allowFirstRelevantHit: true)?.sourceID == "35593344",
      "跨语言搜索首条：Oppenheimer → 《奥本海默》2023 电影")
check(DoubanBridge.pick(oppenheimerSearch, kind: .movie, year: 2001, season: 0,
                        queries: ["Oppenheimer"], allowFirstRelevantHit: true) == nil,
      "首条规则必须有年份锚点（2001 年查不到就留原文）")
check(DoubanBridge.pick(oppenheimerSearch, kind: .tv, year: 2023, season: 0,
                        queries: ["Oppenheimer"], allowFirstRelevantHit: true) == nil,
      "首条规则不跨形态（2023 年没有同名剧集条目不硬接 1980 那部）")

// 电影与剧集同名不互桥
let movieOnly = [
    CatalogRecord(source: .douban, sourceID: "movie", title: "蝙蝠侠", year: 1989, kind: .movie)
]
check(DoubanBridge.pick(movieOnly, kind: .tv, year: 1989, season: 0, queries: ["Batman"]) == nil,
      "剧集查询不接同名电影条目")

// 签名图床 → 稳定图床
check(DoubanBridge.stableCover(
        "https://qnmob3-sign.doubanio.com/view/photo/large/public/p2876555451.jpg?sa_cv=x&sa_ct=y")
      == "https://img3.doubanio.com/view/photo/l_ratio_poster/public/p2876555451.jpg",
      "签名封面 URL 归一成稳定图床")
check(DoubanBridge.stableCover(
        "https://img2.doubanio.com/view/photo/m_ratio_poster/public/p2937593221.jpg")
      == "https://img3.doubanio.com/view/photo/l_ratio_poster/public/p2937593221.jpg",
      "m_ratio 封面升到 l_ratio")
check(DoubanBridge.stableCover("https://image.tmdb.org/t/p/w500/a.jpg")
      == "https://image.tmdb.org/t/p/w500/a.jpg", "非豆瓣图床原样返回")

print(failures == 0 ? "ALL PASS" : "\(failures) FAILURE(S)")
exit(failures == 0 ? 0 : 1)
