import XCTest

/// 海报墙（v2）交互回归：
///   1. 精选首屏出现「编辑精选」与片单行；
///   2. 点海报先进入目录详情，再手动打开选源面板；
///   3. 固定 12 个栏目，不依赖外部榜单、凭据或模拟器中原有的用户数据。
final class PosterWallUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-offlinePosterWall", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        if name.contains("testPlaylistDetailMatchesHomeAndContinuesPaging") {
            app.launchArguments.append("-offlinePlaylistPagination")
        }
        app.launch()
        XCTAssertTrue(app.buttons["posterwall-hero"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["编辑精选"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["为你推荐"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.staticTexts["我的片库"].exists)
        // 等启动页退出，避免点到覆盖层。
        XCTAssertTrue(app.tabBars.buttons["搜索"].wait(for: \.isHittable, toEqual: true, timeout: 5))
    }

    func testPosterWallFeatured() throws {
        shoot("pw-01-featured")
        let first = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'catalog-'")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        first.tap()
        let more = app.buttons["detail-more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["没有找到可播放源"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(app.sheets.count, 0, "点击海报先进入详情，不能直接弹出手选面板")
        shoot("pw-02-detail")
        more.tap()
        let manual = app.buttons["手动选源"].firstMatch
        XCTAssertTrue(manual.waitForExistence(timeout: 3))
        manual.tap()
        XCTAssertTrue(app.staticTexts["没有找到可播放的来源"].waitForExistence(timeout: 5))
        shoot("pw-03-resolve")
        app.swipeDown(velocity: .fast)
        XCTAssertTrue(more.wait(for: \.isHittable, toEqual: true, timeout: 4))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["posterwall-hero"].waitForExistence(timeout: 5))
    }

    func testPosterWallFeaturedRowsAreRich() throws {
        let expected = ["一周口碑榜", "正在热映", "2026 高分电影", "2025 高分电影", "剧集推荐", "综艺推荐",
                        "IMDb 热门", "TMDB 本周趋势 · 电影", "当季新番", "豆瓣 Top 250", "TMDB 高分电影", "IMDb Top 250"]
        var seen = Set<String>()
        for _ in 0..<12 {
            let visible = app.staticTexts.matching(NSPredicate(format: "label IN %@", expected)).allElementsBoundByIndex
            for element in visible where app.frame.intersects(element.frame) { seen.insert(element.label) }
            if seen.count == expected.count { break }
            app.swipeUp(velocity: .slow)
        }
        XCTAssertEqual(seen, Set(expected))
        shoot("pw-05-featured-bottom")
    }

    func testPosterWallTaste() throws {
        app.buttons["口味设置"].tap()
        XCTAssertTrue(app.staticTexts["内容形态"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["评分门槛"].exists)
        XCTAssertTrue(app.staticTexts["新鲜度"].exists)
        XCTAssertFalse(app.buttons["清空"].exists)
        shoot("pw-08-taste")
    }

    /// 根页使用内联大标题，发现与片库的右上角操作共享系统按钮尺寸。
    func testRootTabNavigationLayout() throws {
        let discoverTitle = app.navigationBars.staticTexts["发现"].firstMatch
        let tasteButton = app.buttons["口味设置"]
        XCTAssertTrue(discoverTitle.waitForExistence(timeout: 5))
        XCTAssertTrue(tasteButton.isHittable)
        let titleFrame = discoverTitle.frame
        let buttonFrame = tasteButton.frame
        print("[navigation] 发现 title=\(titleFrame) action=\(buttonFrame)")
        XCTAssertLessThan(titleFrame.minX, app.frame.width / 4, "大标题应靠左")
        XCTAssertGreaterThan(titleFrame.height, 28, "保留大标题字号")
        XCTAssertEqual(titleFrame.midY, buttonFrame.midY, accuracy: 5)
        shoot("nav-discover")

        app.tabBars.buttons["片库"].tap()
        let libraryTitle = app.navigationBars.staticTexts["片库"].firstMatch
        let settingsButton = app.buttons["library-settings"]
        XCTAssertTrue(libraryTitle.waitForExistence(timeout: 5))
        XCTAssertTrue(settingsButton.isHittable)
        print("[navigation] 片库 title=\(libraryTitle.frame) action=\(settingsButton.frame)")
        XCTAssertEqual(libraryTitle.frame.minX, titleFrame.minX, accuracy: 2)
        XCTAssertEqual(libraryTitle.frame.midY, titleFrame.midY, accuracy: 2)
        XCTAssertEqual(libraryTitle.frame.height, titleFrame.height, accuracy: 2)
        XCTAssertEqual(libraryTitle.frame.midY, settingsButton.frame.midY, accuracy: 5)
        // 系统无障碍框的宽度会随 SF Symbol 改变，玻璃容器的形状须用截图核对。
        XCTAssertEqual(settingsButton.frame.height, buttonFrame.height, accuracy: 2)
        XCTAssertEqual(settingsButton.frame.midX, buttonFrame.midX, accuracy: 2)
        shoot("nav-library")

        settingsButton.tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(settingsButton.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(libraryTitle.frame.midY, titleFrame.midY, accuracy: 2)

        app.tabBars.buttons["搜索"].tap()
        let searchTitle = app.navigationBars.staticTexts["搜索"].firstMatch
        let searchField = app.textFields["search-field"]
        XCTAssertTrue(searchTitle.waitForExistence(timeout: 5))
        XCTAssertTrue(searchField.waitForExistence(timeout: 5))
        print("[navigation] 搜索 title=\(searchTitle.frame) field=\(searchField.frame)")
        XCTAssertEqual(searchTitle.frame.minX, titleFrame.minX, accuracy: 2)
        XCTAssertEqual(searchTitle.frame.midY, titleFrame.midY, accuracy: 2)
        XCTAssertEqual(searchTitle.frame.height, titleFrame.height, accuracy: 2)
        XCTAssertGreaterThanOrEqual(searchField.frame.minY, searchTitle.frame.maxY)
        shoot("nav-search-focus")
        let cancel = app.buttons["search-cancel"]
        if cancel.waitForExistence(timeout: 3) {
            cancel.tap()
        }
        shoot("nav-search")

        app.tabBars.buttons["发现"].tap()
        XCTAssertTrue(tasteButton.wait(for: \.isHittable, toEqual: true, timeout: 5))
        app.swipeUp(velocity: .slow)
        XCTAssertTrue(discoverTitle.exists)
        XCTAssertEqual(discoverTitle.frame.midY, titleFrame.midY, accuracy: 2)
        tasteButton.tap()
        XCTAssertTrue(app.staticTexts["内容形态"].waitForExistence(timeout: 5))
    }

    func testPlaylistDetailMatchesHomeAndContinuesPaging() throws {
        app.buttons["口味设置"].tap()
        let romance = app.buttons["爱情"]
        XCTAssertTrue(romance.waitForExistence(timeout: 5))
        if !romance.isHittable { app.swipeUp(velocity: .slow) }
        romance.tap()
        app.navigationBars.buttons.firstMatch.tap()

        let recommendAll = app.buttons["playlist-taste.recommend-all"]
        XCTAssertTrue(recommendAll.wait(for: \.isHittable, toEqual: true, timeout: 5))
        recommendAll.tap()
        let catalogCards = NSPredicate(format: "identifier BEGINSWITH 'catalog-'")
        let firstRecommendation = app.buttons.matching(catalogCards).firstMatch
        XCTAssertTrue(firstRecommendation.waitForExistence(timeout: 5))
        XCTAssertEqual(firstRecommendation.identifier, "catalog-douban:test-douban.showing-3",
                       "选择爱情后，命中的作品应排在推荐首位")
        app.navigationBars.buttons.firstMatch.tap()

        let seeAll = app.buttons["playlist-douban.showing-all"]
        for _ in 0..<6 {
            if seeAll.exists && seeAll.isHittable { break }
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(seeAll.isHittable)
        let headerBottom = seeAll.frame.maxY
        let cardsBelowHeader = app.buttons.matching(catalogCards).allElementsBoundByIndex
            .filter { $0.frame.minY > headerBottom }
        let rowTop = try XCTUnwrap(cardsBelowHeader.map { $0.frame.minY }.min())
        let rowCards = cardsBelowHeader.filter { abs($0.frame.minY - rowTop) < 2 }
        let preview = Array(rowCards.sorted { $0.frame.minX < $1.frame.minX }.prefix(3))
        let homeIDs = preview.map(\.identifier)
        let homeLabels = preview.map(\.label)
        let firstSourceIDs = ["douban.weekly-0", "douban.showing-1", "douban.showing-3"]
            .map { "catalog-douban:test-\($0)" }
        XCTAssertEqual(homeIDs, firstSourceIDs, "首页片单应保留跨栏目出现的作品和来源顺序")

        seeAll.tap()
        XCTAssertTrue(app.navigationBars["正在热映"].waitForExistence(timeout: 5))
        let detailCards = app.buttons.matching(catalogCards)
        XCTAssertTrue(detailCards.firstMatch.waitForExistence(timeout: 5))
        let detailPrefix = Array(detailCards.allElementsBoundByIndex.prefix(homeIDs.count))
        XCTAssertEqual(detailPrefix.map(\.identifier), firstSourceIDs, "详情应沿用片单的来源顺序")
        XCTAssertEqual(detailPrefix.map(\.label), homeLabels, "卡片信息应与首页一致")

        let lastCard = app.buttons["catalog-douban:test-douban.showing-9"]
        for _ in 0..<4 {
            if lastCard.exists && lastCard.isHittable { break }
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(lastCard.isHittable, "应从正确的来源位置翻到下一页")
        XCTAssertTrue(app.buttons["catalog-douban:test-douban.showing-7"].exists)
        XCTAssertEqual(detailCards.matching(identifier: "catalog-douban:test-douban.showing-4").count, 1)
    }

    func testRecommendDetailHasRefresh() throws {
        let seeAll = app.buttons.matching(NSPredicate(format: "label == '全部'")).firstMatch
        XCTAssertTrue(seeAll.waitForExistence(timeout: 5))
        seeAll.tap()
        let refresh = app.buttons["recommend-refresh"]
        XCTAssertTrue(refresh.waitForExistence(timeout: 5))
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'catalog-'"))
        let old = cards.firstMatch.identifier
        refresh.tap()
        let changed = NSPredicate(format: "identifier != %@ AND identifier != ''", old)
        let updated = XCTNSPredicateExpectation(predicate: changed, object: cards.firstMatch)
        wait(for: [updated], timeout: 5)
        XCTAssertTrue(refresh.waitForExistence(timeout: 5))
        shoot("pw-10-recommend-detail")
    }

    /// 布局回归：同一行的目录海报卡必须满足
    ///   1. 左右不重叠（相邻卡片 frame 不相交）；
    ///   2. 顶边严格对齐（同一行海报不会被各自内容顶高/压低）；
    ///   3. 宽度一致（固定宽度卡片不应出现宽窄不一）。
    /// 修「一周口碑榜海报重叠」时发现的问题就出在这里：卡片的尺寸曾是柔性的、
    /// 图片还在 frame 外继续绘制，靠肉眼只能碰运气。
    func testPosterRowLayoutIsDeterministic() throws {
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

    private func shoot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
