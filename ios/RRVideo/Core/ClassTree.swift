import Foundation

/// 源分类表的两级结构恢复 + 顶层分类判定。
///
/// 移植自鸿蒙 `entry/src/main/ets/common/ClassTree.ets`（两边是同一套策略，勿各自演化）。
///
/// 背景：部分 Apple CMS 源的 `ac=list` 只返回扁平 class 数组（完全没有 `type_pid`）。
/// 若直接按扁平表渲染，首页「媒体类型」会堆起几十个平级分类；若按关键词硬归并成固定几类，
/// 又会把源自己的分类结构揉碎（「邵氏电影」被塞进电影、「两性课堂」被塞进更多）。
/// 正确做法是：**先恢复源自身的两级结构，再按一级大类分行**，整个过程只依据源数据。
///
/// 推断只在「表里确实缺 pid」时启用；源给了明确父级的分支一律尊重源数据，绝不改写。
enum ClassTree {

    /// 一级大类名（仅在**开头连续块**内做精确匹配）。
    private static let roots: [String] = [
        "电影", "电影片", "连续剧", "剧集", "电视剧", "电视剧片",
        "综艺", "综艺片", "动漫", "动漫片", "动画", "动画片", "纪录片", "记录片"
    ]

    /// 独立一级标记：名称以此**开头**即提升为一级，避免尾部的独立分类被挂进某个大类。
    private static let marks: [String] = [
        "体育", "赛事", "预告", "斯诺克", "演唱会", "写真", "课堂", "4k",
        "有声", "直播", "热舞", "邵氏", "两性", "知识", "影视", "短剧"
    ]

    /// 与内置「推荐」语义重复的源分类名，不进媒体类型行。
    static let recommendAliases: [String] = [
        "推荐", "精选", "首页", "精选推荐", "热门推荐", "最新推荐"
    ]

    // MARK: - 名字判定

    static func isRootName(_ name: String) -> Bool {
        let text = name.trimmingCharacters(in: .whitespaces).lowercased()
        return roots.contains(text)
    }

    static func isMarkedRoot(_ name: String) -> Bool {
        let text = name.trimmingCharacters(in: .whitespaces).lowercased()
        guard !text.isEmpty else { return false }
        return marks.contains { text.hasPrefix($0) }
    }

    /// 一级大类对应的子项关键词。顺序即优先级：「动漫/动画」必须在「电影/片」之前，
    /// 否则「动画电影」会被判成电影的子项。
    private static func keywords(of rootName: String) -> [String] {
        let name = rootName.trimmingCharacters(in: .whitespaces).lowercased()
        switch name {
        case "动漫", "动漫片", "动画", "动画片":
            return ["动漫", "动画"]
        case "综艺", "综艺片":
            return ["综艺"]
        case "电视剧", "电视剧片", "连续剧", "剧集":
            return ["电视剧", "连续剧", "剧"]
        case "电影", "电影片":
            return ["电影", "片"]
        case "纪录片", "记录片":
            return ["纪录"]
        default:
            return [name]
        }
    }

    static func isRecommendAlias(_ name: String) -> Bool {
        let text = name.trimmingCharacters(in: .whitespaces)
        return recommendAliases.contains(text)
    }

    // MARK: - 结构恢复

    /// 整表是否完全没有父级信息（全为空或 "0"）。
    static func isFlat(_ list: [TypeClass]) -> Bool {
        !list.contains { !$0.typePid.isEmpty && $0.typePid != "0" }
    }

    /// 就地补齐缺失的 `typePid`，把扁平表恢复成两级表。
    ///
    /// - Returns: 被补上父级的条目数量；0 表示未做任何改动。
    @discardableResult
    static func inferFlatHierarchy(_ list: inout [TypeClass]) -> Int {
        guard list.count >= 3 else { return 0 }

        let missing = list.filter { $0.typePid.isEmpty }.count
        guard missing >= 2 else { return 0 }

        // 1) 开头连续块：从 index 0 起连续命中一级名的最长前缀
        var block = 0
        while block < list.count, isRootName(list[block].typeName) {
            block += 1
        }
        guard block >= 2 else { return 0 }   // 不是两级表，保持原样以免误伤真平铺源

        // 2) 关键词 → 一级 typeId（扁平数组，避免 Dictionary 遍历顺序问题）
        var pairs: [(String, String)] = []
        for index in 0..<block {
            let id = list[index].typeId
            for keyword in keywords(of: list[index].typeName) {
                pairs.append((keyword, id))
            }
        }

        var lastPid = list[block - 1].typeId
        var assigned = 0

        for index in 0..<list.count {
            if index < block {
                if list[index].typePid.isEmpty { list[index].typePid = "0" }
                continue
            }
            // 源已给出明确父级：尊重它
            if !list[index].typePid.isEmpty, list[index].typePid != "0" {
                lastPid = list[index].typePid
                continue
            }
            if isMarkedRoot(list[index].typeName) {
                list[index].typePid = "0"
                lastPid = list[index].typeId
                continue
            }
            let name = list[index].typeName.trimmingCharacters(in: .whitespaces).lowercased()
            var pid = pairs.first { !name.isEmpty && name.contains($0.0) }?.1 ?? ""
            if pid.isEmpty { pid = lastPid }   // 关键词不命中：沿用上一个已归属条目的父级
            if !pid.isEmpty {
                list[index].typePid = pid
                lastPid = pid
                assigned += 1
            }
        }
        return assigned
    }

    /// 返回恢复过结构的副本（调用方持有的 `let` 数组也能安全使用；重复调用幂等）。
    static func normalized(_ list: [TypeClass]) -> [TypeClass] {
        var copy = list
        inferFlatHierarchy(&copy)
        return copy
    }

    // MARK: - 查询

    /// 一级分类。有层级就取 `typePid == "0"/空` 的；整表没有层级则平铺全给。
    /// 同时剔除与内置「推荐」语义重复的源分类。
    static func topLevel(_ list: [TypeClass]) -> [TypeClass] {
        let hasHierarchy = list.contains { !$0.typePid.isEmpty && $0.typePid != "0" }
        let source = hasHierarchy
            ? list.filter { $0.typePid.isEmpty || $0.typePid == "0" }
            : list
        return source.filter { !$0.typeName.isEmpty && !isRecommendAlias($0.typeName) }
    }

    /// 某个一级分类下的子分类（顺序沿用源顺序）。
    static func children(of typeID: String, in list: [TypeClass]) -> [TypeClass] {
        guard !typeID.isEmpty else { return [] }
        return list.filter { $0.typePid == typeID && $0.typeId != typeID && !$0.typeName.isEmpty }
    }
}
