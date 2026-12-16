-- Scripts/game/Hud.lua
--
-- 三份 RmlUi 文档 + 一套自算的命中几何：
--   UI/Hud.rml      背包行 / 飘字 / 拉杆竖条与进度灯 / 详情卡 / 渔具店面板（LuaRmlUIComponent，数据绑定）
--   UI/ReelBar.rml  绿区（普通 RmlUIComponent，每帧 SetPosition 画布像素，尺寸按鱼漂档 SetSize）
--   UI/FishMark.rml 鱼标记（要按鱼种换图，所以也是绑定文档 + SetPosition）
--
-- 输入不经 RmlUi：本文档树里 pointer-events 全关，点哪儿由 HitTest 用 Config 的
-- dp 几何 × UI_SCALE 算出来。理由在 Hud.rml 头部注释里。

local Config = require("game.Config")

local Hud = {}
Hud.__index = Hud

local SPECIES_KEY = {
    crucian = "c", koi = "k", puffer = "p",
    carp = "y", bream = "b", grass = "g", catfish = "n", bass = "l",
    culter = "q", yellowcat = "h", mandarin = "m", snakehead = "s", sturgeon = "x",
}
local SEGMENTS = 10

local function clamp(v, lo, hi)
    return math.min(math.max(v, lo), hi)
end

