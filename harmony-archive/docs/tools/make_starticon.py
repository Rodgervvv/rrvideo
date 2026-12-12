#!/usr/bin/env python3
"""重绘系统启动窗图标 startIcon.png。

设计：透明底 + 橙色对角渐变「TV 屏幕 + 播放键 + 底座」图形标，
替代原先的橙色圆角方块（方块在浅灰/深黑启动窗底色上显得笨重）。
4x 超采样绘制后 LANCZOS 缩回 1024，保证边缘与圆角抗锯齿。

用法: python harmony/tools/make_starticon.py
输出: entry/src/main/resources/base/media/startIcon.png（相对 harmony-archive/）
"""
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw

ROOT = Path(__file__).resolve().parent.parent.parent  # ★harmony-archive/（归档后脚本在 docs/tools/）
OUT = ROOT / "entry/src/main/resources/base/media/startIcon.png"

S = 4096  # 4x of 1024
C1 = (255, 160, 64)   # #FFA040 渐变亮端（左上）
C2 = (240, 87, 10)    # #F0570A 渐变暗端（右下）

# 1x 设计坐标（1024 画布）
SCREEN = (162, 256, 862, 696)   # TV 屏幕圆角矩形
SCREEN_R = 140
STAND = (402, 732, 622, 768)    # 底座圆角条
TRI = ((461, 388), (461, 564), (613, 476))  # 播放三角（光学校正居中）
TRI_ROUND = 40                  # 角部圆角半径（1x）


def rounded_poly(pts, r: float, segs: int = 20):
    """凸多边形圆角化：每个角用顶点为控制点的二次贝塞尔替代。"""
    n = len(pts)
    out = []
    for i in range(n):
        prev, cur, nxt = pts[(i - 1) % n], pts[i], pts[(i + 1) % n]
        p1 = (cur[0] + (prev[0] - cur[0]) * r / dist(prev, cur),
              cur[1] + (prev[1] - cur[1]) * r / dist(prev, cur))
        p2 = (cur[0] + (nxt[0] - cur[0]) * r / dist(nxt, cur),
              cur[1] + (nxt[1] - cur[1]) * r / dist(nxt, cur))
        for k in range(segs + 1):
            t = k / segs
            a = (p1[0] + (cur[0] - p1[0]) * t, p1[1] + (cur[1] - p1[1]) * t)
            b = (cur[0] + (p2[0] - cur[0]) * t, cur[1] + (p2[1] - cur[1]) * t)
            out.append((a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t))
    return out


def dist(a, b) -> float:
    return ((a[0] - b[0]) ** 2 + (a[1] - b[1]) ** 2) ** 0.5


def diag_gradient(bbox) -> Image.Image:
    """bbox 对角线方向的 C1→C2 线性渐变（RGB）。"""
    x0, y0, x1, y1 = bbox
    w, h = x1 - x0, y1 - y0
    gx = Image.linear_gradient("L").transpose(Image.ROTATE_90).resize((w, h))
    gy = Image.linear_gradient("L").resize((w, h))
    half = lambda p: p * 127 // 255
    diag = ImageChops.add(gx.point(half), gy.point(half))
    luts = [
        [int(c1 + (c2 - c1) * t / 254) for t in range(256)]
        for c1, c2 in zip(C1, C2)
    ]
    return Image.merge("RGB", [diag.point(lut) for lut in luts])


def main() -> None:
    img = Image.new("RGBA", (S, S), (0, 0, 0, 0))

    # TV 屏幕 + 底座：渐变填充
    for box, radius in ((SCREEN, SCREEN_R), (STAND, (STAND[3] - STAND[1]) // 2)):
        mask = Image.new("L", (S, S), 0)
        ImageDraw.Draw(mask).rounded_rectangle(
            [v * 4 for v in box], radius=radius * 4, fill=255)
        grad = diag_gradient(
            (box[0] * 4, box[1] * 4, box[2] * 4, box[3] * 4)).convert("RGBA")
        layer = Image.new("RGBA", (S, S), (0, 0, 0, 0))
        layer.paste(grad, (box[0] * 4, box[1] * 4))
        img.paste(layer, (0, 0), mask)

    # 播放三角：白色，角部二次贝塞尔圆角
    tri = Image.new("L", (S, S), 0)
    tri_pts = [tuple(v * 4 for v in p)
               for p in rounded_poly(TRI, TRI_ROUND)]
    ImageDraw.Draw(tri).polygon(tri_pts, fill=255)
    img.paste((255, 255, 255, 255), (0, 0), tri)

    img = img.resize((1024, 1024), Image.LANCZOS)
    OUT.parent.mkdir(parents=True, exist_ok=True)
    img.save(OUT)
    print(f"written: {OUT}")


if __name__ == "__main__":
    main()
