import Foundation

/// 播放恢复策略（纯逻辑，不依赖 AVFoundation/UI，供离线探针直接编译）。
///
/// 目的：失败回调、断流 watchdog、VLC 错误可能在同一时刻同时触发。
/// 如果每个来源都自行重载，会出现“重载风暴”并互相踩掉加载 token。
/// 所有恢复动作都必须先经过这里，且有明确次数上限。
enum PlaybackRecoveryAction: Equatable, Sendable {
    /// 原线路原地重试当前集
    case retrySameEpisode
    /// 切到下一线路（仍保留同一集号/同一片源）
    case switchLine
    /// 放弃，展示原始错误
    case giveUp
}

struct PlaybackRecoveryPolicy: Sendable {
    /// 每条线路允许的原地重试次数
    let maxRetriesPerLine: Int
    /// 一次播放会话允许的换线路次数
    let maxLineSwitches: Int

    init(maxRetriesPerLine: Int = 2, maxLineSwitches: Int = 2) {
        self.maxRetriesPerLine = max(0, maxRetriesPerLine)
        self.maxLineSwitches = max(0, maxLineSwitches)
    }

    /// - Parameters:
    ///   - retries: 当前线路已原地重试次数
    ///   - lineSwitches: 本次播放已换线路次数
    ///   - canSwitchLine: 是否还有下一条线路
    func action(retries: Int, lineSwitches: Int, canSwitchLine: Bool) -> PlaybackRecoveryAction {
        if retries < maxRetriesPerLine {
            return .retrySameEpisode
        }
        if canSwitchLine && lineSwitches < maxLineSwitches {
            return .switchLine
        }
        return .giveUp
    }
}
