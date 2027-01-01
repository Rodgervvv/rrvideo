import XCTest
import UIKit

final class iOS15CompatibilityUITests: XCTestCase {
    private var app: XCUIApplication!

    private func launch(_ extraArguments: [String]) {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = [
            "-forceLegacyUI",
            "-AppleLanguages", "(zh-Hans)",
            "-AppleLocale", "zh_CN"
        ] + extraArguments
        app.launch()
    }

    func testLegacyNavigationStackFlow() throws {
        launch(["-offlineClassic", "-offlineMockSource", "-resetPlaybackHistory"])

        let kind = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'kind-'")
        ).firstMatch
        XCTAssertTrue(kind.waitForExistence(timeout: 20), "旧版导航首页应显示媒体类型")
        kind.tap()

        let filter = app.buttons["filter-menu-t"]
        let fallbackFilter = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH '类型'")
        ).firstMatch
        let categoryReady = filter.waitForExistence(timeout: 5) || fallbackFilter.waitForExistence(timeout: 2)
        XCTAssertTrue(categoryReady, "旧版导航应能推入分类页")

        let poster = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'poster-'")
        ).firstMatch
        XCTAssertTrue(poster.waitForExistence(timeout: 10), "分类页应显示海报")
        poster.tap()
        XCTAssertTrue(app.buttons["detail-more"].waitForExistence(timeout: 12),
                      "旧版导航应能从分类页继续推入详情页")

        goBack()
        XCTAssertTrue((filter.exists ? filter : fallbackFilter).waitForExistence(timeout: 5),
                      "返回一次应只退出详情页")
        XCTAssertFalse(app.buttons["detail-more"].exists)

        goBack()
        XCTAssertTrue(kind.waitForExistence(timeout: 5), "再返回一次应回到发现首页")

        app.tabBars.buttons["片库"].tap()
        let settings = app.buttons["library-settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8), "旧版导航片库页应显示设置按钮")
        settings.tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5))

        let configs = app.buttons.matching(
            NSPredicate(format: "label CONTAINS '我的片源'")
        ).firstMatch
        XCTAssertTrue(configs.waitForExistence(timeout: 6))
        configs.tap()
        XCTAssertTrue(app.navigationBars["我的片源"].waitForExistence(timeout: 5))

        let config = app.buttons.matching(
            NSPredicate(format: "label CONTAINS '本地假源'")
        ).firstMatch
        XCTAssertTrue(config.waitForExistence(timeout: 6))
        config.press(forDuration: 1.2)
        let manage = app.buttons["查看片源列表"].firstMatch
        XCTAssertTrue(manage.waitForExistence(timeout: 5))
        manage.tap()
        XCTAssertTrue(app.navigationBars["片源列表"].waitForExistence(timeout: 5),
                      "旧版导航应支持四层连续下钻")

        for _ in 0..<3 {
            goBack()
        }
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 5),
                      "逐层返回后应回到片库根页")
    }

    func testLegacyOnboardingPasteAndDetailRoute() throws {
        let profile = UUID()
        let url = try XCTUnwrap(
            URL(string: "http://127.0.0.1:8799/onboarding/\(profile.uuidString)/tvbox.json")
        )
        launch([
            "-offlineOnboarding", profile.uuidString, "-slowDetailResolution",
            "-pasteURL", url.absoluteString
        ])

        let addSource = app.buttons["onboarding-add-source"]
        XCTAssertTrue(addSource.waitForExistence(timeout: 12))
        UIPasteboard.general.url = url
        addSource.tap()

        let paste = app.buttons["onboarding-paste-connect"]
        XCTAssertTrue(paste.waitForExistence(timeout: 8), "旧版粘贴按钮应出现在添加片源表单")
        XCTAssertTrue(paste.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        paste.tap()

        XCTAssertTrue(app.staticTexts["编辑精选"].waitForExistence(timeout: 15),
                      "旧版粘贴路径应完成片源接入")
        let hero = app.buttons["posterwall-hero"]
        XCTAssertTrue(hero.waitForExistence(timeout: 8))
        hero.tap()

        XCTAssertTrue(app.buttons["detail-more"].waitForExistence(timeout: 15),
                      "旧版导航应能从海报墙进入目录详情")
        goBack()
        XCTAssertTrue(hero.waitForExistence(timeout: 6), "旧版导航返回后应保留发现首页状态")
    }

    func testLegacyTasteChipFlow() throws {
        launch(["-offlinePosterWall"])

        let taste = app.buttons["口味设置"]
        XCTAssertTrue(taste.waitForExistence(timeout: 20))
        taste.tap()
        XCTAssertTrue(app.staticTexts["内容形态"].waitForExistence(timeout: 8))

        let labels = ["剧情", "喜剧", "动作", "爱情", "科幻", "悬疑", "犯罪", "恐怖"]
        for label in labels {
            XCTAssertTrue(app.buttons[label].firstMatch.waitForExistence(timeout: 4),
                          "旧版流式布局应显示题材胶囊：\(label)")
        }

        if !app.buttons["爱情"].firstMatch.isHittable {
            app.swipeUp(velocity: .slow)
        }
        let frames = labels.map { app.buttons[$0].firstMatch.frame }
        XCTAssertTrue(frames.allSatisfy { $0.width > 0 && $0.height > 0 })
        let rowCenters = Set(frames.map { Int(($0.midY * 2).rounded()) })
        XCTAssertGreaterThan(rowCenters.count, 1, "旧版流式布局应自动换行")
        for index in frames.indices {
            for other in frames.indices where other > index {
                XCTAssertFalse(frames[index].insetBy(dx: 1, dy: 1).intersects(frames[other]),
                               "旧版流式布局的胶囊不应重叠")
            }
        }

        XCTAssertTrue(app.buttons["爱情"].firstMatch.isHittable)
        app.buttons["爱情"].firstMatch.tap()

        goBack()
        XCTAssertTrue(taste.wait(for: \.isHittable, toEqual: true, timeout: 6))
    }

    func testLegacyCastMenuDismissal() throws {
        launch(["-offlineClassic", "-offlineMockSource", "-resetPlaybackHistory"])

        let kind = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'kind-'")
        ).firstMatch
        XCTAssertTrue(kind.waitForExistence(timeout: 20))
        kind.tap()

        let poster = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'poster-'")
        ).firstMatch
        XCTAssertTrue(poster.waitForExistence(timeout: 10))
        poster.tap()

        let play = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH '播放' OR label BEGINSWITH '继续播放'")
        ).firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 15))
        play.tap()

        let cast = app.descendants(matching: .any)["player-airplay"]
        if !cast.waitForExistence(timeout: 4) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(cast.waitForExistence(timeout: 6), "播放器应显示投屏入口")
        cast.tap()

        let done = app.buttons["cast-menu-done"]
        XCTAssertTrue(done.waitForExistence(timeout: 8),
                      "iOS 15 投屏面板回退为 sheet 时应提供完成按钮")
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5),
                      "点击完成后应关闭投屏面板")
    }

    private func goBack() {
        let bar = app.navigationBars.firstMatch
        guard bar.exists else { return }
        let byIdentifier = bar.buttons.matching(identifier: "BackButton").firstMatch
        let byLabel = bar.buttons.matching(
            NSPredicate(format: "label == '返回' OR label == 'Back'")
        ).firstMatch
        let button = byIdentifier.exists ? byIdentifier : byLabel
        guard button.exists else { return }
        button.tap()
        Thread.sleep(forTimeInterval: 1)
    }

}