function Hud.Build(scene, inventory, shop)
    local self = setmetatable({}, Hud)
    self.inv = inventory
    self.shop = shop
    self.canvasW, self.canvasH, self.scale = 0.0, 0.0, 1.0

    -- 绑定读的值：槽位、分段进度、飘字、提示、卡片、竖条显隐
    self.slots = {}
    for i = 0, Config.SLOT_COUNT - 1 do
        self.slots[i] = { has = false, n = "", kind = nil }
    end
    self.segOn = 0
    self.showToast = false
    self.toast = ""
    self.toastT = 0.0
    self.hint = ""
    self.showReel = false
    self.showCard = false
    self.cardSlot = nil
    self.cardName = ""
    self.cardDesc = ""
    self.cardSell = ""
    self.cardKind = nil
    self.markKind = nil
    self.bagOpen = true
    self.showShop = false
    self.gearTxt = {}
    self.gearBtn = {}
    self.gearCan = {}
    self.shopTab = "gear"
    self.showCpCustom = false
    self.cpBtn = {}
    self.cpUse = {}
    self.cpSlots = {}
    self.cpAny = false
    self.cpPart = false
    self.cpFull = false

    local comp = scene:CreateComponent("LuaRmlUIComponent")
    self.comp = comp
    comp:SetHandlers({
        onInit = function(w)
            self.w = w
            for i = 0, Config.SLOT_COUNT - 1 do
                local slot = self.slots[i]
                w:BindReadonlyProperty("s" .. i .. "has", function() return slot.has end)
                w:BindReadonlyProperty("s" .. i .. "count", function() return slot.n end)
                for _, key in pairs(SPECIES_KEY) do
                    local k = key
                    w:BindReadonlyProperty("s" .. i .. k, function() return slot.kind == k end)
                end
            end
            for s = 0, SEGMENTS - 1 do
                local idx = s
                w:BindReadonlyProperty("seg" .. s, function() return idx < self.segOn end)
            end
            w:BindReadonlyProperty("showToast", function() return self.showToast end)
            w:BindReadonlyProperty("toast", function() return self.toast end)
            w:BindReadonlyProperty("hint", function() return self.hint end)
            w:BindReadonlyProperty("showReel", function() return self.showReel end)
            w:BindReadonlyProperty("bagOpen", function() return self.bagOpen end)
            w:BindReadonlyProperty("showCard", function() return self.showCard end)
            w:BindReadonlyProperty("cardName", function() return self.cardName end)
            w:BindReadonlyProperty("cardDesc", function() return self.cardDesc end)
            w:BindReadonlyProperty("cardSell", function() return self.cardSell end)
            w:BindReadonlyProperty("gold", function() return tostring(self.inv:Gold()) end)
            w:BindReadonlyProperty("showShop", function() return self.showShop end)
            w:BindReadonlyProperty("shopGold", function() return tostring(self.inv:Gold()) end)
            for i = 1, #Config.GEAR_ORDER do
                local idx = i - 1
                w:BindReadonlyProperty("g" .. idx .. "txt", function() return self.gearTxt[idx] or "" end)
                w:BindReadonlyProperty("g" .. idx .. "btn", function() return self.gearBtn[idx] or "" end)
                w:BindReadonlyProperty("g" .. idx .. "can", function() return self.gearCan[idx] == true end)
                w:BindReadonlyProperty("g" .. idx .. "cant", function() return self.gearCan[idx] ~= true end)
            end
            w:BindReadonlyProperty("shopGear", function() return self.shopTab == "gear" end)
            w:BindReadonlyProperty("shopCouplet", function() return self.shopTab == "couplet" end)
            w:BindReadonlyProperty("showCpCustom", function() return self.showCpCustom end)
            w:BindReadonlyProperty("cpAny", function() return self.cpAny end)
            w:BindReadonlyProperty("cpPart", function() return self.cpPart end)
            w:BindReadonlyProperty("cpFull", function() return self.cpFull end)
            for i = 0, Config.COUPLET_CHARS * 2 - 1 do
                local idx = i
                w:BindReadonlyProperty("cps" .. idx, function() return self.cpSlots[idx + 1] or "" end)
            end
            for i = 1, #Config.COUPLET_PRESETS do
                local idx = i - 1
                w:BindReadonlyProperty("cpUse" .. idx, function() return self.cpUse[idx] == true end)
                w:BindReadonlyProperty("cpDead" .. idx, function() return self.cpUse[idx] ~= true end)
                w:BindReadonlyProperty("cpBtn" .. idx, function() return self.cpBtn[idx] or "" end)
            end
            for _, key in pairs(SPECIES_KEY) do
                local k = key
                w:BindReadonlyProperty("card" .. k:upper(), function() return self.cardKind == k end)
            end
        end,
    })
    comp:SetResource("UI/Hud.rml")

    -- 后建的文档 z 序更高：绿区压在竖条上，鱼标记压在绿区上
    self.bar = scene:CreateComponent("RmlUIComponent")
    self.bar:SetResource("UI/ReelBar.rml")
    -- autoSize 默认 true 时 SetSize 会被静默忽略（C++ 侧 `autoSize_ = true` 默认值），
    -- body height:100% 就解析到自动文档上，绿区高度会整个乱掉。必须先关掉。
    self.bar:SetAutoSize(false)
    self.mark = scene:CreateComponent("LuaRmlUIComponent")
    self.mark:SetHandlers({
        onInit = function(w)
            self.markW = w
            for _, key in pairs(SPECIES_KEY) do
                local k = key
                w:BindReadonlyProperty("mark" .. k:upper(), function() return self.markKind == k end)
            end
        end,
    })
    self.mark:SetResource("UI/FishMark.rml")
    self.markParentOn = true
    self:ReelVisible(false)
    self:Layout(self.canvasW, self.canvasH, self.scale)
    return self
end

function Hud:Dirty(name)
    if self.w then
        self.w:MarkDirty(name)
    end
end

----------------------------------------------------------------------
-- 布局与命中
----------------------------------------------------------------------

