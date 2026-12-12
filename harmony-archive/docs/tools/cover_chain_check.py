#!/usr/bin/env python3
"""
首屏高清封面链 / 低清判定 / 海报缓存 —— 离线验证台。

为什么要有：真机跑一轮「冷启 → 等补齐 → 看换图」要 1~2 分钟，而这些逻辑里
**撞错片**和**缓存误删**是代价最高、又完全可以从纯逻辑上先压掉的错误。

本文件是 ArkTS 实现的**镜像**，不是重构：
  · 低清判定        ← components/PosterImage.ets   isLowRes()
  · TVmaze 打分     ← api/TvmazeApi.ets            scoreOf() / pick()
  · 豆瓣封面闸门    ← api/DoubanApi.ets            coverOk
  · 封面源链        ← api/CoverApi.ets             next()
  · 退避与预算      ← pages/HomeView.ets           runCoverQueue()
  · 缓存校验与淘汰  ← common/PosterCache.ets       sniff() / trimPool()

用法：
    python3 tools/cover_chain_check.py --selftest
    python3 tools/cover_chain_check.py --guard     # 校验常量没和 ArkTS 漂移
"""

import os
import re
import struct
import sys

# ★仓库根：脚本在 harmony/tools/，往上三层
# ★ROOT = harmony-archive/（2026-12-12 归档后，脚本从 harmony/tools/ 移到 harmony-archive/docs/tools/）
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
ETS = os.path.join(ROOT, 'entry/src/main/ets')

# ===== 与 ArkTS 对齐的常量 =====
LOW_RES_RATIO = 0.62
ACCEPT_SCORE = 5
COVER_BUDGET_PER_ENTRY = 3
COVER_BACKOFF_MS = [3000, 8000, 20000, 60000]
COVER_MAX_ATTEMPTS = 4
COVER_RATE_PAUSE_MS = 30000
MAX_LOW_BYTES = 40 * 1024 * 1024
MAX_HIGH_BYTES = 80 * 1024 * 1024
MIN_LOW = 1024
MIN_HIGH = 4096
MAX_ITEM_LOW = 1536 * 1024
MAX_ITEM_HIGH = 3 * 1024 * 1024

PASS = 0
FAIL = 0


def chk(name, cond, extra=''):
    global PASS, FAIL
    if cond:
        PASS += 1
        print('  ok   %s' % name)
    else:
        FAIL += 1
        print('  FAIL %s  %s' % (name, extra))


# ---------------------------------------------------------------- 低清判定
def is_low_res(w, h, cw, ch, fit='Cover'):
    """镜像 PosterImage.isLowRes（Cover 用 min、Contain 用 max）"""
    if w <= 0 or h <= 0 or cw <= 1 or ch <= 1:
        return False
    sx = w / cw
    sy = h / ch
    ratio = max(sx, sy) if fit == 'Contain' else min(sx, sy)
    return ratio < LOW_RES_RATIO


# ---------------------------------------------------------------- 图片魔数
def sniff(b, min_bytes):
    if len(b) < min_bytes or len(b) < 12:
        return ''
    if b[0] == 0xFF and b[1] == 0xD8 and b[2] == 0xFF:
        return 'jpg'
    if b[0] == 0x89 and b[1] == 0x50 and b[2] == 0x4E and b[3] == 0x47:
        return 'png'
    if b[0] == 0x47 and b[1] == 0x49 and b[2] == 0x46:
        return 'gif'
    if b[0] == 0x52 and b[1] == 0x49 and b[2] == 0x46 and b[3] == 0x46 \
            and b[8:12] == b'WEBP':
        return 'webp'
    return ''


# ---------------------------------------------------------------- TVmaze
def is_movie(m):
    t = m.get('typeName', '')
    return '电影' in t


