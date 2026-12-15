-- Scripts/main.lua
--
-- FishingGuy 入口：一屏固定的国风小院 + 水塘，点击走位、滑动抛竿、星露谷式拉杆、六格背包。
-- 本文件不含玩法逻辑，只做装配 + 指针手势路由（点/滑/拖三选一）+ 帧循环。
--
-- 宿主约定（与 FireGame 相同）：编辑器 GameView Play / LuaGamePlayer 都在 C++ 侧注入全局
--   `scene` 后再执行本脚本；场景根节点挂 LuaGameScript 且 Script Path = Scripts/main.lua。
-- require 以 Scripts/ 为基准，故写 game.Config。
--
-- 坐标：rml 与输入是画布像素（左上原点，y 向下）；玩法是背景图像素（同样 y 向下）。
--   两者的换算只发生在 World.ScreenToImage 一处，业务代码不碰世界坐标（除写节点位置）。

local Config = require("game.Config")
local World = require("game.World")
local Audio = require("game.Audio")
local Inventory = require("game.Inventory")
local Shop = require("game.Shop")
local Save = require("game.Save")
local Line = require("game.Line")
local PowerBar = require("game.PowerBar")
local Player = require("game.Player")
local Cast = require("game.Cast")
local Reel = require("game.Reel")
local Hud = require("game.Hud")
local Couplet = require("game.Couplet")

local renderer = GetSubsystem("Renderer")
local input = GetSubsystem("Input")
local rmlUi = GetSubsystem("RmlUI")

-- 像素画必须近邻采样；Sprite2D 自带的贴图不吃逐张过滤设置，只能改全局默认，
-- 且要在素材加载之前定下来。
if renderer then
    renderer:SetTextureFilterMode(FILTER.NEAREST)
end

local pipeline = scene:GetComponent("RenderPipeline")
if pipeline then
    pipeline:SetAttribute("Color Space", Config.COLOR_SPACE)
    pipeline:SetAttribute("Render Path", { type = "RenderPath", name = Config.RENDER_PATH })
end

local camNode = scene:GetChild("Camera")
local camera = camNode and camNode:GetComponent("Camera")
if not camera then
    print("FishingGuy MARK no Camera component on node 'Camera'：视口建不起来，画面会是空的")
end

-- 画布尺寸只能问 RmlUI 要：编辑器 GameView 里它的 context 才是那块 backbuffer
local function CanvasSize()
    local ui = GetSubsystem("RmlUI")
    if ui and ui.GetCanvasSize then
        local size = ui:GetCanvasSize()
        if size.x > 0 and size.y > 0 then
            return size.x, size.y
        end
    end
    local graphics = GetSubsystem("Graphics")
    if graphics and graphics:GetWidth() > 0 then
        return graphics:GetWidth(), graphics:GetHeight()
    end
    return 0.0, 0.0
end

if rmlUi and not rmlUi:LoadFont("Fonts/NotoSansSC-Regular.otf", true) then
    print("FishingGuy MARK font fallback FAILED: Fonts/NotoSansSC-Regular.otf")
end

local canvasW, canvasH = CanvasSize()
local uiScale = Config.ComputeUIScale(canvasW, canvasH)

----------------------------------------------------------------------
-- 装配
----------------------------------------------------------------------
local audio = Audio.Build(scene)
local inv = Inventory.Build()
local shop = Shop.Build(inv)
World.Build(scene)
local player = Player.Build(scene)
local couplet = Couplet.Build(scene)
local line = Line.Build(scene)
local powerBar = PowerBar.Build(scene)
local caster = Cast.Build(scene, audio, line)
local reel = Reel.Build()
local hud = Hud.Build(scene, inv, shop)

if rmlUi then
    rmlUi:SetScale(uiScale)
end
World.FitCamera(camera, canvasW, canvasH)
hud:Layout(canvasW, canvasH, uiScale)
hud:SyncInventory()
hud:SyncGold()
audio:BgmStart()

-- 读档：金币/背包/装备档位/对联（档位读档会重推 REEL_BAR_RATIO 等全局数值）
local saved = Save.Load()
if saved then
    inv:LoadState({ gold = saved.gold, slots = saved.slots })
    shop:LoadState(saved.gear)
    shop:LoadCoupletState(saved.couplet)
    hud:SyncInventory()
    hud:SyncGold()
    couplet:Apply(shop:CurrentCouplet())
