# -*- coding: utf-8 -*-
"""海盗风 UI 贴图生成脚本。

把 ImageGen 出的品红底原图抠成透明、裁切、缩放成 UI 直接可用的贴图，写进
Data/Textures/UIStyle/。改了配色/尺寸要重跑本脚本（decorator 不能染色，颜色只能烘进贴图）。

用法：
    python Tools/gen_ui_pirate.py --src <放 AI 原图的目录>
    （--out 默认 Data/Textures/UIStyle，--preview 额外输出九宫格拉伸预览到 <out>/_preview）

原图命名：pirate_src_<name>_*.png，name 取 panel / wheel / knob / firedisc / cannonball /
btn_gold / btn_teal。原图是 ImageGen 按文末提示词生成的，背景统一
为纯品红 #FF00FF（海盗配色里没有品红，抠起来不会误伤）。

抠像为什么用 min(r,b)-g 而不是"到品红的距离"：金色/羊皮纸/青色都离品红很远，但边缘那圈
抗锯齿像素是"深棕描边 + 品红"的混合，min(r,b)-g 能把混合比例线性映射成 alpha；
再把 alpha<200 的像素颜色整体换成深棕（描边色），残余的品红边就看不见了。
"""
import argparse
import glob
import os

from PIL import Image, ImageChops, ImageDraw, ImageFilter

KEY_LO = 90     # m <= KEY_LO：完全不透明
KEY_HI = 180    # m >= KEY_HI：完全透明
EDGE_DARK = (38, 24, 15)   # 描边色，用来盖掉边缘残留的品红

# 输出规格：name -> (输出文件名, 目标宽度, 是否套圆形蒙版)
# 圆盘一律 256x256、炮弹 128x128 —— 与旧 toy 主题同一套尺寸，GameHud.rml 里的 sprite 矩形
# 只需要换图名和 src，不用改几何。
SPECS = {
    "panel":      ("pirate_panel.png", 900, False),
    "wheel":      ("pirate_wheel.png", 256, False),
    "knob":       ("pirate_knob.png", 256, True),
    "firedisc":   ("pirate_fire_disc.png", 256, True),
    "cannonball": ("pirate_cannonball.png", 128, True),
    "btn_gold":   ("pirate_btn_board.png", 256, True),
    "btn_teal":   ("pirate_btn_disembark.png", 256, True),
}

# 需要补成正方形但不能套圆形蒙版的：船舵的把手伸出圆外，套蒙版会被切掉。
SQUARE = {"wheel"}


def key_magenta(im):
    """品红底抠透明。返回 RGBA。"""
    im = im.convert("RGBA")
    r, g, b, _ = im.split()
    # min(r,b) - g：纯品红是 255，物体像素基本 <= 0（负值被截到 0，等价于"不透明"）
    m = ImageChops.subtract(ImageChops.darker(r, b), g)
    alpha = m.point(
        lambda v: 0 if v >= KEY_HI else (255 if v <= KEY_LO else int(255 * (KEY_HI - v) / (KEY_HI - KEY_LO)))
    )
    # 腐蚀 1px 去掉最外圈混合像素，再把"仍然偏透明"的像素颜色统一成描边色
    eroded = alpha.filter(ImageFilter.MinFilter(3))
    solid = eroded.point(lambda v: 255 if v >= 200 else 0)
    rgb = Image.composite(im.convert("RGB"), Image.new("RGB", im.size, EDGE_DARK), solid)
    soft = eroded.filter(ImageFilter.GaussianBlur(0.7))
    out = rgb.copy()
    out.putalpha(soft)
    return out


def crop_alpha(im, thresh=16):
    bbox = im.getchannel("A").point(lambda v: 255 if v > thresh else 0).getbbox()
    return im.crop(bbox) if bbox else im


