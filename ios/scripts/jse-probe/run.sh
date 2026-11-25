#!/bin/bash
# QuickJS 宿主桥验收（不依赖真机 / 模拟器）。
#
# 验的是 C 层最容易出错的三件事：host.js 能否完成初始化、事件泵能否排空、
# 失败与超时是否被包装成结构化 JSON（Swift 侧直接 JSONSerialization 解）。
#
# 用法：bash ios/scripts/jse-probe/run.sh
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

clang -O1 \
  -I "$ROOT/ThirdParty/quickjs" \
  -I "$ROOT/RRVideo/Core/JSEngine" \
  -include "$ROOT/ThirdParty/quickjs/quickjs_config.h" \
  "$ROOT/ThirdParty/quickjs/quickjs.c" \
  "$ROOT/ThirdParty/quickjs/cutils.c" \
  "$ROOT/ThirdParty/quickjs/libregexp.c" \
  "$ROOT/ThirdParty/quickjs/libunicode.c" \
  "$ROOT/ThirdParty/quickjs/libbf.c" \
  "$ROOT/RRVideo/Core/JSEngine/rr_qjs.c" \
  "$HERE/main.c" \
  -lm -o "$OUT/probe" 2>/dev/null

# 程序按相对路径读 js/host.js，所以切到资源目录再跑
cd "$ROOT/RRVideo/Resources"
"$OUT/probe"
