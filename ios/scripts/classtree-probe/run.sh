#!/bin/bash
# 媒体类型 / 二级筛选器的离线回归。
#
# 直接拿 App 里那份 Core 源码编成 macOS 可执行文件跑断言：不依赖模拟器、不需要签名。
# 覆盖两件「错了会静默错」的事：
#   1. 扁平 class 表恢复两级结构（源不吐 type_pid 时，首页媒体类型与分类页的「类型」维度全靠它）；
#   2. 分类页筛选维度的装配顺序（类型 / 排序 / 源维度 / 兜底年份地区）。
#
# 用法：bash ios/scripts/classtree-probe/run.sh
# 退出码 0 = 全部通过。
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

# ClassTree / CategoryFilters 特意只 import Foundation，就是为了能这样跑
for f in Models.swift ClassTree.swift CategoryFilters.swift; do
  cp "$ROOT/RRVideo/Core/$f" "$OUT/$f"
done
cp "$HERE/main.swift" "$OUT/main.swift"

xcrun -sdk macosx swiftc -O "$OUT"/*.swift -o "$OUT/probe"
"$OUT/probe" "$@"
