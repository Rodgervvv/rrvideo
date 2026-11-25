import Foundation

/// 分类页顶部「二级筛选器」的维度装配。
///
/// 原则（2026-11-26 用户定稿）：**先源数据、再兜底**。
///   1. 「类型」= 源分类表里该一级分类的子分类（type_pid 指过来那批），这是源自己的结构；
///   2. 其它维度直接吃源站 `ac=list&t=<id>` 返回的 `filters`（年代/地区/语言/字母/剧情…），键名沿用源；
///   3. 源没给的，才按平台惯例补：CMS 补「排序 / 年份 / 地区」，Emby 补「排序 / 方向 / 观看」。
///
/// 与鸿蒙 `HomeView.pickTopClass` 的差别只有一处：那边是「本地合成优先、源 filters 只补缺」，
/// 这里反过来 —— 源真给了年代/地区就用源的值，避免合成列表里出现该源根本没有的选项。
enum CategoryFilters {

    static func build(typeID: String,
                      classes: [TypeClass],
                      kind: SiteKind,
                      source: [FilterGroup],
                      now: Date = Date()) -> [FilterGroup] {
        var output: [FilterGroup] = []
        var seenKeys = Set<String>()

        func append(_ group: FilterGroup) {
            let key = group.key
            guard !key.isEmpty, !group.values.isEmpty, !seenKeys.contains(key) else { return }
            seenKeys.insert(key)
            output.append(group)
        }

        // 1) 类型：源分类表里的子分类（≥2 个才有意义，1 个等于没得选）
        let children = ClassTree.children(of: typeID, in: classes)
        if children.count >= 2 {
            append(FilterGroup(key: "t", name: "类型",
                               values: children.map { FilterValue(v: $0.typeId, n: $0.typeName) }))
        }

        // 2) 源提供的维度。`class` 是 Apple CMS 对「类型」的键名，统一改叫 t 走 curTid 通道。
        var sourceGroups: [FilterGroup] = []
        for group in source {
            let mappedKey = normalizeKey(group.key)
            let name = mappedKey == "t" ? "类型" : (mappedKey == "by" ? "排序" : group.name)
            sourceGroups.append(FilterGroup(key: mappedKey, name: name.isEmpty ? mappedKey : name,
                                            values: dedupe(group.values)))
        }

        // 类型之后紧跟排序：这是分类页最常改的两个维度，不该被埋在源的长列表末尾
        if let fromSource = sourceGroups.first(where: { $0.key == "by" }) {
            append(fromSource)
        } else {
            append(sortGroup(kind: kind))
        }
        for group in sourceGroups where group.key != "by" {
            append(group)
        }

        // 3) 兜底：源没给才补
        if kind == .emby {
            append(FilterGroup(key: "dir", name: "方向", values: [
                FilterValue(v: "desc", n: "降序"),
                FilterValue(v: "asc", n: "升序")
            ]))
            append(FilterGroup(key: "watched", name: "观看", values: [
                FilterValue(v: "unplayed", n: "未看"),
                FilterValue(v: "played", n: "已看")
            ]))
        } else {
            append(yearGroup(now: now))
            append(FilterGroup(key: "area", name: "地区", values: [
                FilterValue(v: "大陆", n: "大陆"),
                FilterValue(v: "香港", n: "中国香港"),
                FilterValue(v: "台湾", n: "中国台湾"),
                FilterValue(v: "美国", n: "美国"),
                FilterValue(v: "韩国", n: "韩国"),
                FilterValue(v: "日本", n: "日本"),
                FilterValue(v: "泰国", n: "泰国"),
                FilterValue(v: "英国", n: "英国"),
                FilterValue(v: "法国", n: "法国"),
                FilterValue(v: "其他", n: "其他")
            ]))
        }

        return output
    }

    /// 排序：Emby 用它的 SortBy 短名，CMS 用 Apple CMS 标准参数
    private static func sortGroup(kind: SiteKind) -> FilterGroup {
        if kind == .emby {
            return FilterGroup(key: "by", name: "排序", values: [
                FilterValue(v: "date", n: "最近添加"),
                FilterValue(v: "premiere", n: "发行时间"),
                FilterValue(v: "rating", n: "评分"),
                FilterValue(v: "name", n: "名称"),
                FilterValue(v: "random", n: "随机")
            ])
        }
        return FilterGroup(key: "by", name: "排序", values: [
            FilterValue(v: "time", n: "最新"),
            FilterValue(v: "hits", n: "最热"),
            FilterValue(v: "score", n: "评分")
        ])
    }

    /// 源筛选键名归一：各 CMS 模板的叫法不一样，但语义就那几类。
    private static func normalizeKey(_ raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespaces).lowercased() {
        case "class", "type", "tid", "t": return "t"
        case "by", "order", "orderby", "sort": return "by"
        default: return raw
        }
    }

    private static func dedupe(_ values: [FilterValue]) -> [FilterValue] {
        var seen = Set<String>()
        return values.filter { !$0.v.isEmpty || !$0.n.isEmpty ? seen.insert($0.v + "|" + $0.n).inserted : false }
    }

    private static func yearGroup(now: Date) -> FilterGroup {
        let current = Calendar(identifier: .gregorian).component(.year, from: now)
        let years = (0..<12).map { FilterValue(v: "\(current - $0)", n: "\(current - $0)") }
        return FilterGroup(key: "year", name: "年份", values: years)
    }
}
