#!/bin/bash
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

# ★Core 文件必须和 App target 里编的是同一份源码；新增 Core 文件要加进这个列表，
#   漏加的表现是「找不到类型」，不是探针本身的错。
swiftc -parse-as-library -O \
  "$ROOT/RRVideo/Core/Models.swift" \
  "$ROOT/RRVideo/Core/TextUtils.swift" \
  "$ROOT/RRVideo/Core/NetworkClient.swift" \
  "$HERE/main.swift" \
  -o "$OUT/probe"

"$OUT/probe"
