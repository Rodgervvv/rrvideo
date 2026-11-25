import Foundation

// 媒体类型（源分类表）与分类页筛选器的离线回归。
//
// 这两块错了**不会崩**，只会静默地：
//   - 首页把源的分类结构揉碎（该显示「连续剧」却显示成一堆「更多」）；
//   - 分类页少了「类型」维度，或者把源没有的年代/地区塞给源，点了全是空列表。
// 所以关键边界必须锁死。

var failures = 0
func check(_ name: String, _ passed: Bool, _ detail: String = "") {
    if passed {
        print("  ✅ \(name)")
    } else {
        failures += 1
        print("  ❌ \(name)\(detail.isEmpty ? "" : " — \(detail)")")
    }
}

func cls(_ id: String, _ name: String, _ pid: String = "") -> TypeClass {
    TypeClass(typeId: id, typeName: name, typePid: pid)
}

func names(_ list: [TypeClass]) -> [String] { list.map(\.typeName) }

// MARK: - 扁平表 → 两级结构

print("== 扁平表恢复两级（无尽源形态）==")
// 苹果 CMS 惯例：一级大类在最前面且连续，子分类按名字关键词归属
let flatSource = [
    cls("1", "电影"), cls("2", "连续剧"), cls("3", "综艺"), cls("4", "动漫"),
    cls("5", "体育"),
    cls("6", "动作片"), cls("7", "喜剧片"), cls("8", "科幻片"),
    cls("9", "国产剧"), cls("10", "欧美剧"),
    cls("11", "大陆综艺"), cls("12", "国产动漫"),
    cls("13", "纪录片"), cls("14", "预告片"), cls("15", "两性课堂")
]
var flat = flatSource
let assigned = ClassTree.inferFlatHierarchy(&flat)
check("推断出的子分类数量", assigned == 8, "\(assigned)")
check("一级块保留 0", flat[0].typePid == "0", flat[0].typePid)
check("体育提升为一级", flat[4].typePid == "0", flat[4].typePid)
check("动作片归电影", flat[5].typePid == "1", flat[5].typePid)
check("喜剧片归电影", flat[6].typePid == "1", flat[6].typePid)
check("国产剧归连续剧", flat[8].typePid == "2", flat[8].typePid)
check("欧美剧归连续剧", flat[9].typePid == "2", flat[9].typePid)
check("大陆综艺归综艺", flat[10].typePid == "3", flat[10].typePid)
check("国产动漫归动漫", flat[11].typePid == "4", flat[11].typePid)
check("纪录片按「片」关键词归电影（与鸿蒙同策略）", flat[12].typePid == "1", flat[12].typePid)
check("预告片提升为一级", flat[13].typePid == "0", flat[13].typePid)
check("两性课堂提升为一级", flat[14].typePid == "0", flat[14].typePid)

let top = ClassTree.topLevel(flat)
check("一级分类列表", names(top) == ["电影", "连续剧", "综艺", "动漫", "体育", "预告片", "两性课堂"],
      "\(names(top))")
check("电影的子分类", names(ClassTree.children(of: "1", in: flat)) == ["动作片", "喜剧片", "科幻片", "纪录片"],
      "\(names(ClassTree.children(of: "1", in: flat)))")

print("== 不误伤真平铺源 ==")
let plain = [cls("1", "动作片"), cls("2", "喜剧片"), cls("3", "战争片")]
var plainCopy = plain
check("开头没有连续一级名 → 不改", ClassTree.inferFlatHierarchy(&plainCopy) == 0)
check("平铺表原样返回一级", names(ClassTree.topLevel(plainCopy)) == ["动作片", "喜剧片", "战争片"])

print("== 源已给 type_pid 时一律尊重 ==")
let hierarchical = [
    cls("1", "电影", "0"), cls("2", "连续剧", "0"),
    cls("6", "动作片", "1"), cls("7", "国产剧", "2")
]
var hierarchyCopy = hierarchical
check("不缺 pid → 不推断", ClassTree.inferFlatHierarchy(&hierarchyCopy) == 0)
check("一级分类只取 pid=0", names(ClassTree.topLevel(hierarchyCopy)) == ["电影", "连续剧"],
      "\(names(ClassTree.topLevel(hierarchyCopy)))")
check("子分类按 pid 取", names(ClassTree.children(of: "1", in: hierarchyCopy)) == ["动作片"],
      "\(names(ClassTree.children(of: "1", in: hierarchyCopy)))")

print("== 部分缺 pid：只补缺的 ==")
let partial = [cls("1", "电影", "0"), cls("2", "连续剧", "0"),
               cls("6", "动作片"), cls("7", "国产剧")]
var partialCopy = partial
check("补了 2 条", ClassTree.inferFlatHierarchy(&partialCopy) == 2)
check("动作片归电影", partialCopy[2].typePid == "1", partialCopy[2].typePid)
check("国产剧归连续剧", partialCopy[3].typePid == "2", partialCopy[3].typePid)

