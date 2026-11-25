import Foundation

/// 广告识别引擎：从 HLS media 清单里识别并剔除「CDN 插播的广告分片」。
///
/// 纯逻辑（文本进、文本出），不碰网络、不碰播放器 —— 因此可以被
/// 本机播放代理（`HLSAdProxy`）与运行时兜底 seek（`PlaybackHost`）共用，
/// 保证「自动过滤」与「手动/兜底」语义完全一致。
///
/// 事实基础（HarmonyOS 版 2026-11-06 对 **109 份真实清单** 普查，18 个内置源 × 8 部片）：
///   - 注入器 A「ppvod」：明文注释 `# ppvod-ad-injected v1`，7 段 / 25.8s
///   - 注入器 B「adjump」：分片绝对路径 `/video/adjump/time/*.ts`，9 段 / 25.8s
///   - 静默型：成对 DISCONTINUITY、同目录 md5 命名、无任何标记，4~5 段 / 15.8~19.1s
///   - 共通：广告块整体 **4~9 段 / 15.8~25.8s**，位置在 296s / 1516s / 3834s（**从无片头广告**）
///
/// 设计原则：**宁可漏跳过，也绝不误删正片。**
/// 所有规则按置信度分级，任何存疑情形一律走「安全闸门」放弃过滤、原样透传。
enum AdFilter {

    // MARK: - 规则常量（与 HarmonyOS 版逐条对齐，勿随意调大）

    /// 广告路径关键字（命中即高置信）。刻意不含 `/ad/` —— 太容易误伤正片路径。
    static let adPathKeys: [String] = [
        "/adjump/", "/advert/", "/advertisement/", "/preroll/", "/midroll/", "/ads/",
    ]

    /// 明文广告标记：非 `#EXT` 注释里出现 ad-inject / ad_inject / adinject 等。
    static let adMarkPattern = "ad[-_ ]?inject"

    /// 结构规则允许的广告块上限（分片数 / 时长）。
    /// 实测广告块 4~9 段 / 15.8~25.8s；16 段 / 60s 有 2~3 倍余量，
    /// 再放大等于把「误删一大段正片」的爆炸半径放大。
    static let maxAdSegs = 16
    static let maxAdMs = 60_000

    /// 结构规则候选块的数量上限：超过即判「封装伪影」。
    /// 实测分离度：真广告清单 1~4 块；非凡资源部分片「每 5 段一个 DISCONTINUITY」59~63 块。
    static let maxAdBlocks = 8

    /// 结构规则候选块总时长占全片比例上限：超过同样判「封装伪影」
    /// （真广告 1.0%~2.4%，伪影 98.9%~99.8%）。
    static let maxCandidateRatio = 0.2

    /// 结构规则要求：广告目录的分片数占全清单比例低于此值（防「正片中途换 CDN」被误判）。
    static let maxForeignRatio = 0.2

    /// 安全闸门：剔除比例超过此值即判定误检，整体放弃。
    static let abortRatio = 0.4

    // MARK: - 结果模型

    /// 一个广告区间（**原始时间轴**坐标，ms）。未过滤播放器的坐标即此坐标。
    struct AdRange: Identifiable, Equatable {
        var startMs = 0
        var endMs = 0
        var segCount = 0
        /// 2 = 高置信（明文标记 / 广告路径 / 标准 CUE / 同素材重复）；1 = 中置信（结构规则）
        var confidence = 0
        /// marker | ad-path | cue | repeat | disc-prefix | disc-block
        var reason = ""

        var id: Int { startMs }
        var startSeconds: Double { Double(startMs) / 1000 }
        var endSeconds: Double { Double(endMs) / 1000 }
    }

    struct Result {
        /// 过滤后的清单文本；aborted 或未变更时为原文
        var text = ""
        var ads: [AdRange] = []
        var removedSegments = 0
        var removedMs = 0
        var changed = false
        var aborted = false
        var abortReason = ""
        var isMaster = false
        var isLive = false
        var totalSegments = 0
        var totalMs = 0

        /// 便于日志与诊断页展示的一行摘要。
        var summary: String {
            if changed {
                return "剔除 \(removedSegments) 段 / \(removedMs / 1000)s，共 \(ads.count) 个广告块"
            }
            if aborted {
                return "放弃过滤（\(abortReason)）"
            }
            return "未检出广告"
        }
    }

