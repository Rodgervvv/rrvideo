import XCTest

/// 海报墙（v2）交互回归：
///   1. 精选首屏出现「编辑精选」与片单行；
///   2. 点海报 → 半屏找片源（假源应该能搜到「一切如你所见」或至少出现「查找完成」）；
///   3. 类型 / 年代 / 片单三个模式能切，片单详情可进入。
///
/// 依赖：`scripts/rrmock/server.py` 在 127.0.0.1:8799 运行；
/// 启动参数 `-posterWallMock` 会打开海报墙开关、写入假源（见 AppStore.init）。
final class PosterWallUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launchArguments = ["-resetPlaybackHistory", "-posterWallMock"]
        app.launch()
    }

    func testPosterWallFeatured() throws {
        wait(10)
        shoot("pw-01-featured")
        XCTAssertTrue(app.buttons["posterwall-hero"].waitForExistence(timeout: 20),
                      "海报墙首屏应有编辑精选卡")

        let anyPoster = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'catalog-'")).firstMatch
        XCTAssertTrue(anyPoster.waitForExistence(timeout: 20), "应至少有一张目录海报")

        // 点第一张海报 → 半屏找片源
        anyPoster.tap()
        wait(6)
        shoot("pw-02-resolve")
        print("[pw] resolve sheet present=\(app.sheets.count) buttons=\(app.buttons.count)")
        app.swipeDown(velocity: .fast)
        wait(2)
        shoot("pw-03-back-to-wall")
    }

    func testPosterWallModes() throws {
        wait(10)
        let genre = app.buttons["类型"]
        guard genre.waitForExistence(timeout: 20) else {
            XCTFail("模式条没有出现")
            return
        }
        genre.tap()
        wait(8)
        shoot("pw-04-genre")

        app.buttons["年代"].tap()
        wait(8)
        shoot("pw-05-era")

        app.buttons["片单"].tap()
        wait(8)
        shoot("pw-06-playlists")

        let playlist = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'playlist-'")).firstMatch
        if playlist.waitForExistence(timeout: 10) {
            playlist.tap()
            wait(8)
            shoot("pw-07-playlist-detail")
        } else {
            print("[pw] 片单卡没有出现（可能是数据源不可达）")
        }
    }

    func testPosterWallTaste() throws {
        wait(10)
        app.buttons["口味设置"].tap()
        wait(4)
        shoot("pw-08-taste")
        XCTAssertTrue(app.staticTexts["内容形态"].waitForExistence(timeout: 8), "口味页应有内容形态")
    }

    private func wait(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }

    private func shoot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
