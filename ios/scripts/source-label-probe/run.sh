#!/bin/bash
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

# ★新增 Core 文件必须加进这个列表，漏加会「找不到类型」。
# ★AppSettings 现在引用 Discovery 层的 TasteProfile（首页 v2）；本探针不需要它，
#   编译前把这段裁掉，避免为一份设置模型把整套目录层拖进来。
OUTMODEL="$(mktemp -d)"
trap 'rm -rf "$OUT" "$OUTMODEL"' EXIT
python3 - "$ROOT/RRVideo/Core/Models.swift" "$OUTMODEL/Models.swift" <<'PYFIX'
import sys
text = open(sys.argv[1]).read()
start = text.index("struct AppSettings: Codable, Hashable, Sendable {")
end = text.index("struct PlaybackRequest: Identifiable, Sendable {")
open(sys.argv[2], "w").write(text[:start] + text[end:])
PYFIX

swiftc -parse-as-library -O \
  "$OUTMODEL/Models.swift" \
  "$ROOT/RRVideo/Core/TextUtils.swift" \
  "$ROOT/RRVideo/Core/TitleKey.swift" \
  "$ROOT/RRVideo/Core/TitleMeta.swift" \
  "$ROOT/RRVideo/Core/SourcePresentation.swift" \
  "$ROOT/RRVideo/Core/SourceCapability.swift" \
  "$ROOT/RRVideo/Core/SourceHealth.swift" \
  "$ROOT/RRVideo/Core/SourceIdentity.swift" \
  "$ROOT/RRVideo/Core/AutoSource.swift" \
  "$HERE/main.swift" \
  -o "$OUT/probe"

"$OUT/probe"