    // MARK: - 内部结构

    /// 一个分片：其前导标签行 + URI 行
    private struct SegEntry {
        var tags: [String] = []
        var uri = ""
        var absUri = ""
        var dir = ""
        var durMs = 0
        /// tags 里是否含 `#EXT-X-DISCONTINUITY`（即本分片开启了新块）
        var hasDisc = false
    }

    /// 由 DISCONTINUITY 切出的连续分片块
    private struct Block {
        var start = 0
        var end = 0
        var hasLeftDisc = false
        /// 右侧还有下一个切点（即「被成对包裹」）
        var hasRightDisc = false
    }

    // MARK: - 对外入口

    /// 识别并剔除广告分片。
    /// - Parameters:
    ///   - playlistText: media 清单原文（主清单会直接 aborted，由调用方另行处理变体 URI）
    ///   - baseUrl: 清单自身的 URL（用于把相对 / 根相对分片地址解析成绝对地址）
    static func filter(_ playlistText: String, baseUrl: String) -> Result {
        var r = Result()
        r.text = playlistText
        if playlistText.isEmpty || !playlistText.contains("#EXTM3U") {
            r.aborted = true
            r.abortReason = "notm3u8"
            return r
        }
        let hasStreamInf = playlistText.contains("#EXT-X-STREAM-INF")
        let hasExtinf = playlistText.contains("#EXTINF")
        // 闸门 1：主清单不在此过滤（只由调用方改写变体 URI）
        if hasStreamInf, !hasExtinf {
            r.isMaster = true
            r.aborted = true
            r.abortReason = "master"
            return r
        }
        r.isLive = !playlistText.contains("#EXT-X-ENDLIST")
        // 闸门 2：分片共享同一资源文件，剔除会破坏字节偏移
        if playlistText.contains("#EXT-X-BYTERANGE") {
            r.aborted = true
            r.abortReason = "byterange"
            return r
        }

        // ---- 解析 ----
        var head: [String] = []
        var tail: [String] = []
        var segs: [SegEntry] = []
        var pending: [String] = []
        // ★ 分界点是「第一条 #EXTINF」而不是「第一条分片 URI」：
        //   #EXTINF 属于它后面那个分片的标签块。若用「是否见过分片 URI」判断，
        //   第一条 #EXTINF 会被误归到 head，导致首个分片时长算成 0、广告区间整体偏移一个分片。
        var started = false
        for rawLine in playlistText.components(separatedBy: "\n") {
            var ln = rawLine
            if ln.hasSuffix("\r") { ln.removeLast() }
            let t = ln.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t.hasPrefix("#") {
                if t.hasPrefix("#EXTINF") { started = true }
                if started { pending.append(ln) } else { head.append(ln) }
                continue
            }
            var s = SegEntry()
            s.tags = pending
            pending = []
            s.uri = t
            s.absUri = resolveUri(t, base: baseUrl)
            s.dir = dirOf(s.absUri)
            s.durMs = lastExtinfMs(s.tags)
            s.hasDisc = s.tags.contains { $0.contains("#EXT-X-DISCONTINUITY") }
            segs.append(s)
            started = true
        }
        tail.append(contentsOf: pending)

        r.totalSegments = segs.count
        let totalMs = segs.reduce(0) { $0 + $1.durMs }
        r.totalMs = totalMs
        // 闸门 7：解析异常
        if segs.count < 2 {
            r.aborted = true
            r.abortReason = "unparsable"
            return r
        }

        // ---- 分块（以「tags 含 DISCONTINUITY 的分片」为切点）----
        let cuts = segs.indices.filter { segs[$0].hasDisc }
        var blocks: [Block] = []
        if cuts.isEmpty {
            blocks.append(Block(start: 0, end: segs.count - 1))
        } else {
            if cuts[0] > 0 {
                blocks.append(Block(start: 0, end: cuts[0] - 1))
            }
            for (j, st) in cuts.enumerated() {
                let en = (j + 1 < cuts.count) ? cuts[j + 1] - 1 : segs.count - 1
                if en < st { continue }
                blocks.append(Block(start: st, end: en, hasLeftDisc: true, hasRightDisc: j + 1 < cuts.count))
            }
        }

        // ---- 主导目录（正片分片最多，其目录即主导）----
        var dirCount: [String: Int] = [:]
        var dirOrder: [String] = []
        for s in segs {
            if dirCount[s.dir] == nil { dirOrder.append(s.dir) }
            dirCount[s.dir, default: 0] += 1
        }
        var dom = ""
        var domN = -1
        for k in dirOrder {
            let v = dirCount[k] ?? 0
            if v > domN {
                domN = v
                dom = k
            }
        }

        // ---- 同素材重复（R5）：块的 URI 序列出现 ≥2 次 ----
        var seqCount: [String: Int] = [:]
        var seqKeys: [String] = []
        for b in blocks {
            let key = blockKey(segs, b)
            seqKeys.append(key)
            seqCount[key, default: 0] += 1
        }

        // ---- 逐块判定（第一遍：R1/R2/R3/R5 + 记录 R4 候选）----
        var isAd = [Bool](repeating: false, count: blocks.count)
        var conf = [Int](repeating: 0, count: blocks.count)
        var reason = [String](repeating: "", count: blocks.count)
        /// R4 候选块的时长（-1 = 不是候选）。判定放第二遍，需先按全清单统计排除封装伪影。
        var r4Ms = [Int](repeating: -1, count: blocks.count)

        for (bi, b) in blocks.enumerated() {
            let n = b.end - b.start + 1
            var c = 0
            var rs = ""
            // R1 明文标记（命中 ppvod 注入器）
            if blockHasMarker(segs, b) {
                c = 2
                rs = "marker"
            }
            // R2 广告路径字面（命中 adjump 注入器）
            if c < 2, blockHasAdPath(segs, b) {
                c = 2
                rs = "ad-path"
            }
            // R3 标准 CUE / SCTE35 / DATERANGE（实测 0 次，未来兼容）
            if c < 2, blockHasCue(segs, b) {
                c = 2
                rs = "cue"
            }
            // R5 同素材重复（两个注入器都命中：同一广告素材被插 2-3 次）
            if c < 2, n >= 2, let cnt = seqCount[seqKeys[bi]], cnt >= 2 {
                c = 2
                rs = "repeat"
            }
            // R4 候选：**成对 DISCONTINUITY + 段数/时长在闸门内**。
            //   这里只记时长，判定放到第二遍 —— 必须先按全清单统计排除「封装伪影」。
            //   ⚠️ 原版曾额外要求「目录突变」，导致全哈希命名、分片躺根目录的源恒判 clean
            //      （实测漏掉 19.6s / 17.4s 两段）。现改为：成对 DISC + 时长在闸门内即候选，
            //      目录突变只用于升置信度。
            var cand = -1
            if c == 0, b.hasLeftDisc, b.hasRightDisc, n <= maxAdSegs {
                var d = 0
                for i in b.start...b.end { d += segs[i].durMs }
                if d <= maxAdMs { cand = d }
            }
            r4Ms[bi] = cand
            isAd[bi] = c > 0
            conf[bi] = c
            reason[bi] = rs
        }

        // ---- 闸门 2.5：封装伪影 ----
        // 部分源把整片按「每 5 个分片一个 DISCONTINUITY」封装：全片 59~63 个块、每块约 20s，
        // 与真广告块（4~9 段 / 15.8~25.8s）**形状完全重叠**。唯一可靠的区分是数量与覆盖率：
        //   真广告清单：候选 1~4 块，占全片 1.0%~2.4%
        //   封装伪影：  候选 59~63 块，占全片 98.9%~99.8%
        // 命中即整份放弃结构规则（一个分片都不删）—— 宁可漏跳，绝不误删。
        // 注意：只统计「没被 R1/R2/R3/R5 命中」的候选，故带明文标记的真广告不会被误伤。
        var r4Cnt = 0
        var r4TotalMs = 0
        for v in r4Ms where v >= 0 {
            r4Cnt += 1
            r4TotalMs += v
        }
        if r4Cnt > 0, r4Cnt >= maxAdBlocks || (totalMs > 0 && r4TotalMs > Int(Double(totalMs) * maxCandidateRatio)) {
            r.aborted = true
            r.abortReason = "packaging"
            return r
        }

        // ---- 第二遍：对剩下的 R4 候选做结构判定 ----
        for bi in blocks.indices where r4Ms[bi] >= 0 {
            let b = blocks[bi]
            var allForeign = true
            var fDirs: [String] = []
            for i in b.start...b.end {
                if segs[i].dir == dom {
                    allForeign = false
                    continue
                }
                if !fDirs.contains(segs[i].dir) { fDirs.append(segs[i].dir) }
            }
            // 块内「最主要的外来目录」在整条清单里有多少分片（越稀有越像广告）。
            // 取最大值是保守口径：只要有一个外来目录在清单里很常见，就不升级为高置信。
            var fn = 0
            for d in fDirs {
                let v = dirCount[d] ?? 0
                if v > fn { fn = v }
            }
            if allForeign, fn < Int(Double(segs.count) * maxForeignRatio) {
                conf[bi] = 2
                reason[bi] = "disc-prefix"
            } else {
                conf[bi] = 1
                reason[bi] = "disc-block"
            }
            isAd[bi] = true
        }

        // 闸门 3：live 滚动窗口语义敏感，只允许高置信规则
        if r.isLive {
            for bi in blocks.indices where conf[bi] < 2 {
                isAd[bi] = false
                conf[bi] = 0
                reason[bi] = ""
            }
        }

        // ---- 统计 + 安全闸门 4/5 ----
        var removedSegs = 0
        var removedMs = 0
        for bi in blocks.indices where isAd[bi] {
            for i in blocks[bi].start...blocks[bi].end {
                removedSegs += 1
                removedMs += segs[i].durMs
            }
        }
        if removedSegs == 0 {
            return r // 未检出：changed = false，原样返回（干净源的常态）
        }
        if removedSegs >= segs.count {
            r.aborted = true
            r.abortReason = "all"
            return r
        }
        if removedSegs > Int(Double(segs.count) * abortRatio)
            || (totalMs > 0 && removedMs > Int(Double(totalMs) * abortRatio)) {
            r.aborted = true
            r.abortReason = "ratio"
            return r
        }

        // ---- 重建文本 ----
        // ★ 拼接处必须保留一条 `#EXT-X-DISCONTINUITY`：删掉广告块后前后正片 PTS 跳变，
        //   按 HLS 规范必须声明不连续。做法是「什么都不剥」—— 广告块自己的左 DISC 随块消失，
        //   下一块首分片的那条保留，恰好一条。
        //   （旧实现把下一块首分片的 DISC 也剥掉，AVPlayer 总时长估算偏移 6.2s，seek 跨拼接点音画不同步。）
        var out: [String] = head
        var prefixMs = [Int](repeating: 0, count: segs.count)
        var cum = 0
        for i in segs.indices {
            prefixMs[i] = cum
            cum += segs[i].durMs
        }
        for (bi, b) in blocks.enumerated() {
            if isAd[bi] {
                var ar = AdRange()
                ar.startMs = prefixMs[b.start]
                ar.endMs = prefixMs[b.end] + segs[b.end].durMs
                ar.segCount = b.end - b.start + 1
                ar.confidence = conf[bi]
                ar.reason = reason[bi]
                r.ads.append(ar)
                continue
            }
            for i in b.start...b.end {
                out.append(contentsOf: segs[i].tags)
                out.append(segs[i].uri)
            }
        }
        out.append(contentsOf: tail)

        r.text = out.joined(separator: "\n")
        r.removedSegments = removedSegs
        r.removedMs = removedMs
        r.changed = true
        return r
    }

