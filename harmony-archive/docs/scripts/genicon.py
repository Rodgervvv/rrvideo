#!/usr/bin/env python3
# TVBox 鸿蒙版 APP 图标生成器（纯代码绘制，无外部素材）
# 设计：橙色渐变圆角方块 + 白色圆角屏幕框 + 框内左下的投屏波纹
# 用法：python3 -m venv /tmp/iconenv && /tmp/iconenv/bin/pip install numpy
#       /tmp/iconenv/bin/python harmony/scripts/genicon.py <输出目录>
# 输出：icon.png / startIcon.png（1024×1024 RGBA，需拷贝到
#       entry/src/main/resources/base/media/ 与 AppScope/resources/base/media/app_icon.png）
import math
import struct
import zlib

import numpy as np

SS = 3            # 超采样倍数
W = 1024          # 输出尺寸
H = W * SS        # 高分辨率画布

def hex2rgb(h):
    h = h.lstrip('#')
    return tuple(int(h[i:i + 2], 16) / 255.0 for i in (0, 2, 4))

PRIMARY = hex2rgb('FF6A00')   # 品牌橙
LIGHT = hex2rgb('FFB055')     # 渐变浅橙
DEEP = hex2rgb('F55F00')      # 渐变深橙（右下）

# ---------- 高分辨率坐标网格 ----------
yy, xx = np.mgrid[0:H, 0:H].astype(np.float64)
xx = (xx + 0.5) / SS
yy = (yy + 0.5) / SS

def rounded_box_sdf(cx, cy, hw, hh, r):
    """圆角矩形的精确有符号距离（<=0 在内部）"""
    dx = np.abs(xx - cx) - (hw - r)
    dy = np.abs(yy - cy) - (hh - r)
    ax = np.maximum(dx, 0.0)
    ay = np.maximum(dy, 0.0)
    return np.sqrt(ax * ax + ay * ay) + np.minimum(np.maximum(dx, dy), 0.0) - r

def point_seg_dist2(px, py, ax, ay, bx, by):
    """点到线段的距离平方（向量化）"""
    vx = bx - ax
    vy = by - ay
    wx = px - ax
    wy = py - ay
    L2 = vx * vx + vy * vy
    t = np.clip((wx * vx + wy * vy) / L2, 0.0, 1.0)
    dx = wx - t * vx
    dy = wy - t * vy
    return dx * dx + dy * dy

def deflate_vertex(ax, ay, bx, by, cx, cy, r):
    """顶点 (ax,ay) 沿角平分线向内缩进，使边内移 r"""
    u1x, u1y = bx - ax, by - ay
    u2x, u2y = cx - ax, cy - ay
    n1 = math.hypot(u1x, u1y)
    n2 = math.hypot(u2x, u2y)
    u1x, u1y = u1x / n1, u1y / n1
    u2x, u2y = u2x / n2, u2y / n2
    bx_, by_ = u1x + u2x, u1y + u2y
    nb = math.hypot(bx_, by_)
    bx_, by_ = bx_ / nb, by_ / nb
    half = math.acos(max(-1.0, min(1.0, u1x * u2x + u1y * u2y))) / 2.0
    d = r / math.sin(half)
    return ax + bx_ * d, ay + by_ * d

def rounded_triangle_mask(vx, vy, r):
    """圆角三角形：缩内三角形 + 半径 r 扩张（精确圆角，边线保持原位）"""
    A = (vx[0], vy[0]); B = (vx[1], vy[1]); C = (vx[2], vy[2])
    # 缩内三角形顶点
    eA = deflate_vertex(A[0], A[1], B[0], B[1], C[0], C[1], r)
    eB = deflate_vertex(B[0], B[1], C[0], C[1], A[0], A[1], r)
    eC = deflate_vertex(C[0], C[1], A[0], A[1], B[0], B[1], r)
    # 缩内三角形三条边的内侧半平面
    def inside(px, py, qx, qy, nx, ny):
        return (xx - px) * nx + (yy - py) * ny >= 0.0
    def edge_normal(px, py, qx, qy, ox, oy):
        # 指向与对顶点 o 同侧的法线
        dx, dy = qx - px, qy - py
        n = math.hypot(dx, dy)
        nx, ny = -dy / n, dx / n
        if (ox - px) * nx + (oy - py) * ny < 0:
            nx, ny = -nx, -ny
        return nx, ny
    nAB = edge_normal(eA[0], eA[1], eB[0], eB[1], eC[0], eC[1])
    nBC = edge_normal(eB[0], eB[1], eC[0], eC[1], eA[0], eA[1])
    nCA = edge_normal(eC[0], eC[1], eA[0], eA[1], eB[0], eB[1])
    inside_E = (inside(eA[0], eA[1], eB[0], eB[1], nAB[0], nAB[1])
                & inside(eB[0], eB[1], eC[0], eC[1], nBC[0], nBC[1])
                & inside(eC[0], eC[1], eA[0], eA[1], nCA[0], nCA[1]))
    d2 = np.minimum(np.minimum(
        point_seg_dist2(xx, yy, eA[0], eA[1], eB[0], eB[1]),
        point_seg_dist2(xx, yy, eB[0], eB[1], eC[0], eC[1])),
        point_seg_dist2(xx, yy, eC[0], eC[1], eA[0], eA[1]))
    return inside_E | (d2 <= r * r)

