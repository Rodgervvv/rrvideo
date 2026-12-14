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
cp "$ROOT/RRVideo/Core/TitleKey.swift" "$OUT/TitleKey.swift"
cp "$ROOT/RRVideo/Core/Discovery/DoubanBridge.swift" "$OUT/DoubanBridge.swift"
cp "$HERE/main.swift" "$OUT/main.swift"

# 直接使用 App 的分类映射，避免探针替身与真实题材归一规则不一致。
cp "$ROOT/RRVideo/Core/Discovery/CatalogTaxonomy.swift" "$OUT/CatalogTaxonomy.swift"

xcrun -sdk macosx swiftc -O "$OUT"/*.swift -o "$OUT/probe"
"$OUT/probe" --fixture "$HERE/fixture/home-rows.json"
