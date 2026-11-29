import Foundation

/// 源格式回归探针（S1）。
///
/// 覆盖 2026-11-29 实测出的 5 个格式缺口 + 站点字段语义：
///   1) storeHouse / urls / 顶层数组 三种多仓容器
///   2) 首行 // 注释 + 正文含 `-----` 的正常 JSON（曾被误判为 AES 加密）
///   3) 字符串内裸控制字符（曾被 JSONSerialization 拒收）
///   4) type3 相对驱动按**配置地址**解析（不是 spider 地址）
///   5) timeout 秒 → 毫秒
///
/// 全部用内联 fixture，不联网、不需要模拟器。改 `NetworkClient` / `TextUtils` / `Models` 后必跑。
@main
struct SourceFormatProbe {
    static var failures = 0

    static func check(_ name: String, _ condition: @autoclosure () -> Bool) {
        if condition() {
            print("  PASS \(name)")
        } else {
            print("  FAIL \(name)")
            failures += 1
        }
    }

    static func main() {
        print("== 1. 多仓容器 ==")
        checkStoreHouse()
        checkURLs()
        checkTopLevelArray()

        print("\n== 2. 解码顺序（不能把正常 JSON 误判成加密）==")
        checkLeadingCommentWithDashes()
        checkRealEnvelopeWithoutKey()
        checkPlainConfig()

        print("\n== 3. 字符串内裸控制字符 ==")
        checkRawNewlineInString()

        print("\n== 4. type3 相对驱动基准 ==")
        checkType3ConfigBase()

        print("\n== 5. timeout 秒 → 毫秒 ==")
        checkTimeoutSeconds()

        print("\n== 6. 站点字段语义 ==")
        checkSiteExtras()
        checkExtIdentifierNotJoined()

        print("\n== 7. 根数组 ==")
        checkRootArray()

        if failures == 0 {
            print("\nAll source format checks passed")
        } else {
            print("\n\(failures) source format check(s) failed")
            exit(1)
        }
    }

    // MARK: - 1. 多仓容器

    static let baseURL = "https://cfg.example/multi/tvbox_multi.json"

    static func checkStoreHouse() {
        let json = """
        {"storeHouse":[
          {"sourceName":"[196ms] 电视","sourceUrl":"https://a.example/jsm.json"},
          {"sourceName":"[221ms] 荐片","sourceUrl":"https://b.example/0821.json"}
        ]}
        """
        let repos = try? ConfigParser.extractRepos(json, baseURL: baseURL)
        check("storeHouse 被识别为多仓", repos?.count == 2)
        check("storeHouse 用 sourceName 作名字", repos?.first?.name == "[196ms] 电视")
        check("storeHouse 用 sourceUrl 作地址", repos?.first?.url == "https://a.example/jsm.json")
    }

    static func checkURLs() {
        let json = """
        {"urls":[{"name":"影视仓","url":"./sub/a.json"}]}
        """
        let repos = try? ConfigParser.extractRepos(json, baseURL: baseURL)
        check("urls 仍被识别", repos?.count == 1)
        check("urls 相对地址按配置基准解析",
              repos?.first?.url == "https://cfg.example/multi/sub/a.json")
    }

    static func checkTopLevelArray() {
        let json = """
        [{"sourceName":"仓一","sourceUrl":"https://c.example/a.json"},
         {"sourceName":"仓二","sourceUrl":"https://d.example/b.json"}]
        """
        let repos = try? ConfigParser.extractRepos(json, baseURL: baseURL)
        check("顶层数组多仓被识别", repos?.count == 2)
        check("顶层数组名字正确", repos?.last?.name == "仓二")
    }

    // MARK: - 2. 解码顺序

    static func checkLeadingCommentWithDashes() {
        // ok 仓真实形态：首行 // 注释，正文里含 -----（普通文本，不是信封）
        let json = """
        //以下内容为互联网收集，只为自用。
        {
          "sites": [
            {"key":"a","name":"A","type":1,"api":"https://a.example/api.php/provide/vod"},
            {"key":"b","name":"B","type":1,"api":"https://b.example/api.php/provide/vod"}
          ],
          "parses": [],
          "notes": "分隔线 ----- 下面是备用接口"
        }
        """
        do {
            let parsed = try ConfigParser.parse(json, baseURL: "https://x.example/m.json")
            check("首行注释 + 正文含 ----- 不再被判加密", true)
            check("首行注释被剥掉后仍能解析出源", parsed.sites.count == 2)
        } catch {
            check("首行注释 + 正文含 ----- 不再被判加密", false)
            print("     错误：\(error.localizedDescription)")
        }
    }

    static func checkRealEnvelopeWithoutKey() {
        // 真信封：整段是 Base64 形态的密文，且地址没给 key=
        let body = String(repeating: "QUJDREVGR0hJSktMTU5PUFFSU1RVVldYWVo=", count: 4)
        let text = "-----\n\(body)\n-----"
        do {
            _ = try ConfigParser.reveal(text, configURL: "https://x.example/m.json")
            check("真信封缺 key 时报错", false)
        } catch {
            let message = error.localizedDescription
            check("真信封缺 key 时给出「缺少 key」文案", message.contains("key"))
        }
    }

    static func checkPlainConfig() {
        let json = #"{"sites":[{"key":"a","name":"A","type":1,"api":"https://a.example/vod"}]}"#
        do {
            let parsed = try ConfigParser.parse(json, baseURL: "https://x.example/m.json")
            check("明文 JSON 原样解析", parsed.sites.count == 1)
        } catch {
            check("明文 JSON 原样解析", false)
        }
    }

