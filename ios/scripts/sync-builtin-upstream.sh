#!/bin/bash
set -euo pipefail

# 从上游 TVBox 配置拉取「内置片源」清单，写进 App 包里的 BuiltinSources.json。
# （BuiltinSources.json 已被 .gitignore 排除，永不进公开仓库。）
#
# 用法：
#   bash ios/scripts/sync-builtin-upstream.sh            # 用默认上游
#   bash ios/scripts/sync-builtin-upstream.sh <url>      # 换别的订阅地址
#
# ★只保留 type 0/1（CMS JSON/XML）。上游 219 个站里 195 个是 type3 的
#   `csp_` 源，它们由 Java 类实现（需要 JAR/dex），iOS 版跑不了；
#   混进清单只会在「片源列表」里堆一排「iOS 版无法运行」。
#   真正能跑的 type3（api 是 .js 文件）目前上游一个都没有。
#
# 跑完记得 `xcodegen generate`（资源清单变了不影响 target，但保持习惯），再构建。
# 已有安装想立刻换成新清单：App 里「片源与配置 → 内置片源 → 恢复内置源」。

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
UPSTREAM="${1:-https://gh-proxy.com/https://raw.githubusercontent.com/YiMing918/ym-tvbox/main/peter_tvbox_pro.json}"
DEST="$ROOT/RRVideo/Resources/BuiltinSources.json"
RAW="$(mktemp)"
TMP="$(mktemp)"
trap 'rm -f "$RAW" "$TMP"' EXIT

# gh-proxy 走 LibreSSL 容易 SSL_ERROR_SYSCALL，失败就回源直连再试。
if ! curl -sSL --max-time 30 "$UPSTREAM" -o "$RAW"; then
  echo "proxy failed, retrying origin directly…" >&2
  ORIGIN="$(printf '%s' "$UPSTREAM" | sed -E 's#^https://gh-proxy\.com/##')"
  curl -sSL --max-time 30 "$ORIGIN" -o "$RAW"
fi
if ! python3 -I -c "import json,sys;json.load(open(sys.argv[1]))" "$RAW"; then
  echo "上游返回的不是 JSON：$(head -c 200 "$RAW")" >&2
  exit 1
fi

python3 -I - "$RAW" "$TMP" <<'PY'
import json, sys

src, dst = sys.argv[1], sys.argv[2]
config = json.load(open(src))
sites = [s for s in config.get("sites", []) if s.get("type") in (0, 1)]
if not sites:
    raise SystemExit("上游没有可用的 type 0/1 源")

# 能连通的排前面（用户实测本网络下这 12 个稳定，其余多数超时）；
# 不在名单里的保持上游原顺序。
stable = ["seed_bdzy", "seed_gszy", "seed_jszy", "seed_hhzy", "seed_mdzy", "seed_ukzy",
          "seed_taopian", "seed_fszy", "seed_hyzy", "seed_wlzy", "seed_zdzy", "seed_zy360"]
sites.sort(key=lambda s: stable.index(s["key"]) if s.get("key") in stable else 99)

json.dump({"name": "内置片源", "sites": sites}, open(dst, "w"), ensure_ascii=False, indent=2)
open(dst, "a").write("\n")
print(f"kept {len(sites)} type 0/1 sites (dropped {len(config.get('sites', [])) - len(sites)} type3/csp)")
PY

mv "$TMP" "$DEST"
echo "Synced built-in sources to $DEST"
