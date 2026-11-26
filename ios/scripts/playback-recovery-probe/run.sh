#!/bin/bash
# 播放恢复策略的离线回归：不依赖模拟器/真机。
# 覆盖原地重试上限、换线路上限、无线路可换、0 次配置。
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

cp "$ROOT/RRVideo/Core/PlaybackRecoveryPolicy.swift" "$OUT/"
cp "$HERE/main.swift" "$OUT/"

xcrun -sdk macosx swiftc -O "$OUT"/*.swift -o "$OUT/probe"
"$OUT/probe" "$@"
