import Foundation
import os

/// 统一日志出口。
///
/// iOS 侧之前**一行日志都没有**，所以豆瓣/封面/评分这类「静默失败」只能靠猜
/// （2026-11-25 排查详情页豆瓣分消失时，只能靠 macOS 探针反推，绕了一大圈）。
/// 现在统一用 `Logger`：`xcrun simctl spawn booted log stream` 和 Console.app 都能看，
/// 真机上也能用 `idevicesyslog` 抓。
///
/// 用法约定：
///   · 字符串一律 `\(value, privacy: .public)` —— 默认 `Logger` 会把动态字符串打成
///     `<private>`，等于没打（第一次用就踩了这个，日志里全是 `<private>`）；
///   · 只打「决策点」：走了哪个分支、用了哪个候选、为什么被拒。不要打循环内的每一条。
enum RLog {
    private static let subsystem = "com.rodger.rrvideo"

    /// 豆瓣 + 百科（身份匹配、限流、金丝雀）
    static let meta = Logger(subsystem: subsystem, category: "meta")
    /// 封面升清链（源站 / 豆瓣 / 百科 / TVmaze）
    static let cover = Logger(subsystem: subsystem, category: "cover")
    /// 多平台评分（IMDb / 烂番茄 / Trakt）
    static let ratings = Logger(subsystem: subsystem, category: "ratings")
    /// 播放器：方向切换、画中画（PiP）起停与失败原因
    static let playback = Logger(subsystem: subsystem, category: "playback")
    static let onboarding = Logger(subsystem: subsystem, category: "onboarding")
}
