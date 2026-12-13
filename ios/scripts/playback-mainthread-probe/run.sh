#!/bin/bash
# 播放器主线程阻塞的静态回归（2026-12-13 真机卡死事故）。
#
# 事故：iPhone 上「卡在播放器加载界面 + 任何按钮都点不动」，系统日志
# `0x8BADF00D scene-update watchdog`。崩溃栈两条：
#   1) PlaybackHost.sampleAVSpeed → AVPlayerItem.accessLog → itemasync_CopyProperty
#   2) PlaybackHost.loadCurrentEpisode → AVURLAsset.init → FigAssetRemoteCreateWithURL
# 两者都是**同步 IPC 到 media 守护进程**，片源异常时会阻塞十几秒。
#
# 这个探针不跑播放器（macOS 上复现不出同等条件），只对源码做结构断言：
# 这些调用不允许出现在任何主线程可达的同步路径上。
#
# 用法：
#   bash ios/scripts/playback-mainthread-probe/run.sh   # 退出码 0 = 通过
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
HOST="$ROOT/RRVideo/Playback/PlaybackHost.swift"
PLAYER="$ROOT/RRVideo/Playback/PlayerScreen.swift"

python3 -I - "$HOST" "$PLAYER" <<'PY'
import re
import sys

host_path, player_path = sys.argv[1], sys.argv[2]
host_raw = open(host_path, encoding="utf-8").read()
player_raw = open(player_path, encoding="utf-8").read()

failures = []

def fail(message):
    failures.append(message)

def strip_comments(text):
    """去掉 // 行注释和 /* */ 块注释，保留换行数以维持行号。"""
    out = []
    i = 0
    n = len(text)
    while i < n:
        if text.startswith("//", i):
            j = text.find("\n", i)
            if j == -1:
                break
            out.append("\n")
            i = j + 1
        elif text.startswith("/*", i):
            j = text.find("*/", i + 2)
            if j == -1:
                break
            out.append("\n" * text.count("\n", i, j))
            i = j + 2
        else:
            out.append(text[i])
            i += 1
    return "".join(out)

host = strip_comments(host_raw)
player = strip_comments(player_raw)

def line_of(text, index):
    return text.count("\n", 0, index) + 1

# ---- 1. 不允许在主线程路径上直接读 item 的同步属性 -------------------------
# 这些属性/方法都会走 `itemasync_CopyProperty` 的同步 IPC。
SYNC_ITEM_READS = [
    r"\.accessLog\s*\(",
    r"\.errorLog\s*\(",
    r"\.error\s*\?\.localizedDescription",
    r"\.loadedTimeRanges\b",
    r"\.presentationSize\b",
]
# 允许出现在「后台读取的 helper」里：nonisolated static func read* 的实现体。
HELPER_DECL = re.compile(r"nonisolated\s+static\s+func\s+read\w+\s*\(")

def enclosing_decl(text, index):
    """返回 index 所属函数声明的首行文本（从最近的 `func` 回溯）。"""
    head = text.rfind("func ", 0, index)
    if head == -1:
        return None
    # 声明一直延伸到 '{'
    brace = text.find("{", head)
    if brace == -1 or brace > index:
        return None
    return text[head:brace]

def in_helper(text, index):
    decl = enclosing_decl(text, index)
    return bool(decl and HELPER_DECL.search(decl))

def in_detached(text, index):
    """匹配是否落在某个 Task.detached { ... } 块内（括号配平）。"""
    pattern = "Task.detached"
    start = 0
    while True:
        prior = text.find(pattern, start)
        if prior == -1 or prior > index:
            return False
        brace = text.find("{", prior)
        if brace == -1 or brace > index:
            return False
        depth = 0
        for ch in text[brace:index]:
            if ch == "{":
                depth += 1
            elif ch == "}":
                depth -= 1
                if depth == 0:
                    break
        else:
            return depth > 0
        start = prior + len(pattern)

def check_sync_reads(text, path):
    for pattern in SYNC_ITEM_READS:
        for match in re.finditer(pattern, text):
            if in_helper(text, match.start()) or in_detached(text, match.start()):
                continue
            fail(f"{path}:{line_of(text, match.start())} 同步读取 `{pattern}` 不在 "
                 f"nonisolated 后台 helper / Task.detached 里（会卡主线程）")

check_sync_reads(host, "PlaybackHost.swift")
check_sync_reads(player, "PlayerScreen.swift")

# ---- 2. AVURLAsset 构造必须包在 detached 任务里 -----------------------------
for match in re.finditer(r"AVURLAsset\s*\(\s*url:", host):
    if not in_detached(host, match.start()):
        fail(f"PlaybackHost.swift:{line_of(host, match.start())} "
             f"AVURLAsset 在主线程上构造（init 里同步建 XPC，片源异常会卡十几秒）")

# ---- 3. sampleAVSpeed 必须有在途闸门，不能每拍叠一个阻塞任务 ---------------
sample = host.find("func sampleAVSpeed()")
if sample == -1:
    fail("PlaybackHost.swift 找不到 sampleAVSpeed()")
else:
    body = host[sample:host.find("\n    }", sample)]
    if "speedSamplePending" not in body:
        fail("PlaybackHost.swift sampleAVSpeed() 缺少 speedSamplePending 在途闸门："
             "IPC 卡住时会在 0.5 秒节奏上不断叠加阻塞任务")

# ---- 4. 时间观察者里的批量属性读取也要有闸门 -------------------------------
observer = host.find("func installTimeObserver()")
if observer == -1:
    fail("PlaybackHost.swift 找不到 installTimeObserver()")
else:
    body = host[observer:host.find("\n    }\n", observer)]
    if "itemStatsPending" not in body:
        fail("PlaybackHost.swift installTimeObserver() 缺少 itemStatsPending 在途闸门")

# ---- 5. 换集/停止时必须清掉在途闸门，否则换集后再也采不到网速 ------------
for marker in ["func beginEpisodeLoad()", "func stop()"]:
    idx = host.find(marker)
    if idx == -1:
        fail(f"PlaybackHost.swift 找不到 {marker}")
        continue
    body = host[idx:idx + 4000]
    for flag in ["speedSamplePending", "itemStatsPending"]:
        if f"{flag} = false" not in body:
            fail(f"PlaybackHost.swift {marker} 没有重置 {flag}")

if failures:
    print("FAIL")
    for item in failures:
        print("  ✗", item)
    sys.exit(1)

print("PASS  主线程同步 IPC 回归：")
print("  · item.accessLog / errorLog / error / loadedTimeRanges / presentationSize")
print("    只出现在 nonisolated 后台 helper 或 Task.detached 内")
print("  · AVURLAsset 构造在 detached 任务里")
print("  · 网速采样与 item 统计读取都有在途闸门，换集/停止时重置")
PY
