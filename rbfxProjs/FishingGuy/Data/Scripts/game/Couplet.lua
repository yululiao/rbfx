-- Scripts/game/Couplet.lua
-- 门口对联：两条竖幅贴在门两侧柱上（上联观者右侧、下联观者左侧）。
-- 贴图是烘好字的红纸条（Tools/gen_couplet.py），走场景精灵所以永远跟着背景图缩放。
-- 商店买预设联走 Couplet:Apply 换整条贴图；定制联走字粒：空白条（couplet_blank.png）
-- 上叠 5 个 18px 字粒精灵（couplet_glyphs/glyph_XX.png），几何由 Config.COUPLET 与
-- gen_couplet.py 里那套数字对齐，位置不动。

local World = require("game.World")
local Config = require("game.Config")

local Couplet = {}
Couplet.__index = Couplet

local LAYER = 1       -- 与水缸同层：墙上的装饰，不压角色
local GLYPH_LAYER = 2 -- 字粒压在条幅(1)上、角色(3)之下；门口区域角色到不了

--- 一列 5 个字粒节点：预建、隐藏，SetCustom 时启用
local function MakeGlyphCol(parent, prefix, stripX)
    local col = {}
    local PX = Config.PIXEL_SIZE
    for k = 1, Config.COUPLET_CHARS do
        local node = parent:CreateChild(prefix .. k)
        local comp = node:CreateComponent("StaticSprite2D")
        comp:SetColor(Color(1, 1, 1, 1))
        comp:SetUseHotSpot(true)
        comp:SetHotSpot(Vector2(0.5, 0.5))
        comp:SetLayer(GLYPH_LAYER)
        comp:SetEnabled(false)
        -- 本地坐标 = 字中心图像像素 - 条幅中心像素（条幅节点停在整条中心）
        local yk = Config.COUPLET.charY0 + (k - 1) * Config.COUPLET.step + Config.COUPLET.char * 0.5
        node:SetPosition(Vector3(
            (Config.COUPLET.charCX - stripX) * PX,
            (Config.COUPLET.y - yk) * PX, 0.0))
        col[k] = { node = node, comp = comp }
    end
    return col
end

function Couplet.Build(scene)
    local self = setmetatable({}, Couplet)
    self.rightNode, self.rightSpr = World.NewSprite(scene, "CoupletRight",
        "Textures/Prop/couplet_right.png", LAYER, 0.5, 0.5)
    self.leftNode, self.leftSpr = World.NewSprite(scene, "CoupletLeft",
        "Textures/Prop/couplet_left.png", LAYER, 0.5, 0.5)
    World.SetNodePos(self.rightNode, Config.COUPLET.rightX, Config.COUPLET.y)
    World.SetNodePos(self.leftNode, Config.COUPLET.leftX, Config.COUPLET.y)
    self.rightGlyphs = MakeGlyphCol(self.rightNode, "CpGlyphR", Config.COUPLET.rightX)
    self.leftGlyphs = MakeGlyphCol(self.leftNode, "CpGlyphL", Config.COUPLET.leftX)
    return self
end

function Couplet:HideGlyphs()
    for _, col in ipairs({ self.rightGlyphs, self.leftGlyphs }) do
        for k = 1, Config.COUPLET_CHARS do
            col[k].comp:SetEnabled(false)
        end
    end
end

--- 换联（预设/回默认）：传整条贴图资源路径，nil 表示保持原样；字粒一律收掉
function Couplet:SetCouplet(rightPath, leftPath)
    if rightPath then
        local sp = World.Spr(rightPath)
        if sp then
            self.rightSpr:SetSprite(sp)
        end
    end
    if leftPath then
        local sp = World.Spr(leftPath)
        if sp then
            self.leftSpr:SetSprite(sp)
        end
    end
    self:HideGlyphs()
end

--- 定制联：空白条打底，按文字叠字粒。text 各 5 字、字都在字表里（调用方先校验）
function Couplet:SetCustom(rightText, leftText)
    self:SetCouplet("Textures/Prop/couplet_blank.png", "Textures/Prop/couplet_blank.png")
    local function place(col, text)
        local chars = Config.SliceChars(text or "")
        for k = 1, Config.COUPLET_CHARS do
            local g = col[k]
            local idx = chars[k] and Config.GlyphIndex(chars[k]) or nil
            local sp = idx and World.Spr(string.format(
                "Textures/Prop/couplet_glyphs/glyph_%02d.png", idx - 1)) or nil
            if sp then
                g.comp:SetSprite(sp)
            end
            g.comp:SetEnabled(sp ~= nil)
        end
    end
    place(self.rightGlyphs, rightText)
    place(self.leftGlyphs, leftText)
end

--- 应用一副联（存档读回/商店换联统一入口）：预设匹配换整条图，否则全字可渲染走字粒。
--- 返回是否真的换上了。
function Couplet:Apply(right, left)
    for _, p in ipairs(Config.COUPLET_PRESETS) do
        if p.right == right and p.left == left then
            self:SetCouplet(p.rightImg, p.leftImg)
            return true
        end
    end
    if Config.ValidCoupletTexts(right, left) then
        self:SetCustom(right, left)
        return true
    end
    return false
end

return Couplet
