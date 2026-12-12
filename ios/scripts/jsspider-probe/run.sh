#!/bin/bash
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
OUT="$(mktemp -d)"
SERVER_PID=""
cleanup() {
  if [[ -n "$SERVER_PID" ]]; then
    kill "$SERVER_PID" 2>/dev/null || true
    wait "$SERVER_PID" 2>/dev/null || true
  fi
  rm -rf "$OUT"
}
trap cleanup EXIT

APP="$OUT/JSSpiderProbe.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp -R "$ROOT/RRVideo/Resources/js" "$APP/Contents/Resources/js"

C_SOURCES=(
  "$ROOT/ThirdParty/quickjs/quickjs.c"
  "$ROOT/ThirdParty/quickjs/cutils.c"
  "$ROOT/ThirdParty/quickjs/libregexp.c"
  "$ROOT/ThirdParty/quickjs/libunicode.c"
  "$ROOT/ThirdParty/quickjs/libbf.c"
  "$ROOT/RRVideo/Core/JSEngine/rr_qjs.c"
)
C_OBJECTS=()
for source in "${C_SOURCES[@]}"; do
  object="$OUT/$(basename "${source%.c}").o"
  clang -O1 \
    -I "$ROOT/ThirdParty/quickjs" \
    -I "$ROOT/RRVideo/Core/JSEngine" \
    -include "$ROOT/ThirdParty/quickjs/quickjs_config.h" \
    -c "$source" -o "$object"
  C_OBJECTS+=("$object")
done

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

swiftc -parse-as-library -O \
  -I "$ROOT/ThirdParty/quickjs" \
  -I "$ROOT/RRVideo/Core/JSEngine" \
  -Xcc -I -Xcc "$ROOT/ThirdParty/quickjs" \
  -Xcc -I -Xcc "$ROOT/RRVideo/Core/JSEngine" \
  -import-objc-header "$ROOT/RRVideo/RRVideo-Bridging-Header.h" \
  "$OUTMODEL/Models.swift" \
  "$ROOT/RRVideo/Core/TextUtils.swift" \
  "$ROOT/RRVideo/Core/NetworkClient.swift" \
  "$ROOT/RRVideo/Core/CMSParser.swift" \
  "$ROOT/RRVideo/Core/JSEngine/JSHostHTTP.swift" \
  "$ROOT/RRVideo/Core/JSEngine/JSEngine.swift" \
  "$ROOT/RRVideo/Core/JSSpider.swift" \
  "$HERE/Main.swift" \
  "${C_OBJECTS[@]}" \
  -lm \
  -o "$APP/Contents/MacOS/JSSpiderProbe"

PORT="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')"
python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$HERE/fixture" \
  >/dev/null 2>&1 &
SERVER_PID=$!

for _ in {1..30}; do
  if curl -fsS "http://127.0.0.1:$PORT/driver.js" >/dev/null 2>&1; then break; fi
  sleep 0.1
done

JSSP_DRIVER="http://127.0.0.1:$PORT/driver.js?probe=$RANDOM" \
  "$APP/Contents/MacOS/JSSpiderProbe"
