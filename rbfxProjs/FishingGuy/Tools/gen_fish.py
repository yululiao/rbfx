# gen_fish.py — AI 底稿 → 256 鱼精灵（FishingGuy）
# 流程：白底泛洪抠透明 → 边缘 fringe 二值化 → 裁 bbox → 缩放到与现有鱼同宽(178px) →
#       居中贴 256×256 画布。目标与 Data/Textures/Fish/fish_*.png 的规格对齐。
# 用法：python gen_fish.py <raw.png> <id>
#   底稿放 vibe_images/fish_raw/，产物写 Data/Textures/Fish/fish_<id>.png
import sys
import os
from collections import deque
from PIL import Image

TARGET_W = 178          # 与现有三鱼同宽
MAX_H = 212             # 鱼身最高限制（puffer 实测 170，留余量）
CANVAS = 256

RAW_DIR = r"D:\GameEngines\vibe_images\fish_raw"
OUT_DIR = r"D:\GameEngines\rbfx\rbfxProjs\FishingGuy\Data\Textures\Fish"


def check_watermark(im):
    # 右下角 12% 区域数近白像素：带「AI生成」水印时约 131 个，干净为 0（实测经验值）
    w, h = im.size
    x0, y0 = int(w * 0.88), int(h * 0.88)
    cnt = 0
    pix = im.load()
    for y in range(y0, h):
        for x in range(x0, w):
            r, g, b = pix[x, y][0], pix[x, y][1], pix[x, y][2]
            if r > 225 and g > 225 and b > 225:
                cnt += 1
    return cnt


def flood_remove_bg(im, tol=70):
    # 从四边泛洪掉与边框主色接近的像素（白底每次都会漂，只能按边框现算）
    w, h = im.size
    pix = im.load()
    sr, sg, sb = pix[0, 0][0], pix[0, 0][1], pix[0, 0][2]
    gone = set()
    q = deque()
    for x in range(w):
        q.append((x, 0))
        q.append((x, h - 1))
    for y in range(h):
        q.append((0, y))
        q.append((w - 1, y))
    while q:
        x, y = q.popleft()
        if (x, y) in gone:
            continue
        r, g, b, a = pix[x, y]
        if a > 0 and abs(r - sr) <= tol and abs(g - sg) <= tol and abs(b - sb) <= tol:
            gone.add((x, y))
            if x > 0:
                q.append((x - 1, y))
            if x < w - 1:
                q.append((x + 1, y))
            if y > 0:
                q.append((x, y - 1))
            if y < h - 1:
                q.append((x, y + 1))
    for x, y in gone:
        pix[x, y] = (0, 0, 0, 0)


def binarize_fringe(im):
    # alpha<200 的光晕一律清零，否则淡色 fringe 撑大 bbox、鱼被缩一圈
    w, h = im.size
    pix = im.load()
    for y in range(h):
        for x in range(w):
            if pix[x, y][3] < 200:
                pix[x, y] = (0, 0, 0, 0)


def crop_bbox(im):
    w, h = im.size
    pix = im.load()
    minx, miny, maxx, maxy = w, h, -1, -1
    for y in range(h):
        for x in range(w):
            if pix[x, y][3] > 0:
                if x < minx:
                    minx = x
                if x > maxx:
                    maxx = x
                if y < miny:
                    miny = y
                if y > maxy:
                    maxy = y
    return im.crop((minx, miny, maxx + 1, maxy + 1))


def main():
    if len(sys.argv) != 3:
        print("usage: gen_fish.py <raw.png> <id>")
        return 1
    raw_name, fish_id = sys.argv[1], sys.argv[2]
    raw_path = os.path.join(RAW_DIR, raw_name)
    out_path = os.path.join(OUT_DIR, "fish_" + fish_id + ".png")

    im = Image.open(raw_path).convert("RGBA")
    wm = check_watermark(im)
    print("watermark near-white px:", wm, "(0 = clean)")

    flood_remove_bg(im)
    binarize_fringe(im)
    body = crop_bbox(im)

    bw, bh = body.size
    scale = TARGET_W / bw
    if bh * scale > MAX_H:
        scale = MAX_H / bh
    nw, nh = max(1, int(bw * scale)), max(1, int(bh * scale))
    body = body.resize((nw, nh), Image.BOX)

    canvas = Image.new("RGBA", (CANVAS, CANVAS), (0, 0, 0, 0))
    canvas.paste(body, ((CANVAS - nw) // 2, (CANVAS - nh) // 2), body)
    canvas.save(out_path)
    print("saved", out_path, "body", (nw, nh))


if __name__ == "__main__":
    sys.exit(main())
