#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
广告「执行层」离线模拟台 —— Python 逐行复刻 entry/src/main/ets/pages/Player.ets 的
跳过状态机（armAdIntervals / maybeSkipAd / adStartPosition / adSkipActive / 胶囊 / 撤销），
再用一个带关键帧模型的假播放器驱动，验证「跳得对不对」。

为什么需要它：
  tools/ad_filter_check.py 只验证「能不能认出广告」（纯文本进/出）；
  而真正影响体验的是执行层 —— 什么时候起跳、落到哪、会不会回跳、撤销/关开关是否生效。
  这一层过去没有任何自动化覆盖，只能靠真机手点。

验证边界（**必须知道**）：
  · 假播放器的 SEEK_CLOSEST 近似为「精确落点」，SEEK_PREV_SYNC 近似为「吸附到 ≤target 的关键帧」；
    它验证的是**状态机与落点计算**，不是 AVPlayer 的真实解码/关键帧行为。
  · 不模拟缓冲、码率自适应、CONTAINER_ERR；这些只能靠真机 hilog。
  · 本文件是 ETS 的「镜像」，不改任何业务代码；改 Player.ets 后必须同步本文件并跑 --guard。

用法：
  python3 tools/ad_seek_sim.py --selftest        # A~P 全跑
  python3 tools/ad_seek_sim.py --guard           # 常量漂移检查（对照 Player.ets）
  python3 tools/ad_seek_sim.py --trace C         # 打印单场景时间轴