function Hud:Layout(canvasW, canvasH, scale)
    self.canvasW, self.canvasH, self.scale = canvasW or 0.0, canvasH or 0.0, scale or 1.0
    local B, R, C = Config.BAG, Config.REEL, Config.CARD
    local s = scale

    local rowLeft = canvasW * 0.5 - B.rowW * 0.5 * s
    self.slotRects = {}
    for i = 1, Config.SLOT_COUNT do
        self.slotRects[i] = {
            x = rowLeft + B.slotLefts[i] * s, y = B.rowTop * s, w = B.slot * s, h = B.slot * s,
        }
    end

    self.bagRect = { x = rowLeft, y = (B.rowTop + B.bagTop) * s, w = B.bag * s, h = B.bag * s }
    self.rowRect = { x = rowLeft, y = B.rowTop * s, w = B.rowW * s, h = B.slot * s }

    local trackLeft = canvasW - (R.right + R.w) * s
    local trackTop = canvasH * 0.5 - R.h * 0.5 * s
    self.track = { x = trackLeft, y = trackTop, w = R.w * s, h = R.h * s }
    self.inner = {
        x = trackLeft + R.pad * s, y = trackTop + R.pad * s,
        w = R.innerW * s, h = R.innerH * s,
    }
    self.markPx = R.mark * s

    self.cardRect = {
        x = canvasW * 0.5 - C.w * 0.5 * s, y = canvasH * 0.5 - C.h * 0.5 * s,
        w = C.w * s, h = C.h * s,
    }
    self.sellRect = {
        x = self.cardRect.x + C.sell.x * s, y = self.cardRect.y + C.sell.y * s,
        w = C.sell.w * s, h = C.sell.h * s,
    }
    self.closeRect = {
        x = canvasW * 0.5 + C.w * 0.5 * s - C.close * s,
        y = canvasH * 0.5 - C.h * 0.5 * s, w = C.close * s, h = C.close * s,
    }

    local S, SB = Config.SHOP, Config.SHOP_BTN
    self.shopRect = {
        x = canvasW * 0.5 - S.w * 0.5 * s, y = canvasH * 0.5 - S.h * 0.5 * s,
        w = S.w * s, h = S.h * s,
    }
    self.shopCloseRect = {
        x = self.shopRect.x + S.w * s - S.close * s, y = self.shopRect.y,
        w = S.close * s, h = S.close * s,
    }
    self.shopBuyRects = {}
    for i = 1, #Config.GEAR_ORDER do
        local rowY = self.shopRect.y + (S.rowTop + (i - 1) * (S.rowH + S.rowGap)) * s
        self.shopBuyRects[i] = {
            x = self.shopRect.x + S.buyX * s, y = rowY + S.buyDy * s,
            w = S.buyW * s, h = S.buyH * s,
        }
    end
    self.shopBtnRect = {
        x = SB.left * s, y = canvasH - (SB.bottom + SB.size) * s,
        w = SB.size * s, h = SB.size * s,
    }

    local CU = Config.COUPLET_UI
    local ox, oy = self.shopRect.x, self.shopRect.y
    self.shopTabRects = {
        gear = { x = ox + CU.tabGear.x * s, y = oy + CU.tabGear.y * s, w = CU.tabGear.w * s, h = CU.tabGear.h * s },
        couplet = { x = ox + CU.tabCouplet.x * s, y = oy + CU.tabCouplet.y * s, w = CU.tabCouplet.w * s, h = CU.tabCouplet.h * s },
    }
    self.cpCustomBtnRect = {
        x = ox + CU.customBtn.x * s, y = oy + CU.customBtn.y * s,
        w = CU.customBtn.w * s, h = CU.customBtn.h * s,
    }
    self.cpUseRects = {}
    for i = 1, #Config.COUPLET_PRESETS do
        local rowY = oy + (S.rowTop + (i - 1) * (S.rowH + S.rowGap)) * s
        self.cpUseRects[i] = {
            x = ox + S.buyX * s, y = rowY + S.buyDy * s,
            w = S.buyW * s, h = S.buyH * s,
        }
    end
    local CC = CU.custom
    self.cpCloseRect = { x = ox + S.w * s - CC.close * s, y = oy, w = CC.close * s, h = CC.close * s }
    self.cpSlotRects = {}
    for i = 0, Config.COUPLET_CHARS * 2 - 1 do
        local side = (i < Config.COUPLET_CHARS) and 1 or 2
        local k = i % Config.COUPLET_CHARS
        self.cpSlotRects[i + 1] = {
            x = ox + CC.slotX[side] * s, y = oy + (CC.slotY0 + k * CC.slotStep) * s,
            w = CC.slot * s, h = CC.slot * s,
        }
    end
    self.cpGlyphRects = {}
    for i = 0, #Config.COUPLET_GLYPH_CHARS - 1 do
        local col, row = i % CC.cols, math.floor(i / CC.cols)
        self.cpGlyphRects[i + 1] = {
            x = ox + (CC.gridX + col * (CC.cell + CC.gap)) * s,
            y = oy + (CC.gridY + row * (CC.cell + CC.gap)) * s,
            w = CC.cell * s, h = CC.cell * s,
        }
    end
    self.cpClearRect = {
        x = ox + CC.clear.x * s, y = oy + CC.clear.y * s, w = CC.clear.w * s, h = CC.clear.h * s,
    }
    self.cpOkRect = {
        x = ox + CC.ok.x * s, y = oy + CC.ok.y * s, w = CC.ok.w * s, h = CC.ok.h * s,
    }

    if self.showReel then
        self.bar:SetSize(Vector2(self.inner.w, self.inner.h * Config.REEL_BAR_RATIO))
    end
