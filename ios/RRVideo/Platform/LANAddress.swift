import Foundation

// MARK: - 局域网地址
//
// iOS 上本机 Wi-Fi 固定是 `en0`；Mac 上可能是 en0/en1/en5/en10（USB 网卡、
// 雷雳网桥、私有 Wi-Fi 接口都会换名字）。原实现只认 en0 —— 在 Mac 上
// 广告代理和 DLNA 会**静默**拿不到地址（本地网络地址为空 → 电视/代理都不工作）。
//
// 规则：
//   1. 优先 en0（绝大多数 Mac 的 Wi-Fi/以太网）；
//   2. 否则取**第一个非回环、非 169.254 自分配、有 IPv4 的**活动接口；
//   3. iOS 保持原来的「只认 en0」语义不变（蜂窝 pdp_ip* 不能给接收端用）。

enum LANAddress {
    static func ipv4Address() -> String? {
        let preferred = "en0"
        var preferredHit: String?
        var fallbackHit: String?

        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = pointer.pointee
            guard let addr = interface.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            // 接口必须是 UP 且非回环。
            let flags = Int32(interface.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }

            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let rc = getnameinfo(addr, socklen_t(addr.pointee.sa_len),
                                 &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            guard rc == 0 else { continue }
            let text = String(cString: host)
            guard !text.isEmpty, text != "0.0.0.0" else { continue }
            // 169.254.*：DHCP 失败后的自分配地址，接收端不可达。
            guard !text.hasPrefix("169.254.") else { continue }

            if String(cString: interface.ifa_name) == preferred {
                preferredHit = text
            } else if fallbackHit == nil {
                #if os(iOS)
                // iOS：蜂窝（pdp_ip*）不能给电视/接收端用，跳过。
                let name = String(cString: interface.ifa_name)
                if name.hasPrefix("pdp_ip") { continue }
                #endif
                fallbackHit = text
            }
        }
        return preferredHit ?? fallbackHit
    }
}
