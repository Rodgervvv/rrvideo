import XCTest

/// 占位用例，**不要删**。
///
/// `project.yml` 里 `RRVideoTests` 的 `sources` 指向 `Tests/`。原先这个目录是空的，
/// 而 git 不跟踪空目录 —— 新人 clone 下来 `xcodegen generate` 会直接失败：
/// `Target "RRVideoTests" has a missing source directory ".../ios/Tests"`。
///
/// 这里放一个真正能跑的空断言，既让目录进版本库，也让 unit-test target 有编译单元。
/// 需要写真正的单元测试时，在本文件旁边新增文件即可（记得重跑 `xcodegen generate`）。
final class PlaceholderTests: XCTestCase {
    func testTargetBuilds() {
        XCTAssertTrue(true, "占位用例：仅用于让 Tests/ 目录进版本库并保证 target 可编译")
    }
}