end

local function inside(r, x, y)
    return x >= r.x and x <= r.x + r.w and y >= r.y and y <= r.y + r.h
end

--- 返回 "card"（卡片开着，整屏吞掉）、"close"、"sell"、"reel"、"bag"、"slot{i}"、
--- "shopopen"（左下店钮）、"shopclose"/"shopbuy{i}"/"shop"（面板开着）、
--- "shopgear"/"shopcouplet"（页签）、"cpuse{i}"/"cpcustom"（对联页）、
--- "cpclose"/"cpclear"/"cpok"/"cpslot{i}"/"cpglyph{i}"/"cp"（定制面板），否则 nil（交给世界）。
--- 顺序即优先级：拉杆中整屏都是拖拽面（竖条只有 68dp 宽，要求按住它等于逼玩家
--- 盯着小条条操作），此时背包格子不该再抢同一根手指；商店面板开着时整屏吞掉点击。
function Hud:HitTest(x, y)
    if self.showCard then
        if inside(self.closeRect, x, y) then
            return "close"
        end
        if inside(self.sellRect, x, y) then
            return "sell"
        end
        return "card"
    end
    if self.showReel then
        return "reel"
    end
    if self.showCpCustom then
        if inside(self.cpCloseRect, x, y) then
            return "cpclose"
        end
        if inside(self.cpClearRect, x, y) then
            return "cpclear"
        end
        if inside(self.cpOkRect, x, y) then
            return "cpok"
        end
        for i = 0, Config.COUPLET_CHARS * 2 - 1 do
            if inside(self.cpSlotRects[i + 1], x, y) then
                return "cpslot" .. i
            end
        end
        for i = 0, #Config.COUPLET_GLYPH_CHARS - 1 do
            if inside(self.cpGlyphRects[i + 1], x, y) then
                return "cpglyph" .. i
            end
        end
        return "cp"
    end
    if self.showShop then
        if inside(self.shopCloseRect, x, y) then
            return "shopclose"
        end
        if inside(self.shopTabRects.gear, x, y) then
            return "shopgear"
        end
        if inside(self.shopTabRects.couplet, x, y) then
            return "shopcouplet"
        end
        if self.shopTab == "couplet" then
            if inside(self.cpCustomBtnRect, x, y) then
                return "cpcustom"
            end
            for i = 1, #Config.COUPLET_PRESETS do
                if inside(self.cpUseRects[i], x, y) then
                    return "cpuse" .. (i - 1)
                end
            end
        else
            for i = 1, #Config.GEAR_ORDER do
                if inside(self.shopBuyRects[i], x, y) then
                    return "shopbuy" .. (i - 1)
                end
            end
        end
        return "shop"
    end
    if inside(self.shopBtnRect, x, y) then
        return "shopopen"
    end
    if inside(self.bagRect, x, y) then
        return "bag"
    end
    if not self.bagOpen then
        -- 收起后整条背包行都算袋标：点原格子位置也能展开，且不会误触抛竿
        return inside(self.rowRect, x, y) and "bag" or nil
    end
    for i = 1, Config.SLOT_COUNT do
        if inside(self.slotRects[i], x, y) then
            return "slot" .. (i - 1)
        end
    end
    return nil
