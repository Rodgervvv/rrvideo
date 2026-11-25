import Foundation

@main
struct JSSpiderProbe {
    static var failures = 0

    static func check(_ name: String, _ condition: @autoclosure () -> Bool) {
        if condition() {
            print("  PASS \(name)")
        } else {
            print("  FAIL \(name)")
            failures += 1
        }
    }

    static func main() async {
        guard let driver = ProcessInfo.processInfo.environment["JSSP_DRIVER"] else {
            print("JSSP_DRIVER is missing")
            exit(2)
        }

        var site = Site()
        site.key = "probe"
        site.name = "Probe"
        site.type = 3
        site.api = driver
        site.driver = driver
        site.ext = #"{"prefix":"ext"}"#
        site.runnable = true
        site.searchable = true
        site.timeoutMs = 10_000

        do {
            let classes = try await JSSpider.shared.classes(site: site)
            check("home classes", classes.count == 1)
            check("class mapping", classes.first?.typeId == "movie" && classes.first?.typeName == "Movies")

            let filters = try await JSSpider.shared.filters(site: site, typeID: "movie")
            check("home filters", filters.first?.key == "year" && filters.first?.values.count == 1)

            let home = try await JSSpider.shared.homePage(site: site)
            check("home list", home.list.count == 1)
            check("vod mapping", home.list.first?.vodId == "home-1")
            check("ext object init", home.list.first?.remarks == "http-ext-home")

            let category = try await JSSpider.shared.list(
                site: site, typeID: "movie", page: 2, filters: ["year": "2026"]
            )
            check("category list", category.list.count == 1)
            check("category paging", category.page == 2 && category.pageCount == 2)

            let detail = try await JSSpider.shared.detail(site: site, id: "detail-1")
            check("detail mapping", detail?.vodId == "detail-1")
            check("detail play fields",
                  detail?.playFrom == "Line A" && detail?.playUrl == "Episode 1$episode-token")

            let search = try await JSSpider.shared.search(site: site, keyword: "Probe Query", page: 1)
            check("search list", search.list.first?.name == "Probe Query")

            let play = try await JSSpider.shared.play(
                site: site, flag: "Line A", id: "episode-token"
            )
            check("play url", play.url == "https://media.example/episode-token.mp4")
            check("play headers",
                  play.headers["Referer"] == "https://player.example/"
                    && play.headers["X-Probe"] == "Line A")
        } catch {
            print("  FAIL spider threw: \(error.localizedDescription)")
            failures += 1
        }

        if failures == 0 {
            print("\nAll JSSpider checks passed")
        } else {
            print("\n\(failures) JSSpider check(s) failed")
        }
        exit(failures == 0 ? 0 : 1)
    }
}