# ---------- 各图层（1024 坐标系） ----------
# 1) 背景圆角方块（鸿蒙风格 22.5% 圆角）
icon_mask = rounded_box_sdf(W / 2, H / (2 * SS), W / 2, W / 2, W * 0.225) <= 0

# 2) 电视屏（白色圆角矩形）
SCR_W, SCR_H, SCR_R = 640.0, 448.0, 76.0
scr_cx, scr_cy = 512.0, 486.0
screen = rounded_box_sdf(scr_cx, scr_cy, SCR_W / 2, SCR_H / 2, SCR_R) <= 0

# 3) 播放三角（负空间，光学右移 12）
tri_h = 210.0
tri_w = tri_h * math.sqrt(3) / 2.0     # 等边三角形
tcy = scr_cy
tcx = scr_cx + 12.0
tvx = [tcx - tri_w / 2, tcx - tri_w / 2, tcx + tri_w / 2]
tvy = [tcy - tri_h / 2, tcy + tri_h / 2, tcy]
triangle = rounded_triangle_mask(tvx, tvy, 20.0)

# 4) 底座（现代单柱式电视底座）
STD_W, STD_H, STD_R = 150.0, 26.0, 13.0
std_cx, std_cy = 512.0, 740.0
stand = rounded_box_sdf(std_cx, std_cy, STD_W / 2, STD_H / 2, STD_R) <= 0

# ---------- 颜色合成 ----------
t = np.clip(((xx / W) + (yy / W)) / 2.0, 0.0, 1.0)
t = t * t * (3.0 - 2.0 * t)  # smoothstep
base = np.zeros((H, H, 3))
for c in range(3):
    lin = LIGHT[c] * (1.0 - t) + DEEP[c] * t
    base[:, :, c] = lin

# 左上柔和高光（灵动感，保持扁平）
sx, sy, sigma = W * 0.30, W * 0.20, W * 0.42
sheen = np.exp(-(((xx - sx) ** 2 + (yy - sy) ** 2) / (2.0 * sigma * sigma))) * 0.16
base = base + (1.0 - base) * sheen[:, :, None]

# 白色图层：屏幕/底座 → 白色；三角负空间 → 回到底色
white = np.array([1.0, 1.0, 1.0])
rgb = base.copy()
m_screen = screen & ~triangle
rgb[m_screen] = white
rgb[stand] = white

# 高分辨率 alpha：图标外透明，内部不透明
alpha_hi = icon_mask.astype(np.float64)

# ---------- 3×3 平均降采样（抗锯齿） ----------
rgb_hi = rgb * alpha_hi[:, :, None]
rgb_ds = rgb_hi.reshape(W, SS, W, SS, 3).mean(axis=(1, 3))
a_ds = alpha_hi.reshape(W, SS, W, SS).mean(axis=(1, 3))
rgb_ds = np.where(a_ds[:, :, None] > 1e-6, rgb_ds / np.maximum(a_ds[:, :, None], 1e-6), 0.0)

rgba = np.zeros((W, W, 4), dtype=np.uint8)
rgba[:, :, :3] = np.clip(rgb_ds * 255.0 + 0.5, 0, 255).astype(np.uint8)
rgba[:, :, 3] = np.clip(a_ds * 255.0 + 0.5, 0, 255).astype(np.uint8)

# ---------- 手写 PNG 编码 ----------
def write_png(path, arr):
    h, w, _ = arr.shape
    raw = b''.join(b'\x00' + arr[y].tobytes() for y in range(h))
    def chunk(tag, data):
        c = tag + data
        return struct.pack('>I', len(data)) + c + struct.pack('>I', zlib.crc32(c) & 0xffffffff)
    png = b'\x89PNG\r\n\x1a\n'
    png += chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 6, 0, 0, 0))
    png += chunk(b'IDAT', zlib.compress(raw, 9))
    png += chunk(b'IEND', b'')
    with open(path, 'wb') as f:
        f.write(png)

import sys
out_dir = sys.argv[1]
write_png(f'{out_dir}/icon.png', rgba)
write_png(f'{out_dir}/startIcon.png', rgba)
# 预览（256）
prev = rgba.reshape(256, 4, 256, 4, 4).mean(axis=(1, 3))
pa = np.zeros((256, 256, 4), dtype=np.uint8)
pa[:] = np.clip(prev + 0.5, 0, 255).astype(np.uint8)
write_png(f'{out_dir}/icon_preview.png', pa)
print('done')
