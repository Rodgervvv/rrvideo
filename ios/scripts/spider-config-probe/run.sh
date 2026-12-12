#!/bin/bash
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

OUTMODEL="$(mktemp -d)"
trap 'rm -rf "$OUTMODEL"' EXIT
# ★AppSettings 引用了 Discovery 层的 TasteProfile（首页 v2）；探针不需要它，编译前裁掉。
python3 - "$ROOT/RRVideo/Core/Models.swift" "$OUTMODEL/Models.swift" <<'PYFIX'
import sys
text = open(sys.argv[1]).read()
start = text.index("struct AppSettings: Codable, Hashable, Sendable {")
end = text.index("struct PlaybackRequest: Identifiable, Sendable {")
open(sys.argv[2], "w").write(text[:start] + text[end:])
PYFIX

swiftc -O \
  "$OUTMODEL/Models.swift" \
  "$ROOT/RRVideo/Core/TextUtils.swift" \
  "$ROOT/RRVideo/Core/NetworkClient.swift" \
  "$HERE/main.swift" \
  -o "$OUT/probe"

"$OUT/probe"
