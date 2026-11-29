import Foundation

// 多平台评分链路的离线回归。
//
// 直接拿 App 里那份 `Core/RatingsApi.swift` + `Core/TvmazeApi.swift` + `Core/TitleMeta.swift`
// 编成 macOS 可执行文件跑断言，不需要模拟器、不需要签名。
// 覆盖的都是「错了会静默显示错分」的地方：片名清洗、类型护栏、烂番茄正则、缓存 TTL。
//
// 用法：bash ios/scripts/ratings-probe/run.sh
// 加 `--live` 会真的打一次 IMDb / TVmaze 公开接口（默认不打，避免回归依赖外网）。

var failures = 0
func check(_ name: String, _ passed: Bool, _ detail: String = "") {
    if passed {
        print("  ✅ \(name)")
    } else {
        failures += 1
        print("  ❌ \(name)\(detail.isEmpty ? "" : " — \(detail)")")
    }
}

print("== 片名清洗 ==")
check("去季标记", TitleCleaner.searchName("庆余年 第二季") == "庆余年")
check("去括号补充", TitleCleaner.searchName("三体 (2023)") == "三体")
check("去画质噪声", TitleCleaner.searchName("流浪地球2 HD 国语") == "流浪地球2")
check("去空后保留原样", TitleCleaner.searchName("The Batman") == "The Batman")
check("剧集主名", TitleCleaner.seriesKey("怪奇物语 第三季") == "怪奇物语")

print("== 类型护栏 ==")
check("电影", TitleCleaner.kindHint("动作片") == .movie)
check("电影-邵氏", TitleCleaner.kindHint("邵氏电影") == .movie)
check("剧集-国产剧", TitleCleaner.kindHint("国产剧") == .tv)
check("剧集-连续剧", TitleCleaner.kindHint("连续剧") == .tv)
check("动漫算剧集", TitleCleaner.kindHint("日韩动漫") == .tv)
check("动画片算电影", TitleCleaner.kindHint("动画片") == .movie)
check("剧情片算电影", TitleCleaner.kindHint("剧情片") == .movie)
check("综艺算剧集", TitleCleaner.kindHint("大陆综艺") == .tv)
check("体育不算剧集", TitleCleaner.kindHint("体育赛事") == .other)
check("空分类不设限", TitleCleaner.kindHint("") == .other)

