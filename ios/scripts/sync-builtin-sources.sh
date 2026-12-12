#!/bin/bash
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
PRIMARY="${1:-$ROOT/../harmony-archive/entry/src/main/resources/rawfile/merged.json}"
LEGACY="${2:-$ROOT/../harmony-archive/entry/src/main/resources/rawfile/config.json}"
DEST="$ROOT/RRVideo/Resources/BuiltinSources.json"
TMP="$(mktemp)"
trap 'rm -f "$TMP"' EXIT

# 鸿蒙侧的内置清单已随归档移除（2026-12-12），这里只作为「本机可选」的合并工具：
# 找不到就直接退出，不影响构建 —— App 本来就是不带片源的空壳。
if [[ ! -f "$PRIMARY" || ! -f "$LEGACY" ]]; then
  echo "No local source lists in harmony-archive/entry/.../rawfile/ (expected: public repo carries no sources)."
  exit 0
fi

jq -s '
  def priority:
    if (.api | contains("wujinapi")) then 0
    elif (.api | contains("guangsuapi")) then 1
    elif (.api | contains("apibdzy")) then 2
    elif (.api | contains("jszyapi")) then 3
    else 10
    end;
  (([.[0].sites[]] | sort_by(priority)) + .[1].sites) as $sites
  | {
      name: "内置片源",
      sites: (reduce $sites[] as $site (
          [];
          if any(.[]; .key == $site.key and .api == $site.api)
          then .
          else . + [$site]
          end
        )
        | map(.name |= (sub("^❤"; "") | sub("^影视 \\| "; "") | sub("^️"; "")))
      )
    }
' "$PRIMARY" "$LEGACY" > "$TMP"

mv "$TMP" "$DEST"
echo "Synced built-in sources to $DEST"
echo "Run xcodegen generate before building so the resource is included."
