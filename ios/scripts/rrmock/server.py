#!/usr/bin/env python3
"""本地假 CMS 源：只为验证首页「媒体类型」与分类页的「两级结构恢复 + 二级筛选器」。

刻意做成**扁平 class 表（不带 type_pid）**，模拟无尽源那类不吐层级信息的源。

用法：
    python3 scripts/rrmock/gen_posters.py     # 生成 /posters/*.png（需要 Pillow）
    python3 scripts/rrmock/server.py          # 监听 127.0.0.1:8799
    # 新建一个 CMS 源，接口填 http://127.0.0.1:8799/api.php/provide/vod/

预期（用这份假数据）：
    首页媒体类型 = 电影 / 连续剧 / 动漫 / 综艺（由扁平表推断出来的一级分类）
    点「电影」→ 二级页「共 18 部」（父类只有 3 条 → 子类聚合动作片/喜剧片/科幻片）
    筛选器 = 类型(动作片/喜剧片/科幻片) / 排序 / 年代(源给的 3 档) / 地区(源给的 3 档)
"""
import json
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Lock
from urllib.parse import urlparse, parse_qs

PORT = 8799
HERE = os.path.dirname(os.path.abspath(__file__))
RETRIED_CONFIGS = set()
RETRY_LOCK = Lock()

CLASSES = [
    ("1", "电影"), ("2", "连续剧"), ("3", "动漫"), ("4", "综艺"),
    ("6", "动作片"), ("7", "喜剧片"), ("8", "科幻片"),
    ("9", "国产剧"), ("10", "日韩剧"),
    ("11", "国产动漫"), ("12", "大陆综艺"),
]

TITLES = {
    "1": ["电影·壹", "电影·贰", "电影·叁"],
    "6": ["动作片·壹", "动作片·贰", "动作片·叁", "动作片·肆", "动作片·伍", "动作片·陆"],
    "7": ["喜剧片·壹", "喜剧片·贰", "喜剧片·叁", "喜剧片·肆", "喜剧片·伍", "喜剧片·陆"],
    "8": ["科幻片·壹", "科幻片·贰", "科幻片·叁", "科幻片·肆", "科幻片·伍", "科幻片·陆"],
    "2": ["剧集·壹", "剧集·贰", "剧集·叁", "剧集·肆", "剧集·伍"],
    "9": ["国产剧·壹", "国产剧·贰", "国产剧·叁", "国产剧·肆"],
    "10": ["日韩剧·壹", "日韩剧·贰", "日韩剧·叁", "日韩剧·肆"],
    "3": ["动漫·壹", "动漫·贰", "动漫·叁"],
    "11": ["国漫·壹", "国漫·贰", "国漫·叁", "国漫·肆"],
    "4": ["综艺·壹", "综艺·贰", "综艺·叁"],
    "12": ["大陆综艺·壹", "大陆综艺·贰", "大陆综艺·叁"],
}

HOME = ["首页新片·%02d" % i for i in range(1, 15)]

FILTERS = [
    {"key": "class", "name": "类型", "value": [{"n": "动作片", "v": "6"}, {"n": "喜剧片", "v": "7"}]},
    {"key": "year", "name": "年代", "value": [{"n": "2026", "v": "2026"},
                                            {"n": "2025", "v": "2025"},
                                            {"n": "2024", "v": "2024"}]},
    {"key": "area", "name": "地区", "value": [{"n": "大陆", "v": "大陆"},
                                            {"n": "中国香港", "v": "香港"},
                                            {"n": "日本", "v": "日本"}]},
]


def movie(vid, name, tid):
    return {
        "vod_id": vid,
        "vod_name": name,
        "vod_pic": "http://127.0.0.1:%d/posters/%s.png" % (PORT, vid),
        "vod_remarks": "HD",
        "vod_year": "2026",
        "vod_area": "大陆",
        "type_id": tid,
        "type_name": dict(CLASSES).get(tid, ""),
        "vod_play_from": "m3u8",
        "vod_play_url": "第01集$http://127.0.0.1:%d/media/%s.m3u8" % (PORT, vid),
        "vod_content": "本地假数据",
    }


def list_for(tid):
    if not tid:
        return [movie("h%02d" % i, name, "1") for i, name in enumerate(HOME, 1)]
    names = TITLES.get(tid, [])
    return [movie("%s%02d" % (tid, i), name, tid) for i, name in enumerate(names, 1)]


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass

    def _json(self, payload):
        body = json.dumps(payload, ensure_ascii=False).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        parsed = urlparse(self.path)
        query = parse_qs(parsed.query)

        if parsed.path == "/onboarding/unavailable":
            self.send_error(503)
            return
        if parsed.path.startswith("/onboarding/") and parsed.path.endswith(("/tvbox.json", "/retry.json")):
            endpoint = "/api.php/provide/vod/"
            if parsed.path.endswith("/retry.json"):
                with RETRY_LOCK:
                    if parsed.path not in RETRIED_CONFIGS:
                        RETRIED_CONFIGS.add(parsed.path)
                        endpoint = "/onboarding/unavailable"
            self._json({"sites": [{"key": "rrmock-onboarding", "name": "本地测试片库", "type": 1,
                                   "api": f"http://127.0.0.1:{PORT}{endpoint}"}]})
            return

        if parsed.path.startswith("/posters/"):
            name = os.path.basename(parsed.path)
            path = os.path.join(HERE, "posters", name)
            if not os.path.exists(path):
                self.send_error(404)
                return
            data = open(path, "rb").read()
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return

        # 播放流：`media/` 下若放了 HLS 分片就照原样吐出去（用来验播放器横竖屏与画中画）。
        # 假数据里每部片都写 `<vod_id>.m3u8`，并不存在对应文件，所以**任何** `.m3u8`
        # 都回同一份 `index.m3u8`；分片按真实文件名（seg0.ts …）取。
        # 没有 `media/` 目录就 404 —— 和旧行为一致，不影响纯列表类测试。
        if parsed.path.startswith("/media/"):
            name = os.path.basename(parsed.path)
            if name.endswith(".m3u8"):
                name = "index.m3u8"
            path = os.path.join(HERE, "media", name)
            if not os.path.exists(path):
                self.send_error(404)
                return
            data = open(path, "rb").read()
            ctype = "application/vnd.apple.mpegurl" if name.endswith(".m3u8") else "video/mp2t"
            self.send_response(200)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return

        ac = (query.get("ac") or [""])[0]
        tid = (query.get("t") or [""])[0]

        if ac in ("list", "videolist", "detail"):
            payload = {
                "code": 1,
                "msg": "ok",
                "page": 1,
                "pagecount": 1,
                "total": len(list_for(tid)),
                "class": [{"type_id": i, "type_name": n} for i, n in CLASSES],
                "list": list_for(tid),
            }
            if ac != "detail" and tid:
                payload["filters"] = FILTERS
            self._json(payload)
            return

        self._json({"code": 0, "msg": "unknown"})


if __name__ == "__main__":
    ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
