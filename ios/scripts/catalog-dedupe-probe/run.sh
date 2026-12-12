#!/bin/bash
# 跨源去重（CatalogIdentity）的离线回归。
#
# 直接拿 App 里那份 Core 源码编成 macOS 可执行文件跑断言：
# 不依赖模拟器、不联网，也不需要签名。
#
# 用法：
#   bash ios/scripts/catalog-dedupe-probe/run.sh   # 退出码 0 = 全部通过
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

# 去重只需要这几份纯 Foundation 源码：
#   TextCJK（CJK 判断）/ CatalogModels（CatalogWork）/ CatalogMerger（合并与字段择优）
#   CatalogIdentity（被验证对象）
cp "$ROOT/RRVideo/Core/Discovery/TextCJK.swift" "$OUT/TextCJK.swift"
cp "$ROOT/RRVideo/Core/Discovery/CatalogModels.swift" "$OUT/CatalogModels.swift"
cp "$ROOT/RRVideo/Core/Discovery/CatalogMerger.swift" "$OUT/CatalogMerger.swift"
cp "$ROOT/RRVideo/Core/Discovery/CatalogIdentity.swift" "$OUT/CatalogIdentity.swift"
cp "$ROOT/RRVideo/Core/Discovery/DoubanBridge.swift" "$OUT/DoubanBridge.swift"
cp "$HERE/main.swift" "$OUT/main.swift"

# `TitleMeta` / `HTMLText` / `Movie` 都只为 `CatalogMerger` 的同名判断服务：
# 这里只保留合并器真正用到的 `TitleMeta.normalized`，避免把 Models.swift 整份拖进来。
cat > "$OUT/TitleMeta.swift" <<'STUB'
import Foundation

enum TitleMeta {
    /// 与 App 里同名方法保持一致（去括号补充信息 / 季集标记 / 年份 / 标点）。
    static func normalized(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        text = text.replacingOccurrences(of: "（", with: "(").replacingOccurrences(of: "）", with: ")")
        text = text.replacingOccurrences(of: "【", with: "[").replacingOccurrences(of: "】", with: "]")
        let patterns = [
            #"[\(\[][^\)\]]*[\)\]]"#,
            #"第[一二三四五六七八九十百0-9]+季"#,
            #"第[一二三四五六七八九十百0-9]+部"#,
            #"全[0-9]+集"#,
            #"共[0-9]+集"#,
            #"(?:19|20)\d{2}"#
        ]
        for pattern in patterns {
            text = text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        let lowered = text.lowercased()
        let kept = lowered.unicodeScalars.filter { scalar in
            CharacterSet.alphanumerics.contains(scalar) || (0x4E00...0x9FFF).contains(scalar.value)
        }
        return String(String.UnicodeScalarView(kept))
    }
}
STUB

# CatalogMerger 依赖当日分类表（`CatalogTaxonomy.normalizeGenre`）：这里只保留
# 归一化需要的几个函数，避免把整份分类表 + TMDB 映射一起拖进来。
cat > "$OUT/CatalogTaxonomyStub.swift" <<'STUB'
import Foundation

enum CatalogTaxonomy {
    static func normalizeGenre(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch text.lowercased() {
        case "drama": return "剧情"
        case "comedy": return "喜剧"
        case "action": return "动作"
        case "crime": return "犯罪"
        case "animation": return "动画"
        case "documentary": return "纪录"
        default: return text
        }
    }
}
STUB

xcrun -sdk macosx swiftc -O "$OUT"/*.swift -o "$OUT/probe"
"$OUT/probe" --fixture "$HERE/fixture/home-rows.json"
