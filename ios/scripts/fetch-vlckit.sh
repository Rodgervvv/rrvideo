#!/usr/bin/env bash
# 下载并展开 MobileVLCKit（LGPLv2.1）。二进制不入库，构建前执行一次。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VENDOR="$ROOT/Vendor"
FILE="MobileVLCKit-3.7.5-a213fd11-6de05adc.tar.xz"
URL="https://download.videolan.org/pub/cocoapods/prod/${FILE}"

mkdir -p "$VENDOR"

if [ -d "$VENDOR/MobileVLCKit.xcframework" ]; then
  echo "MobileVLCKit.xcframework already present."
  exit 0
fi

echo "Downloading ${FILE} (~233 MB)..."
if [ -n "${HTTPS_PROXY:-}" ]; then
  echo "Using proxy: ${HTTPS_PROXY}"
  curl -L --fail -x "$HTTPS_PROXY" -o "$VENDOR/$FILE" "$URL"
else
  curl -L --fail -o "$VENDOR/$FILE" "$URL"
fi

echo "Extracting..."
tar -xf "$VENDOR/$FILE" -C "$VENDOR"
rm -f "$VENDOR/$FILE"

if [ ! -d "$VENDOR/MobileVLCKit.xcframework" ]; then
  echo "Unexpected archive layout; expected Vendor/MobileVLCKit.xcframework" >&2
  exit 1
fi

echo "Done. Run 'xcodegen generate' in ios/ afterwards."
