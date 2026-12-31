#!/usr/bin/env bash
# 工程清理脚本（2026-10-16 新增，2026-11-26 补 iOS 侧，2026-11-28 目录收整后仍在仓库根）
#
# 鸿蒙已于 2026-12-12 归档到 harmony-archive/（只读），这里仍保留它的一键清理；iOS 脚本在 ios/scripts/。
#
#   scripts/clean.sh soft   —— 只清"纯噪音"：构建日志、构建报告、Finder 元数据、
#                              编译器中断留下的临时目录。
#                              ★不影响增量缓存，下次构建仍然很快（鸿蒙 ~1.5s / iOS 增量数十秒）。
#   scripts/clean.sh deep   —— 连构建产物与增量缓存一起清。
#                              鸿蒙：entry/build、entry/.cxx、.hvigor 缓存 → 下次全量约 26s
#                              iOS ：ios/build 整个（含 dev/sim）、Xcode 用户状态、可再生 mock 素材
#                              用于打包/交接/排除故障。
#
# 常用：日常保持 soft 后的状态即可；交接前跑一次 deep。
#      ★深交接（要进 U 盘/发人）时，ios/Vendor 也可以删（975MB）——
#        但它要外网重下（scripts/fetch-vlckit.sh），国内必须走代理，别不小心删了又断网。
set -euo pipefail
cd "$(dirname "$0")/.."

soft() {
  # --- 鸿蒙（harmony-archive/） ---
  rm -rf harmony-archive/.hvigor/outputs harmony-archive/.hvigor/report
  # --- 鸿蒙 JS 宿主测试台（harmony-archive/docs/tools/build_jshost_test.sh 的产物）---
  rm -rf harmony-archive/build/jshost_obj
  # --- iOS：只清日志/索引/中断残留，保留 Build 增量缓存 ---
  rm -rf ios/build/Logs
  rm -rf ios/build/*/Logs 2>/dev/null || true
  find ios/build -name 'swbuild.tmp.*' -type d -prune -exec rm -rf {} + 2>/dev/null || true
  find ios/build -name '*.tmp' -delete 2>/dev/null || true
  # --- 通用 ---
  find . -name '.DS_Store' -not -path './.git/*' -delete 2>/dev/null || true
  echo "  · 已清构建日志/临时目录/DS_Store（增量缓存保留）"
}

deep() {
  soft
  rm -rf harmony-archive/entry/build harmony-archive/entry/.cxx harmony-archive/.hvigor/cache harmony-archive/.hvigor/dependencyMap harmony-archive/build build
  echo "  · 鸿蒙：已清构建产物与增量缓存（下次全量约 26s）"
  rm -rf ios/build ios/build-dev-check ios/DerivedData
  rm -rf ios/RRVideo.xcodeproj/xcuserdata ios/RRVideo.xcodeproj/project.xcworkspace/xcuserdata
  rm -rf ios/scripts/rrmock/media ios/scripts/rrmock/posters
  echo "  · iOS ：已清构建目录、Xcode 用户状态与 mock 素材（下次全量约 3–5 分钟）"
  echo "  · 保留 ios/Vendor（975MB，VLCKit 二进制，重下需代理）"
}

case "${1:-soft}" in
  soft) echo "== soft clean：保留增量缓存，构建速度不受影响"; soft ;;
  deep) echo "== deep clean：清空构建产物"; deep ;;
  *) echo "用法: scripts/clean.sh [soft|deep]"; exit 1 ;;
esac

echo "当前工程体积: $(du -sh . | cut -f1)"