def pad_square(im):
    """圆盘类原图裁出来常常差一两像素不是正方形，补透明边凑成正方形再缩放，避免拉伸变形。"""
    side = max(im.width, im.height)
    canvas = Image.new("RGBA", (side, side), (0, 0, 0, 0))
    canvas.paste(im, ((side - im.width) // 2, (side - im.height) // 2))
    return canvas


def circle_mask(size, ratio=0.985, feather=1.2):
    """软边圆蒙版：保证圆盘外缘干净（真机上 border-radius 是多边形逼近、边缘不 AA）。"""
    ss = 4
    big = Image.new("L", (size * ss, size * ss), 0)
    d = ImageDraw.Draw(big)
    r = size * ss * ratio * 0.5
    c = size * ss * 0.5
    d.ellipse((c - r, c - r, c + r, c + r), fill=255)
    return big.resize((size, size), Image.LANCZOS).filter(ImageFilter.GaussianBlur(feather))


def build_press(size=256):
    """开火键按下态：一块暖金软边圆盘，叠在按钮上整块亮起来。"""
    ss = 4
    big = Image.new("L", (size * ss, size * ss), 0)
    d = ImageDraw.Draw(big)
    r = size * ss * 0.47
    c = size * ss * 0.5
    d.ellipse((c - r, c - r, c + r, c + r), fill=255)
    mask = big.resize((size, size), Image.LANCZOS).filter(ImageFilter.GaussianBlur(6))
    return Image.merge("RGBA", (
        Image.new("L", (size, size), 255),
        Image.new("L", (size, size), 226),
        Image.new("L", (size, size), 150),
        mask,
    ))


def ninepatch_preview(src, outer, inner, out_size):
    """按 RmlUi 的九宫格规则把贴图拉伸到目标尺寸，用来肉眼检查拉伸后会不会糊。"""
    w, h = out_size
    x0, y0, x1, y1 = inner
    W, H = src.size
    corners = [(0, 0, x0, y0), (x1, 0, W, y0), (0, y1, x0, H), (x1, y1, W, H)]
    canvas = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    # 左上/右上/左下/右下角保持原始像素比例，中间三条边与中心各自拉伸
    cw, ch = x0, y0
    rw, rh = W - x1, H - y1      # 右上/左下角的原始宽高
    mid_w, mid_h = w - cw - rw, h - ch - rh

    def put(box, dst, size):
        if size[0] <= 0 or size[1] <= 0:
            return
        canvas.paste(src.crop(box).resize(size, Image.LANCZOS), dst)

    canvas.paste(src.crop((0, 0, x0, y0)), (0, 0))
    canvas.paste(src.crop((x1, 0, W, y0)), (w - rw, 0))
    canvas.paste(src.crop((0, y1, x0, H)), (0, h - rh))
    canvas.paste(src.crop((x1, y1, W, H)), (w - rw, h - rh))
    put((x0, 0, x1, y0), (cw, 0), (mid_w, ch))
    put((x0, y1, x1, H), (cw, h - rh), (mid_w, rh))
    put((0, y0, x0, y1), (0, ch), (cw, mid_h))
    put((x1, y0, W, y1), (w - rw, ch), (rw, mid_h))
    put((x0, y0, x1, y1), (cw, ch), (mid_w, mid_h))
    return canvas


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    project = os.path.dirname(here)
    ap = argparse.ArgumentParser()
    ap.add_argument("--src", required=True, help="放 AI 原图的目录")
    ap.add_argument("--out", default=os.path.join(project, "Data", "Textures", "UIStyle"))
    ap.add_argument("--preview", action="store_true", help="额外输出九宫格拉伸预览")
    args = ap.parse_args()
    os.makedirs(args.out, exist_ok=True)

    for name, (out_name, width, circle) in SPECS.items():
        hits = sorted(glob.glob(os.path.join(args.src, "pirate_src_%s_*.png" % name)))
        if not hits:
            print("!! 缺少原图:", name)
            continue
        im = crop_alpha(key_magenta(Image.open(hits[-1])))
        if circle or name in SQUARE:
            im = pad_square(im)
            height = width
        else:
            height = round(width * im.height / im.width)
        im = im.resize((width, height), Image.LANCZOS)
        if circle:
            mask = circle_mask(width)
            im.putalpha(ImageChops.multiply(im.getchannel("A"), mask))
        path = os.path.join(args.out, out_name)
        im.save(path)
        print("%-28s %dx%d  <- %s" % (out_name, im.width, im.height, os.path.basename(hits[-1])))

    press = build_press()
    press.save(os.path.join(args.out, "pirate_press.png"))
    print("%-28s %dx%d  <- 程序生成" % ("pirate_press.png", press.width, press.height))

    if args.preview:
        prev = os.path.join(args.out, "_preview")
        os.makedirs(prev, exist_ok=True)
        # 内框写成 (x0, y0, x1, y1)，与 RCSS 里声明的 x y 宽 高 是同一组数字（见 default.rcss）
        for out_name, inner, size in (
            ("pirate_panel.png", (110, 110, 790, 473), (640, 560)),
        ):
            src = Image.open(os.path.join(args.out, out_name))
            ninepatch_preview(src, (0, 0, src.width, src.height), inner, size).save(
                os.path.join(prev, out_name.replace(".png", "_stretched.png"))
            )
        print("预览已写入", prev)


# ---------------------------------------------------------------------------
# ImageGen 提示词（原图来源；改美术风格时照着改，重跑 ImageGen 再跑本脚本）
#
# panel     : 矩形海盗对话框：厚做旧木框 + 铁角件 + 四角麻绳，内部整张羊皮纸留空；1536x1024。
# wheel     : 一只正面平视的船舵（八辐、辐端把手、铜轮毂）；1024x1024。
# knob      : 一枚俯视的黄铜罗盘帽；1024x1024。
# firedisc  : 一只俯视的木盾按钮（深木盘 + 厚铜边 + 八颗铆钉，中心留空）；1024x1024。
# cannonball: 一颗黑色铁炮弹（左上高光、深色描边）；1024x1024。
# btn_gold  : 一只俯视的木质圆按钮（深木盘 + 厚金边 + 铆钉，中心留空）；1024x1024。
# btn_teal  : 同上，铜绿（青色）包浆边；1024x1024。
#
# 统一约束：背景为完全纯平的品红 #FF00FF（无渐变/无阴影/无纹理），主体无投影，无文字、无水印。
# ---------------------------------------------------------------------------
if __name__ == "__main__":
    main()