def tvmaze_score(m, s):
    """镜像 TvmazeApi.scoreOf"""
    if is_movie(m):
        return -99
    sc = 0
    yr = s.get('premiered', '')[:4]
    my = m.get('year', '')
    if len(my) >= 4 and len(yr) == 4:
        if yr == my:
            sc += 3
        elif abs(int(yr) - int(my)) > 1:
            sc -= 3
    if s.get('language') == 'Chinese' or s.get('country') in ('CN', 'TW', 'HK'):
        sc += 2
    t = m.get('typeName', '')
    src_tv = any(k in t for k in ('剧', '连续', '电视'))
    src_anime = any(k in t for k in ('动漫', '动画'))
    src_variety = any(k in t for k in ('综艺', '真人秀'))
    st = s.get('type', '')
    if src_tv and st in ('Scripted', 'Documentary'):
        sc += 1
    if src_anime and st == 'Animation':
        sc += 1
    if src_variety and st == 'Reality':
        sc += 1
    if src_tv and st == 'Reality':
        sc -= 2
    return sc


def tvmaze_pick(m, shows):
    """镜像 TvmazeApi.pick：唯一候选才放行"""
    best = None
    passed = 0
    for s in shows:
        sc = tvmaze_score(m, s)
        s = dict(s)
        s['score'] = sc
        if sc < ACCEPT_SCORE or not s.get('image'):
            continue
        passed += 1
        if best is None or sc > best['score']:
            best = s
    if passed == 0:
        return None
    if passed > 1:
        return None  # ambiguous
    return best


# ---------------------------------------------------------------- 豆瓣 coverOk
def douban_cover_ok(confidence, exact_title, same_year, score):
    """
    镜像 CoverApi.fromDouban 的闸门：`if (!coverOk && confidence < 2) return null`
    即 **coverOk 或 confidence>=2** 才放行，其中
    coverOk = score>=4 或（标题精确 + 年份相同）。
    """
    cover_ok = score >= 4 or (exact_title and same_year)
    return bool(cover_ok or confidence >= 2)


# ---------------------------------------------------------------- 封面源链
class ChainState:
    def __init__(self):
        self.reason = 'no-source'


def chain_next(m, tried, state, behavior):
    """
    镜像 CoverApi.next()。behavior 描述各源「有没有货」：
      origin: bool      源站升清是否产出了新 URL
      douban_cached_ok / douban_net_ok: bool   豆瓣是否给出可用封面
      douban_cached_present: bool  是否有缓存条目（有但无封面）
      rate_limited: bool
      baike_ok / tvmaze_ok: bool
    """
    state.reason = 'no-source'

    if 'origin' not in tried:
        tried.add('origin')
        if behavior.get('origin'):
            return {'url': 'origin-big', 'source': 'origin'}

    if 'douban' not in tried:
        if behavior.get('douban_cached_present'):
            tried.add('douban')
            if behavior.get('douban_cached_ok'):
                return {'url': 'douban-cached', 'source': 'douban'}
        elif behavior.get('rate_limited'):
            # 不写 tried：限流解除后还能再来
            state.reason = 'rate-limited'
        else:
            tried.add('douban')
            if behavior.get('douban_net_ok'):
                return {'url': 'douban-net', 'source': 'douban'}

    if 'baike' not in tried:
        tried.add('baike')
        if behavior.get('baike_ok'):
            return {'url': 'baike-big', 'source': 'baike'}

    if 'tvmaze' not in tried:
        tried.add('tvmaze')
        if behavior.get('tvmaze_ok'):
            return {'url': 'tvmaze-big', 'source': 'tvmaze'}

    return None


def backoff_after(attempts):
    """第 attempts 次失败后的等待（镜像 HomeView：索引 attempts-1，越界取末位）"""
    idx = min(max(attempts - 1, 0), len(COVER_BACKOFF_MS) - 1)
    return COVER_BACKOFF_MS[idx]


def trim_should_fire(used, budget):
    return used > budget * 1.1