    // MARK: - 3. 裸控制字符

    static func checkRawNewlineInString() {
        // 小盒子4K 仓的真实形态：字符串里带裸换行
        let json = "{\"sites\":[{\"key\":\"a\",\"name\":\"优\n酷\",\"type\":1,\"api\":\"https://a.example/vod\"}]}"
        do {
            let parsed = try ConfigParser.parse(json, baseURL: "https://x.example/m.json")
            check("字符串内裸换行被转义后能解析", parsed.sites.count == 1)
            check("裸换行保留为空白而不是丢字", parsed.sites.first?.name == "优\n酷")
        } catch {
            check("字符串内裸换行被转义后能解析", false)
            print("     错误：\(error.localizedDescription)")
        }
    }

    // MARK: - 4. type3 相对驱动基准

    static func checkType3ConfigBase() {
        let json = """
        {
          "spider": "./jar/fan.txt;md5;abc",
          "sites": [
            {"key":"js","name":"JS 源","type":3,"api":"./lib/drpy2.min.js","ext":"./js/360影视.js"}
          ]
        }
        """
        do {
            let parsed = try ConfigParser.parse(json, baseURL: "https://tv.203511.xyz/0821.json")
            let site = parsed.sites.first
            // 配置在 /0821.json，所以 ./lib/x → https://tv.203511.xyz/lib/x
            check("type3 driver 按配置地址解析",
                  site?.driver == "https://tv.203511.xyz/lib/drpy2.min.js")
            // ext 里是中文文件名，resolveAPI 会做百分号编码（请求时才合法），
            // 所以这里比对解码后的形式，只验「基准是配置地址 + 路径拼接正确」。
            let decodedExt = (site?.ext ?? "").removingPercentEncoding ?? ""
            check("type3 ext 按配置地址解析", decodedExt == "https://tv.203511.xyz/js/360影视.js")
            check("type3 ext 里的 ./ 已被规范化掉", !decodedExt.contains("/./"))
            check("type3 仍可运行", site?.runnable == true)
        } catch {
            check("type3 driver 按配置地址解析", false)
            print("     错误：\(error.localizedDescription)")
        }
    }

    // MARK: - 5. timeout

    static func checkTimeoutSeconds() {
        let json = """
        {"sites":[
          {"key":"t10","name":"T10","type":1,"api":"https://a.example/vod","timeout":10},
          {"key":"t15","name":"T15","type":1,"api":"https://b.example/vod","timeout":15},
          {"key":"t0","name":"T0","type":1,"api":"https://c.example/vod"}
        ]}
        """
        guard let parsed = try? ConfigParser.parse(json, baseURL: "https://x.example/m.json") else {
            check("timeout 可解析", false)
            return
        }
        let t10 = parsed.sites.first { $0.key == "t10" }
        let t15 = parsed.sites.first { $0.key == "t15" }
        let t0 = parsed.sites.first { $0.key == "t0" }
        check("timeout 按秒存成毫秒", t10?.timeoutMs == 10_000)
        check("timeout:10 访问器给出 10 秒", t10?.effectiveTimeoutSec == 10)
        check("timeout:15 访问器给出 15 秒", t15?.effectiveTimeoutSec == 15)
        check("timeout 缺省给出 20 秒（CMS）", t0?.effectiveTimeoutSec == 20)
    }

    // MARK: - 6. 站点字段语义

    static func checkSiteExtras() {
        let json = """
        {"sites":[
          {"key":"x","name":"X","type":1,"api":"https://a.example/vod",
           "searchable":0,"quickSearch":1,"filterable":0,"changeable":0,"hide":1,
           "header":{"Referer":"https://a.example/"},"playerType":2}
        ]}
        """
        guard let site = (try? ConfigParser.parse(json, baseURL: "https://x.example/m.json"))?.sites.first
        else {
            check("站点字段被读进 SiteExtras", false)
            return
        }
        check("searchable:0 生效", site.searchable == false)
        check("quickSearch 记入 extras", site.extras?.quickSearch == true)
        check("filterable 记入 extras", site.extras?.filterable == false)
        check("changeable 记入 extras", site.extras?.changeable == false)
        check("hide 记入 extras", site.extras?.hide == true)
        check("header 记入 extras", site.extras?.header?["Referer"] == "https://a.example/")
        check("playerType 记入 extras", site.extras?.playerType == 2)
        check("protocolClass 是 cmsXML（type1）", site.extras?.protocolClass == "cmsXML")
    }

    static func checkExtIdentifierNotJoined() {
        let json = """
        {"sites":[{"key":"t","name":"T","type":3,
          "api":"./libs/js/drpy2.min.js","ext":"proxy"}]}
        """
        guard let site = (try? ConfigParser.parse(json, baseURL: "https://host.example/box/m.json"))?.sites.first
        else {
            check("ext 标识串不被拼成地址", false)
            return
        }
        check("ext \"proxy\" 原样保留", site.ext == "proxy")
    }

    // MARK: - 7. 根数组

    static func checkRootArray() {
        let text = "[{\"a\":1},{\"b\":2}]"
        let array = try? JSONCleaner.array(from: text)
        check("根数组被解析", array?.count == 2)
        check("根数组元素保留方括号语义", array?.last?["b"] as? Int == 2)
        // 根对象仍走 object 入口
        check("根对象不受影响", (try? JSONCleaner.object(from: "{\"a\":1}"))?["a"] as? Int == 1)
    }
}