end

--- 折叠/展开六个背包格（袋标点击）
function Hud:ToggleBag()
    self.bagOpen = not self.bagOpen
    self:Dirty("bagOpen")
end

--- 渔具店面板开关（左下「店」钮 / 面板右上 ×）
function Hud:ShowShop(on)
    on = on and true or false
    if self.showShop == on then
        return
    end
    self.showShop = on
    self:Dirty("showShop")
    if on then
        self:SetShopTab("gear")
        self:RefreshShop()
        self:RefreshCouplet()
    end
end

function Hud:IsShopOpen()
    return self.showShop
end

--- 商店页签："gear"（装备）/"couplet"（对联）
function Hud:SetShopTab(tab)
    if self.shopTab == tab then
        return
    end
    self.shopTab = tab
    self:Dirty("shopGear")
    self:Dirty("shopCouplet")
end

--- 装备行文案：当前档数值 → 下一档数值（满级时不带箭头）
local function GearStatLine(key, cur, nxt)
    local curTxt, nxtTxt
    if key == "rod" then
        curTxt = "射程 " .. (Config.CAST_MAX_BASE + cur.cast)
        nxtTxt = nxt and (Config.CAST_MAX_BASE + nxt.cast) or nil
    elseif key == "float" then
        curTxt = string.format("绿区 %d%%", math.floor(cur.zone * 100 + 0.5))
        nxtTxt = nxt and string.format("%d%%", math.floor(nxt.zone * 100 + 0.5)) or nil
    elseif key == "hook" then
        curTxt = "咬钩 " .. cur.bite .. "s"
        nxtTxt = nxt and (nxt.bite .. "s") or nil
    else
        curTxt = string.format("卖价 ×%.2f", cur.sell)
        nxtTxt = nxt and string.format("×%.2f", nxt.sell) or nil
    end
    if nxtTxt then
        return curTxt .. " → " .. nxtTxt
    end
    return curTxt
end

--- 渔具店面板刷新：金币计数 + 四类装备的行文案与按钮态。整体重推，成本可忽略。
function Hud:RefreshShop()
    if not self.shop then
        return
    end
    self:Dirty("shopGold")
    for i, key in ipairs(Config.GEAR_ORDER) do
        local gear = Config.GEAR[key]
        local tier = self.shop:GearTier(key)
        local cur = gear.tiers[tier]
        local nxt = gear.tiers[tier + 1]
        local txt, btn, can
        if not nxt then
            txt, btn, can = GearStatLine(key, cur, nil) .. "（满级）", "已满级", false
        elseif self.inv:Gold() < nxt.cost then
            txt, btn, can = GearStatLine(key, cur, nxt), "金币不足", false
        else
            txt, btn, can = GearStatLine(key, cur, nxt), string.format("购买 %d 金", nxt.cost), true
        end
        self.gearTxt[i - 1] = txt
        self.gearBtn[i - 1] = btn
        self.gearCan[i - 1] = can
        self:Dirty("g" .. (i - 1) .. "txt")
        self:Dirty("g" .. (i - 1) .. "btn")
        self:Dirty("g" .. (i - 1) .. "can")
        self:Dirty("g" .. (i - 1) .. "cant")
    end
end

