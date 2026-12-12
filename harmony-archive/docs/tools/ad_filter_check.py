#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
AdFilter 离线验证台 —— Python 逐行复刻 entry/src/main/ets/common/AdFilter.ets。

为什么需要它：广告识别规则的任何误判都会**删掉正片**，属于不可接受的错误。
所以规则必须先在这台离线验证台上跑过真实数据批量比对，通过硬门槛后才允许进 App。

硬门槛（全部必须满足）：
  ① 干净源池误报率 == 0        （删除任意分片都算误报）
  ② 注入源池检出率 >= 95%      （删除的分片集合必须与 ground truth 完全一致）
  ③ 时间轴偏差 == 0            （删除分片 EXTINF 之和 == GT 广告时长）
  ④ 安全闸门违例 == 0          （剔除比例 > 40% 的实例）
  ⑤ 幂等性                    （对已过滤文本再跑一次无变化）

用法：
  python3 tools/ad_filter_check.py --selftest          # 内嵌回归用例（无需网络）
  python3 tools/ad_filter_check.py --crawl             # 抓取真实清单到缓存
  python3 tools/ad_filter_check.py --offline           # 用缓存跑全量比对
  python3 tools/ad_filter_check.py                     # crawl + offline 一把跑
"""

import os
import re
import sys
import json
import time
import random
import hashlib
import argparse
import collections
import concurrent.futures as cf
import urllib.request
import urllib.parse
import ssl

# 本机 shell 有 HTTP_PROXY/HTTPS_PROXY，会让源请求报 Tunnel connect —— 必须清掉才能直连
for _k in ('http_proxy', 'https_proxy', 'HTTP_PROXY', 'HTTPS_PROXY', 'all_proxy', 'ALL_PROXY'):
    os.environ.pop(_k, None)

# ★仓库根：脚本在 harmony/tools/，往上三层
# ★ROOT = harmony-archive/（2026-12-12 归档后，脚本从 harmony/tools/ 移到 harmony-archive/docs/tools/）
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
CACHE = '/tmp/ad_cache'
POOL = '/tmp/m3u8_list.json'
UA = 'Mozilla/5.0 (Linux, Android 12) AppleWebKit/537.36 Chrome/120 Mobile Safari/537.36'
CTX = ssl.create_default_context()
CTX.check_hostname = False
CTX.verify_mode = ssl.CERT_NONE

# ===== 与 AdFilter.ets 一一对应的常量 =====
AD_PATH_KEYS = ['/adjump/', '/advert/', '/advertisement/', '/preroll/', '/midroll/', '/ads/']
AD_MARK_RE = re.compile(r'ad[-_ ]?inject', re.I)
MAX_AD_SEGS = 16          # ★2026-11-06 按 109 份真实清单收紧（实测广告 4~9 段）
MAX_AD_MS = 60000         # 实测最大 25.8s，60s 留 2.3 倍余量
MAX_AD_BLOCKS = 8         # 结构规则候选块数量上限（超过=封装伪影，真广告 1~4 块）
MAX_CANDIDATE_RATIO = 0.2 # 候选块总时长占全片比例上限（真广告 1~2.4%，伪影 98.9~99.8%）
MAX_FOREIGN_RATIO = 0.2
ABORT_RATIO = 0.4

# 已知「干净」的源（普查 111 份样本 0 广告）—— 用于误报率统计
CLEAN_SITE_KEYS = ('率率', '闪电', '无尽', '非凡')
# 已知「注入」的源
INJECT_SITE_KEYS = ('量子资源2', '量子资源', '暴风')


def http_get(url, timeout=12, referer=None):
    h = {'User-Agent': UA}
    if referer:
        h['Referer'] = referer
    else:
        m = re.match(r'https?://([^/]+)', url)
        if m:
            h['Referer'] = 'https://%s/' % m.group(1)
    return urllib.request.urlopen(urllib.request.Request(url, headers=h),
                                  timeout=timeout, context=CTX).read().decode('utf-8', 'ignore')


# =====================================================================
# AdFilter 复刻
# =====================================================================

def resolve_uri(uri, base):
    if uri.startswith('http://') or uri.startswith('https://'):
        return uri
    b = base or ''
    if uri.startswith('//'):
        i = b.find('://')
        return (b[:i] if i > 0 else 'https') + ':' + uri
    se = b.find('://')
    if se < 0:
        return uri
    if uri.startswith('/'):
        he = b.find('/', se + 3)
        return (b + uri) if he < 0 else (b[:he] + uri)
    q = b.find('?')
    clean = b[:q] if q >= 0 else b
    sl = clean.rfind('/')
    if sl < 0:
        return uri
    return clean[:sl + 1] + uri


def dir_of(abs_uri):
    q = abs_uri.find('?')
    clean = abs_uri[:q] if q >= 0 else abs_uri
    sl = clean.rfind('/')
    return '' if sl < 0 else clean[:sl + 1]


def last_extinf_ms(tags):
    for t in reversed(tags):
        t = t.strip()
        if not t.startswith('#EXTINF:'):
            continue
        v = t[8:].strip()
        c = v.find(',')
        if c >= 0:
            v = v[:c].strip()
        try:
            return round(float(v) * 1000)
        except ValueError:
            return 0
    return 0


class Seg:
    __slots__ = ('tags', 'uri', 'abs_uri', 'dir', 'dur_ms', 'has_disc', 'idx')


def parse_playlist(text, base):
    head, tail, segs = [], [], []
    # ★ 分界点是「第一条 #EXTINF」而不是「第一条分片 URI」：
    #   #EXTINF 属于它后面那个分片的标签块。用「是否见过分片 URI」判断会让
    #   第一条 #EXTINF 落到 head，首个分片时长算成 0，广告区间整体偏移一个分片。
    pending, started = [], False
    for ln in text.split('\n'):
        if ln.endswith('\r'):
            ln = ln[:-1]
        t = ln.strip()
        if not t or t.startswith('#'):
            if t.startswith('#EXTINF'):
                started = True
            (pending if started else head).append(ln)
            continue
        s = Seg()
        s.tags = pending
        pending = []
        s.uri = t
        s.abs_uri = resolve_uri(t, base)
        s.dir = dir_of(s.abs_uri)
        s.dur_ms = last_extinf_ms(s.tags)
        s.has_disc = any('#EXT-X-DISCONTINUITY' in x for x in s.tags)
        s.idx = len(segs)
        segs.append(s)
        started = True
    tail.extend(pending)
    return head, segs, tail


def filter_playlist(text, base):
    """复刻 AdFilter.filter()，返回 (result_dict, removed_idx_set)"""
    r = dict(text=text, ads=[], removed_segments=0, removed_ms=0, changed=False,
             aborted=False, abort_reason='', is_master=False, is_live=False,
             total_segments=0, total_ms=0)
    src = text or ''
    if not src or '#EXTM3U' not in src:
        r['aborted'] = True
        r['abort_reason'] = 'notm3u8'
        return r, set()
    has_si = '#EXT-X-STREAM-INF' in src
    has_ei = '#EXTINF' in src
    if has_si and not has_ei:
        r['is_master'] = True
        r['aborted'] = True
        r['abort_reason'] = 'master'
        return r, set()
    r['is_live'] = '#EXT-X-ENDLIST' not in src
    if '#EXT-X-BYTERANGE' in src:
        r['aborted'] = True
        r['abort_reason'] = 'byterange'
        return r, set()

    head, segs, tail = parse_playlist(src, base)
    r['total_segments'] = len(segs)
    total_ms = sum(s.dur_ms for s in segs)
    r['total_ms'] = total_ms
    if len(segs) < 2:
        r['aborted'] = True
        r['abort_reason'] = 'unparsable'
        return r, set()

    cuts = [i for i, s in enumerate(segs) if s.has_disc]
    blocks = []
    if not cuts:
        blocks.append((0, len(segs) - 1, False, False))
    else:
        if cuts[0] > 0:
            blocks.append((0, cuts[0] - 1, False, False))
        for j, st in enumerate(cuts):
            en = cuts[j + 1] - 1 if j + 1 < len(cuts) else len(segs) - 1
            if en < st:
                continue
            blocks.append((st, en, True, j + 1 < len(cuts)))

    dir_count = collections.Counter(s.dir for s in segs)
    dom = dir_count.most_common(1)[0][0]

    seq_keys = [''.join(segs[i].abs_uri + '|' for i in range(b[0], b[1] + 1)) for b in blocks]
    seq_count = collections.Counter(seq_keys)

    is_ad, conf, reason = [], [], []
    r4_ms = []  # R4 候选块时长（-1 = 非候选），判定放第二遍以排除封装伪影
    for bi, (st, en, ld, rd) in enumerate(blocks):
        n = en - st + 1
        c, rs = 0, ''
        # R1 明文标记
        for i in range(st, en + 1):
            for t in segs[i].tags:
                t2 = t.strip()
                if len(t2) < 2 or not t2.startswith('#') or t2.startswith('#EXT'):
                    continue
                if AD_MARK_RE.search(t2):
                    c, rs = 2, 'marker'
                    break
            if c:
                break
        # R2 广告路径
        if c < 2:
            for i in range(st, en + 1):
                u = segs[i].abs_uri.lower()
                if any(k in u for k in AD_PATH_KEYS):
                    c, rs = 2, 'ad-path'
                    break
        # R3 标准 CUE
        if c < 2:
            for i in range(st, en + 1):
                if any(x in t for t in segs[i].tags
                       for x in ('#EXT-X-CUE-OUT', '#EXT-X-CUE-IN', '#EXT-X-SCTE35',
                                 '#EXT-X-DATERANGE', '#EXT-X-ASSET')):
                    c, rs = 2, 'cue'
                    break
        # R5 同素材重复
        if c < 2 and n >= 2 and seq_count[seq_keys[bi]] >= 2:
            c, rs = 2, 'repeat'
        # R4 候选（判定放第二遍：先按全清单统计排除「封装伪影」）
        cand = -1
        if c == 0 and ld and rd and n <= MAX_AD_SEGS:
            dur = sum(segs[i].dur_ms for i in range(st, en + 1))
            if dur <= MAX_AD_MS:
                cand = dur
        r4_ms.append(cand)
        is_ad.append(c > 0)
        conf.append(c)
        reason.append(rs)

    # 闸门 2.5：封装伪影（每 5 段一个 DISCONTINUITY 的封装方式）
    r4_cnt = sum(1 for v in r4_ms if v >= 0)
    r4_total = sum(v for v in r4_ms if v >= 0)
    if r4_cnt > 0 and (r4_cnt >= MAX_AD_BLOCKS
                       or (total_ms > 0 and r4_total > total_ms * MAX_CANDIDATE_RATIO)):
        r['aborted'] = True
        r['abort_reason'] = 'packaging'
        return r, set()

    # 第二遍：对剩余候选做结构判定
    for bi in range(len(blocks)):
        if r4_ms[bi] < 0:
            continue
        st, en = blocks[bi][0], blocks[bi][1]
        all_foreign = all(segs[i].dir != dom for i in range(st, en + 1))
        f_dirs = {segs[i].dir for i in range(st, en + 1) if segs[i].dir != dom}
        fn = max((dir_count.get(d, 0) for d in f_dirs), default=0)
        if all_foreign and fn < len(segs) * MAX_FOREIGN_RATIO:
            conf[bi], reason[bi] = 2, 'disc-prefix'
        else:
            conf[bi], reason[bi] = 1, 'disc-block'
        is_ad[bi] = True

    if r['is_live']:
        for bi in range(len(blocks)):
            if conf[bi] < 2:
                is_ad[bi], conf[bi], reason[bi] = False, 0, ''

    removed = set()
    removed_ms = 0
    for bi, (st, en, ld, rd) in enumerate(blocks):
        if not is_ad[bi]:
            continue
        for i in range(st, en + 1):
            removed.add(i)
            removed_ms += segs[i].dur_ms
    if not removed:
        return r, set()
    if len(removed) >= len(segs):
        r['aborted'] = True
        r['abort_reason'] = 'all'
        return r, set()
    if len(removed) > len(segs) * ABORT_RATIO or (total_ms > 0 and removed_ms > total_ms * ABORT_RATIO):
        r['aborted'] = True
        r['abort_reason'] = 'ratio'
        return r, set()

    # ★2026-11-06 与 ETS 对齐：拼接处**保留**一条 DISCONTINUITY（旧实现会剥掉，
    #   导致 AVPlayer 总时长估算偏移 6.2s、跨拼接 seek 可能音画不同步）
    prefix, cum = [], 0
    for s in segs:
        prefix.append(cum)
        cum += s.dur_ms

    out = list(head)
    for bi, (st, en, ld, rd) in enumerate(blocks):
        if is_ad[bi]:
            r['ads'].append(dict(start_ms=prefix[st],
                                 end_ms=prefix[en] + segs[en].dur_ms,
                                 seg_count=en - st + 1,
                                 confidence=conf[bi],
                                 reason=reason[bi]))
            continue
        for i in range(st, en + 1):
            s = segs[i]
            for t in s.tags:
                out.append(t)
            out.append(s.uri)
    out.extend(tail)

    r['text'] = '\n'.join(out)
    r['removed_segments'] = len(removed)
    r['removed_ms'] = removed_ms
    r['changed'] = True
    return r, removed


def ground_truth(text, base):
    """Ground truth 广告分片下标集合。
    注入器 A：块内出现 `ad-injected` 注释  → 该块全部为广告
    注入器 B：分片地址含 /adjump/         → 该分片为广告
    """
    _, segs, _ = parse_playlist(text, base)
    cuts = [i for i, s in enumerate(segs) if s.has_disc]
    blocks = []
    if not cuts:
        blocks.append((0, len(segs) - 1))
    else:
        if cuts[0] > 0:
            blocks.append((0, cuts[0] - 1))
        for j, st in enumerate(cuts):
            en = cuts[j + 1] - 1 if j + 1 < len(cuts) else len(segs) - 1
            if en >= st:
                blocks.append((st, en))
    gt = set()
    for st, en in blocks:
        marked = False
        for i in range(st, en + 1):
            for t in segs[i].tags:
                t2 = t.strip()
                if t2.startswith('#') and not t2.startswith('#EXT') and AD_MARK_RE.search(t2):
                    marked = True
        if marked:
            gt.update(range(st, en + 1))
    for i, s in enumerate(segs):
        if '/adjump/' in s.abs_uri.lower():
            gt.add(i)
    return gt, segs


# =====================================================================
# 内嵌回归用例（无需网络）
# =====================================================================

# 注意：fixture 必须贴近真实体量。真实清单有上千分片、广告占比约 2%；
# 若造一个「7 分片里 3 个是广告」的迷你清单，会正确触发「剔除比例 > 40% 判误检」的安全闸门，
# 测的就不是识别规则而是闸门了。所以下面每个 fixture 都铺 80 个正片分片打底。

BASE = 'https://v.cdnlz13.com/20230907/17401_57feadd2/2000k/hls/mixed.m3u8'


def _ppvod_fixture():
    """注入器 A 真实形态：正片(相对路径) → 明文标记 + 成对 DISCONTINUITY 包裹的 7 分片广告(绝对路径) → 正片"""
    pre = ''.join('#EXTINF:3.336667,\n5f0843997c7000%04d.ts\n' % i for i in range(40))
    post = ''.join('#EXTINF:3.336667,\n5f0843997c7001%04d.ts\n' % i for i in range(40))
    ad = '# ppvod-ad-injected v1\n#EXT-X-DISCONTINUITY\n'
    for i in range(6):
        ad += '#EXTINF:4,\n/20261003/84_9109598f/2000k/hls/751808405d700000%d.ts\n' % i
    ad += '#EXTINF:1.76,\n/20261003/84_9109598f/2000k/hls/751808405d7000006.ts\n'
    return ('#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:7\n#EXT-X-MEDIA-SEQUENCE:0\n'
            + pre + ad + '#EXT-X-DISCONTINUITY\n' + post + '#EXT-X-ENDLIST\n')


def _adjump_fixture(pods=2):
    """注入器 B 真实形态：无任何注释标记，靠路径 /video/adjump/time/ 识别；pods=2 时同一素材插两次"""
    pre = ''.join('#EXTINF:3,\n0000%03d.ts\n' % i for i in range(40))
    mid = ''.join('#EXTINF:3,\n0001%03d.ts\n' % i for i in range(40))
    post = ''.join('#EXTINF:3,\n0002%03d.ts\n' % i for i in range(40))
    ad = '#EXT-X-DISCONTINUITY\n' + ''.join(
        '#EXTINF:2.9,\n/video/adjump/time/1787320198904000000%d.ts\n' % i for i in range(3))
    body = pre + ad + '#EXT-X-DISCONTINUITY\n' + mid
    body += (ad + '#EXT-X-DISCONTINUITY\n' + post) if pods >= 2 else post
    return ('#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:6\n#EXT-X-PLAYLIST-TYPE:VOD\n'
            '#EXT-X-MEDIA-SEQUENCE:0\n' + body + '#EXT-X-ENDLIST\n')


def _structural_fixture():
    """未知注入器：无注释标记、路径也无关键字，只能靠「成对 DISCONTINUITY + 目录突变」识别"""
    pre = ''.join('#EXTINF:3,\ncontent/%04d.ts\n' % i for i in range(40))
    post = ''.join('#EXTINF:3,\ncontent/%04d.ts\n' % (i + 40) for i in range(40))
    ad = ('#EXT-X-DISCONTINUITY\n'
          + ''.join('#EXTINF:4,\nother-cdn/creative/%02d.ts\n' % i for i in range(6))
          + '#EXTINF:1.76,\nother-cdn/creative/06.ts\n')
    return ('#EXTM3U\n#EXT-X-TARGETDURATION:7\n#EXT-X-MEDIA-SEQUENCE:0\n'
            + pre + ad + '#EXT-X-DISCONTINUITY\n' + post + '#EXT-X-ENDLIST\n')


def _long_disc_fixture():
    """★回归用例：成对 DISCONTINUITY 包裹、但**真实时长 200s** 的块必须 0 删除。

    这正是 ETS 旧版 `break` bug 的受害场景：块首就是主导目录分片时，旧实现把 dur
    只算成一个分片（3s），于是 120s 安全阀失效、整块被当广告删掉。
    """
    pre = ''.join('#EXTINF:3,\ncontent/%04d.ts\n' % i for i in range(40))
    post = ''.join('#EXTINF:3,\ncontent/%04d.ts\n' % (i + 40) for i in range(40))
    # 50 个 4s 分片 = 200s，同目录（模拟正片中途换编码产生的长块）
    body = ''.join('#EXTINF:4,\ncontent/%04d.ts\n' % (i + 100) for i in range(50))
    return ('#EXTM3U\n#EXT-X-TARGETDURATION:7\n#EXT-X-MEDIA-SEQUENCE:0\n'
            + pre + '#EXT-X-DISCONTINUITY\n' + body + '#EXT-X-DISCONTINUITY\n'
            + post + '#EXT-X-ENDLIST\n')


def _repeat_only_fixture():
    """仅「同素材重复」可识别：广告与正片同目录（R4 不触发），但同一组分片被插了两次"""
    pre = ''.join('#EXTINF:3,\ncontent/c%04d.ts\n' % i for i in range(40))
    mid = ''.join('#EXTINF:3,\ncontent/m%04d.ts\n' % i for i in range(40))
    post = ''.join('#EXTINF:3,\ncontent/p%04d.ts\n' % i for i in range(40))
    ad = ('#EXT-X-DISCONTINUITY\n'
          + ''.join('#EXTINF:3,\ncontent/spot%d.ts\n' % i for i in range(4)))
    return ('#EXTM3U\n#EXT-X-TARGETDURATION:7\n#EXT-X-MEDIA-SEQUENCE:0\n'
            + pre + ad + '#EXT-X-DISCONTINUITY\n' + mid
            + ad + '#EXT-X-DISCONTINUITY\n' + post + '#EXT-X-ENDLIST\n')

# 闪电式：大量 discontinuity 但所有分片同目录 → 必须 0 删除
MANY_DISC_CLEAN = '#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXT-X-MEDIA-SEQUENCE:0\n' + ''.join(
    '#EXTINF:2,\nyyv2.qwe132456.cc/a%d.ts\n#EXT-X-DISCONTINUITY\n' % i for i in range(40)
) + '#EXT-X-ENDLIST\n'

MASTER = """#EXTM3U
#EXT-X-STREAM-INF:PROGRAM-ID=1,BANDWIDTH=800000,RESOLUTION=1920x800
2000k/hls/mixed.m3u8
"""

BYTERANGE = """#EXTM3U
#EXT-X-TARGETDURATION:6
#EXT-X-BYTERANGE:75232@0
#EXTINF:6,
#EXT-X-DISCONTINUITY
/video/adjump/time/a.ts
#EXTINF:6,
/video/adjump/time/b.ts
#EXT-X-ENDLIST
"""

LIVE_WITH_STRUCTURE = """#EXTM3U
#EXT-X-TARGETDURATION:6
#EXT-X-MEDIA-SEQUENCE:100
#EXTINF:3,
aaa/1.ts
#EXTINF:3,
aaa/2.ts
#EXT-X-DISCONTINUITY
#EXTINF:3,
bbb/9.ts
#EXTINF:3,
bbb/10.ts
#EXT-X-DISCONTINUITY
#EXTINF:3,
aaa/3.ts
"""


def selftest():
    print('=' * 78)
    print('内嵌回归用例')
    print('=' * 78)
    fail = 0

    def chk(name, cond, extra=''):
        nonlocal fail
        if not cond:
            fail += 1
        print('  %s %s%s' % ('✅' if cond else '❌', name, ('  ' + extra) if extra else ''))

    # ---- 1. ppvod：明文标记注入器 ----
    txt = _ppvod_fixture()
    gt, segs = ground_truth(txt, BASE)
    r, rm = filter_playlist(txt, BASE)
    chk('ppvod 检出 7 分片', r['changed'] and len(rm) == 7, 'removed=%d' % len(rm))
    chk('ppvod 与 GT 精确一致', rm == gt)
    chk('ppvod 剔除时长 25.76s', r['removed_ms'] == 25760, '%dms' % r['removed_ms'])
    chk('ppvod 区间数 1 且起点 = 正片总时长', len(r['ads']) == 1 and r['ads'][0]['start_ms'] == 40 * 3337,
        'start=%s' % [a['start_ms'] for a in r['ads']])
    chk('ppvod 区间跨度 = 25760ms',
        len(r['ads']) == 1 and r['ads'][0]['end_ms'] - r['ads'][0]['start_ms'] == 25760)
    chk('ppvod 规则 = marker', len(r['ads']) == 1 and r['ads'][0]['reason'] == 'marker')
    # ★拼接处必须保留 1 条（删掉广告后前后正片 PTS 跳变，按 HLS 规范要声明不连续）
    chk('ppvod 拼接处保留 1 条 DISCONTINUITY', r['text'].count('#EXT-X-DISCONTINUITY') == 1,
        '剩 %d' % r['text'].count('#EXT-X-DISCONTINUITY'))
    chk('ppvod 全局标签原样保留',
        '#EXT-X-MEDIA-SEQUENCE:0' in r['text'] and '#EXT-X-ENDLIST' in r['text']
        and '#EXT-X-TARGETDURATION:7' in r['text'])
    chk('ppvod 广告分片已彻底消失', '20261003' not in r['text'])
    kept = parse_playlist(r['text'], BASE)[1]
    chk('ppvod 分片数 = 原文 - 7', len(kept) == len(segs) - 7, '%d vs %d' % (len(kept), len(segs) - 7))
    chk('ppvod 首/末正片分片未变', kept[0].uri == segs[0].uri and kept[-1].uri == segs[-1].uri)
    chk('ppvod 删除点两侧正片直接相邻',
        kept[39].uri == '5f0843997c70000039.ts' and kept[40].uri == '5f0843997c70010000.ts',
        '%s | %s' % (kept[39].uri, kept[40].uri))

    # ---- 2. adjump：路径字面注入器（无任何注释标记）----
    for pods, exp in ((1, 3), (2, 6)):
        t2 = _adjump_fixture(pods)
        g2, _ = ground_truth(t2, BASE)
        r2, rm2 = filter_playlist(t2, BASE)
        chk('adjump(pods=%d) 检出 %d 分片' % (pods, exp), len(rm2) == exp, 'removed=%d' % len(rm2))
        chk('adjump(pods=%d) 与 GT 精确一致' % pods, rm2 == g2)
        chk('adjump(pods=%d) 无广告路径残留' % pods, '/adjump/' not in r2['text'])
        chk('adjump(pods=%d) 拼接处保留 %d 条 DISCONTINUITY' % (pods, pods),
            r2['text'].count('#EXT-X-DISCONTINUITY') == pods,
            '剩 %d' % r2['text'].count('#EXT-X-DISCONTINUITY'))

    # ---- 3. 结构性规则：无标记、无关键字，只有「成对 DISCONTINUITY + 目录突变」----
    t3 = _structural_fixture()
    r3, rm3 = filter_playlist(t3, BASE)
    chk('结构性检出 7 分片', len(rm3) == 7, 'removed=%d' % len(rm3))
    chk('结构性规则 = disc-prefix', len(r3['ads']) == 1 and r3['ads'][0]['reason'] == 'disc-prefix',
        str([a['reason'] for a in r3['ads']]))
    # ★期望值从 1 改为 2：这条断言原先反映的是 Python 版「只保留 all_foreign 分支、
    #   从不升级置信度」的旧行为，而 ETS 一直是 `allForeign && 目录稀有 → disc-prefix(c=2)`。
    #   本次把两边对齐到 ETS 口径。c=2 只影响 live 闸门（live 只保留 c>=2），不影响点播剔除。
    chk('结构性置信度 = 2（目录突变，高置信）',
        len(r3['ads']) == 1 and r3['ads'][0]['confidence'] == 2,
        str([a.get('confidence') for a in r3['ads']]))

    # ---- 3b. ★回归：成对 DISCONTINUITY 但真实时长 200s 的长块，必须 0 删除 ----
    t3b = _long_disc_fixture()
    r3b, rm3b = filter_playlist(t3b, BASE)
    chk('长 DISCONTINUITY 块（200s）0 删除', len(rm3b) == 0,
        'removed=%d reason=%s' % (len(rm3b), str([a.get('reason') for a in r3b['ads']])))
    chk('长 DISCONTINUITY 块未改动清单', r3b['changed'] is False)

    # ---- 3c. ★2026-11-06 真实形态回归（三条，全部来自 109 份清单实测）----

    # 3c-1 封装伪影：每 5 段一个 DISCONTINUITY，全片 63 块 → 必须整份放弃、0 删除
    art = ['#EXTM3U', '#EXT-X-TARGETDURATION:5', '#EXT-X-PLAYLIST-TYPE:VOD']
    for b in range(63):
        if b > 0:
            art.append('#EXT-X-DISCONTINUITY')
        for k in range(5):
            art.append('#EXTINF:4,')
            art.append('seg/%d_%d.ts' % (b, k))
    art.append('#EXT-X-ENDLIST')
    r_art, rm_art = filter_playlist('\n'.join(art), 'https://x.com/a/index.m3u8')
    chk('封装伪影（63 块 × 5 段）判 packaging 且 0 删除',
        r_art['aborted'] and r_art['abort_reason'] == 'packaging' and len(rm_art) == 0,
        '%s removed=%d' % (r_art['abort_reason'], len(rm_art)))

    # 3c-2 静默广告 pod（电影天堂形态）：2 段 19.1s/15.8s，无标记、同目录
    sil = ['#EXTM3U', '#EXT-X-TARGETDURATION:7', '#EXT-X-PLAYLIST-TYPE:VOD']
    for i in range(20):
        sil.append('#EXTINF:5,')
        sil.append('c/%d.ts' % i)
    sil.append('#EXT-X-DISCONTINUITY')
    for i, d in enumerate([5.57, 2.93, 5.7, 3.33, 1.53]):
        sil.append('#EXTINF:%s,' % d)
        sil.append('c/ad1_%d.ts' % i)
    sil.append('#EXT-X-DISCONTINUITY')
    for i in range(20):
        sil.append('#EXTINF:5,')
        sil.append('c/%d.ts' % (100 + i))
    sil.append('#EXT-X-DISCONTINUITY')
    for i, d in enumerate([6.67, 2.13, 3.23, 3.73]):
        sil.append('#EXTINF:%s,' % d)
        sil.append('c/ad2_%d.ts' % i)
    sil.append('#EXT-X-DISCONTINUITY')
    for i in range(20):
        sil.append('#EXTINF:5,')
        sil.append('c/%d.ts' % (200 + i))
    sil.append('#EXT-X-ENDLIST')
    r_sil, rm_sil = filter_playlist('\n'.join(sil), 'https://x.com/a/index.m3u8')
    chk('静默广告 pod（5+4 段）检出 9 分片', len(rm_sil) == 9, 'removed=%d' % len(rm_sil))
    chk('静默广告 pod 规则 = disc-block（同目录，中置信）',
        len(r_sil['ads']) == 2 and all(a['reason'] == 'disc-block' for a in r_sil['ads']),
        str([a['reason'] for a in r_sil['ads']]))

    # 3c-3 正片短尾块（天堂《工地恋歌》实测 16.9s，只有左侧 DISCONTINUITY）→ 0 删除
    tail = ['#EXTM3U', '#EXT-X-TARGETDURATION:7', '#EXT-X-PLAYLIST-TYPE:VOD']
    for i in range(30):
        tail.append('#EXTINF:5,')
        tail.append('c/%d.ts' % i)
    tail.append('#EXT-X-DISCONTINUITY')
    for i, d in enumerate([4.0, 3.5, 3.2, 3.1, 3.1]):
        tail.append('#EXTINF:%s,' % d)
        tail.append('c/tail%d.ts' % i)
    tail.append('#EXT-X-ENDLIST')
    r_tail, rm_tail = filter_playlist('\n'.join(tail), 'https://x.com/a/index.m3u8')
    chk('正片短尾块（16.9s，仅左 DISC）0 删除', len(rm_tail) == 0 and not r_tail['changed'],
        'removed=%d' % len(rm_tail))

    # ---- 4. 仅「同素材重复」可识别 ----
    t4 = _repeat_only_fixture()
    r4, rm4 = filter_playlist(t4, BASE)
    chk('同素材重复检出 8 分片（2 处 × 4）', len(rm4) == 8, 'removed=%d' % len(rm4))
    chk('规则 = repeat', len(r4['ads']) == 2 and all(a['reason'] == 'repeat' for a in r4['ads']),
        str([a['reason'] for a in r4['ads']]))

    # ---- 5. 干净池：大量 discontinuity 但同目录 → 0 删除 ----
    r5, rm5 = filter_playlist(MANY_DISC_CLEAN, 'https://v2.qqqrst.com/a/b/index.m3u8')
    chk('干净（40 个 discontinuity 同目录）0 删除', not r5['changed'] and not rm5,
        'changed=%s removed=%d' % (r5['changed'], len(rm5)))

    # ---- 6. 安全闸门 ----
    r6, _ = filter_playlist(MASTER, 'https://x.com/a/index.m3u8')
    chk('主清单 isMaster 且不删', r6['is_master'] and r6['aborted'] and not r6['changed'])
    r7, _ = filter_playlist(BYTERANGE, 'https://bfeng10.com/a/index.m3u8')
    chk('BYTERANGE 闸门放弃', r7['aborted'] and r7['abort_reason'] == 'byterange')
    r8, rm8 = filter_playlist(LIVE_WITH_STRUCTURE, 'https://x.com/a/index.m3u8')
    chk('live 下结构性规则不生效', r8['is_live'] and not rm8, 'removed=%d' % len(rm8))
    thin = ('#EXTM3U\n#EXT-X-TARGETDURATION:7\n#EXT-X-MEDIA-SEQUENCE:0\n'
            + ''.join('#EXTINF:3,\nc%d.ts\n' % i for i in range(5))
            + '#EXT-X-DISCONTINUITY\n'
            + ''.join('#EXTINF:4,\n/video/adjump/time/s%d.ts\n' % i for i in range(6))
            + '#EXT-X-DISCONTINUITY\n#EXTINF:3,\nc9.ts\n#EXT-X-ENDLIST\n')
    r9, rm9 = filter_playlist(thin, BASE)
    chk('剔除比例闸门放弃（6/12 = 50% > 40%）',
        r9['aborted'] and r9['abort_reason'] == 'ratio' and not rm9, r9['abort_reason'])

    # ---- 7. 幂等性 ----
    r10, rm10 = filter_playlist(r['text'], BASE)
    chk('幂等（ppvod 过滤后再过滤无变化）', not r10['changed'] and not rm10 and r10['text'] == r['text'])
    r11, rm11 = filter_playlist(r2['text'], BASE)
    chk('幂等（adjump 过滤后再过滤无变化）', not r11['changed'] and not rm11)
    r12, rm12 = filter_playlist(t3 and r3['text'], BASE)
    chk('幂等（结构性过滤后再过滤无变化）', not r12['changed'] and not rm12)

    print('\n  %s' % ('全部通过 ✅' if fail == 0 else '%d 项未通过 ❌' % fail))
    return fail


# =====================================================================
# 抓取 + 批量比对
# =====================================================================

def load_pool():
    if os.path.exists(POOL):
        return json.load(open(POOL))
    pool = []
    for f in ('entry/src/main/resources/rawfile/merged.json',
              'entry/src/main/resources/rawfile/config.json'):
        p = os.path.join(ROOT, f)
        if not os.path.exists(p):
            continue
        for s in json.load(open(p)).get('sites', []):
            if s.get('type') in (0, 1) and s.get('api'):
                pool.append((s.get('name', ''), s.get('api', '')))
    out = []

    def one(kv):
        n, u = kv
        sep = '&' if '?' in u else '?'
        res = []
        try:
            j = json.loads(http_get(u + sep + 'ac=videolist&pg=1', 15))
            for m in j.get('list', [])[:6]:
                for part in (m.get('vod_play_url') or '').split('$$$'):
                    for it in part.split('#'):
                        url = it.split('$', 1)[1].strip() if '$' in it else it.strip()
                        if url.startswith('http') and 'm3u8' in url:
                            res.append((n, m.get('vod_name', ''), url))
        except Exception:
            pass
        return res

    with cf.ThreadPoolExecutor(max_workers=10) as ex:
        for r in ex.map(one, pool):
            out += r
    json.dump(out, open(POOL, 'w'), ensure_ascii=False)
    return out


def extract_media(html, page_url):
    """从网页播放页里抠出内嵌的 m3u8（与 App 侧 Http.extractMedia 同口径）"""
    m = re.search(r'["\'](/[^\s"\'<>\\]+?\.m3u8[^\s"\'<>\\]*)["\']', html)
    if m:
        u = urllib.parse.urlsplit(page_url)
        return u.scheme + '://' + u.netloc + m.group(1)
    m = re.search(r'https?://[^\s"\'<>\\]+?\.m3u8[^\s"\'<>\\]*', html)
    return m.group(0) if m else ''


def fetch_manifest(url):
    """返回 (media_playlist_text, media_url)；主清单则下钻到最高码率变体。
    ★2026-11-06：很多源给的是网页播放页而非 m3u8，这里自动抠一次（原实现直接报 not m3u8，
    导致 crawl 覆盖率只有 52%，量子/非凡/新浪/电影天堂等 6 个源全部抓不到）。"""
    t = http_get(url, 14)
    if '#EXTM3U' not in t[:64]:
        real = extract_media(t, url)
        if not real:
            raise ValueError('not m3u8')
        url = real
        t = http_get(url, 14)
        if '#EXTM3U' not in t[:64]:
            raise ValueError('not m3u8')
    if '#EXT-X-STREAM-INF' in t:
        best, bw = None, -1
        cur = None
        for ln in t.split('\n'):
            s = ln.strip()
            if s.startswith('#EXT-X-STREAM-INF'):
                m = re.search(r'BANDWIDTH=(\d+)', s)
                cur = int(m.group(1)) if m else 0
            elif s and not s.startswith('#') and cur is not None:
                if cur > bw:
                    bw, best = cur, s
                cur = None
        if not best:
            raise ValueError('no variant')
        su = best if best.startswith('http') else url.rsplit('/', 1)[0] + '/' + best
        return http_get(su, 14), su
    return t, url


def crawl(n=300, seed=11):
    os.makedirs(CACHE, exist_ok=True)
    pool = load_pool()
    random.seed(seed)
    sample = random.sample(pool, min(n, len(pool)))
    print('抓取 %d 条清单 …' % len(sample))

    def one(item):
        # 池文件可能是 (源名, 片名, url) 或 (源名, 片名, playFrom, url) —— 取首两项与末项
        name, vn, u = item[0], item[1], item[-1]
        h = hashlib.md5(u.encode()).hexdigest()[:16]
        fp = os.path.join(CACHE, h + '.json')
        if os.path.exists(fp):
            return 'cached'
        try:
            t, mu = fetch_manifest(u)
            json.dump(dict(site=name, vod=vn, url=u, media_url=mu, text=t),
                      open(fp, 'w'), ensure_ascii=False)
            return 'ok'
        except Exception as e:
            return 'fail:' + str(e)[:30]

    with cf.ThreadPoolExecutor(max_workers=12) as ex:
        res = list(ex.map(one, sample))
    c = collections.Counter(r.split(':')[0] for r in res)
    print('  %s' % dict(c))
    return c


def offline(verbose=False):
    files = [os.path.join(CACHE, f) for f in os.listdir(CACHE) if f.endswith('.json')] \
        if os.path.isdir(CACHE) else []
    if not files:
        print('缓存为空，请先 --crawl')
        return 1
    print('=' * 78)
    print('批量比对：%d 份真实清单' % len(files))
    print('=' * 78)

    stat = collections.defaultdict(lambda: dict(n=0, inj=0, det=0, exact=0, fp=0,
                                                ms_ok=0, gate=0, idem_fail=0, reason=collections.Counter()))
    bad = []

    for fp in files:
        try:
            d = json.load(open(fp))
        except Exception:
            continue
        site, url, text = d.get('site', ''), d.get('media_url') or d.get('url', ''), d.get('text', '')
        if not text:
            continue
        try:
            gt, segs = ground_truth(text, url)
            r, rm = filter_playlist(text, url)
        except Exception as e:
            bad.append((site, url, 'exception %s' % e))
            continue
        if not segs:
            continue

        is_inject_site = any(k in site for k in INJECT_SITE_KEYS)
        is_clean_site = any(k in site for k in CLEAN_SITE_KEYS)
        bucket = 'inject' if is_inject_site else ('clean' if is_clean_site else 'other')
        st = stat[bucket]
        st['n'] += 1
        if gt:
            st['inj'] += 1
        if rm:
            st['det'] += 1
            st['reason'][r['ads'][0]['reason'] if r['ads'] else '?'] += 1
            if rm == gt:
                st['exact'] += 1
            else:
                bad.append((site, url, '集合不一致 rm=%d gt=%d 差=%d'
                            % (len(rm), len(gt), len(rm ^ gt))))
        if is_clean_site and rm:
            st['fp'] += 1
            bad.append((site, url, '★误报：干净源删除了 %d 个分片' % len(rm)))
        # 时间轴
        if rm:
            gt_ms = sum(segs[i].dur_ms for i in gt)
            if gt_ms == 0 or abs(r['removed_ms'] - gt_ms) == 0:
                st['ms_ok'] += 1
            else:
                bad.append((site, url, '时长偏差 %dms' % (r['removed_ms'] - gt_ms)))
            if r['removed_segments'] > len(segs) * ABORT_RATIO:
                st['gate'] += 1
            # 幂等
            r2, rm2 = filter_playlist(r['text'], url)
            if r2['changed'] or rm2:
                st['idem_fail'] += 1
                bad.append((site, url, '幂等失败：二次过滤仍有变更'))

    print('\n%-8s %6s %6s %6s %6s %6s %6s %6s' %
          ('池', '样本', '有广告', '检出', '精确', '误报', '时长OK', '幂等失败'))
    print('-' * 62)
    for k in ('inject', 'clean', 'other'):
        if k not in stat:
            continue
        s = stat[k]
        print('%-8s %6d %6d %6d %6d %6d %6d %6d' %
              (k, s['n'], s['inj'], s['det'], s['exact'], s['fp'], s['ms_ok'], s['idem_fail']))
    print('\n命中规则分布：')
    for k in stat:
        if stat[k]['reason']:
            print('  %-8s %s' % (k, dict(stat[k]['reason'])))

    inj, cln = stat.get('inject'), stat.get('clean')
    print('\n' + '=' * 78)
    print('硬门槛判定')
    print('=' * 78)
    ok = True

    def gate(name, cond, detail):
        nonlocal ok
        if not cond:
            ok = False
        print('  %s %-34s %s' % ('✅' if cond else '❌', name, detail))

    if cln:
        gate('① 干净源误报 == 0', cln['fp'] == 0, '误报 %d / 样本 %d' % (cln['fp'], cln['n']))
    if inj:
        rate = inj['exact'] / max(1, inj['inj'])
        gate('② 注入源检出 >= 95%', rate >= 0.95,
             '精确 %d/%d = %.1f%%' % (inj['exact'], inj['inj'], rate * 100))
        gate('③ 时间轴偏差 == 0', inj['ms_ok'] >= inj['det'],
             'OK %d / 检出 %d' % (inj['ms_ok'], inj['det']))
        gate('④ 安全闸门违例 == 0', inj['gate'] == 0, '违例 %d' % inj['gate'])
        gate('⑤ 幂等', inj['idem_fail'] == 0, '失败 %d' % inj['idem_fail'])

    if bad:
        print('\n问题明细（最多 25 条）：')
        for site, url, msg in bad[:25]:
            print('  [%s] %s\n      %s' % (site, msg, url[:96]))

    print('\n%s' % ('★ 全部硬门槛通过' if ok else '✗ 存在未通过项，规则需继续迭代'))
    return 0 if ok else 1


def sanitize(url):
    """对单条真实清单做「净化后不变量」校验（预拼接的前置保障）"""
    print('=' * 78)
    print('清单净化校验（预拼接不变量）')
    print('=' * 78)
    try:
        t, mu = fetch_manifest(url)
    except Exception as e:
        print('  抓取失败：%s' % e)
        return 1
    r, rm = filter_playlist(t, mu)
    _, segs_in, _ = parse_playlist(t, mu)
    out = r['text'] if r['changed'] else t
    _, segs_out, _ = parse_playlist(out, mu)
    in_ms = sum(s.dur_ms for s in segs_in)
    out_ms = sum(s.dur_ms for s in segs_out)
    reasons = collections.Counter(a['reason'] for a in r['ads'])
    print('  清单：%s' % mu[:110])
    print('  分片 %d -> %d，时长 %.3fs -> %.3fs（剔除 %d 分片 / %dms）'
          % (len(segs_in), len(segs_out), in_ms / 1000.0, out_ms / 1000.0,
             r['removed_segments'], r['removed_ms']))
    print('  规则：%s' % (dict(reasons) if reasons else '无'))
    if r['aborted']:
        print('  闸门：%s（整份原样透传）' % r['abort_reason'])

    ok = True

    def chk(name, cond, detail=''):
        nonlocal ok
        if not cond:
            ok = False
        print('  %s %s%s' % ('✅' if cond else '❌', name, ('  ' + detail) if detail else ''))

    chk('分片数 = 原文 - 剔除', len(segs_out) == len(segs_in) - r['removed_segments'],
        '%d vs %d' % (len(segs_out), len(segs_in) - r['removed_segments']))
    chk('ΣEXTINF = 原时长 - 剔除时长', abs(out_ms - (in_ms - r['removed_ms'])) <= 1,
        '%.3f vs %.3f' % (out_ms / 1000.0, (in_ms - r['removed_ms']) / 1000.0))
    chk('ENDLIST 保留', ('#EXT-X-ENDLIST' in t) == ('#EXT-X-ENDLIST' in out))
    chk('KEY/MAP 行数未被放大',
        out.count('#EXT-X-KEY') <= t.count('#EXT-X-KEY')
        and out.count('#EXT-X-MAP') <= t.count('#EXT-X-MAP'))
    disc_in, disc_out = t.count('#EXT-X-DISCONTINUITY'), out.count('#EXT-X-DISCONTINUITY')
    # ⚠ 这不是失败项：当前实现会在拼接处抹掉 DISC（Phase 2 才改为「保留恰好一条」）。
    print('  ℹ 拼接处 DISCONTINUITY：原文 %d 条 -> 输出 %d 条%s'
          % (disc_in, disc_out,
             '（★当前为 0，预拼接正式启用前需改为每个拼接点保留 1 条）'
             if (r['removed_segments'] > 0 and disc_out == 0) else ''))
    print('\n  %s' % ('全部不变量通过 ✅' if ok else '存在未通过项 ❌'))
    return 0 if ok else 1


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--selftest', action='store_true')
    ap.add_argument('--crawl', action='store_true')
    ap.add_argument('--offline', action='store_true')
    ap.add_argument('--sanitize', metavar='URL', default=None)
    ap.add_argument('-n', type=int, default=300)
    a = ap.parse_args()

    if a.sanitize:
        return sanitize(a.sanitize)

    rc = 0
    if a.selftest or not (a.crawl or a.offline):
        rc |= selftest()
    if a.crawl or not (a.crawl or a.offline or a.selftest):
        print()
        crawl(a.n)
    if a.offline or not (a.crawl or a.offline or a.selftest):
        print()
        rc |= offline()
    return rc


if __name__ == '__main__':
    sys.exit(main())
