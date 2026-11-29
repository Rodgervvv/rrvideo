import Foundation
import Network

/// 网络可达性。只用来做两件事：
///   1) 离线时**整轮不记健康失败**（断网不等于源失效）
///   2) 蜂窝网络下跳过抽样播放探测（用户流量）
final class NetworkMonitor: @unchecked Sendable {
    static let shared = NetworkMonitor()

    enum Interface: String, Sendable {
        case wifi, cellular, wired, other, none
    }

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.rodger.rrvideo.network")
    private let lock = NSLock()
    private var currentInterface: Interface = .other
    private var currentOnline = true

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let interface: Interface
            if path.status != .satisfied {
                interface = .none
            } else if path.usesInterfaceType(.wifi) {
                interface = .wifi
            } else if path.usesInterfaceType(.cellular) {
                interface = .cellular
            } else if path.usesInterfaceType(.wiredEthernet) {
                interface = .wired
            } else {
                interface = .other
            }
            self.lock.lock()
            self.currentInterface = interface
            self.currentOnline = path.status == .satisfied
            self.lock.unlock()
        }
        monitor.start(queue: queue)
    }

    var isOnline: Bool {
        lock.lock(); defer { lock.unlock() }
        return currentOnline
    }

    var interface: Interface {
        lock.lock(); defer { lock.unlock() }
        return currentInterface
    }

    /// 是否允许做重探测（抽样播放）。蜂窝且用户勾了「只用 Wi-Fi 测速」时不允许。
    func allowsPlaybackProbe(wifiOnly: Bool) -> Bool {
        guard isOnline else { return false }
        if !wifiOnly { return true }
        return interface == .wifi || interface == .wired
    }
}
