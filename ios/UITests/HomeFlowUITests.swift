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

        // 进详情
        let poster = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'poster-'")).firstMatch
        if poster.waitForExistence(timeout: 8) {
            poster.tap()
            wait(4)
            shoot("04-detail")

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