print("== 烂番茄页面解析 ==")
// 真实页面片段（2026-11-25 抓的 /m/madden，两个字段不在同一个 JSON 对象里，
// 所以正则必须是「从字段名开始向后找第一个 scorePercent」，不能贪心跨对象）
let rtPage = #"""
{"audienceScore":{"certified":false,"likedCount":null,"notLikedCount":null,"ratingCount":null,"reviewCount":null,"reviewsPageUrl":"/m/madden/reviews/all-audience","scorePercent":"50%","sentiment":"NEGATIVE","title":"Popcornmeter"},
"criticsScore":{"averageRating":"3.50","certified":false,"likedCount":8,"notLikedCount":46,"ratingCount":54,"reviewCount":54,"reviewsPageUrl":"/m/madden/reviews","scorePercent":"15%","sentiment":"NEGATIVE","title":"Tomatometer"},
"dateCreated":"2026-02-06"
"""#
let critics = RatingsParsing.firstCapture(rtPage, #""criticsScore":\{[^}]*?"scorePercent":"([0-9]+)%""#)
let audience = RatingsParsing.firstCapture(rtPage, #""audienceScore":\{[^}]*?"scorePercent":"([0-9]+)%""#)
check("影评人分", critics == "15", "got \(critics ?? "nil")")
check("观众分", audience == "50", "got \(audience ?? "nil")")
check("年份", RatingsParsing.firstCapture(rtPage, #""dateCreated":"([0-9]{4})"#) == "2026")
// 防止「字段缺失却抓到别的分」：只有 audienceScore 时不能给出 critics
let onlyAudience = #"{"audienceScore":{"scorePercent":"88%"}}"#
check("缺影评人分时留空", RatingsParsing.firstCapture(onlyAudience, #""criticsScore":\{[^}]*?"scorePercent":"([0-9]+)%""#) == nil)

print("== IMDb 联想 JSONP 剥壳 ==")
let jsonp = #"imdb$madden({"d":[{"id":"tt24818230","l":"Madden","qid":"movie","y":2026}]})"#
let payload = RatingsParsing.jsonpBody(jsonp)
check("剥壳后可解析", payload != nil && payload!.contains("tt24818230"), payload ?? "nil")
check("非 JSONP 不误判", RatingsParsing.jsonpBody("{\"d\":[]}") == nil)

print("== 缓存 TTL ==")
var complete = RatingsInfo()
complete.douban = "7.5"; complete.imdb = "6.1"; complete.rtCritics = "15%"; complete.rtAudience = "50%"
var partial = RatingsInfo()
partial.douban = "7.5"
let empty = RatingsInfo()
check("全渠道 7 天", RatingsApi.ttl(for: complete) == 7 * 24 * 3600)
check("部分渠道 30 分钟", RatingsApi.ttl(for: partial) == 30 * 60)
check("全空 30 分钟", RatingsApi.ttl(for: empty) == 30 * 60)
check("hasAny 只认非空", RatingsInfo().hasAny() == false && partial.hasAny())

print("== Trakt（可选凭据）==")
// 没填 client_id 时必须**不发请求**：`fetchTrakt` 第一行就返回 nil。
// 这条不能只靠「结果为空」判断 —— 空也可能是 401，必须断言「没配就不请求」这个前置条件。
let noCred = await RatingsApi.traktScoreForProbe(hitId: "tt33764258", isTV: false, clientId: "")
check("空 client_id 不发请求", noCred == nil)
check("client_id 前后空格会被裁剪后判定", await RatingsApi.traktScoreForProbe(
    hitId: "tt33764258", isTV: false, clientId: "   ") == nil)

print("== TVmaze 打分 ==")
var tvMovie = Movie()
tvMovie.name = "庆余年"
tvMovie.typeName = "国产剧"
tvMovie.year = "2019"
var show = TvmazeShow()
show.name = "Joy of Life"
show.premiered = "2019-11-26"
show.language = "Chinese"
show.country = "CN"
show.type = "Scripted"
show.image = "https://example.com/a.jpg"
check("同剧高分", TvmazeApi.scoreOf(tvMovie, show) >= 6, "score=\(TvmazeApi.scoreOf(tvMovie, show))")
var wrongYear = show
wrongYear.premiered = "2011-01-01"
check("年份差 >1 扣分", TvmazeApi.scoreOf(tvMovie, wrongYear) <= 3, "score=\(TvmazeApi.scoreOf(tvMovie, wrongYear))")
var movieType = tvMovie
movieType.typeName = "动作片"
check("电影直接拒", TvmazeApi.scoreOf(movieType, show) == -99)

if CommandLine.arguments.contains("--live") {
    print("== 实时接口（--live）==")
    let semaphore = DispatchSemaphore(value: 0)
    Task {
        var m = Movie()
        m.name = "Madden"
        m.typeName = "动作片"
        m.year = "2026"
        // ★必须先清缓存：上一次跑出来的「全空」结果会被 UserDefaults 留下（TTL 30 分钟），
        //   不清就会看到「刚修好的请求仍然没分」，误判成代码没生效（实测踩过一次）。
        MetaCache.remove("ratings_v1||")
        MetaCache.remove("titlemeta||")
        let info = await RatingsApi.lookup(m, douban: nil)
        print("  live: imdb=\(info.imdb.isEmpty ? "nil" : info.imdb) rt=\(info.rtCritics.isEmpty ? "nil" : info.rtCritics)/\(info.rtAudience.isEmpty ? "nil" : info.rtAudience) tt=\(info.imdbId)")
        check("实时 IMDb 有分", !info.imdb.isEmpty)
        semaphore.signal()
    }
    _ = semaphore.wait(timeout: .now() + 40)

    // 第二个样本：源站真实片名（带年份后缀）→ 中文联想 + 年份护栏能否同时站住。
    // 用「奥德赛2026」是因为 IMDb 的 q 桶第一条就是 The Odyssey (2026)，而烂番茄
    // 有 the_odyssey_2026 / _2026_2 / _2026_3 三个同名页 —— 年份护栏必须把错页筛掉。
    let sem2 = DispatchSemaphore(value: 0)
    Task {
        var m = Movie()
        m.name = "奥德赛2026"
        m.typeName = "动作片"
        m.year = "2026"
        MetaCache.remove("ratings_v1||")
        MetaCache.remove("titlemeta||")
        let info = await RatingsApi.lookup(m, douban: nil)
        print("  live2: tt=\(info.imdbId) en=\(info.enTitle) imdb=\(info.imdb.isEmpty ? "nil" : info.imdb) "
              + "rt=\(info.rtCritics.isEmpty ? "nil" : info.rtCritics)/\(info.rtAudience.isEmpty ? "nil" : info.rtAudience)")
        check("中文名能联想到 tt", info.imdbId.hasPrefix("tt"), info.imdbId)
        check("中文名能拿到 IMDb 分", !info.imdb.isEmpty)
        check("中文名能拿到烂番茄分", !info.rtCritics.isEmpty)
        sem2.signal()
    }
    _ = sem2.wait(timeout: .now() + 40)

    // 第三个样本：完全匹配不上时必须**全空**（fail-open），不能拿同名的错片分。
    let sem3 = DispatchSemaphore(value: 0)
    Task {
        var m = Movie()
        m.name = "马登"
        m.typeName = "动作片"
        m.year = "2026"
        MetaCache.remove("ratings_v1||")
        MetaCache.remove("titlemeta||")
        let info = await RatingsApi.lookup(m, douban: nil)
        print("  live3: tt=\(info.imdbId.isEmpty ? "nil" : info.imdbId) imdb=\(info.imdb.isEmpty ? "nil" : info.imdb)")
        check("对不上的片宁可不显示", info.imdbId.isEmpty && info.imdb.isEmpty)
        sem3.signal()
    }
    _ = sem3.wait(timeout: .now() + 40)
}

print(failures == 0 ? "\n全部通过" : "\n\(failures) 项失败")
exit(failures == 0 ? 0 : 1)
