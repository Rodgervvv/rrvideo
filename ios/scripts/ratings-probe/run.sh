#!/bin/bash
# 多平台评分链路（IMDb / 烂番茄 / TVmaze）的离线回归。
#
# 直接拿 App 里那份 Core 源码编成 macOS 可执行文件跑断言：
# 不依赖模拟器（本机 Xcode 27 没有 Simulator.app），也不需要签名。
#
# 用法：
#   bash ios/scripts/ratings-probe/run.sh          # 只跑离线断言
#   bash ios/scripts/ratings-probe/run.sh --live   # 额外打一次真实接口
# 退出码 0 = 全部通过。
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

# Core 层这些文件都只 import Foundation —— 拿它们编 macOS 可执行文件不用动 UIKit/SwiftUI
# （RLog 只 import os，macOS 上同样可用，少了它 MetaService 编不过）
for f in Models.swift TextUtils.swift TitleMeta.swift TitleKey.swift MetaCache.swift RLog.swift \
         MetaService.swift TvmazeApi.swift RatingsApi.swift; do
  cp "$ROOT/RRVideo/Core/$f" "$OUT/$f"
done
cp "$HERE/main.swift" "$OUT/main.swift"

# ★探针只用到 Movie/Site 段；AppSettings 现在引用 Discovery 层的 TasteProfile（首页 v2）。
#   在编译前把这段裁掉，避免为一份数据模型把整套目录层拖进来。
python3 - "$OUT/Models.swift" <<'PYFIX'
import sys
path = sys.argv[1]
text = open(path).read()
start = text.index("struct AppSettings: Codable, Hashable, Sendable {")
end = text.index("struct PlaybackRequest: Identifiable, Sendable {")
open(path, "w").write(text[:start] + text[end:])
PYFIX


xcrun -sdk macosx swiftc -O "$OUT"/*.swift -o "$OUT/probe"
"$OUT/probe" "$@"