    // MARK: - 判定辅助

    /// R1：块内任一标签行是「非 `#EXT` 注释」且匹配广告注入标记
    private static func blockHasMarker(_ segs: [SegEntry], _ b: Block) -> Bool {
        for i in b.start...b.end {
            for raw in segs[i].tags {
                let t = raw.trimmingCharacters(in: .whitespaces)
                if t.count < 2 || !t.hasPrefix("#") { continue }
                if t.hasPrefix("#EXT") { continue } // 标准标签，不是注释
                if t.range(of: adMarkPattern, options: [.regularExpression, .caseInsensitive]) != nil {
                    return true
                }
            }
        }
        return false
    }

    /// R2：块内任一分片地址命中广告路径关键字
    private static func blockHasAdPath(_ segs: [SegEntry], _ b: Block) -> Bool {
        for i in b.start...b.end {
            let u = segs[i].absUri.lowercased()
            if adPathKeys.contains(where: { u.contains($0) }) { return true }
        }
        return false
    }

    /// R3：块内标签含标准广告 cue / SCTE-35 / DATERANGE
    private static func blockHasCue(_ segs: [SegEntry], _ b: Block) -> Bool {
        let keys = ["#EXT-X-CUE-OUT", "#EXT-X-CUE-IN", "#EXT-X-SCTE35", "#EXT-X-DATERANGE", "#EXT-X-ASSET"]
        for i in b.start...b.end {
            for t in segs[i].tags where keys.contains(where: { t.contains($0) }) {
                return true
            }
        }
        return false
    }

