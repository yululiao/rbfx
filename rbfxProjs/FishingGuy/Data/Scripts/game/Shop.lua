-- Scripts/game/Shop.lua
--
-- 渔具店：四类装备（鱼竿/鱼漂/鱼钩/鱼篓）各五档，卖鱼攒金币逐档购买。
-- 数值只由装备档位决定（用户 2026-12 定稿：不走钓鱼等级）。
-- 生效方式：购买后把当前档位写进 Config.REEL_BAR_RATIO / BITE_WINDOW /
-- CAST_MAX_DIST / SELL_BONUS，各玩法模块每竿读这些常量。

local Config = require("game.Config")

local Shop = {}
Shop.__index = Shop

function Shop.Build(inv)
    local self = setmetatable({}, Shop)
    self.inv = inv
    self.gear = {}
    for _, key in ipairs(Config.GEAR_ORDER) do
        self.gear[key] = 1
    end
    self:ApplyStats()
    -- 对联：当前文字 + 已拥有预设。默认那副（p0）永远拥有、免费换回。
    local p0 = Config.COUPLET_PRESETS[1]
    self.couplet = { right = p0.right, left = p0.left }
    self.cpOwned = { [p0.key] = true }
    return self
end

function Shop:GearTier(key)
    return self.gear[key] or 1
end

function Shop:GearMax(key)
    return #Config.GEAR[key].tiers
end

function Shop:ApplyStats()
    local rod = Config.GEAR.rod.tiers[self.gear.rod]
    local flt = Config.GEAR.float.tiers[self.gear.float]
    local hook = Config.GEAR.hook.tiers[self.gear.hook]
    local basket = Config.GEAR.basket.tiers[self.gear.basket]
    Config.CAST_MAX_DIST = Config.CAST_MAX_BASE + rod.cast
    Config.REEL_BAR_RATIO = flt.zone
    Config.BITE_WINDOW = hook.bite
    Config.SELL_BONUS = basket.sell
end

--- 买下一档。返回 "ok" / "gold" / "max" / "none"（未知装备）
function Shop:TryBuy(key)
    local gear = Config.GEAR[key]
    if not gear then
        return "none"
    end
    local tier = self.gear[key]
    if tier >= #gear.tiers then
        return "max"
    end
    local cost = gear.tiers[tier + 1].cost
    if not self.inv:Spend(cost) then
        return "gold"
    end
    self.gear[key] = tier + 1
    self:ApplyStats()
    return "ok"
end

--- 存档：四类装备档位
function Shop:SaveState()
    local gear = {}
    for _, key in ipairs(Config.GEAR_ORDER) do
        gear[key] = self.gear[key]
    end
    return gear
end

--- 读档：档位夹进 1..max，随后 ApplyStats 重推全部数值
function Shop:LoadState(gear)
    if type(gear) ~= "table" then
        return
    end
    for _, key in ipairs(Config.GEAR_ORDER) do
        local t = gear[key]
        if type(t) == "number" then
            self.gear[key] = math.max(1, math.min(#Config.GEAR[key].tiers, math.floor(t)))
        end
    end
    self:ApplyStats()
end

----------------------------------------------------------------------
-- 对联：预设购买/换用 + 定制。状态存 Shop（有 inv 可扣钱），
-- 渲染由 Couplet:Apply 做；两列文字与已拥有列表进存档。
----------------------------------------------------------------------
function Shop:FindPreset(key)
    for _, p in ipairs(Config.COUPLET_PRESETS) do
        if p.key == key then
            return p
        end
    end
    return nil
end

function Shop:CurrentCouplet()
    return self.couplet.right, self.couplet.left
end

function Shop:OwnedPreset(key)
    return self.cpOwned[key] == true
end

function Shop:IsCoupletCurrent(key)
    local p = self:FindPreset(key)
    return p ~= nil and self.couplet.right == p.right and self.couplet.left == p.left
end

--- 买预设。返回 "ok" / "gold" / "owned"（已拥有，走 UsePreset）/ "none"
function Shop:TryBuyPreset(key)
    local p = self:FindPreset(key)
    if not p then
        return "none"
    end
    if self.cpOwned[key] then
        return "owned"
    end
    if not self.inv:Spend(p.cost) then
        return "gold"
    end
    self.cpOwned[key] = true
    self.couplet = { right = p.right, left = p.left }
    return "ok"
end

--- 换用已拥有的预设（免费）。返回 "ok" / "none"
function Shop:UsePreset(key)
    local p = self:FindPreset(key)
    if not p or not self.cpOwned[key] then
        return "none"
    end
    self.couplet = { right = p.right, left = p.left }
    return "ok"
end

--- 定制联直接写入当前文字（调用方已保证两列可渲染）
function Shop:SetCustomCouplet(right, left)
    self.couplet = { right = right, left = left }
end

--- 存档：当前两列文字 + 已拥有预设 keys
function Shop:CoupletSaveState()
    local owned = {}
    for _, p in ipairs(Config.COUPLET_PRESETS) do
        if self.cpOwned[p.key] then
            owned[#owned + 1] = p.key
        end
    end
    return { right = self.couplet.right, left = self.couplet.left, owned = owned }
end

--- 读档：文字必须是「某预设」或「全字可渲染」才收；坏值保持现状
function Shop:LoadCoupletState(cp)
    if type(cp) ~= "table" then
        return
    end
    if type(cp.owned) == "table" then
        for _, k in ipairs(cp.owned) do
            if self:FindPreset(k) then
                self.cpOwned[k] = true
            end
        end
    end
    if Config.ValidCoupletTexts(cp.right, cp.left) then
        self.couplet = { right = cp.right, left = cp.left }
    end
end

return Shop
