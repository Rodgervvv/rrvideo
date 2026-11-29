import Foundation

// 首页「多季合并」的离线回归。
//
// 拿 App 里真实的 `Core/TitleKey.swift` + `Core/SeriesMerge.swift` 编成 macOS 可执行文件跑断言。
// 这里错了不会崩，只会**静默把 S2 的卡并到 S1 上**（点进去看到错季的源），
// 所以关键边界必须锁死。

var failures = 0
func check(_ name: String, _ passed: Bool, _ detail: String = "") {
    if passed {
        print("  ✅ \(name)")
    } else {
        failures += 1
        print("  ❌ \(name)\(detail.isEmpty ? "" : " — \(detail)")")
    }
}

func season(_ name: String) -> Int { TitleKey.seasonOf(name) }
func key(_ name: String) -> String { TitleKey.seriesKey(name) }
func base(_ name: String) -> String { TitleKey.displayBase(name) }

// MARK: - 季号归一

print("== 季号归一 ==")
check("阿拉伯季", season("庆余年 第2季") == 2, "\(season("庆余年 第2季"))")
check("中文数字季", season("庆余年第二季") == 2, "\(season("庆余年第二季"))")
check("第部算季", season("某剧 第二部") == 2, "\(season("某剧 第二部"))")
check("第辑算季", season("某综艺 第十辑") == 10, "\(season("某综艺 第十辑"))")
check("S02 写法", season("Show S02") == 2, "\(season("Show S02"))")
check("Season 3 写法", season("Show Season 3") == 3, "\(season("Show Season 3"))")
check("前导零", season("Show 第04季") == 4, "\(season("Show 第04季"))")
check("无季标记为 0", season("庆余年") == 0, "\(season("庆余年"))")
check("十一季", season("某剧第十一季") == 11, "\(season("某剧第十一季"))")
check("二十季", season("某剧第二十季") == 20, "\(season("某剧第二十季"))")

// MARK: - 系列基名

print("== 系列基名 ==")
// 各季必须归到同一个 key（这是合并的前提）
let s1 = key("庆余年 第一季")
let s2 = key("庆余年第二季")
let s3 = key("庆余年 第3季 1080P")
check("各季同 key", s1 == s2 && s2 == s3, "\(s1) / \(s2) / \(s3)")
check("基名不含季标记", !s1.contains("季"), s1)
check("基名去掉画质噪声", s3 == s1, "\(s3)")
// 保守闸门：基名过短不聚合（宁可多一张卡，绝不错并）
check("单字片名不聚合", key("三") == "", "「\(key("三"))」")
// 年份与噪词交替出现要能剥干净
check("尾年份 + 语种", key("庆余年 粤语 2026") == s1, "\(key("庆余年 粤语 2026"))")
// 括号里的季标记不能被丢掉（否则 S2 并进 S1）
check("括号内季标记", key("某剧（第二季）") == key("某剧第二季"),
      "\(key("某剧（第二季）")) vs \(key("某剧第二季"))")
// 片名本身就是年份的影片不能被剥成空串
check("年份片名不剥空", key("2012") == "2012", "\(key("2012"))")
check("1921 同理", key("1921") == "1921", "\(key("1921"))")
// 特别篇 / 番外 必须与正片不同 key（宁可多一张卡）
check("特别篇不并入正片", key("某剧 特别篇") != key("某剧"),
      "\(key("某剧 特别篇")) vs \(key("某剧"))")
// 全角/标点差异要归一
check("全角括号", key("某剧（2026）") == key("某剧 2026"),
      "\(key("某剧（2026）")) vs \(key("某剧 2026"))")

// MARK: - 展示名

print("== 展示名 ==")
check("去季标记", base("庆余年 第二季") == "庆余年", "\(base("庆余年 第二季"))")
check("保留大小写、只去尾部标点", base("The Odyssey: S02") == "The Odyssey", "\(base("The Odyssey: S02"))")
check("去尾部年份", base("庆余年 2026") == "庆余年", "\(base("庆余年 2026"))")
check("过短时回退原片名", base("三") == "三")
check("空串安全", base("") == "")

// MARK: - 聚合

print("== 跨源多季合并 ==")
func make(_ name: String, site: String, vod: String, pic: String = "", year: String = "",
          remarks: String = "") -> Movie {
    var movie = Movie()
    movie.name = name
    movie.siteKey = site
    movie.vodId = vod
    movie.pic = pic
    movie.year = year
    movie.remarks = remarks
    return movie
}