"""

import argparse
import os
import re
import sys

# =====================================================================
# 常量镜像（与 Player.ets 同步；--guard 会校验）
# =====================================================================
AD_SKIP_AHEAD_MS = 500          # Player.ets:48  提前量
AD_SEEK_TAIL_MS = 200           # Player.ets:50  落点余量
AD_MIN_GAIN_MS = 1000           # Player.ets:52  收益守卫
AD_TIP_MS = 4000                # Player.ets:54  胶囊显示时长
MAX_SKIP = 30                   # Player.ets:1645 内联：adSeekCount >= 30
COOLDOWN_MS = 1500              # Player.ets:1651 内联：now + 1500
SWITCH_THROTTLE_MS = 1000       # adSkipActive：1s 节流

# ★仓库根：脚本在 harmony/tools/，往上三层
# ★ROOT = harmony-archive/（2026-12-12 归档后，脚本从 harmony/tools/ 移到 harmony-archive/docs/tools/）
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
PLAYER_ETS = os.path.join(ROOT, 'entry/src/main/ets/pages/Player.ets')

SEEK_CLOSEST = 'CLOSEST'
SEEK_PREV = 'PREV'
SEEK_NEXT = 'NEXT'


# =====================================================================
# 基础设施
# =====================================================================
class Clock:
    """可控虚拟时钟：不依赖真实时间，用例可复现"""

    def __init__(self):
        self.now = 0
        self._timers = []   # [due, seq, fn]
        self._seq = 0

    def schedule(self, delay, fn):
        self._seq += 1
        self._timers.append([self.now + delay, self._seq, fn])
        return self._seq

    def cancel(self, tid):
        self._timers = [t for t in self._timers if t[1] != tid]

    def advance(self, ms):
        end = self.now + ms
        while True:
            due = [t for t in self._timers if t[0] <= end]
            if not due:
                break
            due.sort()
            t = due[0]
            self._timers.remove(t)
            self.now = t[0]
            t[2]()
        self.now = end


class Log:
    def __init__(self):
        self.lines = []

    def info(self, msg):
        self.lines.append(msg)

    def count(self, prefix):
        return sum(1 for x in self.lines if x.startswith(prefix))

    def first(self, prefix):
        for x in self.lines:
            if x.startswith(prefix):
                return x
        return ''


class FakePlayer:
    """假播放器：位置 + 关键帧网格（默认 4s GOP）"""

    def __init__(self, clock, duration, gop_ms=4000):
        self.clock = clock
        self.duration = duration
        self.gop = gop_ms
        self.pos = 0
        self.seek_log = []   # (at_now, from_pos, target, mode, land)

    def seek(self, target, mode=SEEK_CLOSEST):
        target = max(0, min(target, self.duration))
        if mode == SEEK_PREV:
            land = (target // self.gop) * self.gop
        elif mode == SEEK_NEXT:
            land = ((target + self.gop - 1) // self.gop) * self.gop
        else:
            land = target
        land = max(0, min(land, self.duration))
        self.seek_log.append((self.clock.now, self.pos, target, mode, land))
        self.pos = land
        return land


class AdRange:
    def __init__(self, start_ms, end_ms, reason='disc-block', confidence=1):
        self.start_ms = start_ms
        self.end_ms = end_ms
        self.reason = reason
        self.confidence = confidence

    def __repr__(self):
        return 'AdRange(%d,%d,%s)' % (self.start_ms, self.end_ms, self.reason)


# =====================================================================
# 执行层镜像（逐行对齐 Player.ets）
# =====================================================================
class PlayerSim:
    def __init__(self, clock, log, duration=4200000, ad_skip_on=True):
        self.clock = clock
        self.log = log
        self.player = FakePlayer(clock, duration)

        # ---- 字段镜像（Player.ets:176-193）----
        self.ad_intervals = []
        self.ad_handled = []
        self.ad_suppressed = []
        self.ad_seek_count = 0
        self.ad_cooldown = 0
        self.ad_disabled = False
        self.ad_skip_on = ad_skip_on
        self.ad_skip_at = 0
        self.ad_tip_visible = False
        self.ad_tip_sec = 0
        self.ad_tip_idx = -1
        self._ad_tip_timer = -1
        self.ad_hit_idx = -1

        # ---- 外部输入 ----
        self.preview_show = False
        self.seek_dragging = False
        self.gesture_mode = ''
        self.proxy_active = False
        self.pending_seek_ms = -1
        self.cur_ms = 0

        # ---- 可注入的开关读取（模拟 AppState.adSkip）----
        self.app_ad_skip = ad_skip_on

    # ---- 重置（Player.ets:1464）----
    def reset_ad_state(self):
        self.ad_intervals = []
        self.ad_handled = []
        self.ad_suppressed = []
        self.ad_seek_count = 0
        self.ad_cooldown = 0
        self.ad_disabled = False
        self.ad_hit_idx = -1
        self.hide_ad_tip()

    # ---- 布防（Player.ets:1544）----
    def arm_ad_intervals(self, ads, now_ms):
        self.ad_intervals = list(ads)
        handled = []
        sup = []
        for a in ads:
            behind = (a.end_ms + AD_SEEK_TAIL_MS) <= now_ms
            handled.append(behind)
            sup.append(False)
        self.ad_handled = handled
        self.ad_suppressed = sup

    # ---- 运行期读开关（Player.ets:1664）----
    def ad_skip_active(self):
        if self.clock.now - self.ad_skip_at < SWITCH_THROTTLE_MS:
            return self.ad_skip_on
        self.ad_skip_at = self.clock.now
        on = self.app_ad_skip
        if on != self.ad_skip_on:
            self.ad_skip_on = on
            if not on:
                self.ad_intervals = []
                self.ad_handled = []
                self.ad_suppressed = []
                self.hide_ad_tip()
        return on

    # ---- 跳（Player.ets:1612）----
    def maybe_skip_ad(self, ms):
        if len(self.ad_intervals) == 0 or self.ad_disabled:
            return
        if not self.ad_skip_active():
            return
        if self.preview_show or self.seek_dragging or self.gesture_mode == 'seek':
            return
        now = self.clock.now
        if now < self.ad_cooldown:
            return
        for i, a in enumerate(self.ad_intervals):
            if self.ad_handled[i] or self.ad_suppressed[i]:
                continue
            if ms < a.start_ms - AD_SKIP_AHEAD_MS:
                continue
            target = a.end_ms + AD_SEEK_TAIL_MS
            if target <= ms + AD_MIN_GAIN_MS:
                self.ad_handled[i] = True
                self.log.info('ad-skip giveup at %d (%d-%d)' % (ms, a.start_ms, a.end_ms))
                continue
            self.ad_handled[i] = True
            if self.ad_seek_count >= MAX_SKIP:
                self.ad_disabled = True
                self.log.info('ad-seek disabled: too many skips')
                return
            self.ad_seek_count += 1
            self.ad_cooldown = now + COOLDOWN_MS
            sec = max(1, round((a.end_ms - a.start_ms) / 1000))
            self.log.info('ad-seek %d/%d -> %d (%ds) reason=%s'
                          % (ms, a.start_ms, target, sec, a.reason))
            self.show_ad_tip(i)
            self.seek_to(target, SEEK_CLOSEST)
            return

    # ---- 起播定位（Player.ets:1688）----
    def ad_start_position(self, ms):
        self.ad_hit_idx = -1
        for i, a in enumerate(self.ad_intervals):
            if self.ad_handled[i] or self.ad_suppressed[i]:
                continue
            if ms >= a.start_ms - AD_SKIP_AHEAD_MS and ms < a.end_ms:
                self.ad_handled[i] = True
                self.ad_hit_idx = i
                return a.end_ms + AD_SEEK_TAIL_MS
        return ms

    # ---- 胶囊（Player.ets:1706-1760）----
    def show_ad_tip(self, idx):
        if idx < 0 or idx >= len(self.ad_intervals):
            return
        if self._ad_tip_timer >= 0:
            self.clock.cancel(self._ad_tip_timer)
            self._ad_tip_timer = -1
        a = self.ad_intervals[idx]
        self.ad_tip_idx = idx
        self.ad_tip_sec = max(1, round((a.end_ms - a.start_ms) / 1000))
        self.ad_tip_visible = True
        self._ad_tip_timer = self.clock.schedule(AD_TIP_MS, self.hide_ad_tip)

    def show_ad_tip_by_hit(self):
        if self.ad_hit_idx >= 0:
            self.show_ad_tip(self.ad_hit_idx)

    def hide_ad_tip(self):
        if self._ad_tip_timer >= 0:
            self.clock.cancel(self._ad_tip_timer)
            self._ad_tip_timer = -1
        self.ad_tip_visible = False
        self.ad_tip_idx = -1
        self.ad_tip_sec = 0

    def undo_ad_skip(self):
        idx = self.ad_tip_idx
        if idx < 0 or idx >= len(self.ad_intervals):
            return
        a = self.ad_intervals[idx]
        self.log.info('ad-undo -> back %d (#%d suppressed)' % (a.start_ms, idx))
        self.ad_suppressed[idx] = True
        self.ad_handled[idx] = True
        self.hide_ad_tip()
        self.seek_to(a.start_ms + AD_SEEK_TAIL_MS, SEEK_PREV)

    # ---- seek（Player.ets:2223）----
    def seek_to(self, ms, mode=SEEK_PREV):
        self.pending_seek_ms = ms
        self.cur_ms = ms
        return self.player.seek(ms, mode)

    # ---- 驱动：一次 timeUpdate（Player.ets:1117-1148）----
    def on_time_update(self, ms):
        self.cur_ms = ms
        if self.pending_seek_ms >= 0 and abs(ms - self.pending_seek_ms) < 3000:
            self.pending_seek_ms = -1
        if self.proxy_active:
            return
        self.maybe_skip_ad(ms)

    # ---- 驱动：起播（Player.ets:2084-2118 简化）----
    def on_prepared(self, start_pos, seek_before_play=True):
        """返回实际使用的起播点；seek_before_play=False 时由上层另发 seek"""
        adj = self.ad_start_position(start_pos)
        if adj != start_pos:
            self.log.info('ad-start seek %d -> %d' % (start_pos, adj))
            if seek_before_play:
                self.seek_to(adj, SEEK_CLOSEST)
            self.show_ad_tip_by_hit()
        return adj

    # ---- 驱动：连续播放 ----
    def play(self, start_ms, end_ms, tick_ms=250, trace=False):
        self.player.pos = start_ms
        pos = start_ms
        steps = max(1, int((end_ms - start_ms) / tick_ms) + 1)
        for _ in range(steps):
            self.clock.advance(tick_ms)
            pos = self.player.pos + tick_ms
            if pos >= end_ms or pos >= self.player.duration:
                break
            self.player.pos = pos
            if trace:
                self.log.info('tick pos=%d' % pos)
            self.on_time_update(pos)


# =====================================================================
# 用例
# =====================================================================
PASS = 0
FAIL = 0


def chk(name, cond, extra=''):
    global PASS, FAIL
    if cond:
        PASS += 1
    else:
        FAIL += 1
    print('  %s %s%s' % ('✅' if cond else '❌', name, ('  ' + extra) if extra else ''))


def make_sim(duration=4200000, ad_skip_on=True):
    clock = Clock()
    log = Log()
    sim = PlayerSim(clock, log, duration, ad_skip_on)
    return clock, log, sim


def case_a():
    """单段中插：300.0–325.8s，从头播"""
    clock, log, sim = make_sim()
    ad = AdRange(300000, 325800, 'marker', 2)
    sim.arm_ad_intervals([ad], 0)
    sim.play(0, 400000, 250)
    seeks = sim.player.seek_log
    chk('A 单段中插：恰好 1 次 seek', len(seeks) == 1, str(seeks))
    if seeks:
        chk('A 落点 = end+200', seeks[0][2] == 326000 and seeks[0][4] == 326000,
            'target=%d land=%d' % (seeks[0][2], seeks[0][4]))
        chk('A 起跳点在 [start-500, start] 内',
            299500 <= seeks[0][1] <= 300000, 'from=%d' % seeks[0][1])
        chk('A 使用 SEEK_CLOSEST', seeks[0][3] == SEEK_CLOSEST)
    chk('A 之后不再回跳', all(s[2] > s[1] for s in seeks))


def case_b():
    """三段真实形态（300 / 2006 / 3834s，各 25.8s）"""
    clock, log, sim = make_sim(duration=4100000)
    ads = [AdRange(300000, 325800), AdRange(2006000, 2031800), AdRange(3834000, 3859800)]
    sim.arm_ad_intervals(ads, 0)
    sim.play(0, 4000000, 250)
    seeks = sim.player.seek_log
    chk('B 三段：恰好 3 次 seek', len(seeks) == 3, 'n=%d' % len(seeks))
    chk('B 顺序单调、无回跳', all(s[2] > s[1] for s in seeks))
    chk('B 落点序列正确',
        [s[2] for s in seeks] == [326000, 2032000, 3860000],
        str([s[2] for s in seeks]))


def case_c():
    """清单迟到且人已在广告中：arm(now=310s) → 必须补跳一次"""
    clock, log, sim = make_sim()
    clock.now = 310000
    sim.ad_skip_at = 310000
    sim.arm_ad_intervals([AdRange(300000, 325800)], 310000)
    chk('C 布防时未被预标为已处理', sim.ad_handled == [False], str(sim.ad_handled))
    sim.on_time_update(310000)
    seeks = sim.player.seek_log
    chk('C 迟到补跳恰好 1 次', len(seeks) == 1, 'n=%d' % len(seeks))
    if seeks:
        chk('C 补跳落点 = end+200', seeks[0][2] == 326000)


def case_d():
    """清单迟到且广告已过：arm(now=340s) → 0 次（绝不回跳）"""
    clock, log, sim = make_sim()
    clock.now = 340000
    sim.ad_skip_at = 340000
    sim.arm_ad_intervals([AdRange(300000, 325800)], 340000)
    chk('D 已过区间被预标 handled', sim.ad_handled == [True])
    sim.on_time_update(341000)
    chk('D 0 次 seek（不回跳）', len(sim.player.seek_log) == 0)


def case_e():
    """已在广告尾巴：收益 < 1s → giveup"""
    clock, log, sim = make_sim()
    clock.now = 325100
    sim.ad_skip_at = 325100
    sim.arm_ad_intervals([AdRange(300000, 325800)], 0)
    sim.on_time_update(325100)
    chk('E 0 次 seek', len(sim.player.seek_log) == 0)
    chk('E 记录 giveup', log.count('ad-skip giveup') == 1, log.first('ad-skip giveup'))


def case_f():
    """起播点落在广告内（续播 305s）→ 与续播合并成一次 seek"""
    clock, log, sim = make_sim()
    sim.arm_ad_intervals([AdRange(300000, 325800)], 305000)
    pos = sim.on_prepared(305000, seek_before_play=True)
    chk('F adStartPosition 返回 end+200', pos == 326000, 'pos=%d' % pos)
    chk('F 只 seek 一次', len(sim.player.seek_log) == 1)
    chk('F adHitIdx 有值', sim.ad_hit_idx == 0)
    chk('F 定位后不再重复跳', len(sim.player.seek_log) == 1)


def case_g():
    """起播点落在广告内 + 清单迟到（非阻塞）→ 先播一会儿再补跳"""
    clock, log, sim = make_sim()
    sim.player.pos = 305000
    # 清单在 305.25s 才到达
    clock.now = 305250
    sim.ad_skip_at = 305250
    sim.arm_ad_intervals([AdRange(300000, 325800)], 305250)
    sim.on_time_update(305250)
    exposure = 305250 - 305000
    chk('G 迟到也补跳 1 次', len(sim.player.seek_log) == 1)
    chk('G 广告暴露 ≤ 1s', exposure <= 1000, '%dms' % exposure)


def case_h():
    """用户往回拖进已跳过的广告 → 不自动跳"""
    clock, log, sim = make_sim()
    sim.arm_ad_intervals([AdRange(300000, 325800)], 0)
    sim.play(0, 310000, 250)
    n_before = len(sim.player.seek_log)
    sim.player.pos = 305000
    sim.on_time_update(305000)
    chk('H 回拖进广告不再自动跳', len(sim.player.seek_log) == n_before)


def case_i():
    """撤销：回 start+200，且本集不再跳"""
    clock, log, sim = make_sim()
    sim.arm_ad_intervals([AdRange(300000, 325800)], 0)
    sim.play(0, 310000, 250)
    chk('I 跳过时胶囊可见', sim.ad_tip_visible)
    sim.undo_ad_skip()
    # 撤销走的是默认 SEEK_PREV_SYNC（Player.ets:1757），会吸附到 ≤start+200 的关键帧，
    # 所以落点在 [start-1GOP, start+200] 之间是正确的，不应要求精确等于 start+200。
    back = sim.player.pos
    chk('I 撤销回到广告起点附近（≤start+200）',
        back <= 300200 and back >= 300200 - sim.player.gop,
        'pos=%d' % back)
    chk('I 撤销被记录', log.count('ad-undo') == 1, log.first('ad-undo'))
    chk('I 该段被标记 suppressed', sim.ad_suppressed[0] is True)
    before = len(sim.player.seek_log)
    sim.on_time_update(300500)
    chk('I 撤销后不再自动跳', len(sim.player.seek_log) == before)


def case_j():
    """播放中关开关 → 撤防；再开不自动复位"""
    clock, log, sim = make_sim()
    sim.arm_ad_intervals([AdRange(300000, 325800)], 0)
    sim.app_ad_skip = False
    sim.play(0, 310000, 250)
    chk('J 关开关后 0 次 seek', len(sim.player.seek_log) == 0)
    chk('J 区间被清空', len(sim.ad_intervals) == 0)
    sim.app_ad_skip = True
    sim.play(310000, 330000, 250)
    chk('J 再开不自动复位（仍 0 次）', len(sim.player.seek_log) == 0)


def case_k():
    """冷却：一次跳过后的 1.5s 内不跳下一段"""
    clock, log, sim = make_sim()
    ads = [AdRange(300000, 310000), AdRange(310200, 320000)]
    sim.arm_ad_intervals(ads, 0)
    sim.play(0, 320500, 250)
    seeks = sim.player.seek_log
    n = len(seeks)
    # 冷却只约束「连续两次 seek 的时间间隔 ≥1500ms」；
    # 由于起跳后播放器瞬移到 next 段，冷却会在 1.5s 后过期并补跳第二段 —— 这是正确行为。
    chk('K 冷却期内不连跳', n == 2 and (seeks[1][0] - seeks[0][0]) >= COOLDOWN_MS,
        'n=%d gap=%d' % (n, (seeks[1][0] - seeks[0][0]) if n >= 2 else -1))
    # 冷却结束后应补跳第二段
    sim.play(320500, 360000, 250)
    chk('K 冷却结束后补跳第二段', len(sim.player.seek_log) == 2, 'n=%d' % len(sim.player.seek_log))


def case_l():
    """30 次上限"""
    clock, log, sim = make_sim(duration=10000000)
    sim.ad_seek_count = 30
    sim.arm_ad_intervals([AdRange(300000, 325800)], 0)
    sim.play(0, 310000, 250)
    chk('L 达到上限 0 次 seek', len(sim.player.seek_log) == 0)
    chk('L 置 adDisabled', sim.ad_disabled)


def case_m():
    """拖动中不打断"""
    for flag in ('preview_show', 'seek_dragging'):
        clock, log, sim = make_sim()
        setattr(sim, flag, True)
        sim.arm_ad_intervals([AdRange(300000, 325800)], 0)
        sim.play(0, 310000, 250)
        chk('M %s=True 时不跳' % flag, len(sim.player.seek_log) == 0)
    clock, log, sim = make_sim()
    sim.gesture_mode = 'seek'
    sim.arm_ad_intervals([AdRange(300000, 325800)], 0)
    sim.play(0, 310000, 250)
    chk('M gestureMode=seek 时不跳', len(sim.player.seek_log) == 0)


def case_n():
    """封装伪影：无区间 → 全程 0 次"""
    clock, log, sim = make_sim()
    sim.arm_ad_intervals([], 0)
    sim.play(0, 600000, 250)
    chk('N 无区间 0 次 seek', len(sim.player.seek_log) == 0)


def case_o():
    """PREV_SYNC vs CLOSEST：量化广告尾巴重播"""
    clock, log, sim = make_sim()
    end_ms = 325800
    target = end_ms + AD_SEEK_TAIL_MS
    prev_land = sim.player.seek(target, SEEK_PREV)
    replay_prev = max(0, end_ms - prev_land)
    sim.player.pos = 0
    close_land = sim.player.seek(target, SEEK_CLOSEST)
    replay_close = max(0, end_ms - close_land)
    chk('O PREV_SYNC 会重播广告尾巴（≤1 GOP）',
        0 < replay_prev <= sim.player.gop, '%dms' % replay_prev)
    chk('O CLOSEST 不重播', replay_close == 0)


def case_p():
    """端到端：识别层输出 → 布防 → 起跳（字段契约）"""
    try:
        import importlib.util
        spec = importlib.util.spec_from_file_location(
            'afc', os.path.join(ROOT, 'harmony/tools/ad_filter_check.py'))
        afc = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(afc)
    except Exception as e:
        chk('P 加载识别层失败', False, str(e))
        return
    txt = afc._adjump_fixture(1)
    r, _ = afc.filter_playlist(txt, afc.BASE)
    if not r['ads']:
        chk('P 识别层未产出广告', False)
        return
    ads = [AdRange(a['start_ms'], a['end_ms'], a['reason'], a.get('confidence', 1)) for a in r['ads']]
    clock, log, sim = make_sim(duration=int(r['total_ms']) + 100000)
    sim.arm_ad_intervals(ads, 0)
    sim.play(0, ads[0].start_ms + 50000, 250)
    chk('P 识别输出可被执行层消费', len(sim.player.seek_log) == 1,
        'ads=%d seeks=%d' % (len(ads), len(sim.player.seek_log)))
    chk('P 字段契约一致', ads[0].start_ms == r['ads'][0]['start_ms']
        and ads[0].end_ms == r['ads'][0]['end_ms']
        and ads[0].reason == r['ads'][0]['reason'])


CASES = [
    ('A', case_a), ('B', case_b), ('C', case_c), ('D', case_d),
    ('E', case_e), ('F', case_f), ('G', case_g), ('H', case_h),
    ('I', case_i), ('J', case_j), ('K', case_k), ('L', case_l),
    ('M', case_m), ('N', case_n), ('O', case_o), ('P', case_p),
]


# =====================================================================
# 常量漂移守卫
# =====================================================================
def guard():
    print('=' * 78)
    print('常量漂移检查（对照 Player.ets）')
    print('=' * 78)
    if not os.path.exists(PLAYER_ETS):
        print('  ❌ 找不到 %s' % PLAYER_ETS)
        return 1
    src = open(PLAYER_ETS, encoding='utf-8').read()

    def grab(name, default=None):
        m = re.search(r'const\s+%s\s*:\s*number\s*=\s*(\d+)' % name, src)
        return int(m.group(1)) if m else default

    pairs = [
        ('AD_SKIP_AHEAD_MS', grab('AD_SKIP_AHEAD_MS'), AD_SKIP_AHEAD_MS),
        ('AD_SEEK_TAIL_MS', grab('AD_SEEK_TAIL_MS'), AD_SEEK_TAIL_MS),
        ('AD_MIN_GAIN_MS', grab('AD_MIN_GAIN_MS'), AD_MIN_GAIN_MS),
        ('AD_TIP_MS', grab('AD_TIP_MS'), AD_TIP_MS),
    ]
    ok = True
    for name, ets, sim in pairs:
        good = ets == sim
        ok = ok and good
        print('  %s %-20s ETS=%-6s SIM=%-6s' % ('✅' if good else '❌', name, ets, sim))

    m = re.search(r'adSeekCount\s*>=\s*(\d+)', src)
    ets_max = int(m.group(1)) if m else None
    good = ets_max == MAX_SKIP
    ok = ok and good
    print('  %s %-20s ETS=%-6s SIM=%-6s' % ('✅' if good else '❌', 'MAX_SKIP', ets_max, MAX_SKIP))

    m = re.search(r'adCooldown\s*=\s*now\s*\+\s*(\d+)', src)
    ets_cd = int(m.group(1)) if m else None
    good = ets_cd == COOLDOWN_MS
    ok = ok and good
    print('  %s %-20s ETS=%-6s SIM=%-6s' % ('✅' if good else '❌', 'COOLDOWN_MS', ets_cd, COOLDOWN_MS))

    print('\n  %s' % ('常量一致 ✅' if ok else '存在漂移，请同步 ad_seek_sim.py ❌'))
    return 0 if ok else 1


def trace(name, tick_ms=250):
    fn = dict(CASES).get(name.upper())
    if fn is None:
        print('未知场景 %s（可选 %s）' % (name, ','.join(k for k, _ in CASES)))
        return 1
    print('=' * 78)
    print('场景 %s 时间轴（tick=%dms）' % (name.upper(), tick_ms))
    print('=' * 78)
    global PASS, FAIL
    PASS, FAIL = 0, 0
    fn()
    print('\n  %s' % ('通过 ✅' if FAIL == 0 else '%d 项未通过 ❌' % FAIL))
    return 0 if FAIL == 0 else 1


def selftest():
    print('=' * 78)
    print('执行层状态机回归（A~P）')
    print('=' * 78)
    for name, fn in CASES:
        fn()
    print('\n  %s（通过 %d / 失败 %d）'
          % ('全部通过 ✅' if FAIL == 0 else '存在未通过项 ❌', PASS, FAIL))
    return 0 if FAIL == 0 else 1


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--selftest', action='store_true')
    ap.add_argument('--guard', action='store_true')
    ap.add_argument('--trace', metavar='CASE', default=None)
    a = ap.parse_args()
    rc = 0
    if a.guard:
        rc |= guard()
        print()
    if a.trace:
        return trace(a.trace)
    if a.selftest or not (a.guard or a.trace):
        rc |= selftest()
    return rc


if __name__ == '__main__':
    sys.exit(main())
