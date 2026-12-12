#!/bin/bash
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

# ★新增 Core 文件必须加进这个列表，漏加会「找不到类型」。
swiftc -parse-as-library -O -swift-version 5 \
  "$ROOT/RRVideo/Core/Models.swift" \
  "$ROOT/RRVideo/Core/TextUtils.swift" \
  "$ROOT/RRVideo/Core/SourceScheduler.swift" \
  "$HERE/main.swift" \
  -o "$OUT/probe"

"$OUT/probe"