    /// 块的 URI 序列指纹（用于「同素材重复」判定）
    private static func blockKey(_ segs: [SegEntry], _ b: Block) -> String {
        var s = ""
        for i in b.start...b.end {
            s += segs[i].absUri
            s += "|"
        }
        return s
    }

    // MARK: - URI 工具

    /// 把相对 / 根相对 / 协议相对地址解析为绝对地址
    static func resolveUri(_ uri: String, base: String) -> String {
        if uri.hasPrefix("http://") || uri.hasPrefix("https://") { return uri }
        guard !base.isEmpty else { return uri }
        if uri.hasPrefix("//") {
            if let i = base.range(of: "://") {
                return String(base[base.startIndex..<i.lowerBound]) + ":" + uri
            }
            return "https:" + uri
        }
        guard let schemeRange = base.range(of: "://") else { return uri }
        if uri.hasPrefix("/") {
            let afterScheme = schemeRange.upperBound
            if let hostEnd = base[afterScheme...].firstIndex(of: "/") {
                return String(base[base.startIndex..<hostEnd]) + uri
            }
            return base + uri
        }
        let clean = base.firstIndex(of: "?").map { String(base[base.startIndex..<$0]) } ?? base
        guard let slash = clean.lastIndex(of: "/") else { return uri }
        return String(clean[clean.startIndex...slash]) + uri
    }

