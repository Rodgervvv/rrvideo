import SwiftUI
import Combine

/// 自动跳过广告的**第二层**（运行时 seek 兜底）。
///
/// 第一层是本机 HLS 代理（`HLSAdProxy`）—— 它在清单层把广告分片直接删掉，播放器根本看不到广告。
/// 但代理这一层失败的可能始终存在（端口没起来、上游拒绝回环请求、清单需要特殊签名……），
/// 一旦失败就完全不过滤，用户体验会从「无感」掉到「全程广告」。所以保留这一层：
/// 自己抓一份清单算出广告区间，播放到区间边缘时前跳。
///
/// 语义与 HarmonyOS 版逐条对齐（原工程实测打磨出来的参数，别随意调）：
/// - 提前量 500ms 起跳，避免广告首帧闪一下
/// - 落点 `end + 200ms`：精确 seek 会落到广告最后一帧的关键帧上，多走 200ms 才确保进正片
/// - 前跳收益不足 1s 就当「已经播过去了」，只记账**绝不回跳**（慢网补跳会把画面往回拽）
/// - 单集最多 30 次，超过即停用（防 seek 风暴）
/// - 起跳后 1.5s 冷却（防 timeUpdate 抖动重复触发）
/// - 用户点「撤销」的区间本集内不再自动跳
@MainActor
final class AdSkipEngine: ObservableObject {

    /// 跳过提示（可点「撤销」）
    struct Tip: Identifiable, Equatable {
        let id = UUID()
        var index: Int
        var seconds: Int
    }

    // MARK: - 时间常量（与 HarmonyOS 版一致）
    private static let skipAhead: Double = 0.5
    private static let seekTail: Double = 0.2
    private static let minGain: Double = 1.0
    private static let maxSeeks = 30
    private static let cooldown: TimeInterval = 1.5
    private static let tipSeconds: TimeInterval = 4

    @Published private(set) var tip: Tip?
    /// 本集是否真的算出了广告区间（诊断页/调试用）
    @Published private(set) var intervalCount = 0

    /// 由 `PlaybackHost` 注入：真正执行 seek。
    var onSeek: ((Double) -> Void)?

    /// 用户正在拖动进度条时禁止自动跳广告（HarmonyOS `seekDragging/previewShow` 的等价物）。
    private var userSeeking = false
    func setUserSeeking(_ value: Bool) { userSeeking = value }

    private var intervals: [AdFilter.AdRange] = []
    private var handled: [Bool] = []
    private var suppressed: [Bool] = []
    private var cooldownUntil = Date.distantPast
    private var seekCount = 0
    private var disabled = false
    private var tipTimer: Timer?
    /// 会话内清单缓存：同集重播 / 换线路回切 / 暂停恢复都不必重抓清单（空数组也缓存，表示「干净」）
    private var cache: [String: [AdFilter.AdRange]] = [:]

    // MARK: - 准备

    func reset() {
        intervals = []
        handled = []
        userSeeking = false
        suppressed = []
        cooldownUntil = .distantPast
        seekCount = 0
        disabled = false
        intervalCount = 0
        hideTip()
    }

    /// 抓一次清单算广告区间，并按当前播放位置做「已播过的段落」标定。
    /// 任何失败都静默 —— 广告跳不过去是小事，不能影响播放。
    func prepare(url: String, site: Site?, now: Double) async {
        guard !disabled, AdFilter.looksHls(url) else { return }
        if let cached = cache[url] {
            intervals = cached
            arm(now: now)
            return
        }
        do {
            var mediaURL = url
            var media = try await NetworkClient.shared.fetchText(urlString: url, site: site)
            // 主清单只有变体地址，必须再下沉一层才拿得到分片与 EXTINF
            if media.contains("#EXT-X-STREAM-INF"), !media.contains("#EXTINF") {
                let variant = AdFilter.firstVariant(media)
                guard !variant.isEmpty else { return }
                mediaURL = AdFilter.resolveUri(variant, base: url)
                media = try await NetworkClient.shared.fetchText(urlString: mediaURL, site: site)
            }
            // 清单可能几 MB：解析放到后台，避免卡住主线程（对齐 HarmonyOS TaskPool）。
            let result = await Task.detached(priority: .utility) {
                AdFilter.filter(media, baseUrl: mediaURL)
            }.value
            cache[url] = result.ads
            intervals = result.ads
            arm(now: now)
        } catch {
            cache[url] = []
            intervals = []
            arm(now: now)
        }
    }

    /// 标定：把「已经播过去的」区间直接记为已处理，避免起播就倒着跳。
    private func arm(now: Double) {
        handled = intervals.map { $0.endSeconds + Self.seekTail <= now }
        suppressed = [Bool](repeating: false, count: intervals.count)
        cooldownUntil = .distantPast
        seekCount = 0
        intervalCount = intervals.count
    }

    /// 起播定位：若目标位置落在广告区间内，改到区间尾（不回退、不为负）。
    func startPosition(_ seconds: Double) -> Double {
        for (i, a) in intervals.enumerated() where !handled[i] && !suppressed[i] {
            if seconds >= a.startSeconds - Self.skipAhead, seconds < a.endSeconds {
                handled[i] = true
                showTip(index: i, seconds: max(1, Int((a.endSeconds - a.startSeconds).rounded())))
                return a.endSeconds + Self.seekTail
            }
        }
        return seconds
    }

    /// 播放中驱动：命中广告区间就返回前跳目标，否则 nil。
    func maybeSkip(current: Double) -> Double? {
        guard !disabled, !intervals.isEmpty, !userSeeking else { return nil }
        guard Date() >= cooldownUntil else { return nil }
        for (i, a) in intervals.enumerated() where !handled[i] && !suppressed[i] {
            guard current >= a.startSeconds - Self.skipAhead else { continue }
            let target = a.endSeconds + Self.seekTail
            if target <= current + Self.minGain {
                // ③ 已经播过去了：只记账，不回跳
                handled[i] = true
                continue
            }
            handled[i] = true
            guard seekCount < Self.maxSeeks else {
                disabled = true
                return nil
            }
            seekCount += 1
            cooldownUntil = Date().addingTimeInterval(Self.cooldown)
            showTip(index: i, seconds: max(1, Int((a.endSeconds - a.startSeconds).rounded())))
            return target
        }
        return nil
    }

    /// 撤销：退回被跳过的那一段，并把该区间设为「本集不再自动跳」。
    func undo() {
        guard let t = tip, intervals.indices.contains(t.index) else {
            hideTip()
            return
        }
        hideTip()
        suppressed[t.index] = true
        handled[t.index] = true
        onSeek?(max(0, intervals[t.index].startSeconds + 0.2))
    }

    // MARK: - 提示

    private func showTip(index: Int, seconds: Int) {
        tipTimer?.invalidate()
        tip = Tip(index: index, seconds: seconds)
        tipTimer = Timer.scheduledTimer(withTimeInterval: Self.tipSeconds, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.tip = nil }
        }
    }

    private func hideTip() {
        tipTimer?.invalidate()
        tipTimer = nil
        tip = nil
    }
}
