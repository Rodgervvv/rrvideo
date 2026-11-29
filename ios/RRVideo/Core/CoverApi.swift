import Foundation

/// 一个候选封面（尚未验证可下载）
struct CoverCandidate {
    var url: String = ""
    var source: String = ""      // origin | douban | baike | tvmaze
    var confidence: Int = 1
}

/// 封面源链（移植自鸿蒙 `api/CoverApi.ets`）。
///
/// 背景：首屏大图如果只用源站给的图，绝大多数是 270×405，铺满 430pt 宽屏必然发虚。
/// 顺序（每一步都可能提前返回）：
///   ① 源站 URL 原地升清（0 网络）
///   ② 豆瓣匹配（标题精确 + 年份相同，才敢用它的封面）
///   ③ 百度百科（中文覆盖好）
///   ④ TVmaze（无需 key，海报 1250×1800）
///   ⑤ 放弃，保留低清（fail-open）
///
/// ★任何候选都必须**下载成功**才算命中：豆瓣 `l_ratio` 有概率 403/404，
///   拼得出 URL 不等于能看。验证与落盘统一在 `materialize()`。
/// ★每个源独立记否定：豆瓣没收录**不会**把百科/TVmaze 也锁死。
enum CoverApi {
    private static let hitPrefix = "cover_v1|"
    private static let hitTTL: TimeInterval = 7 * 24 * 3600

    /// 零网络：读上一次解析成功的结果
    static func cached(siteKey: String, vodId: String) -> CoverCandidate? {
        guard let entry = MetaCache.value("\(hitPrefix)\(siteKey)|\(vodId)", as: [String: AnyCodableValue].self),
              let stamp = entry["_t"]?.doubleValue,
              Date().timeIntervalSince1970 - stamp < hitTTL,
              let url = entry["url"]?.stringValue, !url.isEmpty else { return nil }
        return CoverCandidate(url: url, source: entry["src"]?.stringValue ?? "", confidence: 2)
    }

    private static func commit(_ movie: Movie, _ candidate: CoverCandidate) {
        let payload: [String: AnyCodableValue] = [
            "url": .string(candidate.url),
            "src": .string(candidate.source),
            "_t": .number(Date().timeIntervalSince1970)
        ]
        MetaCache.store("\(hitPrefix)\(movie.siteKey)|\(movie.vodId)", payload)
        MetaCache.trim(prefix: hitPrefix, keep: 300)
    }

    /// 源站 URL 原地升清（0 网络，纯字符串）
    static func upgradeInPlace(_ url: String) -> String {
        guard !url.isEmpty else { return url }
        if url.contains("doubanio.com") { return MetaService.largerDoubanCover(url) }
        if url.contains("bcebos.com") { return MetaService.largerBaikeCover(url) }
        return url  // 采集站自托管图无通用升清规则，交给后续源
    }

    /// 取下一个候选。`tried` 由调用方持有（同一次解析内去重、失败源跳过）。
    static func next(_ movie: Movie, tried: inout Set<String>) async -> CoverCandidate? {
        // ① 源站升清
        if !tried.contains("origin") {
            tried.insert("origin")
            let up = upgradeInPlace(movie.pic)
            if !up.isEmpty, up != movie.pic {
                return CoverCandidate(url: up, source: "origin", confidence: 2)
            }
        }

        // ② 豆瓣 / ③ 百科（一次 enrich 全拿到，内部各自限流）
        if !tried.contains("meta") {
            tried.insert("meta")
            let bundle = await MetaService.shared.enrich(movie)
            if let douban = bundle.douban, didMatchExactly(douban), !douban.cover.isEmpty {
                let up = MetaService.largerDoubanCover(douban.cover)
                // 非豆瓣图床或形态不是 l_ratio：内容仍是原图，不保证比源站大，保守放弃
                if up.contains("l_ratio_poster") {
                    return CoverCandidate(url: up, source: "douban", confidence: 2)
                }
            }
            if let baike = bundle.baike, baike.confidence >= 2, !baike.cover.isEmpty {
                return CoverCandidate(url: baike.cover, source: "baike", confidence: 2)
            }
        }

        // ④ TVmaze
        if !tried.contains("tvmaze") {
            tried.insert("tvmaze")
            if let show = await TvmazeApi.match(movie), !show.image.isEmpty {
                return CoverCandidate(url: show.image, source: "tvmaze", confidence: 2)
            }
        }
        return nil
    }

    /// 豆瓣封面闸门：只认「完全匹配」（标题精确 + 年份相同）。
    /// 中置信的同名片（翻拍、续集）封面宁可不用，也不要张冠李戴。
    private static func didMatchExactly(_ info: DoubanInfo) -> Bool {
        info.matchLevel >= 2
    }

    /// 验证 + 落盘：下载成功返回可用的 URL（此时图已在 HD 池里，换上去是瞬时的），失败返回空串。
    /// ★必须先落盘再换 UI：换 URL 时命中本地文件，解码快、不闪网络等待。
    static func materialize(_ movie: Movie,
                            _ candidate: CoverCandidate,
                            requirePortrait: Bool = false,
                            minWidth: CGFloat = 0) async -> String {
        let image = await PosterStore.shared.image(urlString: candidate.url, hd: true)
        guard let image else { return "" }
        if requirePortrait, image.size.height <= image.size.width * 1.05 { return "" }
        if minWidth > 0, image.size.width < minWidth { return "" }
        commit(movie, candidate)
        return candidate.url
    }
}

// MARK: - 轻量 JSON 值

/// 只为读缓存里那点字段，避免为每个小结构写一套 Codable。
enum AnyCodableValue: Codable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: AnyCodableValue])

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var doubleValue: Double? {
        if case .number(let value) = self { return value }
        return nil
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(String.self) { self = .string(value); return }
        if let value = try? container.decode(Double.self) { self = .number(value); return }
        if let value = try? container.decode(Bool.self) { self = .bool(value); return }
        if let value = try? container.decode([String: AnyCodableValue].self) { self = .object(value); return }
        self = .string("")
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}
