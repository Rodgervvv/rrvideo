#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""RR影视 logo —— 参数化几何生成器

设计约束：
  * 画布 256x256，所有坐标取整，角度只用 0/45/90/180
  * 单一主符号：几何 R，碗部(counter)内腔是一个右指播放三角
  * 单一路径 + fill-rule=evenodd（外轮廓 + 内腔孔），无 <text>/<image>/filter/mask
  * 不用文字，全部由几何路径构成

用法： python3 build_marks.py variants   # 生成 A 方案变体对照表
        python3 build_marks.py concepts  # 生成最终 concept-a/b/c
"""

import os

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = HERE  # brand/logo


# ---------------------------------------------------------------- R 的几何
def play_r_path(stem_x0=48, stem_w=36, top_y=40, bot_y=216,
                bowl_cx=126, bowl_r=48, tri_h=48, tri_apex=136, leg_w_h=42, tri_dy=0):
    """返回一个几何 R 的 path d。

    坐标派生：
      stem_x1 = stem_x0 + stem_w        竖干右缘（同时是三角内腔的左缘）
      bowl_cy = top_y + bowl_r          碗部圆心纵向位置（碗顶与字高顶齐平）
      bowl_bottom = top_y + 2*bowl_r    碗底 = 腿的起点
      腿：外缘 45° 自 (bowl_cx, bowl_bottom) 斜向右下；内缘与外缘平行，
          水平厚度 leg_w_h（垂直厚度 = leg_w_h / √2，视觉与竖干同重）
      三角内腔：竖直左缘贴竖干右缘，尖端指向右，垂直居中于碗部（tri_dy 可上下微调）
    """
    stem_x1 = stem_x0 + stem_w
    bowl_cy = top_y + bowl_r
    bowl_bottom = top_y + 2 * bowl_r
    leg_dy = bot_y - bowl_bottom                      # 腿的垂直跨度
    leg_out_x = bowl_cx + leg_dy                      # 腿外缘底点 x
    leg_in_x = leg_out_x - leg_w_h                    # 腿内缘底点 x
    leg_root_x = bowl_cx - leg_w_h                    # 腿内缘在碗底处的 x
    tri_cy = bowl_cy + tri_dy
    tri_top = tri_cy - tri_h / 2
    tri_bot = tri_cy + tri_h / 2

    d = (
        f"M {stem_x0} {top_y} "
        f"H {bowl_cx} "
        f"A {bowl_r} {bowl_r} 0 0 1 {bowl_cx} {bowl_bottom} "
        f"L {leg_out_x} {bot_y} "
        f"H {leg_in_x} "
        f"L {leg_root_x} {bowl_bottom} "
        f"H {stem_x1} "
        f"V {bot_y} "
        f"H {stem_x0} Z "
        f"M {stem_x1} {tri_top} L {stem_x1} {tri_bot} L {tri_apex} {tri_cy} Z"
    )
    return d


def svg_doc(path_d, fill="#111111", title="RR影视", w=256, h=256):
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w} {h}" width="{w}" height="{h}" '
        f'role="img" aria-labelledby="title">\n'
        f'  <title id="title">{title}</title>\n'
        f'  <path fill="{fill}" fill-rule="evenodd" d="{path_d}"/>\n'
        f'</svg>\n'
    )


# ---------------------------------------------------------------- 变体对照
VARIANTS = [
    ("v1", dict(stem_w=36, bowl_cx=126, bowl_r=48, tri_h=48, tri_apex=136, leg_w_h=42)),
    ("v2", dict(stem_w=36, bowl_cx=128, bowl_r=51, tri_h=52, tri_apex=140, leg_w_h=46)),
    ("v3", dict(stem_w=36, bowl_cx=124, bowl_r=51, tri_h=52, tri_apex=136, leg_w_h=46)),
    ("v4", dict(stem_w=40, bowl_cx=126, bowl_r=48, tri_h=52, tri_apex=140, leg_w_h=44)),
    ("v5", dict(stem_w=32, bowl_cx=126, bowl_r=48, tri_h=48, tri_apex=138, leg_w_h=40)),
    ("v6", dict(stem_w=36, bowl_cx=130, bowl_r=46, tri_h=50, tri_apex=142, leg_w_h=40)),
]

VARIANTS2 = [
    ("w1", dict(stem_w=36, bowl_cx=122, bowl_r=46, tri_h=46, tri_apex=142, leg_w_h=40)),
    ("w2", dict(stem_w=36, bowl_cx=124, bowl_r=48, tri_h=48, tri_apex=140, leg_w_h=42)),
    ("w3", dict(stem_w=34, bowl_cx=126, bowl_r=48, tri_h=52, tri_apex=144, leg_w_h=40)),
    ("w4", dict(stem_w=36, bowl_cx=120, bowl_r=44, tri_h=44, tri_apex=138, leg_w_h=40)),
    ("w5", dict(stem_w=36, bowl_cx=126, bowl_r=48, tri_h=48, tri_apex=140, leg_w_h=46)),
    ("w6", dict(stem_w=36, bowl_cx=126, bowl_r=48, tri_h=48, tri_apex=136, leg_w_h=42, tri_dy=8)),
]


def build_variants():
    """把变体排成对照表 SVG。"""
    for tag, vset in (("a", VARIANTS), ("b", VARIANTS2)):
        cell = 256
        cols = 3
        rows = (len(vset) + cols - 1) // cols
        W, H = cell * cols, cell * rows
        parts = [
            f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" width="{W}" height="{H}">\n'
            f'  <rect width="{W}" height="{H}" fill="#ffffff"/>\n'
        ]
        for i, (name, params) in enumerate(vset):
            d = play_r_path(**params)
            x = (i % cols) * cell
            y = (i // cols) * cell
            parts.append(
                f'  <g transform="translate({x},{y})">\n'
                f'    <path fill="#111111" fill-rule="evenodd" d="{d}"/>\n'
                f'  </g>\n'
                f'  <text x="{x + 14}" y="{y + 34}" font-family="Helvetica,Arial" font-size="22" fill="#888888">{name}</text>\n'
            )
        parts.append("</svg>\n")
        p = os.path.join(OUT, f"variants-{tag}.svg")
        with open(p, "w", encoding="utf-8") as f:
            f.write("".join(parts))
        print("wrote", p)


# ---------------------------------------------------------------- 最终概念
# A 的定稿参数：无台阶构造（腿根正好落在竖干右缘），碗部与三角内腔比例经三轮对比选定
A_PARAMS = dict(stem_x0=48, stem_w=36, top_y=40, bot_y=216,
                 bowl_cx=128, bowl_r=48, tri_h=52, tri_apex=144, leg_w_h=44)
# R 的外接盒（256 坐标系）
R_BOX = (48, 40, 176, 216)          # x0, y0, x1, y1

BRAND_ORANGE = "#FF6A00"


def _r_bbox(params):
    """R 的实际墨迹外接盒。注意斜腿的底端比碗部右缘更靠右，必须计入。"""
    stem_x0 = params.get("stem_x0", 48)
    stem_w = params.get("stem_w", 36)
    bowl_cx = params.get("bowl_cx", 128)
    bowl_r = params.get("bowl_r", 48)
    top_y = params.get("top_y", 40)
    bot_y = params.get("bot_y", 216)
    leg_dy = bot_y - (top_y + 2 * bowl_r)
    leg_w_h = params.get("leg_w_h", 44)
    x1 = max(bowl_cx + bowl_r, bowl_cx + leg_dy)          # 腿底端外缘
    x0 = min(stem_x0, bowl_cx - leg_w_h)                   # 腿根最左点
    return (x0, top_y, x1, bot_y)


def _place(params, cx, cy, target_h):
    """返回 (scale, tx, ty)：把 R 缩放到 target_h 高并让外接盒中心落在 (cx, cy)。"""
    x0, y0, x1, y1 = _r_bbox(params)
    s = target_h / (y1 - y0)
    tx = cx - s * (x0 + x1) / 2
    ty = cy - s * (y0 + y1) / 2
    return s, tx, ty


def build_concepts():
    d_a = play_r_path(**A_PARAMS)

    # ---- A：单字母符号（几何 R，碗部内腔为右指播放三角）----
    with open(os.path.join(OUT, "concept-a.svg"), "w", encoding="utf-8") as f:
        f.write(svg_doc(d_a, title="RR影视 concept A — 影R"))

    # ---- A 的橙色单色版（品牌色）----
    with open(os.path.join(OUT, "concept-a-orange.svg"), "w", encoding="utf-8") as f:
        f.write(svg_doc(d_a, fill=BRAND_ORANGE, title="RR影视 concept A — 影R（品牌橙）"))

    # ---- B：RR 合字（两个几何 R 并置，等宽等距）----
    RB = _r_bbox(A_PARAMS)
    s_b = 0.58
    w_b = (RB[2] - RB[0]) * s_b
    gap = 38
    x_left = (256 - (2 * w_b + gap)) / 2
    _, tx_b, ty_b = _place(A_PARAMS, 0, 0, (RB[3] - RB[1]) * s_b)
    ty_b = (256 - (RB[3] - RB[1]) * s_b) / 2 - RB[1] * s_b

    def pair_group(dx=0.0, dy=0.0):
        """两个 R 的组合；dx/dy 用于把整组平移到指定位置。"""
        g = []
        for k in (0, 1):
            ox = x_left + k * (w_b + gap) - RB[0] * s_b + dx
            g.append(f'  <g id="r{k + 1}" transform="translate({ox:.1f},{ty_b + dy:.1f}) scale({s_b:.4f})">\n'
                     f'    <path fill="#111111" fill-rule="evenodd" d="{d_a}"/>\n'
                     f'  </g>\n')
        return "".join(g)

    b_parts = [
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256" width="256" height="256" '
        'role="img" aria-labelledby="title">\n',
        '  <title id="title">RR影视 concept B — RR 合字</title>\n',
        pair_group(),
        '</svg>\n',
    ]
    with open(os.path.join(OUT, "concept-b.svg"), "w", encoding="utf-8") as f:
        f.write("".join(b_parts))

    # ---- C：负空间徽标（橙底圆角方 + 反白 R + 穿透的三角内腔）----
    s_c, tx_c, ty_c = _place(A_PARAMS, 128, 128, 158)
    c_parts = [
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256" width="256" height="256" '
        'role="img" aria-labelledby="title">\n',
        '  <title id="title">RR影视 concept C — 负空间徽标</title>\n',
        f'  <rect x="0" y="0" width="256" height="256" rx="56" fill="{BRAND_ORANGE}"/>\n',
        f'  <g id="symbol" transform="translate({tx_c:.1f},{ty_c:.1f}) scale({s_c:.4f})">\n',
        f'    <path fill="#FFFFFF" fill-rule="evenodd" d="{d_a}"/>\n',
        '  </g>\n',
        '</svg>\n',
    ]
    with open(os.path.join(OUT, "concept-c.svg"), "w", encoding="utf-8") as f:
        f.write("".join(c_parts))

    # ---- 横向锁定：符号 + RR影视（字标用 <text>，正式交付需转曲）----
    def lockup(name, symbol_g, symbol_w, symbol_h, text_color="#111111"):
        gap = 24
        fs = 50
        text_w = 168
        total_w = symbol_w + gap + text_w
        total_h = symbol_h + 10
        p = [
            f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {total_w:.0f} {total_h:.0f}" '
            f'width="{total_w:.0f}" height="{total_h:.0f}" role="img" aria-labelledby="title">\n',
            f'  <title id="title">RR影视 横向锁定</title>\n',
            f'  {symbol_g}\n',
            f'  <text x="{symbol_w + gap:.0f}" y="{symbol_h:.0f}" '
            f'font-family="PingFang SC,Source Han Sans SC,Noto Sans SC,Helvetica,Arial" '
            f'font-size="{fs}" font-weight="700" fill="{text_color}" letter-spacing="1">RR影视</text>\n',
            '</svg>\n',
        ]
        with open(os.path.join(OUT, name), "w", encoding="utf-8") as f:
            f.write("".join(p))

    # 符号按外接盒左上角对齐到 (0,0)，便于排版
    def group_at_origin(s, bbox, fill="#111111"):
        return (f'<g transform="translate({-bbox[0] * s:.1f},{-bbox[1] * s:.1f}) scale({s:.4f})">'
                f'<path fill="{fill}" fill-rule="evenodd" d="{d_a}"/></g>')

    s_l = 58 / (RB[3] - RB[1])
    lockup("concept-a-lockup.svg", group_at_origin(s_l, RB),
           (RB[2] - RB[0]) * s_l, (RB[3] - RB[1]) * s_l)

    lockup("concept-b-lockup.svg",
           f'<g transform="translate({-x_left:.1f},{-ty_b:.1f})">\n{pair_group()}</g>',
           2 * w_b + gap, (RB[3] - RB[1]) * s_b)

    lockup("concept-c-lockup.svg", group_at_origin(s_c, RB, BRAND_ORANGE),
           (RB[2] - RB[0]) * s_c, (RB[3] - RB[1]) * s_c)

    print("concepts written")


if __name__ == "__main__":
    import sys
    cmd = sys.argv[1] if len(sys.argv) > 1 else "concepts"
    if cmd == "variants":
        build_variants()
    else:
        build_concepts()
