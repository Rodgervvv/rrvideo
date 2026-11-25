#!/bin/bash
# AdFilter 规则回归验证。
#
# 直接拿 App 里那份 `RRVideo/Core/AdFilter.swift` 编成 macOS 可执行文件跑断言，
# 不依赖模拟器（本机 simctl 设备列表可能是空的），也不需要签名。
#
# 用法：bash ios/scripts/adfilter-probe/run.sh
# 退出码 0 = 全部通过。
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

cp "$ROOT/RRVideo/Core/AdFilter.swift" "$OUT/AdFilter.swift"
cp "$HERE/main.swift" "$OUT/main.swift"

xcrun -sdk macosx swiftc -O "$OUT/AdFilter.swift" "$OUT/main.swift" -o "$OUT/probe"
"$OUT/probe"
