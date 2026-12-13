#!/usr/bin/env bash
# 打包 macOS 版 RR 影视：Release 构建 → 签名 → 可选公证 → 产出 zip。
#
# 用法：
#   bash scripts/build-mac.sh                 # 本机自用（Apple Development 签名）
#   bash scripts/build-mac.sh --notarize      # 分发用（需要 Developer ID Application 证书）
#
# ★公证（--notarize）需要：
#   1. `security find-identity -v -p codesigning` 里出现 "Developer ID Application: ..."；
#   2. notarytool 凭据：`xcrun notarytool store-credentials rrvideo-notary \
#        --apple-id <你的 Apple ID> --team-id <TEAM_ID> --password <App 专用密码>`
#   本仓库不保存任何凭据。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

NOTARIZE=0
[ "${1:-}" = "--notarize" ] && NOTARIZE=1

APP_NAME="RR影视"
BUILD_DIR="$ROOT/build/mac-release"
ARCHIVE="$BUILD_DIR/$APP_NAME.app"

if [ ! -d Vendor/VLCKit-binary/VLCKit.xcframework ]; then
  echo "⚠️  未找到 macOS VLCKit，先运行：bash scripts/fetch-vlckit.sh --mac"
  echo "    （不下载也能打包，VLC 内核会退化为空实现）"
fi

echo "▶ xcodegen generate"
xcodegen generate >/dev/null

echo "▶ 归档（Release，macOS）"
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"
xcodebuild -project RRVideo.xcodeproj \
  -scheme RRVideoMac \
  -configuration Release \
  -destination 'platform=macOS' \
  -derivedDataPath "$BUILD_DIR/dd" \
  -archivePath "$BUILD_DIR/RRVideoMac.xcarchive" \
  archive \
  | grep -E "error:|BUILD|ARCHIVE" | tail -5

# archive 的产物在 .xcarchive/Products/Applications 下，不是 dd 的 Build/Products。
rm -rf "$ARCHIVE"
cp -R "$BUILD_DIR/RRVideoMac.xcarchive/Products/Applications/$APP_NAME.app" "$ARCHIVE"

# 选签名身份：优先 Developer ID（可分发），否则退回 Apple Development（仅本机）。
if [ "$NOTARIZE" = "1" ]; then
  IDENTITY="$(security find-identity -v -p codesigning | grep -o '"Developer ID Application: [^"]*"' | head -1 | tr -d '"')"
  if [ -z "$IDENTITY" ]; then
    echo "✗ --notarize 需要 Developer ID Application 证书；本机只有："
    security find-identity -v -p codesigning | sed -n '1,5p'
    exit 1
  fi
  echo "▶ 使用 Developer ID 签名：$IDENTITY"
  codesign --force --deep --options runtime --timestamp \
    --entitlements RRVideo/Resources/RRVideoMac.entitlements \
    --sign "$IDENTITY" "$ARCHIVE"
else
  IDENTITY="$(security find-identity -v -p codesigning | grep -o '"Apple Development: [^"]*"' | head -1 | tr -d '"')"
  if [ -z "$IDENTITY" ]; then
    echo "⚠️  没有可用签名证书，改用 ad-hoc 签名（仅本机可运行）"
    codesign --force --deep --sign - "$ARCHIVE"
  else
    echo "▶ 使用开发证书签名：$IDENTITY"
    codesign --force --deep \
      --entitlements RRVideo/Resources/RRVideoMac.entitlements \
      --sign "$IDENTITY" "$ARCHIVE"
  fi
fi

echo "▶ 校验签名"
codesign --verify --deep --strict --verbose=2 "$ARCHIVE" 2>&1 | tail -2

if [ "$NOTARIZE" = "1" ]; then
  echo "▶ 提交公证（notarytool）"
  ZIP="$BUILD_DIR/$APP_NAME.zip"
  ditto -c -k --keepParent "$ARCHIVE" "$ZIP"
  xcrun notarytool submit "$ZIP" --keychain-profile rrvideo-notary --wait
  echo "▶ 装订公证票据"
  xcrun stapler staple "$ARCHIVE"
  xcrun stapler validate "$ARCHIVE"
fi

echo "▶ 打包 zip"
ZIP="$BUILD_DIR/$APP_NAME.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$ARCHIVE" "$ZIP"
echo "✓ 完成：$ZIP"
echo "  安装：把 $APP_NAME.app 拖进 /Applications"
