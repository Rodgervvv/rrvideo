import Foundation
import Darwin
import AVFoundation

/// 一台可投的 DLNA 接收端（电视/盒子）。
struct DLNADevice: Identifiable, Hashable, Sendable {
    /// UDN（设备唯一 ID），用来去重与记住上次投的设备。
    let id: String
    let name: String
    /// 设备描述 XML 的地址（SSDP 响应的 LOCATION）。
    let location: URL
    /// AVTransport 服务的 SOAP 控制地址（从描述里解析出来）。
    let controlURL: URL
}

/// DLNA / UPnP AVTransport 投屏器（2026-12-01）。
///
/// 与 AirPlay 的区别（也是用户要它的原因）：
///   · 手机只把**播放地址**推给电视，之后手机跟播放无关 —— 想听歌、刷抖音都不影响电视；
///   · 手机上不需要 AVPlayer 在播，因此不占音频会话。
///
/// 发现：SSDP M-SEARCH。iOS 14+ 的组播需要 `com.apple.developer.networking.multicast`
/// 特批 entitlement（个人签名拿不到），所以这里走**单播扫段**：对本机所在 /24 的每个
/// 地址各发一份 M-SEARCH，标准接收端都会回应（不依赖组播权限）。同时也会向
/// 239.255.255.250 发一次组播，失败就忽略。
///
/// 控制：AVTransport 的 SOAP 动作 —— SetAVTransportURI / Play / Pause / Seek / Stop /
/// GetTransportInfo / GetPositionInfo。
final class DLNACaster: @unchecked Sendable {
    static let shared = DLNACaster()

    enum CastError: LocalizedError {
        case badResponse(String)
        case soap(String)
        case timeout

        var errorDescription: String? {
            switch self {
            case .badResponse(let text): return "设备响应异常：\(text)"
            case .soap(let text): return "设备拒绝了请求：\(text)"
            case .timeout: return "设备没有响应"
            }
        }
    }