    /// 取绝对地址的目录（含末尾 `/`），用于「目录突变」判定
    static func dirOf(_ absUri: String) -> String {
        let clean = absUri.firstIndex(of: "?").map { String(absUri[absUri.startIndex..<$0]) } ?? absUri
        guard let slash = clean.lastIndex(of: "/") else { return "" }
        return String(clean[clean.startIndex...slash])
    }

    /// 取标签块里最后一条 `#EXTINF` 的时长（ms）
    static func lastExtinfMs(_ tags: [String]) -> Int {
        for raw in tags.reversed() {
            let t = raw.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("#EXTINF:") else { continue }
            var v = String(t.dropFirst(8)).trimmingCharacters(in: .whitespaces)
            if let c = v.firstIndex(of: ",") { v = String(v[v.startIndex..<c]).trimmingCharacters(in: .whitespaces) }
            guard let f = Double(v) else { return 0 }
            return Int((f * 1000).rounded())
        }
        return 0
    }

    /// 取主清单里码率最高的变体 URI（运行时兜底需要它才能拿到 media 清单）。取不到返回空串。
    static func firstVariant(_ text: String) -> String {
        var best = ""
        var bestBw = -1
        var cur = -1
        for raw in text.components(separatedBy: "\n") {
            let s = raw.trimmingCharacters(in: .whitespaces)
            if s.hasPrefix("#EXT-X-STREAM-INF") {
                cur = intValue(of: "BANDWIDTH=(\\d+)", in: s) ?? 0
            } else if !s.isEmpty, !s.hasPrefix("#"), cur >= 0 {
                if cur > bestBw {
                    bestBw = cur
                    best = s
                }
                cur = -1
            }
        }
        return best
    }

    private static func intValue(of pattern: String, in text: String) -> Int? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges > 1 else {
            return nil
        }
        return Int(ns.substring(with: m.range(at: 1)))
    }

    /// 该地址是否像 HLS 清单（仅按扩展名粗判，供调用方决定要不要走代理）
    static func looksHls(_ url: String) -> Bool {
        let u = url.lowercased()
        let clean = u.firstIndex(of: "?").map { String(u[u.startIndex..<$0]) } ?? u
        return clean.contains(".m3u8") || clean.contains("/hls/") || clean.contains("m3u")
    }
}
