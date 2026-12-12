#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""内置仓源整理：合并多仓 → 本机连通性实测 → 剔除不可用源 → 生成内置配置。

流程（与 2026-10-05 首次整理一致）：
1. 抓取 3 个上游仓（心魔在线/小马线路/Ray）；
2. 剔除 csp_* Java 蜘蛛源（本客户端 QuickJS 不支持，直接不可跑）；
3. type3 相对路径按来源仓的可靠镜像（jsdelivr/自有域名）绝对化；
4. 去重：type0/1 按 域名+路径（忽略 http/https 差异）；type3 按 驱动+规则 二元组
   （驱动脚本可共用，规则文件才标识站点）；
5. 并发实测：type0/1 请求 api+ac=list 校验返回为影视数据；type3 测规则/驱动脚本可达；
   3 次重试（429/超时/瞬时错误）；
6. 产物写到 harmony/tools/out/（merged.json + repo.json），**不再写进 entry rawfile**。

★2026-12-12 结项：公开仓库已剔除全部内置片源（entry/src/main/resources/rawfile/ 下的
  config.json / merged.json / repo.json 都已删除）。这个脚本保留下来作为「本机自用清单」的
  生成工具：跑完后把 out/ 里的两个文件手工拷进 rawfile/ 才会被 App 读到（它们已被 .gitignore 外的
  目录规则排除，不要把结果提交进仓库）。

用法: python harmony/tools/test_and_merge_sources.py
"""
import json
import io
import os
import ssl
import time
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent  # ★harmony-archive/（归档后脚本在 docs/tools/）
# ★不再写进 entry rawfile：公开仓不携带片源。产物落在 docs/tools/out/，按需手工拷进 rawfile。
OUT_MERGED = ROOT / "docs/tools/out/merged.json"
OUT_REPO = ROOT / "docs/tools/out/repo.json"
TMP = ROOT.parent / ".zcode_tmp/repos"

UA = {"User-Agent": "Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/120 Mobile Safari/537.36"}
CTX = ssl._create_unverified_context()  # 连通性探测：不校验证书链
TIMEOUT = 12

REPOS = [
    ("yw.json", "https://fastly.jsdelivr.net/gh/yw88075/tvbox@main/",
     "https://gh-proxy.com/raw.githubusercontent.com/yw88075/tvbox/main/yw.json"),
    ("xiaoma.json", "https://szyyds.cn/tv/",
     "https://szyyds.cn/tv/x.json"),
    ("ray.json", "https://fastly.jsdelivr.net/gh/dxawi/0@main/",
     "https://fastly.jsdelivr.net/gh/dxawi/0@main/0.json"),
]


def absolutize(url: str, base: str) -> str:
    if not url or url.startswith(("http://", "https://")):
        return url
    return base.rstrip("/") + "/" + url.lstrip("./").lstrip("/")


def enc(url: str) -> str:
    return urllib.parse.quote(url, safe=":/?&=%#[]@!$'()*+,;~")


def fetch(url: str):
    req = urllib.request.Request(enc(url), headers=UA)
    with urllib.request.urlopen(req, timeout=TIMEOUT, context=CTX) as r:
        return r.status, r.read(65536).decode("utf-8", "ignore")


def with_retry(fn, tries=3):
    last = ""
    for i in range(tries):
        try:
            return fn()
        except Exception as e:
            last = f"{type(e).__name__}: {e}"
            time.sleep(1.5 * (i + 1))
    return False, last


def test_t01(site: dict):
    api = site["api"]
    url = api + ("&" if "?" in api else "?") + "ac=list"

    def once():
        st, body = fetch(url)
        ok = st == 200 and ('"class"' in body or '"list"' in body
                            or "<video" in body or "<class" in body)
        return ok, ("" if ok else f"HTTP {st}, 内容异常: {body[:60]!r}")

    ok, msg = with_retry(once)
    return ok, url, msg


def test_t3(site: dict):
    url = site.get("ext") or site["api"]

    def once():
        st, body = fetch(url)
        ok = st == 200 and ("function" in body or "var " in body
                            or "export" in body or "=>" in body)
        return ok, ("" if ok else f"HTTP {st}, 内容异常: {body[:60]!r}")

    ok, msg = with_retry(once)
    return ok, url, msg


def main() -> None:
    os.makedirs(TMP, exist_ok=True)
    merged, seen, dropped_csp, dup = [], set(), 0, 0
    for fname, base, remote in REPOS:
        local = TMP / fname
        if not local.exists() or local.stat().st_size == 0:
            ok = False
            try:
                _, body = fetch(remote)
                local.write_text(body, encoding="utf-8")
                ok = True
            except Exception as e:
                print(f"  抓取失败 {remote}: {e}")
            if not ok:
                raise SystemExit(f"无法下载 {fname}，中止")
        d = json.loads(io.open(local, encoding="utf-8-sig").read())
        for s in d.get("sites", []):
            t = s.get("type")
            api = str(s.get("api", ""))
            if t in (0, 1):
                key = ("t01", api.rstrip("/").lower())
            elif t == 3:
                if api.startswith("csp_"):
                    dropped_csp += 1
                    continue
                s = dict(s)
                s["api"] = absolutize(api, base)
                if s.get("ext"):
                    s["ext"] = absolutize(str(s["ext"]), base)
                s.setdefault("base", base)
                key = ("t3", s["api"].lower(), str(s.get("ext", "")).lower())
            else:
                continue
            if key in seen:
                dup += 1
                continue
            seen.add(key)
            merged.append(s)

    print(f"合并后: {len(merged)} 源, 剔除csp={dropped_csp}, 去重={dup}")

    def run(args):
        i, s = args
        ok, url, msg = (test_t01 if s.get("type") in (0, 1) else test_t3)(s)
        return i, ok, url, msg

    results = {}
    with ThreadPoolExecutor(12) as ex:
        for i, ok, url, msg in ex.map(run, list(enumerate(merged))):
            results[i] = (ok, url, msg)

    alive = [s for i, s in enumerate(merged) if results[i][0]]
    dead = [(s, results[i][2]) for i, s in enumerate(merged) if not results[i][0]]
    print(f"实测通过: {len(alive)}, 不可用: {len(dead)}")
    for s, msg in dead:
        print(f"  ✕ {str(s.get('name')).strip()}: {msg[:90]}")

    seen_k, final = set(), []
    for s in alive:
        k = str(s.get("key", ""))
        if k in seen_k or k == "":
            k = f"{str(s.get('name', 'site')).strip()}_{len(final)}"
            s["key"] = k
        seen_k.add(k)
        final.append(s)

    OUT_MERGED.parent.mkdir(parents=True, exist_ok=True)
    json.dump({"sites": final}, io.open(OUT_MERGED, "w", encoding="utf-8"),
              ensure_ascii=False, indent=1)
    # 只有 merged.json 一类（R18 原样清单已从仓库移除，不再生成）
    repo = {"storeHouse": [
        {"sourceName": "本机合并源", "sourceUrl": "builtin://merged.json"},
    ]}
    io.open(OUT_REPO, "w", encoding="utf-8", newline="\n").write(
        json.dumps(repo, ensure_ascii=False, indent=1) + "\n")
    print(f"\nwritten: {OUT_MERGED} ({len(final)} 源)")
    print(f"written: {OUT_REPO}")


if __name__ == "__main__":
    main()
