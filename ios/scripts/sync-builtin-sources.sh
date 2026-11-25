#!/bin/bash
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
PRIMARY="${1:-$ROOT/../entry/src/main/resources/rawfile/merged.json}"
LEGACY="${2:-$ROOT/../entry/src/main/resources/rawfile/config.json}"
DEST="$ROOT/RRVideo/Resources/BuiltinSources.json"
TMP="$(mktemp)"
trap 'rm -f "$TMP"' EXIT

if [[ ! -f "$PRIMARY" || ! -f "$LEGACY" ]]; then
  echo "Built-in source files not found." >&2
  exit 1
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