let input: [Movie] = [
    make("庆余年 第一季", site: "a", vod: "1", pic: "p1", year: "2019"),
    make("庆余年 第一季", site: "b", vod: "2", pic: "p2"),           // 同季异源
    make("庆余年第二季", site: "a", vod: "3", pic: "p3", year: "2024", remarks: "更新至36集"),
    make("庆余年第二季", site: "a", vod: "3"),                       // 同源同 vodId 重复
    make("三", site: "a", vod: "9"),                                // 不可聚合
    make("另一部剧", site: "b", vod: "10", pic: "p4")
]
let groups = SeriesMerge.merge(input, currentSiteKey: "a")

let qy = groups.first { $0.key == key("庆余年") }
check("合并成一张系列卡", qy != nil)
check("共 2 季", qy?.seasonCount == 2, "\(qy?.seasonCount ?? -1)")
check("季号有序", qy?.seasons.map(\.season) == [1, 2], "\(qy?.seasons.map(\.season) ?? [])")
check("季内同源去重", qy?.seasons.last?.movies.count == 1, "\(qy?.seasons.last?.movies.count ?? -1)")
check("第一季两条源都在", qy?.seasons.first?.movies.count == 2, "\(qy?.seasons.first?.movies.count ?? -1)")
check("源数 = 2", qy?.sourceCount == 2, "\(qy?.sourceCount ?? -1)")
check("展示名用基名", qy?.name == "庆余年", qy?.name ?? "nil")
check("备注择优取「更新」", qy?.remarks == "更新至36集", qy?.remarks ?? "nil")
check("不可聚合的单独成卡", groups.contains { $0.name == "三" })
check("另一部剧独立", groups.contains { $0.name == "另一部剧" })
check("总卡数 3（庆余年 / 三 / 另一部剧）", groups.count == 3, "\(groups.count)")

// 代表条：优先当前片源
check("代表条优先当前源", qy?.pick.siteKey == "a", qy?.pick.siteKey ?? "nil")
check("代表条是该源更完整的那条", qy?.pick.vodId == "3" || qy?.pick.vodId == "1",
      "\(qy?.pick.vodId ?? "nil")")

// 徽章文案
check("多季标签", qy?.seasonLabels == ["第1季", "第2季"], "\(qy?.seasonLabels ?? [])")
let single = SeriesMerge.merge([make("某部电影", site: "a", vod: "5")], currentSiteKey: "a").first
check("单季无季标签", single?.seasons.first?.label(total: 1) == "")

// 空输入不崩
check("空输入返回空", SeriesMerge.merge([], currentSiteKey: nil).isEmpty)
// 全部不可聚合时不能丢内容
let allShort = SeriesMerge.merge([make("三", site: "a", vod: "1"), make("四", site: "b", vod: "2")],
                                 currentSiteKey: nil)
check("不可聚合内容一条不丢", allShort.count == 2, "\(allShort.count)")

print("== 搜索/详情多季拆组 ==")
let seasonPool = [
    make("纸牌屋 第一季", site: "a", vod: "1", pic: "p1", year: "2013"),
    make("纸牌屋 第二季", site: "a", vod: "2", pic: "p2", year: "2014"),
    make("纸牌屋 第三季", site: "b", vod: "3", pic: "p3", year: "2015"),
    make("纸牌屋 第二季", site: "b", vod: "22", year: "2014"),
    make("纸牌屋 第四季", site: "a", vod: "4", year: "2016")
]
let seasonRefs = SeriesSeasons.refs(from: seasonPool,
                                    seriesKey: key("纸牌屋"),
                                    preferredSiteKey: "b")
check("识别出 4 季", seasonRefs.map(\.season) == [1, 2, 3, 4],
      "\(seasonRefs.map(\.season))")
check("季标签", seasonRefs.map(\.label) == ["第1季", "第2季", "第3季", "第4季"],
      "\(seasonRefs.map(\.label))")
check("同季优先当前源", seasonRefs.first { $0.season == 2 }?.movie.siteKey == "b",
      seasonRefs.first { $0.season == 2 }?.movie.siteKey ?? "nil")
check("非本系列条目被过滤",
      SeriesSeasons.refs(from: seasonPool + [make("另一部剧", site: "a", vod: "9")],
                         seriesKey: key("纸牌屋")).count == 4)

print(failures == 0 ? "\n全部通过" : "\n\(failures) 项失败")
exit(failures == 0 ? 0 : 1)