def trim_keep(entries, limit, touched):
    """镜像 trimPool 的排序：未 touched 的先删，同组按 mtime 升序删"""
    def key(e):
        return (1 if e['name'] in touched else 0, e['mtime'])
    total = sum(e['size'] for e in entries)
    kept = sorted(entries, key=key)
    removed = []
    i = 0
    while total > limit and i < len(kept):
        total -= kept[i]['size']
        removed.append(kept[i]['name'])
        i += 1
    return total, removed


# ---------------------------------------------------------------- 自测
def selftest():
    print('\n== 1. 低清判定 ==')
    chk('270x405 / 1080 宽 Cover → 低清', is_low_res(270, 405, 1080, 1920))
    chk('540x810 / 1080 宽 Cover → 低清', is_low_res(540, 810, 1080, 1920))
    chk('1080x1620 / 1080 宽 Cover → 不判', not is_low_res(1080, 1620, 1080, 1920))
    chk('1080x1620 / 1260 宽 Cover → 不判', not is_low_res(1080, 1620, 1260, 2240))
    chk('1080x1620 / 2560 平板 Cover → 判低清', is_low_res(1080, 1620, 2560, 1600))
    chk('1920x1080 / 1080x2340 Contain → 不判',
        not is_low_res(1920, 1080, 1080, 2340, 'Contain'))
    chk('1920x1080 / 1080x2340 Cover → 判低清',
        is_low_res(1920, 1080, 1080, 2340, 'Cover'))
    chk('ev 缺失（0/0）→ 不判', not is_low_res(0, 0, 1080, 1920))
    chk('容器尺寸 0 → 不判', not is_low_res(270, 405, 0, 0))

    print('\n== 2. 图片魔数 ==')
    jpg = bytes([0xFF, 0xD8, 0xFF, 0xE0]) + b'\x00' * 2000
    png = bytes([0x89, 0x50, 0x4E, 0x47]) + b'\x00' * 2000
    gif = b'GIF89a' + b'\x00' * 2000
    webp = b'RIFF' + struct.pack('<I', 6000) + b'WEBP' + b'\x00' * 6000
    html = b'<!DOCTYPE html><html><body>403 Forbidden</body></html>'
    chk('JPEG 通过', sniff(jpg, MIN_LOW) == 'jpg')
    chk('PNG 通过', sniff(png, MIN_LOW) == 'png')
    chk('GIF 通过', sniff(gif, MIN_LOW) == 'gif')
    chk('WEBP 通过', sniff(webp, MIN_HIGH) == 'webp')
    chk('HTML 错误页拒绝', sniff(html, MIN_LOW) == '')
    chk('空文件拒绝', sniff(b'', MIN_LOW) == '')
    chk('小于 minItemBytes 拒绝', sniff(jpg[:500], MIN_LOW) == '')

    print('\n== 3. TVmaze 置信 ==')
    tv = {'typeName': '国产剧', 'year': '2019'}
    chk('年份精确+中文+Scripted → 接受',
        tvmaze_pick(tv, [{'name': 'Joy of Life', 'premiered': '2019-11-26',
                          'language': 'Chinese', 'country': 'CN',
                          'type': 'Scripted', 'image': 'x.jpg'}]) is not None)
    chk('两个候选都过阈值 → 拒绝（ambiguous）',
        tvmaze_pick(tv, [
            {'name': 'A', 'premiered': '2019-01-01', 'language': 'Chinese',
             'country': 'CN', 'type': 'Scripted', 'image': 'a.jpg'},
            {'name': 'B', 'premiered': '2019-02-02', 'language': 'Chinese',
             'country': 'CN', 'type': 'Scripted', 'image': 'b.jpg'}]) is None)
    chk('年份差 2 → 拒绝',
        tvmaze_pick(tv, [{'name': 'A', 'premiered': '2021-01-01',
                          'language': 'Chinese', 'country': 'CN',
                          'type': 'Scripted', 'image': 'a.jpg'}]) is None)
    chk('源是电影 → 拒绝',
        tvmaze_pick({'typeName': '动作片电影', 'year': '2019'},
                    [{'name': 'A', 'premiered': '2019-01-01', 'language': 'Chinese',
                      'country': 'CN', 'type': 'Scripted', 'image': 'a.jpg'}]) is None)
    chk('英语/美国 + 无年份 → 拒绝',
        tvmaze_pick({'typeName': '剧', 'year': ''},
                    [{'name': 'A', 'premiered': '2019-01-01', 'language': 'English',
                      'country': 'US', 'type': 'Scripted', 'image': 'a.jpg'}]) is None)
    chk('无海报字段 → 拒绝',
        tvmaze_pick(tv, [{'name': 'A', 'premiered': '2019-01-01',
                          'language': 'Chinese', 'country': 'CN',
                          'type': 'Scripted', 'image': ''}]) is None)

    print('\n== 4. 豆瓣封面闸门 ==')
    chk('score 4 → 放行', douban_cover_ok(1, False, False, 4))
    chk('confidence 1 + 标题精确 + 年份相同 → 放行',
        douban_cover_ok(1, True, True, 3))
    chk('confidence 1 + 标题前缀包含 → 拒',
        not douban_cover_ok(1, False, True, 3))
    chk('confidence 1 + 年份缺 → 拒', not douban_cover_ok(1, True, False, 3))
    chk('confidence 2 → 放行', douban_cover_ok(2, False, False, 3))

    print('\n== 5. 封面源链 ==')
    st = ChainState()
    tried = set()
    # 豆瓣确认无此片（缓存里有 none 条目）→ 必须继续问百科
    c = chain_next({'name': 'X'}, tried, st,
                   {'douban_cached_present': True, 'douban_cached_ok': False,
                    'baike_ok': True})
    chk('豆瓣无封面后仍会问百科', c is not None and c['source'] == 'baike', str(c))

    st = ChainState()
    tried = set()
    c = chain_next({'name': 'X'}, tried, st, {'rate_limited': True})
    chk('限流 + 无其他源 → 返回 null', c is None)
    chk('限流不写 douban 到 tried', 'douban' not in tried, str(tried))
    chk('限流 reason=rate-limited', st.reason == 'rate-limited', st.reason)

    st = ChainState()
    tried = set()
    c = chain_next({'name': 'X'}, tried, st, {'rate_limited': True, 'tvmaze_ok': True})
    chk('限流时 TVmaze 仍会走', c is not None and c['source'] == 'tvmaze', str(c))

    st = ChainState()
    tried = set()
    c = chain_next({'name': 'X'}, tried, st, {})
    chk('全源无货 → null + no-source', c is None and st.reason == 'no-source')

    print('\n== 6. 退避与预算 ==')
    chk('第 1 次失败退避 3s', backoff_after(1) == 3000)
    chk('第 2 次失败退避 8s', backoff_after(2) == 8000)
    chk('第 3 次 20s', backoff_after(3) == 20000)
    chk('第 4 次 60s（且此时应已 dead）', backoff_after(4) == 60000)
    chk('超过次数仍取 60s（不越界）', backoff_after(9) == 60000)
    chk('MAX_ATTEMPTS=4 时第 4 次即放弃', COVER_MAX_ATTEMPTS == 4)
    chk('预算 3', COVER_BUDGET_PER_ENTRY == 3)
    chk('限流暂停 30s', COVER_RATE_PAUSE_MS == 30000)

    print('\n== 7. 缓存淘汰 ==')
    chk('105% 不触发 trim', not trim_should_fire(int(MAX_LOW_BYTES * 1.05), MAX_LOW_BYTES))
    chk('111% 触发 trim', trim_should_fire(int(MAX_LOW_BYTES * 1.11), MAX_LOW_BYTES))
    entries = [
        {'name': 'touched-new', 'size': 100, 'mtime': 500},
        {'name': 'cold-old', 'size': 100, 'mtime': 100},
        {'name': 'cold-new', 'size': 100, 'mtime': 900},
        {'name': 'touched-old', 'size': 100, 'mtime': 50},
    ]
    total, removed = trim_keep(entries, 250, {'touched-new', 'touched-old'})
    chk('优先删未被本会话碰过的', 'cold-old' in removed and 'cold-new' in removed, str(removed))
    chk('本会话命中的即使最旧也保留',
        'touched-new' not in removed and 'touched-old' not in removed, str(removed))
    chk('淘汰后回到上限内', total <= 250, str(total))

    entries2 = [{'name': 'a', 'size': 100, 'mtime': 300},
                {'name': 'b', 'size': 100, 'mtime': 100}]
    total2, removed2 = trim_keep(entries2, 100, set())
    chk('同组内 mtime 最旧先删', removed2 == ['b'], str(removed2))

    print('\n== 8. 分池预算 ==')
    chk('低清 40MB', MAX_LOW_BYTES == 40 * 1024 * 1024)
    chk('高清 80MB', MAX_HIGH_BYTES == 80 * 1024 * 1024)
    chk('高清单张上限 3MB', MAX_ITEM_HIGH == 3 * 1024 * 1024)
    chk('低清单张上限 1.5MB', MAX_ITEM_LOW == 1536 * 1024)

    print('\n---- 通过 %d / 失败 %d ----' % (PASS, FAIL))
    return FAIL == 0


