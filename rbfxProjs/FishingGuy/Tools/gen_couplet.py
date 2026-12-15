# gen_couplet.py — 生成门口对联红纸条（FishingGuy）
# 上联（观者右侧柱）净地何须扫、下联（观者左侧柱）空门不用关，各一条竖幅。
# 用 FireGame 备份的全量 Noto Sans SC 渲染，与游戏内 UI 同字体；
# 字先 4 倍渲染再 BOX 降采样 + alpha 二值化，出像素颗粒感。
# 产物：Data/Textures/Prop/couplet_right.png / couplet_left.png（26x108）
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

PROJ = Path(__file__).resolve().parents[1]
FONT = PROJ.parent / "FireGame/_font_backup/NotoSansSC-Regular.FULL.otf"
OUT = PROJ / "Data/Textures/Prop"

W, H = 26, 108
CHAR = 18
CHAR_STEP = 19
CHAR_X = 4
CHAR_Y0 = 7

PAPER = (168, 36, 24, 255)      # 红纸
BORDER = (84, 16, 10, 255)      # 外描边
INNER = (198, 66, 45, 255)      # 内圈亮边
GOLD = (242, 212, 107, 255)     # 金帽
GOLD_DARK = (160, 128, 52, 255) # 金帽描边
INK = (22, 12, 8, 255)          # 字色：黑字（红纸黑字是春联正色）
CAP = 5                         # 上下金帽高


def render_char(ch):
    # 4 倍渲染 → BOX 降采样 → 二值化，得到块状像素字；字色 INK 直接填进去
    big = 76
    img = Image.new("RGBA", (big, big), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    font = ImageFont.truetype(str(FONT), 64)
    bbox = d.textbbox((0, 0), ch, font=font)
    x = (big - (bbox[2] - bbox[0])) // 2 - bbox[0]
    y = (big - (bbox[3] - bbox[1])) // 2 - bbox[1]
    d.text((x, y), ch, font=font, fill=(255, 255, 255, 255))
    img = img.resize((CHAR, CHAR), Image.BOX)
    px = img.load()
    for yy in range(CHAR):
        for xx in range(CHAR):
            px[xx, yy] = INK if px[xx, yy][3] > 110 else (0, 0, 0, 0)
    return img


def build_strip(text):
    img = Image.new("RGBA", (W, H), PAPER)
    px = img.load()
    for y in range(H):          # 外描边 1px
        px[0, y] = BORDER
        px[W - 1, y] = BORDER
    for x in range(W):
        px[x, 0] = BORDER
        px[x, H - 1] = BORDER
    for y in range(2, H - 2):   # 内圈亮边 1px
        px[1, y] = INNER
        px[W - 2, y] = INNER
    for x in range(2, W - 2):
        px[x, 2] = INNER
        px[x, H - 3] = INNER
    for cap in ((CAP + 1, CAP + 2), (H - CAP - 3, H - CAP - 2)):
        y0, y1 = cap
        for y in range(y0, y1 + 1):     # 金帽 + 上下描边
            for x in range(3, W - 3):
                px[x, y] = GOLD_DARK if y == y0 or y == y1 else GOLD
    for i, ch in enumerate(text):
        glyph = render_char(ch)
        y = CHAR_Y0 + i * CHAR_STEP
        img.paste(glyph, (CHAR_X, y), glyph)
    return img


# 商店预设联（默认那副 p0 就是开头的 couplet_right/left，不重复出图）：
# key 与 Config.COUPLET_PRESETS 一一对应；字都要落在 GLYPHS 里，这样定制页能复现整副。
PRESETS = [
    ("p1", "财源通四海", "春色满人间"),
    ("p2", "岁岁平安日", "年年如意春"),
    ("p3", "一竿钓春水", "满篓装银鳞"),
]

# 定制字表（42 字，7 列 x 6 行）。顺序即 glyph_00..41 的文件序号，
# 必须与 Config.COUPLET_GLYPH_CHARS 完全一致，改任何一边都要重出图。
GLYPHS = [
    "财", "源", "通", "四", "海", "春", "色",
    "满", "人", "间", "岁", "平", "安", "日",
    "年", "如", "意", "福", "喜", "乐", "吉",
    "祥", "富", "贵", "华", "荣", "金", "银",
    "宝", "丰", "收", "鱼", "虾", "旺", "一",
    "竿", "钓", "水", "篓", "装", "鳞", "兴",
]


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    build_strip("净地何须扫").save(OUT / "couplet_right.png")   # 上联在观者右侧柱
    build_strip("空门不用关").save(OUT / "couplet_left.png")    # 下联在观者左侧柱
    for key, right, left in PRESETS:
        build_strip(right).save(OUT / f"couplet_{key}_right.png")
        build_strip(left).save(OUT / f"couplet_{key}_left.png")
    build_strip("").save(OUT / "couplet_blank.png")             # 定制用的无字红纸条
    glyph_dir = OUT / "couplet_glyphs"
    glyph_dir.mkdir(parents=True, exist_ok=True)
    for i, ch in enumerate(GLYPHS):
        render_char(ch).save(glyph_dir / f"glyph_{i:02d}.png")
    print(f"saved presets x{len(PRESETS)}, blank strip, {len(GLYPHS)} glyphs")


if __name__ == "__main__":
    main()