end

--- 金币、背包、装备或对联变了就落盘（调用点都在变更后的分支里）
local function SaveNow()
    Save.Save({
        gold = inv:Gold(),
        slotCount = Config.SLOT_COUNT,
        slots = inv:SaveState().slots,
        gear = shop:SaveState(),
        couplet = shop:CoupletSaveState(),
    })
end
if camera then
    SetViewport(0, scene, camera)
end

-- 等口时长、抽鱼、鱼重全靠随机；不播种的话每次 Play 都是同一串
math.randomseed(os.time and os.time() or 0)

local HINT_FAR = "点击地面走到水塘边"
local HINT_NEAR = "到了 · 朝水面滑动即可抛竿"
local HINT_WAIT = "等口… 叹号一亮就点屏"
local HINT_BITE = "上钩了！点屏开始拉杆"
local HINT_REEL = "点按让绿区上浮、松手下坠，节奏点按罩住鱼标"
local HINT_FULL = "背包满了（同种鱼叠一格），点顶部的格子看看收获"

--- 站定后的提示：只有真能下竿时才提抛竿，否则新人会对着院子乱滑
local function WalkHint()
    return Config.NearWater(player.x, player.y) and HINT_NEAR or HINT_FAR
end

hud:SetHint(WalkHint())

----------------------------------------------------------------------
-- 拉杆起止
----------------------------------------------------------------------
local fishIdx = nil   -- 这一竿正在拉的鱼

local function EndReel()
    hud:ShowReel(false)
    fishIdx = nil
    caster:End()
    player.locked = false
    player:SetPose("idle")
    hud:SetHint(WalkHint())
end

local function StartReel()
    fishIdx = Reel.RollFish()
    reel:Start(fishIdx)
    hud:ShowReel(true, fishIdx)
    caster:Hook()
    player:SetPose("reel")
    hud:SetHint(HINT_REEL)
end

local function OnCastFail()
    hud:Toast("这个方向够不着水面，走近水边再滑一次", 1.8)
    audio:Click()
end

----------------------------------------------------------------------
-- 指针手势路由
-- 一根手指/鼠标左键一轮：按下先认领（UI 命中→吞掉；咬钩→拉杆），
-- 抬起时按位移量分「点地面走」与「滑动抛竿」。
----------------------------------------------------------------------
local MOUSE_ID = -1
local ptr = nil   -- { id, mode = "ui"|"world"|"reel", x0, y0, x, y }

--- 当前按住的指针（画布像素）。触摸优先，没有触摸时用鼠标左键顶上（编辑器/PC 验证）。
local function SamplePointer()
    local n = input:GetNumTouches()
    for i = 0, n - 1 do
        local t = input:GetTouch(i)
        if t then
            return t.touchID, t.position.x, t.position.y
        end
    end
    if input:GetMouseButtonDown(MOUSEB.LEFT) then
        local m = input:GetMousePosition()
        return MOUSE_ID, m.x, m.y
    end
    return nil
end

local function FindPointer(id)
    local n = input:GetNumTouches()
    for i = 0, n - 1 do
        local t = input:GetTouch(i)
        if t and t.touchID == id then
            return t.position.x, t.position.y
        end
    end
    if id == MOUSE_ID then
        if input:GetMouseButtonDown(MOUSEB.LEFT) then
            local m = input:GetMousePosition()
            return m.x, m.y
        end
        return nil
    end
    return nil
end

local function OnWorldTap(x, y)
    if caster:IsActive() then
        -- 没咬钩时点屏＝收线（星露谷里空竿/不想等了的退出方式）
        hud:Toast("收线", 1.0)
        EndReel()
        return
    end
    local ix, iy = World.ScreenToImage(camera, canvasW, canvasH, x, y)
    if not player:SetGoal(ix, iy) then
        hud:Toast("这儿过不去", 1.2)
    end
end

local function OnWorldSwipe(x0, y0, x1, y1)
    if caster:IsActive() then
        return
    end
    local ax, ay = World.ScreenToImage(camera, canvasW, canvasH, x0, y0)
    local bx, by = World.ScreenToImage(camera, canvasW, canvasH, x1, y1)
    local dx, dy, power = Config.CastPower(ax, ay, bx, by)
    if not dx then
        return
    end
    if caster:Start(player, dx, dy, power) then
        hud:SetHint(HINT_WAIT)
    else
        OnCastFail()
    end
