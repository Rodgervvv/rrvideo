#!/bin/bash
# 系列聚合（多季合并）的离线回归。
#
# 直接拿 App 里那份 Core 源码编成 macOS 可执行文件跑断言：不依赖模拟器、不需要签名。
# 覆盖的都是「错了会静默错并」的地方 —— 季号归一、基名剥离、保守闸门、同源去重。
#
# 用法：bash ios/scripts/series-probe/run.sh
# 退出码 0 = 全部通过。
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

# 这几个文件都只 import Foundation（TitleKey / SeriesMerge 特意不碰 SwiftUI，就是为了能这样跑）
for f in Models.swift TextUtils.swift TitleMeta.swift TitleKey.swift SeriesMerge.swift SeriesSeasons.swift; do
  cp "$ROOT/RRVideo/Core/$f" "$OUT/$f"
done
cp "$HERE/main.swift" "$OUT/main.swift"

xcrun -sdk macosx swiftc -O "$OUT"/*.swift -o "$OUT/probe"
"$OUT/probe" "$@"
