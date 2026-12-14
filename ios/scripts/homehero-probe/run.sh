#!/bin/bash
# 首页横幅选片策略（系列去重 / 打分 / 类型限量 / 轮转）的离线回归。
# 直接拿 App 里那份 Core 源码编成 macOS 可执行文件跑断言，不需要模拟器与签名。
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

cp "$ROOT/RRVideo/Core/Models.swift" "$OUT/Models.swift"
cp "$ROOT/RRVideo/Core/HomeHeroPicker.swift" "$OUT/HomeHeroPicker.swift"
cp "$ROOT/RRVideo/Core/TitleKey.swift" "$OUT/TitleKey.swift"
cp "$HERE/main.swift" "$OUT/main.swift"

# 探针只测 `HomeHeroPicker` 的纯逻辑（Movie + HeroRating），不读设置/快照。
# `AppSnapshot` 现在引用 Discovery 层的 WatchlistItem / PlaylistBookmark（任何 App 文件都不应该
# 为了探针去改业务模型），所以拷进来的 Models.swift 只保留 Movie 相关段落。
python3 - "$OUT/Models.swift" <<'PYFIX'
import sys
path = sys.argv[1]
text = open(path).read()
start = text.index("struct AppSettings: Codable, Hashable, Sendable {")
end = text.index("struct PlaybackRequest: Identifiable, Sendable {")
# 去掉 AppSettings 与 AppSnapshot（引用了 Discovery 层），保留 PlaybackRequest 之后。
text = text[:start] + text[end:]
open(path, "w").write(text)
PYFIX

xcrun -sdk macosx swiftc -O "$OUT"/*.swift -o "$OUT/probe"
"$OUT/probe"
