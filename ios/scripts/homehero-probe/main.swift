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

func movie(_ name: String,
           pic: String = "https://example.com/a.jpg",
           remarks: String = "",
           year: String = "",
           type: String = "电影",
           updateMs: Double = 0) -> Movie {
    var m = Movie()
    m.name = name
    m.pic = pic
    m.remarks = remarks
    m.year = year
    m.typeName = type
    m.updateMs = updateMs
    m.siteKey = "demo"
    m.vodId = name
    return m
}

let now = Date(timeIntervalSince1970: 1_793_000_000) // 2026-10
let fresh = now.timeIntervalSince1970 * 1000 - 2 * 3_600_000
let old = now.timeIntervalSince1970 * 1000 - 200 * 86_400_000

// 1. 系列键：季标记 / 年份 / 语种噪词都要归到同一个 key
let k1 = HomeHeroPicker.seriesKey("庆余年（第二季）")
let k2 = HomeHeroPicker.seriesKey("庆余年 第二季")
let k3 = HomeHeroPicker.seriesKey("庆余年 粤语 2026")
let k4 = HomeHeroPicker.seriesKey("庆余年 S02")
check(k1.count >= 2, "seriesKey 不为空")
check(k1 == k2 && k2 == k3 && k3 == k4, "同一部剧各季/语种/年份归到同一 key（\(k1) / \(k2) / \(k3) / \(k4)）")
check(HomeHeroPicker.seriesKey("A") == "", "单字片名不做聚合")

// 2. 过滤：无海报 / 预告花絮 / 空名
let pool = [
    movie("无海报", pic: ""),
    movie("某片预告", remarks: "预告片"),
    movie("正常电影", updateMs: fresh),
    movie("", updateMs: fresh)
]
let filtered = HomeHeroPicker.pick(from: pool, limit: 12, now: now)
check(filtered.map(\.name) == ["正常电影"], "过滤无海报/预告/空名，只留正片")

// 2b. 推荐位只收正经节目：短剧/篮球/体育赛事不进大图
let kindPool = [
    movie("短剧之王", type: "短剧", updateMs: fresh),
    movie("篮球集锦", type: "体育赛事", updateMs: fresh),
    movie("正常电视剧", type: "欧美剧", updateMs: fresh),
    movie("正常动漫", type: "日本动漫", updateMs: fresh),
    movie("正常综艺", type: "大陆综艺", updateMs: fresh),
    movie("正常电影", type: "电影", updateMs: fresh)
]
let kindPicks = HomeHeroPicker.pick(from: kindPool, limit: 12, now: now)
let kindNames = Set(kindPicks.map(\.name))
check(!kindNames.contains("短剧之王") && !kindNames.contains("篮球集锦"),
      "短剧/篮球不进推荐位（\(kindNames)）")
check(kindNames.isSuperset(of: ["正常电视剧", "正常动漫", "正常综艺", "正常电影"]),
      "电影/剧/动漫/综艺保留（\(kindNames)）")

// 3. 新鲜度与年份参与排序
let freshness = HomeHeroPicker.pick(from: [
    movie("老片", year: "1998", updateMs: old),
    movie("新片", year: "2026", updateMs: fresh)
], limit: 12, now: now)
check(freshness.first?.name == "新片", "更新更近 + 年份更新的排前面")

// 4. 豆瓣缓存热度参与排序（同新鲜度时）
let rated = HomeHeroPicker.pick(
    from: [movie("冷门片"), movie("热门片")],
    limit: 12,
    ratings: ["demo_热门片": HeroRating(rating: 8.8, ratingCount: 200_000)],
    now: now)
check(rated.first?.name == "热门片", "豆瓣热度/评分缓存参与排序")

// 5. 同一系列只留分最高的一季
let seasons = HomeHeroPicker.pick(from: [
    movie("某剧 第一季", year: "2020"),
    movie("某剧 第二季", year: "2026", updateMs: fresh)
], limit: 12, now: now)
check(seasons.count == 1 && seasons.first?.name == "某剧 第二季",
      "同系列只留分最高的一季（\(seasons.map(\.name))）")

// 6. 同类型限量 + 类型轮转
var mixed: [Movie] = []
for i in 0..<12 { mixed.append(movie("剧集\(i)", type: "电视剧", updateMs: fresh - Double(i) * 86_400_000)) }
for i in 0..<6 { mixed.append(movie("电影\(i)", type: "电影", updateMs: fresh - Double(i) * 86_400_000)) }
for i in 0..<6 { mixed.append(movie("综艺\(i)", type: "综艺", updateMs: fresh - Double(i) * 86_400_000)) }
let picks = HomeHeroPicker.pick(from: mixed, limit: 12, now: now)
let typeCounts = Dictionary(grouping: picks, by: \.typeName).mapValues(\.count)
check(picks.count == 12, "凑满 12 条（\(picks.count)）")
check((typeCounts["电视剧"] ?? 0) <= 4, "同类型不超过 ceil(12/3)=4（\(typeCounts)）")
check(Set(picks.prefix(3).map(\.typeName)).count == 3, "前三张类型轮转、不扎堆")

// 7. 候选不足时放宽补齐
let thin = HomeHeroPicker.pick(from: [movie("甲片"), movie("乙片")], limit: 12, now: now)
check(thin.count == 2, "候选不足时按实际数量返回")

print(failures == 0 ? "ALL PASS" : "\(failures) FAILURE(S)")
exit(failures == 0 ? 0 : 1)