end

local function OnSlotTap(i)
    local rec = inv:Slot(i)
    if not rec then
        hud:Toast("空格子", 1.0)
        audio:Click()
        return
    end
    audio:Click()
    hud:ShowCard(i, rec)
end

local function PointerDown(x, y)
    local hit = hud:HitTest(x, y)
    if hit == "close" or hit == "card" then
        hud:HideCard()
        audio:Click()
        return "ui"
    elseif hit == "sell" then
        local fishIdx, count, gain = inv:Sell(hud:CardSlot())
        if fishIdx then
            hud:HideCard()
            hud:SyncInventory()
            hud:SyncGold()
            hud:Toast(string.format("卖出 %s %d 条 +%d 金币", Config.FISH[fishIdx].name, count, gain), 2.2)
            SaveNow()
        end
        audio:Click()
        return "ui"
    elseif hit == "reel" then
        reel:SetHeld(true)
        return "reel"
    elseif hit == "bag" then
        hud:ToggleBag()
        audio:Click()
        return "ui"
    elseif hit and hit:sub(1, 4) == "slot" then
        OnSlotTap(tonumber(hit:sub(5)) + 1)
        return "ui"
    elseif hit == "shopopen" then
        hud:ShowShop(true)
        audio:Click()
        return "ui"
    elseif hit == "shopclose" then
        hud:ShowShop(false)
        audio:Click()
        return "ui"
    elseif hit == "shop" then
        return "ui"
    elseif hit == "shopgear" or hit == "shopcouplet" then
        hud:SetShopTab(hit == "shopgear" and "gear" or "couplet")
        audio:Click()
        return "ui"
    elseif hit == "cpcustom" then
        hud:ShowCpCustom(true)
        audio:Click()
        return "ui"
    elseif hit == "cpclose" then
        hud:ShowCpCustom(false)
        audio:Click()
        return "ui"
    elseif hit == "cpclear" then
        hud:CpClear()
        audio:Click()
        return "ui"
    elseif hit == "cpok" then
        local right, left = hud:CpTexts()
        if right and left then
            shop:SetCustomCouplet(right, left)
            couplet:Apply(right, left)
            hud:ShowCpCustom(false)
            hud:RefreshCouplet()
            hud:Toast("对联换好了", 1.8)
            SaveNow()
        end
        audio:Click()
        return "ui"
    elseif hit and hit:sub(1, 6) == "cpslot" then
        hud:CpRemoveSlot(tonumber(hit:sub(7)))
        audio:Click()
        return "ui"
    elseif hit and hit:sub(1, 7) == "cpglyph" then
        hud:CpAppend(Config.COUPLET_GLYPH_CHARS[tonumber(hit:sub(8)) + 1])
        audio:Click()
        return "ui"
    elseif hit == "cp" then
        return "ui"
    elseif hit and hit:sub(1, 5) == "cpuse" then
        local p = Config.COUPLET_PRESETS[tonumber(hit:sub(6)) + 1]
        if p and not shop:IsCoupletCurrent(p.key) then
            local res = shop:OwnedPreset(p.key) and shop:UsePreset(p.key) or shop:TryBuyPreset(p.key)
            if res == "ok" then
                couplet:Apply(shop:CurrentCouplet())
                hud:RefreshCouplet()
                hud:SyncGold()
                hud:Toast(string.format("对联换好：%s", p.name), 1.8)
                SaveNow()
            elseif res == "gold" then
                hud:Toast("金币不足", 1.5)
            end
        end
        audio:Click()
        return "ui"
    elseif hit and hit:sub(1, 7) == "shopbuy" then
        local key = Config.GEAR_ORDER[tonumber(hit:sub(8)) + 1]
        local res = shop:TryBuy(key)
        if res == "ok" then
            hud:RefreshShop()
            hud:SyncGold()
            hud:Toast(string.format("%s升到 %d 档", Config.GEAR[key].name, shop:GearTier(key)), 2.0)
            SaveNow()
        elseif res == "gold" then
            hud:Toast("金币不足", 1.5)
        elseif res == "max" then
            hud:Toast("已经满级了", 1.5)
        end
        audio:Click()
        return "ui"
    end
    if caster:IsBiting() then
        StartReel()
        return "reel"
    end
    return "world"
