#!/usr/bin/env bash
# 下载并展开 VLCKit（LGPLv2.1）。二进制不入库，构建前执行一次。
#
# 用法：
#   bash scripts/fetch-vlckit.sh        # iOS 版 MobileVLCKit（~233 MB）
#   bash scripts/fetch-vlckit.sh --mac  # macOS 版 VLCKit（~88 MB）
#
# 两个版本是**不同的二进制**，不能互相替代：
#   iOS  → Vendor/MobileVLCKit-binary/MobileVLCKit.xcframework（TARGET_OS_IPHONE）
#   macOS→ Vendor/VLCKit-binary/VLCKit.xcframework（TARGET_OS_OSX）
# 未下载时工程照样能编译：`#if canImport(MobileVLCKit)` / `canImport(VLCKit)`
# 为假，VLC 内核退化为空实现，AVPlayer 内核正常工作。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VENDOR="$ROOT/Vendor"

if [ "${1:-}" = "--mac" ]; then
  # macOS 版的 VLCKit 与 iOS 的 MobileVLCKit 是两个独立构建。
  # 官方目录里 macOS 最高是 3.7.3（iOS 已有 3.7.5），两者大版本相同，
  # 我们在用的 API（statistics / audioTrackNames / drawable）均为 3.x 稳定面，
  # 但升级 VLCKit 时仍要回归一次 VLCBridge 的轨道与码率取值。
  FILE="VLCKit-3.7.3-319ed2c0-79128878.tar.xz"
  URL="https://download.videolan.org/pub/cocoapods/prod/${FILE}"
  DEST="$VENDOR/VLCKit-binary"
  FRAMEWORK="VLCKit.xcframework"
  SIZE_LABEL="~88 MB"
else
  FILE="MobileVLCKit-3.7.5-a213fd11-6de05adc.tar.xz"
  URL="https://download.videolan.org/pub/cocoapods/prod/${FILE}"
  DEST="$VENDOR/MobileVLCKit-binary"
  FRAMEWORK="MobileVLCKit.xcframework"
  SIZE_LABEL="~233 MB"
fi

mkdir -p "$DEST"

if [ -d "$DEST/$FRAMEWORK" ]; then
  echo "$FRAMEWORK already present in $DEST."
  exit 0
fi

echo "Downloading ${FILE} (${SIZE_LABEL})..."
if [ -n "${HTTPS_PROXY:-}" ]; then
  echo "Using proxy: ${HTTPS_PROXY}"
  curl -L --fail -x "$HTTPS_PROXY" -o "$DEST/$FILE" "$URL"
else
  curl -L --fail -o "$DEST/$FILE" "$URL"
fi

echo "Extracting..."
tar -xf "$DEST/$FILE" -C "$DEST"
rm -f "$DEST/$FILE"

# macOS 的官方包多套了一层 "VLCKit - binary package/" 目录（iOS 包没有）。
# 若发现这层包装，把内容物挪到 DEST 根下，保持 Vendor/<x>=binary/<Framework> 的统一布局。
if [ ! -d "$DEST/$FRAMEWORK" ]; then
  for nested in "$DEST"/*/"$FRAMEWORK"; do
    if [ -d "$nested" ]; then
      echo "Flattening nested package layout..."
      parent="$(dirname "$nested")"
      mv "$parent"/* "$DEST"/
      rmdir "$parent"
      break
    fi
  done
fi

if [ ! -d "$DEST/$FRAMEWORK" ]; then
  echo "Unexpected archive layout; expected $DEST/$FRAMEWORK" >&2
  exit 1
fi

echo "Done. Run 'xcodegen generate' in ios/ afterwards."
