"""FishingGuy 卖鱼详情卡面板：程序化九宫格贴图（星露谷风米黄面板）。

用法：在项目根跑 python Tools/gen_ui_card.py
产出：Data/Textures/UI/ui_panel_tan.png（512x512）
九宫格切片（原始像素，配 Hud.rml 里的 @spritesheet）：
    panelOuter = 0,0,512,512
    panelInner = 16,16,480,480   —— 边框 16px：描边 2 + 棕框 12 + 内亮线 2

圆角只在外沿 16px（R16），内部从 16px 起是直角，保证四角不参与拉伸、中段拉长不变形。
"""
from PIL import Image, ImageDraw

OUT = "Data/Textures/UI/ui_panel_tan.png"

OUTLINE = (0x5A, 0x33, 0x16, 255)   # 外描边（最深）
BORDER = (0x6E, 0x45, 0x23, 255)    # 棕框
INLINE = (0x8A, 0x5A, 0x2E, 255)    # 内亮线
BODY = (0xF5, 0xD7, 0xA1, 255)      # 米黄面板底

SIZE = 512
R = 16


def main():
    img = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    # 由外到内填充嵌套圆角矩形：描边 0-1、棕框 2-13、内亮线 14-15、底 16+
    d.rounded_rectangle([0, 0, SIZE - 1, SIZE - 1], radius=R, fill=OUTLINE)
    d.rounded_rectangle([2, 2, SIZE - 3, SIZE - 3], radius=R - 2, fill=BORDER)
    d.rounded_rectangle([14, 14, SIZE - 15, SIZE - 15], radius=2, fill=INLINE)
    d.rounded_rectangle([16, 16, SIZE - 17, SIZE - 17], radius=0, fill=BODY)
    img.save(OUT)
    print("saved", OUT)


if __name__ == "__main__":
    main()
