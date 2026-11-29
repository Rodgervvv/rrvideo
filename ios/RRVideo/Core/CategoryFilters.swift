import Foundation

/// 分类页顶部「二级筛选器」的维度装配。
///
/// 2026-11-26 六改定稿：**完全由源决定**。
///   1. 「类型」= 源分类表里该一级分类的子分类（type_pid 指过来那批）；
///   2. 其它维度只吃源站 `ac=list&t=<id>` 返回的 `filters`（年代/地区/语言/字母/剧情…），
///      键名与选项值原样沿用；
///   3. 源没给的维度**不再本地合成**（旧版会补排序/年份/地区，导致点进去全是空列表）。
///
/// 显式传入 `source`，不在这里发网络；源筛选器由 `CategoryModel.start` 后台取。
enum CategoryFilters {

    static func build(typeID: String,
                      classes: [TypeClass],
                      source: [FilterGroup]) -> [FilterGroup] {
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

        // 2) 源提供的维度。`class` 是 Apple CMS 对「类型」的键名，统一改叫 t 走 curTid 通道；
        //    `order/sort` 统一叫 by。排序仍紧跟类型，方便用户先改它。
        var sourceGroups: [FilterGroup] = []
        for group in source {
            let mappedKey = normalizeKey(group.key)
            let name = mappedKey == "t" ? "类型" : (mappedKey == "by" ? "排序" : group.name)
            sourceGroups.append(FilterGroup(key: mappedKey, name: name.isEmpty ? mappedKey : name,
                                            values: dedupe(group.values)))
        }
        if let by = sourceGroups.first(where: { $0.key == "by" }) { append(by) }
        for group in sourceGroups where group.key != "by" { append(group) }

        return output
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
}
