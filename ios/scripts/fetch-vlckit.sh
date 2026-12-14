#!/usr/bin/env bash
# 下载并展开 iOS 版 MobileVLCKit（LGPLv2.1）。二进制不入库，构建前执行一次。
#
# 用法：
#   bash scripts/fetch-vlckit.sh
#
# 下载到 Vendor/MobileVLCKit-binary/MobileVLCKit.xcframework。
# 未下载时工程照样能编译：`#if canImport(MobileVLCKit)` 为假，
# VLC 内核退化为空实现，AVPlayer 内核正常工作。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VENDOR="$ROOT/Vendor"
FILE="MobileVLCKit-3.7.5-a213fd11-6de05adc.tar.xz"
URL="https://download.videolan.org/pub/cocoapods/prod/${FILE}"
DEST="$VENDOR/MobileVLCKit-binary"
FRAMEWORK="MobileVLCKit.xcframework"
SIZE_LABEL="~233 MB"

if [ "$#" -gt 0 ]; then
  echo "用法: bash scripts/fetch-vlckit.sh（仅支持 iOS）" >&2
  exit 1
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

if [ ! -d "$DEST/$FRAMEWORK" ]; then
  echo "Unexpected archive layout; expected $DEST/$FRAMEWORK" >&2
  exit 1
fi

echo "Done. Run 'xcodegen generate' in ios/ afterwards."
