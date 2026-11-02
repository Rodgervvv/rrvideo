#!/usr/bin/env bash
# 工程清理脚本（2026-10-16 工程整理新增）
#
#   scripts/clean.sh soft   —— 只清"纯噪音"：构建日志、构建报告、Finder 元数据。
#                              ★不影响增量缓存，下次构建仍然 ~1.5s。
#   scripts/clean.sh deep   —— 连构建产物与增量缓存一起清（entry/build、entry/.cxx、.hvigor 缓存）。
#                              用于打包/交接/排除故障；代价是下次构建全量（约 26s）。
#
# 常用：日常保持 soft 后的状态即可；交接前跑一次 deep，工程体积约 5MB。
set -euo pipefail
cd "$(dirname "$0")/.."

soft() {
  rm -rf .hvigor/outputs .hvigor/report
  find . -name '.DS_Store' -not -path './.git/*' -delete 2>/dev/null || true
  echo "  · 已清构建日志/报告/DS_Store"
}

deep() {
  soft
  rm -rf entry/build entry/.cxx .hvigor/cache .hvigor/dependencyMap
  echo "  · 已清构建产物与增量缓存（下次构建为全量）"
}

case "${1:-soft}" in
  soft) echo "== soft clean：保留增量缓存，构建速度不受影响"; soft ;;
  deep) echo "== deep clean：清空构建产物（下次全量构建约 26s）"; deep ;;
  *) echo "用法: scripts/clean.sh [soft|deep]"; exit 1 ;;
esac

echo "当前工程体积: $(du -sh . | cut -f1)"
