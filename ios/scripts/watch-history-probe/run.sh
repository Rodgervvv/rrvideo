#!/bin/bash
# 「已看过」标记（WatchHistoryStore / WatchKey）的离线回归。
#
# 直接拿 App 里那份 Core 源码编成 macOS 可执行文件跑断言：
# 不依赖模拟器、不联网，也不需要签名。
#
# 用法：
#   bash ios/scripts/watch-history-probe/run.sh   # 退出码 0 = 全部通过
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

# 纯 Foundation 源码：
#   TextCJK / CatalogModels（CatalogWork）/ CatalogIdentity（归一标题与形态族）
#   TitleKey（片源站片名去噪，`WatchKey.titleKey` 依赖它）
#   WatchHistory（被验证对象）
cp "$ROOT/RRVideo/Core/Discovery/TextCJK.swift" "$OUT/TextCJK.swift"
cp "$ROOT/RRVideo/Core/Discovery/CatalogModels.swift" "$OUT/CatalogModels.swift"
cp "$ROOT/RRVideo/Core/Discovery/CatalogIdentity.swift" "$OUT/CatalogIdentity.swift"
cp "$ROOT/RRVideo/Core/TitleKey.swift" "$OUT/TitleKey.swift"
cp "$ROOT/RRVideo/Core/Discovery/WatchHistory.swift" "$OUT/WatchHistory.swift"
cp "$HERE/stub.swift" "$OUT/stub.swift"
cp "$HERE/main.swift" "$OUT/main.swift"

xcrun -sdk macosx swiftc -O "$OUT"/*.swift -o "$OUT/probe"
"$OUT/probe"
