import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - 电量与时间状态行（共用）
//
// iOS 用 `UIDevice` 的电池监控与两个通知；macOS 用 `IOPSNotificationCreateRunLoopSource`
// 太底层，而播放器在 Mac 上默认走「可控窗口」形态，电量显示价值不高 ——
// 这里保留统一读取面：Mac 返回 -1（UI 自动隐藏电量），时间仍由 TimelineView 提供。

enum BatteryCondition {
    case unknown
    case unplugged
    case charging
    case full
}

enum DeviceBattery {
    /// 0…1；-1 = 未知（Mac 上恒为 -1，状态行只显示时间/网速）。
    static var level: Float {
        #if os(iOS)
        UIDevice.current.batteryLevel
        #else
        -1
        #endif
    }

    static var condition: BatteryCondition {
        #if os(iOS)
        switch UIDevice.current.batteryState {
        case .charging: return .charging
        case .full: return .full
        case .unplugged: return .unplugged
        default: return .unknown
        }
        #else
        return .unknown
        #endif
    }

    static func startMonitoring() {
        #if os(iOS)
        UIDevice.current.isBatteryMonitoringEnabled = true
        #endif
    }

    static var levelDidChangeNotification: Notification.Name {
        #if os(iOS)
        UIDevice.batteryLevelDidChangeNotification
        #else
        Notification.Name("rr.mac.batteryLevelDidChange")
        #endif
    }

    static var stateDidChangeNotification: Notification.Name {
        #if os(iOS)
        UIDevice.batteryStateDidChangeNotification
        #else
        Notification.Name("rr.mac.batteryStateDidChange")
        #endif
    }
}
