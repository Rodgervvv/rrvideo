#!/bin/bash
# RR影视 HarmonyOS 一键构建脚本（macOS/Linux）
#
# 工具链：DevEco Studio 26.0.0 自带的 hvigor 6.26.8 + HarmonyOS 26.0.0 SDK (API 26)
# 说明：SDK 与 hvigor 均由 DevEco Studio 提供，无需单独下载。
#
# 用法：bash harmony-archive/docs/scripts/build.sh            # 构建 unsigned HAP
#       bash harmony-archive/docs/scripts/build.sh --install    # 构建后尝试 hdc 安装（需已完成自动签名）
set -e

# ★鸿蒙工程已归档到 harmony-archive/（2026-12-12）：entry/ 与 build-profile.json5 都在归档目录根
PROJ_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DEVECO_APP="${DEVECO_APP:-/Applications/DevEco-Studio.app}"
HVIGORW="$DEVECO_APP/Contents/tools/hvigor/bin/hvigorw.js"
NODE_BIN="$DEVECO_APP/Contents/tools/node/bin/node"
OUT="$PROJ_DIR/entry/build/default/outputs/default"
HDC="${HDC:-$DEVECO_APP/Contents/sdk/default/openharmony/toolchains/hdc}"
[ -x "$HDC" ] || HDC="$(command -v hdc || true)"

export DEVECO_SDK_HOME="$DEVECO_APP/Contents/sdk"
export NODE_HOME="$DEVECO_APP/Contents/tools/node"

cd "$PROJ_DIR"

echo "==> [1/2] hvigor assembleHap (HarmonyOS 26)"
"$NODE_BIN" "$HVIGORW" assembleHap --mode module -p product=default -p buildMode=debug --no-daemon

UNSIGNED_HAP="$(find "$OUT" -name "*.hap" | head -1)"
echo "==> HAP: $UNSIGNED_HAP"

if [ "${1:-}" = "--install" ]; then
  echo "==> [2/2] hdc install"
  "$HDC" install -r "$UNSIGNED_HAP"
fi
