import XCTest

/// 无 GUI 模拟器下的交互回归：跑一遍首页 → 三个 Tab → 类型页 → 详情页，逐帧截图存档。
/// 本机 Xcode 27 没有 Simulator.app，鼠标点不了模拟器，只能靠 XCUITest 驱动。
final class HomeFlowUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launch()
    }

    func testHomeFlow() throws {
        wait(5)
        shoot("01-home")
        dumpAX()

        // 媒体类型：电影（趁键盘没弹出、Tab 栏没被挡时先做内容链路）
        let movieKind = app.buttons["kind-movie"]
        guard movieKind.waitForExistence(timeout: 8) else {
            print("[ui] kind-movie 没暴露出来，跳过类型页")
            return
        }
        movieKind.tap()
        wait(3)
        shoot("02-kind-movie")

        // 分类选择器：列出所有项，优先点有内容的「动作片」，拿不到就退回第一项
        print("[ui] 分类选择器按钮：")
        for b in app.buttons.allElementsBoundByIndex.prefix(40) {
            print("[ui]   id=\(b.identifier) label=\(b.label)")
        }
        let action = app.buttons.matching(NSPredicate(format: "label CONTAINS '动作片'")).firstMatch
        let firstOption = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'type-'")).firstMatch
        if action.waitForExistence(timeout: 3) {
            action.tap()
        } else if firstOption.waitForExistence(timeout: 3) {
            firstOption.tap()
        }
        wait(4)
        shoot("03-kind-picked")

        // 进详情。
        // ★优先挑「奥德赛2026」：它是目前唯一能同时命中 IMDb(8.4) 与烂番茄(94%/96%) 的样本
        //   （IMDb 中文联想 + 年份护栏、烂番茄六个同名页里选对 the_odyssey_2026）。
        //   随便点第一张海报的话常常是「马登」这种联想不到的中文新片，评分行永远只剩「百科 已匹配」，
        //   截图上分辨不出「代码没生效」还是「这条数据本来就匹配不上」。
        //   找不到就退回第一张，保证测试不因为源站排行变动而失败。
        let odyssey = app.buttons.matching(NSPredicate(format: "label CONTAINS '奥德赛'")).firstMatch
        let poster = odyssey.waitForExistence(timeout: 4)
            ? odyssey
            : app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'poster-'")).firstMatch
        if poster.waitForExistence(timeout: 8) {
            poster.tap()
            wait(4)
            shoot("04-detail")
            // 多平台评分是异步补的（豆瓣先到，IMDb/烂番茄慢），等 14s 再拍一张看有没有补上
            wait(14)
            shoot("04b-detail-ratings")
            dumpRatings()

            // 起播：模拟器上走的是 VLCKit 的 simulator 切片，能不能解码要看真机之外的运气
            let play = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '播放'")).firstMatch
            if play.waitForExistence(timeout: 4) {
                play.tap()
                wait(12)
                shoot("05-player")
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                wait(2)
                shoot("06-player-controls")
                // 退出全屏播放器，回到详情
                let close = app.buttons["关闭"]
                if close.exists { close.tap() } else { print("[ui] 播放器没有「关闭」按钮") }
                wait(2)
            } else {
                print("[ui] 详情页没找到播放按钮")
            }
        } else {
            shoot("04-no-poster")
            print("[ui] 没有找到可点的海报")
        }

        // Tab 放最后：搜索页会自动聚焦输入框弹出键盘，把 Tab 栏挡住
        tapTab("我的", shot: "07-mine")
        tapTab("搜索", shot: "08-search")
    }

    private func tapTab(_ name: String, shot: String) {
        let inBar = app.tabBars.buttons[name]
        let any = app.buttons.matching(identifier: name).firstMatch
        if inBar.waitForExistence(timeout: 3) {
            inBar.tap()
        } else if any.exists {
            any.tap()
        } else {
            XCTFail("找不到 Tab：\(name)")
            return
        }
        wait(2)
        shoot(shot)
    }

    /// 把详情页评分 chip 的 AX 标签打出来。
    /// 截图只能看出「有没有一排小药丸」，看不出是哪个渠道、分数对不对；
    /// 标签形如 `IMDb 8.4` / `烂番茄影评人 94%`，打在日志里就能直接核对。
    private func dumpRatings() {
        let predicate = NSPredicate(format: "label MATCHES %@",
                                   "^(豆瓣|IMDb|烂番茄影评人|烂番茄观众|Trakt|百科) .*$")
        let chips = app.buttons.matching(predicate)
        let others = app.otherElements.matching(predicate)
        let statics = app.staticTexts.matching(predicate)
        print("[ratings] buttons=\(chips.count) others=\(others.count) texts=\(statics.count)")
        for chip in chips.allElementsBoundByIndex { print("[ratings] btn  \(chip.label)") }
        for chip in others.allElementsBoundByIndex { print("[ratings] other \(chip.label)") }
        for chip in statics.allElementsBoundByIndex { print("[ratings] text \(chip.label)") }
        // 兜底：把详情页前 30 个按钮全打出来，chip 标签没暴露时也能看出它到底在不在
        for (i, b) in app.buttons.allElementsBoundByIndex.prefix(30).enumerated() {
            print("[ratings] all \(i) id=\(b.identifier) label=\(b.label)")
        }
    }

    private func wait(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }

    /// AX 树在 SwiftUI + 无限动画下经常只出来一部分，这里把按钮清单打全，方便判断是「没暴露」还是「标识写错」。
    private func dumpAX() {
        print("[ax] windows=\(app.windows.count) buttons=\(app.buttons.count) tabBars=\(app.tabBars.count) others=\(app.otherElements.count) images=\(app.images.count)")
        let all = app.buttons.allElementsBoundByIndex
        for (i, b) in all.prefix(25).enumerated() {
            print("[ax] \(i) id=\(b.identifier) label=\(b.label)")
        }
        let others = app.otherElements.allElementsBoundByIndex
        for (i, o) in others.prefix(15).enumerated() {
            print("[ax] other \(i) id=\(o.identifier) label=\(o.label)")
        }
    }

    private func shoot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