    private let queue = DispatchQueue(label: "rrvideo.dlna", qos: .userInitiated)
    private let session: URLSession
    /// 当前正在投的设备（SOAP 动作都打给它）。
    private(set) var current: DLNADevice?

    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 10
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: config)
    }

    // MARK: - 发现

    /// 扫描局域网里的 DLNA 接收端。结果回调在主线程。
    func discover(timeout: TimeInterval = 2.5, completion: @escaping ([DLNADevice]) -> Void) {
        queue.async {
            let locations = Self.ssdpSearch(timeout: timeout)
            guard !locations.isEmpty else {
                DispatchQueue.main.async { completion([]) }
                return
            }
            let group = DispatchGroup()
            let lock = NSLock()
            var devices: [DLNADevice] = []
            for location in locations.prefix(24) {
                group.enter()
                self.describe(location: location) { device in
                    if let device {
                        lock.lock()
                        devices.append(device)
                        lock.unlock()
                    }
                    group.leave()
                }
            }
            group.notify(queue: .main) {
                // 同一台设备可能回多次（每个服务一条响应），按 UDN 去重。
                var seen = Set<String>()
                let unique = devices.filter { seen.insert($0.id).inserted }
                completion(unique.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
            }
        }
    }

    /// 单播扫段 + 组播各发一遍 M-SEARCH，收集回包里的 LOCATION。
    private static func ssdpSearch(timeout: TimeInterval) -> [URL] {
        guard let ip = lanIPv4() else { return [] }
        let parts = ip.split(separator: ".")
        guard parts.count == 4 else { return [] }
        let prefix = "\(parts[0]).\(parts[1]).\(parts[2])"

        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return [] }
        defer { close(fd) }

        var rcvTimeout = timeval(tv_sec: 0, tv_usec: 250_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &rcvTimeout, socklen_t(MemoryLayout<timeval>.size))

        let message = "M-SEARCH * HTTP/1.1\r\n"
            + "HOST: 239.255.255.250:1900\r\n"
            + "MAN: \"ssdp:discover\"\r\n"
            + "MX: 2\r\n"
            + "ST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n"
        let payload = Array(message.utf8)

        func send(to host: String) {
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = in_port_t(1900).bigEndian
            guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else { return }
            _ = withUnsafePointer(to: &addr) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    sendto(fd, payload, payload.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }

        // 组播（没有 entitlement 时可能失败，忽略错误）。
        send(to: "239.255.255.250")
        // 单播扫段：覆盖本机 /24。
        for host in 1...254 {
            let address = "\(prefix).\(host)"
            if address == ip { continue }
            send(to: address)
        }

        var locations: [URL] = []
        let deadline = Date().addingTimeInterval(timeout)
        var buffer = [UInt8](repeating: 0, count: 4096)
        while Date() < deadline {
            var from = sockaddr_in()
            var fromLength = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &from) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    recvfrom(fd, &buffer, buffer.count, 0, sa, &fromLength)
                }
            }
            guard count > 0, let text = String(bytes: buffer[0..<count], encoding: .utf8) else { continue }
            for line in text.components(separatedBy: "\r\n") {
                guard line.lowercased().hasPrefix("location:") else { continue }
                let value = line.dropFirst("location:".count)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if let url = URL(string: value) { locations.append(url) }
            }
        }
        // 去重（同一个 LOCATION 会出现在多个 ST 的响应里）。
        var seen = Set<String>()
        return locations.filter { seen.insert($0.absoluteString).inserted }
    }

    /// 本机局域网 IPv4 地址。iOS 只认 en0（蜂窝不能给接收端用）；
    /// 本机 Wi-Fi（en0）的 IPv4 地址。
    private static func lanIPv4() -> String? {
        var result: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = pointer.pointee
            guard let addr = interface.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            guard String(cString: interface.ifa_name) == "en0" else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let rc = getnameinfo(addr, socklen_t(addr.pointee.sa_len),
                                 &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            guard rc == 0 else { continue }
            let text = String(cString: host)
            if !text.isEmpty, text != "0.0.0.0" { result = text }
        }
        return result
    }

    // MARK: - 设备描述

    private func describe(location: URL, completion: @escaping (DLNADevice?) -> Void) {
        var request = URLRequest(url: location)
        request.httpMethod = "GET"
        session.dataTask(with: request) { [weak self] data, _, _ in
            guard let self, let data, !data.isEmpty else { completion(nil); return }
            let parser = DescriptionParser(base: location)
            let xml = XMLParser(data: data)
            xml.delegate = parser
            guard xml.parse(),
                  let control = parser.avTransportControl(),
                  let url = URL(string: control, relativeTo: parser.baseURL)?.absoluteURL
            else {
                completion(nil)
                return
            }
            let name = parser.friendlyName.trimmingCharacters(in: .whitespacesAndNewlines)
            completion(DLNADevice(id: parser.udn.isEmpty ? location.absoluteString : parser.udn,
                                  name: name.isEmpty ? "DLNA 设备" : name,
                                  location: location,
                                  controlURL: url))
        }.resume()
    }

    // MARK: - 控制

    /// 把地址推给电视并开始播放。
    func cast(device: DLNADevice, mediaURL: String, title: String,
              completion: @escaping (Result<Void, Error>) -> Void) {
        current = device
        let isHLS = mediaURL.lowercased().contains(".m3u8")
        let mime = isHLS ? "application/vnd.apple.mpegurl" : "video/mp4"
        let didl = """
        <DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" \
        xmlns:dc="http://purl.org/dc/elements/1.1/" \
        xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/">\
        <item id="0" parentID="-1" restricted="1">\
        <dc:title>\(Self.escape(title))</dc:title>\
        <upnp:class>object.item.videoItem</upnp:class>\
        <res protocolInfo="http-get:*:\(mime):*">\(Self.escape(mediaURL))</res>\
        </item></DIDL-Lite>
        """
        let setBody = "<InstanceID>0</InstanceID>"
            + "<CurrentURI>\(Self.escape(mediaURL))</CurrentURI>"
            + "<CurrentURIMetaData>\(Self.escape(didl))</CurrentURIMetaData>"
        soap(device, action: "SetAVTransportURI", body: setBody) { result in
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success:
                self.soap(device, action: "Play", body: "<InstanceID>0</InstanceID><Speed>1</Speed>") { play in
                    switch play {
                    case .success: completion(.success(()))
                    case .failure(let error): completion(.failure(error))
                    }
                }
            }
        }
    }

    /// 暂停 / 继续。
    func setPlayback(device: DLNADevice, playing: Bool,
                     completion: ((Result<Void, Error>) -> Void)? = nil) {
        let body = playing
            ? "<InstanceID>0</InstanceID><Speed>1</Speed>"
            : "<InstanceID>0</InstanceID>"
        soap(device, action: playing ? "Play" : "Pause", body: body) { result in
            completion?(result.map { _ in () })
        }
    }

    func seek(device: DLNADevice, to seconds: Double,
              completion: ((Result<Void, Error>) -> Void)? = nil) {
        let clamped = max(0, seconds)
        let h = Int(clamped) / 3600
        let m = (Int(clamped) % 3600) / 60
        let s = Int(clamped) % 60
        let target = String(format: "%02d:%02d:%02d", h, m, s)
        let body = "<InstanceID>0</InstanceID><Unit>REL_TIME</Unit><Target>\(target)</Target>"
        soap(device, action: "Seek", body: body) { result in
            completion?(result.map { _ in () })
        }
    }

    func stop(device: DLNADevice, completion: ((Result<Void, Error>) -> Void)? = nil) {
        soap(device, action: "Stop", body: "<InstanceID>0</InstanceID>") { [weak self] result in
            if self?.current?.id == device.id { self?.current = nil }
            completion?(result.map { _ in () })
        }
    }

    /// 拉一次状态：播放态 + 当前位置 + 总时长。回调在主线程。
    func status(device: DLNADevice,
                completion: @escaping (_ state: String?, _ position: Double, _ duration: Double) -> Void) {
        var state: String?
        var position: Double = -1
        var duration: Double = -1
        let group = DispatchGroup()

        group.enter()
        soap(device, action: "GetTransportInfo", body: "<InstanceID>0</InstanceID>") { result in
            if case .success(let xml) = result {
                state = Self.value(of: "CurrentTransportState", in: xml)
            }
            group.leave()
        }
        group.enter()
        soap(device, action: "GetPositionInfo", body: "<InstanceID>0</InstanceID>") { result in
            if case .success(let xml) = result {
                if let text = Self.value(of: "RelTime", in: xml) { position = Self.seconds(from: text) ?? -1 }
                if let text = Self.value(of: "TrackDuration", in: xml) { duration = Self.seconds(from: text) ?? -1 }
            }
            group.leave()
        }
        group.notify(queue: .main) { completion(state, position, duration) }
    }

    // MARK: - SOAP

    private func soap(_ device: DLNADevice, action: String, body: String,
                      completion: @escaping (Result<String, Error>) -> Void) {
        let envelope = "<?xml version=\"1.0\" encoding=\"utf-8\"?>"
            + "<s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" "
            + "s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\">"
            + "<s:Body><u:\(action) xmlns:u=\"urn:schemas-upnp-org:service:AVTransport:1\">"
            + body
            + "</u:\(action)></s:Body></s:Envelope>"
        var request = URLRequest(url: device.controlURL)
        request.httpMethod = "POST"
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.setValue("\"urn:schemas-upnp-org:service:AVTransport:1#\(action)\"",
                         forHTTPHeaderField: "SOAPACTION")
        request.httpBody = Data(envelope.utf8)
        session.dataTask(with: request) { data, response, error in
            if let error {
                DispatchQueue.main.async { completion(.failure(error)) }
                return
            }
            let http = response as? HTTPURLResponse
            let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let code = http?.statusCode ?? 0
            DispatchQueue.main.async {
                if (200..<300).contains(code) {
                    completion(.success(text))
                } else if text.contains("UPnPError") {
                    let codeText = Self.value(of: "errorCode", in: text) ?? "\(code)"
                    completion(.failure(CastError.soap("错误码 \(codeText)")))
                } else {
                    completion(.failure(CastError.badResponse("HTTP \(code)")))
                }
            }
        }.resume()
    }

    // MARK: - 工具

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private static func value(of tag: String, in xml: String) -> String? {
        guard let start = xml.range(of: "<\(tag)>"),
              let end = xml.range(of: "</\(tag)>", range: start.upperBound..<xml.endIndex)
        else { return nil }
        return String(xml[start.upperBound..<end.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func seconds(from text: String) -> Double? {
        let parts = text.split(separator: ":")
        guard parts.count == 3 else { return nil }
        guard let h = Double(parts[0]), let m = Double(parts[1]), let s = Double(parts[2]) else { return nil }
        return h * 3600 + m * 60 + s
    }
}

/// 解析 UPnP 设备描述：friendlyName / UDN / AVTransport 的 controlURL。
private final class DescriptionParser: NSObject, XMLParserDelegate {
    let base: URL
    var friendlyName = ""
    var udn = ""
    var urlBase = ""
    /// (serviceType, controlURL)
    var services: [(type: String, control: String)] = []

    private var currentElement = ""
    private var text = ""
    private var inService = false
    private var serviceType = ""
    private var controlURL = ""

    init(base: URL) {
        self.base = base
    }

    var baseURL: URL {
        if !urlBase.isEmpty, let url = URL(string: urlBase) { return url }
        return base
    }

    func avTransportControl() -> String? {
        services.first { $0.type.contains(":service:AVTransport:") }?.control
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        currentElement = elementName
        text = ""
        if elementName == "service" {
            inService = true
            serviceType = ""
            controlURL = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch elementName {
        case "friendlyName": friendlyName = value
        case "UDN": udn = value
        case "URLBase": urlBase = value
        case "serviceType": if inService { serviceType = value }
        case "controlURL": if inService { controlURL = value }
        case "service":
            if inService, !serviceType.isEmpty, !controlURL.isEmpty {
                services.append((serviceType, controlURL))
            }
            inService = false
        default: break
        }
        _ = currentElement
        currentElement = ""
        text = ""
    }
}

/// 静音保活（2026-12-01）。
///
/// DLNA + 局域网广告代理时，电视拉的是**手机**上的 HLS（网关是 HLSAdProxy）。
/// 一旦 App 被挂起，代理就断供、电视马上卡住。这里用一段静音音频占住「后台音频」
/// 执行权，把 App 留在后台继续供流；`.mixWithOthers` 保证不抢音频路由 ——
/// 用户照样能听歌/刷抖音（这也是 DLNA 模式的意义）。
final class SilentAudioKeepAlive {
    private var player: AVAudioPlayer?
    /// 静音保活使用的 AVAudioSession。
    /// 当前是否独占（非混音）会话。独占才能拿到系统「正在播放」位（控制中心可控制），
    /// 代价是会把其它 App 的音频顶掉。
    private(set) var isExclusive = false

    var isRunning: Bool { player?.isPlaying == true }

    /// - parameter exclusive: true = `.playback` 不混音 —— 系统把这台手机当作
    ///   「正在播放」的 App，控制中心/锁屏出现播放卡片，远程命令能路由过来；
    ///   false = `.mixWithOthers` —— 不打断其它 App，但**拿不到** Now Playing 位
    ///   （Apple 论坛确认：混音会话永远不会成为 Now Playing App）。
    func start(exclusive: Bool = false) {
        // 模式没变且真的在响 → 不用重建；被系统中断停掉过（player 还在但不响）要重建。
        if player != nil, exclusive == isExclusive, player?.isPlaying == true { return }
        stop()
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default,
                                 options: exclusive ? [] : [.mixWithOthers])
        try? session.setActive(true)
        guard let data = Self.silentWAV() else { return }
        player = try? AVAudioPlayer(data: data)
        player?.numberOfLoops = -1
        player?.volume = 0
        player?.play()
        isExclusive = exclusive
    }

    /// 被别的 App 抢占（如开始放音乐）后，会话会被系统停掉：
    /// 等中断结束、且我们还需要保活时把它拉回来。
    func restartIfNeeded() {
        guard player != nil, player?.isPlaying != true else { return }
        let exclusive = isExclusive
        player = nil
        start(exclusive: exclusive)
    }

    func stop() {
        player?.stop()
        player = nil
    }

    /// 1 秒 8kHz 单声道 16bit 静音 WAV。
    private static func silentWAV(seconds: Double = 1, sampleRate: Int = 8000) -> Data? {
        let sampleCount = Int(Double(sampleRate) * seconds)
        let byteRate = sampleRate * 2
        var data = Data()
        func write(_ text: String) { data.append(contentsOf: Array(text.utf8)) }
        func write32(_ value: UInt32) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        func write16(_ value: UInt16) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        write("RIFF"); write32(UInt32(36 + sampleCount * 2)); write("WAVE")
        write("fmt "); write32(16); write16(1); write16(1)
        write32(UInt32(sampleRate)); write32(UInt32(byteRate))
        write16(2); write16(16)
        write("data"); write32(UInt32(sampleCount * 2))
        data.append(Data(count: sampleCount * 2))
        return data
    }
}