--- 对联页刷新：每副预设的按钮态（使用中 / 使用 / 购买 N 金 / 金币不足）
function Hud:RefreshCouplet()
    if not self.shop then
        return
    end
    for i, p in ipairs(Config.COUPLET_PRESETS) do
        local idx = i - 1
        local cur = self.shop:IsCoupletCurrent(p.key)
        local owned = self.shop:OwnedPreset(p.key)
        local can = owned or self.inv:Gold() >= p.cost
        local txt
        if cur then
            txt = "使用中"
        elseif owned then
            txt = "使用"
        elseif can then
            txt = string.format("购买 %d 金", p.cost)
        else
            txt = "金币不足"
        end
        self.cpBtn[idx] = txt
        self.cpUse[idx] = (not cur) and can
        self:Dirty("cpUse" .. idx)
        self:Dirty("cpDead" .. idx)
        self:Dirty("cpBtn" .. idx)
    end
end

----------------------------------------------------------------------
-- 定制对联面板（自选字拼贴）：10 格（先右联 5 格、再左联 5 格），
-- 点字格填到第一个空格，点已填的格移除该字；两列都满才能确定。
----------------------------------------------------------------------
function Hud:ShowCpCustom(on)
    on = on and true or false
    if self.showCpCustom == on then
        return
    end
    self.showCpCustom = on
    if on then
        self:CpClear()
    end
    self:Dirty("showCpCustom")
end

function Hud:CpDirtyFlags()
    local any = false
    local full = true
    for i = 1, Config.COUPLET_CHARS * 2 do
        if self.cpSlots[i] then
            any = true
        else
            full = false
        end
    end
    if any ~= self.cpAny then
        self.cpAny = any
        self:Dirty("cpAny")
    end
    local part = any and not full
    if part ~= self.cpPart then
        self.cpPart = part
        self:Dirty("cpPart")
    end
    if full ~= self.cpFull then
        self.cpFull = full
        self:Dirty("cpFull")
    end
end

function Hud:CpAppend(ch)
    for i = 1, Config.COUPLET_CHARS * 2 do
        if not self.cpSlots[i] then
            self.cpSlots[i] = ch
            self:Dirty("cps" .. (i - 1))
            self:CpDirtyFlags()
            return
        end
    end
end

--- 移除一格（i 0 起）。空出的位置会是下一个填字位
function Hud:CpRemoveSlot(i)
    if self.cpSlots[i + 1] then
        self.cpSlots[i + 1] = nil
        self:Dirty("cps" .. i)
        self:CpDirtyFlags()
    end
end

function Hud:CpClear()
    for i = 0, Config.COUPLET_CHARS * 2 - 1 do
        if self.cpSlots[i + 1] then
            self.cpSlots[i + 1] = nil
            self:Dirty("cps" .. i)
        end
    end
    self:CpDirtyFlags()
end

--- 两列都满时返回右联、左联文字；没满返回 nil
function Hud:CpTexts()
    if not self.cpFull then
        return nil
    end
    local function col(offset)
        local t = {}
        for k = 1, Config.COUPLET_CHARS do
            t[k] = self.cpSlots[offset + k]
        end
        return table.concat(t)
    end
    return col(0), col(Config.COUPLET_CHARS)
end

----------------------------------------------------------------------
-- 显示状态
----------------------------------------------------------------------

--- 背包内容变了就整体推一遍（六格，成本可忽略），只 MarkDirty 真变过的字段
function Hud:SyncInventory()
    for i = 0, Config.SLOT_COUNT - 1 do
        local slot = self.slots[i]
        local rec = self.inv:Slot(i + 1)
        local has = rec ~= nil
        local kind = has and SPECIES_KEY[Config.FISH[rec.fish].id] or nil
        local n = has and tostring(rec.count) or ""
        local changed = slot.has ~= has or slot.kind ~= kind or slot.n ~= n
        if changed then
            slot.has, slot.kind, slot.n = has, kind, n
            self:Dirty("s" .. i .. "has")
            self:Dirty("s" .. i .. "count")
            for _, key in pairs(SPECIES_KEY) do
                self:Dirty("s" .. i .. key)
            end
        end
    end
end

function Hud:Toast(text, duration)
    self.toast = text or ""
    self.showToast = text ~= nil and text ~= ""
    self.toastT = duration or 2.2
    self:Dirty("showToast")
    self:Dirty("toast")
end

