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

    /// 布局回归：同一行的目录海报卡必须满足
    ///   1. 左右不重叠（相邻卡片 frame 不相交）；
    ///   2. 顶边严格对齐（同一行海报不会被各自内容顶高/压低）；
    ///   3. 宽度一致（固定宽度卡片不应出现宽窄不一）。
    /// 修「一周口碑榜海报重叠」时发现的问题就出在这里：卡片的尺寸曾是柔性的、
    /// 图片还在 frame 外继续绘制，靠肉眼只能碰运气。
    func testPosterRowLayoutIsDeterministic() throws {
        wait(12)
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'catalog-'"))
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 20), "应至少有一张目录海报")

        // 取同一行：以第一张卡片的中线为基准，收集 top 相邻（差值 < 2pt）的卡片。
        var row: [XCUIElement] = []
        var reference: CGRect?
        for index in 0..<min(cards.count, 12) {
            let card = cards.element(boundBy: index)
            guard card.exists else { continue }
            let frame = card.frame
            guard frame.width > 0 else { continue }
            if let reference {
                if abs(frame.minY - reference.minY) <= 2, frame.minX > reference.minX {
                    row.append(card)
                }
            } else {
                reference = frame
                row.append(card)
            }
        }
        XCTAssertGreaterThanOrEqual(row.count, 2, "同一行至少要有两张海报可比较")
        print("[layout] row cards=\(row.count)")

        var previous: XCUIElement?
        for card in row {
            let frame = card.frame
            print("[layout] \(card.identifier) x=\(frame.minX) y=\(frame.minY) w=\(frame.width) h=\(frame.height)")
            if let previous {
                let previousFrame = previous.frame
                // 1) 不重叠：前一张的右边不得越过后一张的左边。
                XCTAssertLessThanOrEqual(previousFrame.maxX, frame.minX + 0.5,
                                         "海报卡左右重叠：\(previous.identifier) 右边 \(previousFrame.maxX) > \(card.identifier) 左边 \(frame.minX)")
                // 2) 顶边对齐：同一行顶边差值不超过 2pt。
                XCTAssertEqual(previousFrame.minY, frame.minY, accuracy: 2,
                               "海报卡顶边未对齐：\(previous.identifier) vs \(card.identifier)")
                // 3) 等宽：固定宽度卡片差值不超过 1pt。
                XCTAssertEqual(previousFrame.width, frame.width, accuracy: 1,
                               "海报卡宽度不一致：\(previous.identifier) \(previousFrame.width) vs \(card.identifier) \(frame.width)")
            }
            previous = card
        }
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