end

local function UpdatePointer()
    if ptr then
        local x, y = FindPointer(ptr.id)
        if not x then
            -- 抬起：world 模式在这里才决定是走还是抛；reel 松手进自由落体
            if ptr.mode == "world" then
                powerBar:Hide()
                local dx, dy = ptr.x - ptr.x0, ptr.y - ptr.y0
                if math.sqrt(dx * dx + dy * dy) < Config.TAP_MAX_PX then
                    OnWorldTap(ptr.x, ptr.y)
                else
                    OnWorldSwipe(ptr.x0, ptr.y0, ptr.x, ptr.y)
                end
            elseif ptr.mode == "reel" and reel.active then
                reel:Release()
            end
            ptr = nil
            return
        end
        ptr.x, ptr.y = x, y
        if ptr.mode == "world" then
            -- 拖过点击阈值就开始显蓄力条，力度和出手用同一份算法算
            local dx, dy = x - ptr.x0, y - ptr.y0
            if math.sqrt(dx * dx + dy * dy) < Config.TAP_MAX_PX or caster:IsActive() then
                powerBar:Hide()
            else
                local ax, ay = World.ScreenToImage(camera, canvasW, canvasH, ptr.x0, ptr.y0)
                local bx, by = World.ScreenToImage(camera, canvasW, canvasH, x, y)
                local _, _, power = Config.CastPower(ax, ay, bx, by)
                if power then
                    powerBar:Show(player.x, player.y, power)
                else
                    powerBar:Hide()
                end
            end
        end
    else
        local id, x, y = SamplePointer()
        if id then
            local mode = PointerDown(x, y)
            ptr = { id = id, mode = mode, x0 = x, y0 = y, x = x, y = y }
        end
    end
end

----------------------------------------------------------------------
-- 帧循环
----------------------------------------------------------------------
local function Update(dt)
    local w, h = CanvasSize()
    if w ~= canvasW or h ~= canvasH then
        canvasW, canvasH = w, h
        uiScale = Config.ComputeUIScale(canvasW, canvasH)
        if rmlUi then
            rmlUi:SetScale(uiScale)
        end
        World.FitCamera(camera, canvasW, canvasH)
        hud:Layout(canvasW, canvasH, uiScale)
    end

    UpdatePointer()

    player:Update(dt)
    local ev = caster:Update(dt)
    if ev == "escaped" then
        audio:Fail()
        hud:Toast("手慢了，鱼跑了", 1.6)
        player.locked = false
        player:SetPose("idle")
    end

    -- 底部提示：咬钩 > 等口 > 拉杆 > 站定后的走位/下竿建议
    if caster:IsBiting() then
        hud:SetHint(HINT_BITE)
    elseif caster:IsActive() then
        hud:SetHint(HINT_WAIT)
    elseif reel.active or hud:IsCardOpen() then
        -- 拉杆中/HUD 自己会持续写提示，这里不抢
    elseif not player:IsMoving() then
        hud:SetHint(WalkHint())
    end

    if reel.active then
        local outcome = reel:Update(dt)
        hud:DrawReel(reel)
        if outcome == "win" then
            local idx = fishIdx
            local weight = Reel.RollWeight(idx)
            if inv:Add(idx, weight) then
                audio:Catch()
                hud:SyncInventory()
                hud:Toast(string.format("钓上 %s %.1f 斤", Config.FISH[idx].name, weight), 2.2)
                SaveNow()
                EndReel()
            else
                audio:Fail()
                hud:Toast(HINT_FULL, 2.4)
                EndReel()
            end
        elseif outcome == "lose" then
            audio:Fail()
            hud:Toast("脱钩了…", 1.6)
            EndReel()
        end
    end

    hud:Update(dt)
end

SubscribeToEvent("Update", function(data)
    Update(data.TimeStep)
end)

print(string.format("FishingGuy started: canvas=%.0fx%.0f uiScale=%.2f slots=%d",
    canvasW, canvasH, uiScale, Config.SLOT_COUNT))