# ---------------------------------------------------------------- 常量守卫
def read(rel):
    p = os.path.join(ETS, rel)
    with open(p, encoding='utf-8') as f:
        return f.read()


def guard():
    print('\n== 常量守卫（与 ArkTS 源码比对）==')
    pi = read('components/PosterImage.ets')
    tv = read('api/TvmazeApi.ets')
    hv = read('pages/HomeView.ets')
    pc = read('common/PosterCache.ets')

    checks = [
        ('LOW_RES_RATIO 0.62', r'const LOW_RES_RATIO: number = ([0-9.]+);', pi, LOW_RES_RATIO),
        ('ACCEPT_SCORE 5', r'const ACCEPT_SCORE: number = (\d+);', tv, ACCEPT_SCORE),
        ('预算 3', r'const COVER_BUDGET_PER_ENTRY: number = (\d+);', hv, COVER_BUDGET_PER_ENTRY),
        ('最大尝试 4', r'const COVER_MAX_ATTEMPTS: number = (\d+);', hv, COVER_MAX_ATTEMPTS),
        ('限流暂停 30000', r'const COVER_RATE_PAUSE_MS: number = (\d+);', hv, COVER_RATE_PAUSE_MS),
        ('低清 40MB', r'MAX_LOW_BYTES: number = (\d+) \* 1024 \* 1024;', pc, 40),
        ('高清 80MB', r'MAX_HIGH_BYTES: number = (\d+) \* 1024 \* 1024;', pc, 80),
    ]
    bad = 0
    for name, pat, text, want in checks:
        m = re.search(pat, text)
        if m is None:
            print('  MISS %s（源码里找不到）' % name)
            bad += 1
            continue
        got = float(m.group(1))
        if abs(got - want) > 1e-9:
            print('  DIFF %s  脚本=%s 源码=%s' % (name, want, got))
            bad += 1
        else:
            print('  ok   %s' % name)

    m = re.search(r'const COVER_BACKOFF_MS: number\[\] = \[([0-9,\s]+)\];', hv)
    if m is None:
        print('  MISS COVER_BACKOFF_MS')
        bad += 1
    else:
        arr = [int(x) for x in m.group(1).split(',') if x.strip()]
        if arr != COVER_BACKOFF_MS:
            print('  DIFF COVER_BACKOFF_MS 脚本=%s 源码=%s' % (COVER_BACKOFF_MS, arr))
            bad += 1
        else:
            print('  ok   COVER_BACKOFF_MS')

    print('---- 漂移 %d 项 ----' % bad)
    return bad == 0


def main():
    ok = True
    if '--guard' in sys.argv:
        ok = guard() and ok
    if '--selftest' in sys.argv or len(sys.argv) == 1:
        ok = selftest() and ok
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