print("== 推荐类别名不进媒体类型 ==")
let withRecommend = [cls("1", "推荐", "0"), cls("2", "精选", "0"),
                     cls("3", "电影", "0"), cls("4", "动作片", "3")]
check("剔除推荐/精选", names(ClassTree.topLevel(withRecommend)) == ["电影"],
      "\(names(ClassTree.topLevel(withRecommend)))")

// MARK: - 分类页筛选器

print("== 分类页筛选器（CMS）==")
let cmsClasses = [cls("1", "电影", "0"), cls("2", "连续剧", "0"),
                  cls("6", "动作片", "1"), cls("7", "喜剧片", "1"), cls("8", "爱情片", "1"),
                  cls("9", "国产剧", "2")]
let cmsGroups = CategoryFilters.build(typeID: "1", classes: cmsClasses, kind: .cmsJSON, source: [])
check("维度顺序", cmsGroups.map(\.key) == ["t", "by", "year", "area"], "\(cmsGroups.map(\.key))")
check("类型来自子分类", names2(cmsGroups.first?.values) == ["动作片", "喜剧片", "爱情片"],
      "\(names2(cmsGroups.first?.values))")
check("排序有最新/最热/评分", names2(cmsGroups[1].values) == ["最新", "最热", "评分"])
check("年份 12 档", cmsGroups[2].values.count == 12, "\(cmsGroups[2].values.count)")
check("地区含中国香港", cmsGroups[3].values.contains { $0.n == "中国香港" })

print("== 子分类只有 1 个时不生成类型维度 ==")
let singleChild = CategoryFilters.build(typeID: "2", classes: cmsClasses, kind: .cmsJSON, source: [])
check("只有 1 个子分类 → 无 t", !singleChild.contains { $0.key == "t" },
      "\(singleChild.map(\.key))")

print("== 源给了维度就用源的 ==")
let sourceFilters = [
    FilterGroup(key: "year", name: "年代", values: [FilterValue(v: "2026", n: "2026"),
                                                   FilterValue(v: "2025", n: "2025")]),
    FilterGroup(key: "class", name: "类型", values: [FilterValue(v: "6", n: "动作片"),
                                                    FilterValue(v: "7", n: "喜剧片")]),
    FilterGroup(key: "lang", name: "语言", values: [FilterValue(v: "国语", n: "国语"),
                                                   FilterValue(v: "粤语", n: "粤语")])
]
let merged = CategoryFilters.build(typeID: "1", classes: cmsClasses, kind: .cmsJSON,
                                   source: sourceFilters)
check("源的年代覆盖兜底（只剩 2 档）",
      merged.first { $0.key == "year" }?.values.count == 2,
      "\(merged.first { $0.key == "year" }?.values.count ?? -1)")
check("年代沿用源的名字", merged.first { $0.key == "year" }?.name == "年代")
check("源的 class 映射为 t 且不重复",
      merged.filter { $0.key == "t" }.count == 1 && merged.first { $0.key == "t" }?.name == "类型")
check("语言维度保留", merged.contains { $0.key == "lang" })
check("排序仍在", merged.contains { $0.key == "by" })

print("== Emby 维度 ==")
let embyGroups = CategoryFilters.build(typeID: "abc", classes: [], kind: .emby,
                                       source: [FilterGroup(key: "genre", name: "类型",
                                                            values: [FilterValue(v: "动作", n: "动作")]),
                                                FilterGroup(key: "rate", name: "分级",
                                                            values: [FilterValue(v: "PG-13", n: "PG-13")])])
check("无年份维度（Emby 忽略年份过滤）", !embyGroups.contains { $0.key == "year" },
      "\(embyGroups.map(\.key))")
check("有排序/方向/观看",
      ["by", "dir", "watched"].allSatisfy { key in embyGroups.contains { $0.key == key } },
      "\(embyGroups.map(\.key))")
check("源的 genre/rate 保留", embyGroups.contains { $0.key == "genre" } && embyGroups.contains { $0.key == "rate" })

print("== 键名归一 ==")
let orderGroups = CategoryFilters.build(typeID: "1", classes: cmsClasses, kind: .cmsJSON,
                                        source: [FilterGroup(key: "order", name: "排序",
                                                             values: [FilterValue(v: "desc", n: "倒序"),
                                                                      FilterValue(v: "asc", n: "正序")])])
check("order 归一到 by", orderGroups.filter { $0.key == "by" }.count == 1,
      "\(orderGroups.map(\.key))")
check("源的排序值优先", orderGroups.first { $0.key == "by" }?.values.count == 2,
      "\(orderGroups.first { $0.key == "by" }?.values.count ?? -1)")

print(failures == 0 ? "\n全部通过" : "\n\(failures) 项失败")
exit(failures == 0 ? 0 : 1)

// MARK: - helpers

func names2(_ values: [FilterValue]?) -> [String] {
    (values ?? []).map(\.n)
}
