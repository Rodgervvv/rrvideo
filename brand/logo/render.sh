#!/usr/bin/env bash
# RR影视 logo —— SVG 渲染助手
# 用法: ./render.sh <input.svg> <output.png> [size]
# 说明: 技能自带的 render_png.py 在 macOS 上因缺 --no-sandbox 无法调起 Chrome，
#       这里用同样的 headless Chrome 路径本地实现，SVG 内嵌 <img> 保证按指定像素等比渲染。
set -euo pipefail

IN="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
OUT="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
SIZE="${3:-512}"
CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
if [[ "$SIZE" == *x* ]]; then
  W="${SIZE%%x*}"; H="${SIZE##*x}"
else
  W="$SIZE"; H="$SIZE"
fi

TMP="$(mktemp -d)"
cat > "$TMP/page.html" <<HTML
<!doctype html><html><head><meta charset="utf-8"><style>
html,body{margin:0;padding:0;background:#ffffff}
img{display:block;width:${W}px;height:${H}px}
</style></head><body><img src="file://${IN}"></body></html>
HTML

"$CHROME" --headless=new --disable-gpu --no-sandbox --hide-scrollbars \
  --allow-file-access-from-files \
  --user-data-dir="$TMP/profile" \
  --screenshot="$OUT" --window-size="${W},${H}" \
  --default-background-color=FFFFFFFF "file://$TMP/page.html" 2>/dev/null

rm -rf "$TMP"
[ -f "$OUT" ] && echo "wrote $OUT  ${W}×${H}"
