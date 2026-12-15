-- Scripts/game/Reel.lua
-- 星露谷式拉杆：竖条里「玩家拖的绿色捕获区」与「自己乱窜的鱼标记」两套独立运动，
-- 鱼在区内涨进度、出区掉进度。这里只算归一化物理（0=条顶，1=条底），
-- 像素映射与渲染全在 Hud.lua，方便调手感不碰表现层。
--
-- 绿区物理（星露谷原版手感，用户 2026-12 定稿）：按住 = 向上加速（有限速），
-- 松手 = 重力下坠（有限速），撞上/下壁按 REEL_BOUNCE 回弹；位置与手指坐标无关，
-- 保持高度只能靠点按微调——难度本体。早先的拖拽定位、弹簧追手两版都已废弃（太简单）。

local Config = require("game.Config")

local Reel = {}
Reel.__index = Reel

function Reel.Build()
    local self = setmetatable({}, Reel)
    self.active = false
    self.held = true
    self.zoneV = 0.0
    return self
end

--- fish.power 越大：窜得越快、改向越勤、绿区跟随越沉
function Reel:Start(fishIdx)
    local fish = Config.FISH[fishIdx]
    if not fish then
        return false
    end
    self.fishIdx = fishIdx
    self.power = fish.power
    -- 每竿读一次：买装备改档后 Config.REEL_BAR_RATIO 会被 Shop 改写，绿区尺寸跟着变。
    self.half = Config.REEL_BAR_RATIO * 0.5
    -- 两者都从条底起手（和星露谷一致）：绿区夹在 [half, 1-half]，所以底部是 1-half。
    -- 鱼先静止 0.35 秒再开始乱窜，免得开局就甩出去看不清。
    self.zone = 1.0 - self.half
    self.zoneV = 0.0
    self.held = true
    self.fish = 1.0
    self.fishV = 0.0
    self.fishTargetV = 0.0
    self.fishAccT = 0.35
    self.progress = Config.REEL_START
    self.active = true
    return true
end

--- 按住/点按：绿区持续向上加速（main 在拉杆模式下每个触点按下时调用）
function Reel:SetHeld(on)
    self.held = on and true or false
end

--- 手指抬起：进入重力下坠
function Reel:Release()
    self.held = false
end

function Reel:ZoneRect()
    return self.zone - self.half, self.half * 2
end

function Reel:Fish01()
    return self.fish
end

function Reel:Progress()
    return self.progress
end

function Reel:Update(dt)
    if not self.active then
        return nil
    end

    -- 绿区：按住 = 向上加速，松手 = 重力下坠，都有速度上限；上下壁回弹。
    -- 星露谷式不对称：上升比下落慢，想停在鱼标上只能靠节奏点按。
    if self.held then
        self.zoneV = self.zoneV - Config.REEL_LIFT_ACCEL * dt
        if self.zoneV < -Config.REEL_LIFT_MAXV then
            self.zoneV = -Config.REEL_LIFT_MAXV
        end
    else
        self.zoneV = self.zoneV + Config.REEL_GRAVITY * dt
        if self.zoneV > Config.REEL_FALL_MAXV then
            self.zoneV = Config.REEL_FALL_MAXV
        end
    end
    self.zone = self.zone + self.zoneV * dt
    if self.zone < self.half then
        self.zone = self.half
        if self.zoneV < 0.0 then
            self.zoneV = -self.zoneV * Config.REEL_BOUNCE
        end
    elseif self.zone > 1.0 - self.half then
        self.zone = 1.0 - self.half
        if self.zoneV > 0.0 then
            self.zoneV = -self.zoneV * Config.REEL_BOUNCE
        end
    end

    -- 鱼：随机挑一个目标速度，按惯性逼近；power 越大的鱼速度带越宽、换向越频繁
    local speed = Config.FISH_SPEED_MIN + Config.FISH_SPEED_SPAN * self.power
    self.fishAccT = self.fishAccT - dt
    if self.fishAccT <= 0.0 then
        self.fishTargetV = (math.random() * 2.0 - 1.0) * speed
        self.fishAccT = Config.FISH_DART_HOLD - Config.FISH_DART_POWER * self.power + math.random() * 0.5
    end
    self.fishV = self.fishV + (self.fishTargetV - self.fishV) * math.min(1.0, dt * Config.FISH_INERTIA)
    -- 微重力：鱼自己往下沉，玩家必须一直抬着竿
    self.fish = self.fish + (self.fishV + Config.FISH_SINK * self.power) * dt
    if self.fish < 0.0 then
        -- 撞壁要连目标速度一起翻向：只反射当前速度的话，鱼在壁上被 0.35 衰减压成
        -- 亚像素抖动，只要下一次随机目标还朝壁外，整条鱼就粘在条底不动了。
        self.fish, self.fishV, self.fishTargetV = 0.0, speed * 0.6, speed * 0.5
        self.fishAccT = Config.FISH_DART_HOLD
    elseif self.fish > 1.0 then
        self.fish, self.fishV, self.fishTargetV = 1.0, -speed * 0.6, -speed * 0.5
        self.fishAccT = Config.FISH_DART_HOLD
    end

    local inside = math.abs(self.fish - self.zone) <= self.half
    if inside then
        self.progress = self.progress + Config.REEL_GAIN * dt
    else
        self.progress = self.progress - Config.REEL_LOSS * dt
    end

    if self.progress >= 1.0 then
        self.active = false
        return "win"
    elseif self.progress <= 0.0 then
        self.active = false
        return "lose"
    end
    return nil
end

--- 按权重抽一条鱼（权重之和不必为 1）
function Reel.RollFish()
    local total = 0.0
    for _, f in ipairs(Config.FISH) do
        total = total + f.weight
    end
    local r = math.random() * total
    for i, f in ipairs(Config.FISH) do
        r = r - f.weight
        if r <= 0.0 then
            return i
        end
    end
    return 1
end

--- 中钩后决定这条鱼的体重（进背包用）
function Reel.RollWeight(fishIdx)
    local f = Config.FISH[fishIdx]
    local w = f.minW + math.random() * (f.maxW - f.minW)
    return math.floor(w * 10 + 0.5) / 10
end

return Reel
