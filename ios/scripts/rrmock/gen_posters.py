import os
try:
    from PIL import Image, ImageDraw, ImageFont
except ImportError:
    raise SystemExit("gen_posters.py 需要 Pillow；无 Pillow 时请运行 prepare_assets.sh（用 AppKit 绘制）")

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "posters")
os.makedirs(OUT, exist_ok=True)

TITLES = {
    "1": ["电影·壹","电影·贰","电影·叁"],
    "6": ["动作片·壹","动作片·贰","动作片·叁","动作片·肆","动作片·伍","动作片·陆"],
    "7": ["喜剧片·壹","喜剧片·贰","喜剧片·叁","喜剧片·肆","喜剧片·伍","喜剧片·陆"],
    "8": ["科幻片·壹","科幻片·贰","科幻片·叁","科幻片·肆","科幻片·伍","科幻片·陆"],
    "2": ["剧集·壹","剧集·贰","剧集·叁","剧集·肆","剧集·伍"],
    "9": ["国产剧·壹","国产剧·贰","国产剧·叁","国产剧·肆"],
    "10": ["日韩剧·壹","日韩剧·贰","日韩剧·叁","日韩剧·肆"],
    "3": ["动漫·壹","动漫·贰","动漫·叁"],
    "11": ["国漫·壹","国漫·贰","国漫·叁","国漫·肆"],
    "4": ["综艺·壹","综艺·贰","综艺·叁"],
    "12": ["大陆综艺·壹","大陆综艺·贰","大陆综艺·叁"],
}
HOME = ["首页新片·%02d" % i for i in range(1, 15)]

PALETTE = [(38,44,74),(74,32,44),(24,58,52),(58,40,74),(70,54,26),(30,52,70)]

try:
    font = ImageFont.truetype("/System/Library/Fonts/PingFang.ttc", 34)
    small = ImageFont.truetype("/System/Library/Fonts/PingFang.ttc", 22)
except Exception:
    font = ImageFont.load_default()
    small = font

def draw(vid, name, idx):
    w, h = 300, 450
    c0 = PALETTE[idx % len(PALETTE)]
    c1 = tuple(min(255, v + 46) for v in c0)
    img = Image.new("RGB", (w, h), c0)
    d = ImageDraw.Draw(img)
    for y in range(h):
        t = y / h
        d.line([(0, y), (w, y)], fill=tuple(int(c0[i]*(1-t)+c1[i]*t) for i in range(3)))
    d.text((22, h//2 - 70), name, font=font, fill=(255,255,255))
    d.text((22, h//2 - 18), "LOCAL MOCK", font=small, fill=(255,255,255,160))
    img.save(os.path.join(OUT, vid + ".png"))

for tid, names in TITLES.items():
    for i, name in enumerate(names, 1):
        draw("%s%02d" % (tid, i), name, i + int(tid))
for i, name in enumerate(HOME, 1):
    draw("h%02d" % i, name, i)
print("ok", len(os.listdir(OUT)))