function Hud:SetHint(text)
    text = text or ""
    if text == self.hint then
        return
    end
    self.hint = text
    self:Dirty("hint")
end

function Hud:ReelVisible(on)
    if self.markParentOn == on then
        return
    end
    self.markParentOn = on
    self.bar:SetEnabled(on and true or false)
    self.mark:SetEnabled(on and true or false)
end

function Hud:ShowReel(on, fishIdx)
    if self.showReel ~= on then
        self.showReel = on
        self:Dirty("showReel")
    end
    self:ReelVisible(on)
    if on then
        -- 绿区文档高度 = 鱼漂档决定的 REEL_BAR_RATIO × 内槽高（body 是 height:100% 由文档尺寸撑开）
        self.bar:SetSize(Vector2(self.inner.w, self.inner.h * Config.REEL_BAR_RATIO))
        local kind = SPECIES_KEY[Config.FISH[fishIdx].id]
        if kind ~= self.markKind then
            self.markKind = kind
            if self.markW then
                for _, key in pairs(SPECIES_KEY) do
                    self.markW:MarkDirty("mark" .. key:upper())
                end
            end
        end
        self.segOn = math.floor(Config.REEL_START * SEGMENTS + 0.5)
        self:DirtySegs()
    end
end

--- 每帧把拉杆物理量映射成像素（归一化 0..1 → 内槽矩形）
function Hud:DrawReel(reel)
    local top01 = reel:ZoneRect()
    self.bar:SetPosition(Vector2(self.inner.x, self.inner.y + top01 * self.inner.h))
    -- 鱼标记按中心对齐归一化位置，再夹进内槽：0/1 两端图标不许被裁掉一半
    local innerH = math.max(self.inner.h, 1.0)
    local markTop = clamp(reel:Fish01() * innerH - self.markPx * 0.5, 0.0, math.max(innerH - self.markPx, 0.0))
    self.mark:SetPosition(Vector2(
        self.inner.x + (self.inner.w - self.markPx) * 0.5,
        self.inner.y + markTop))
    self:SetProgress(reel:Progress())
end

function Hud:SetProgress(p)
    local on = clamp(math.floor(p * SEGMENTS + 0.5), 0, SEGMENTS)
    if on ~= self.segOn then
        self.segOn = on
        self:DirtySegs()
    end
end

function Hud:DirtySegs()
    for s = 0, SEGMENTS - 1 do
        self:Dirty("seg" .. s)
    end
end

function Hud:ShowCard(slotIndex, rec)
    local f = rec and Config.FISH[rec.fish]
    if not f then
        return
    end
    local _, _, gain = self.inv:Quote(slotIndex)
    self.cardSlot = slotIndex
    self.cardName = f.name
    self.cardDesc = string.format("共 %d 条，最大 %.1f 斤。%s", rec.count, rec.maxW, f.flavor or "")
    self.cardSell = string.format("卖出 %d 条 · %d 金币", rec.count, gain or 0)
    self.cardKind = SPECIES_KEY[f.id]
    self.showCard = true
    self:Dirty("showCard")
    self:Dirty("cardName")
    self:Dirty("cardDesc")
    self:Dirty("cardSell")
    for _, key in pairs(SPECIES_KEY) do
        self:Dirty("card" .. key:upper())
    end
end

--- 当前详情卡对应的背包格（1 起），卖鱼用
function Hud:CardSlot()
    return self.cardSlot
end

--- 金币变了刷顶部计数
function Hud:SyncGold()
    self:Dirty("gold")
end

function Hud:HideCard()
    if not self.showCard then
        return
    end
    self.showCard = false
    self.cardSlot = nil
    self:Dirty("showCard")
end

function Hud:IsCardOpen()
    return self.showCard
end

function Hud:Update(dt)
    if self.toastT > 0.0 then
        self.toastT = self.toastT - dt
        if self.toastT <= 0.0 and self.showToast then
            self.showToast = false
            self:Dirty("showToast")
        end
    end
end

return Hud
