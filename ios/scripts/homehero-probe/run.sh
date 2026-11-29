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
cp "$HERE/main.swift" "$OUT/main.swift"

xcrun -sdk macosx swiftc -O "$OUT"/*.swift -o "$OUT/probe"
"$OUT/probe"
