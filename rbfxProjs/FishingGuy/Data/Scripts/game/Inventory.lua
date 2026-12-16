-- Scripts/game/Inventory.lua
-- 背包：固定 6 格，同种鱼叠一格（记数量、总重、最大体重），整格卖出换金币。

local Config = require("game.Config")

local Inventory = {}
Inventory.__index = Inventory

function Inventory.Build()
    local self = setmetatable({}, Inventory)
    -- 不预填 nil：表里根本没这个下标时 ipairs 会在第一个洞就停
    self.slots = {}
    self.gold = 0
    return self
end

function Inventory:Find(fishIndex)
    for i = 1, Config.SLOT_COUNT do
        local s = self.slots[i]
        if s and s.fish == fishIndex then
            return i
        end
    end
    return nil
end

function Inventory:FreeSlot()
    for i = 1, Config.SLOT_COUNT do
        if not self.slots[i] then
            return i
        end
    end
    return nil
end

--- 收一条鱼；成功返回 true，没格子返回 false
function Inventory:Add(fishIndex, weight)
    local i = self:Find(fishIndex)
    if not i then
        i = self:FreeSlot()
        if not i then
            return false
        end
        self.slots[i] = { fish = fishIndex, count = 0, maxW = weight, sumW = 0.0 }
    end
    local s = self.slots[i]
    s.count = s.count + 1
    s.maxW = math.max(s.maxW, weight)
    s.sumW = s.sumW + weight
    return true
end

function Inventory:Slot(i)
    return self.slots[i]
end

--- 这一格卖掉的报价：返回 fishIndex, count, gain（总重 × 斤价 × 倍率，四舍五入到整金币）
function Inventory:Quote(i)
    local s = self.slots[i]
    if not s then
        return nil
    end
    local gain = math.floor(s.sumW * Config.FISH[s.fish].price * Config.SELL_BONUS + 0.5)
    return s.fish, s.count, gain
end

--- 整格卖出：清空该格、金币入账；返回 fishIndex, count, gain，空格返回 nil
function Inventory:Sell(i)
    local fishIndex, count, gain = self:Quote(i)
    if not fishIndex then
        return nil
    end
    self.slots[i] = nil
    self.gold = self.gold + gain
    return fishIndex, count, gain
end

function Inventory:Gold()
    return self.gold
end

--- 花金币；不够不扣返回 false
function Inventory:Spend(n)
    if self.gold < n then
        return false
    end
    self.gold = self.gold - n
    return true
end

--- 存档：金币与六格内容（鱼种、数量、最大重、总重）
function Inventory:SaveState()
    local slots = {}
    for i = 1, Config.SLOT_COUNT do
        local s = self.slots[i]
        if s then
            slots[i] = { fish = s.fish, count = s.count, maxW = s.maxW, sumW = s.sumW }
        end
    end
    return { gold = self.gold, slots = slots }
end

--- 读档：逐项校验，坏值整条丢弃（存档被改坏也不崩）
function Inventory:LoadState(t)
    if not t then
        return
    end
    if type(t.gold) == "number" and t.gold >= 0 then
        self.gold = math.floor(t.gold + 0.5)
    end
    if type(t.slots) ~= "table" then
        return
    end
    for i = 1, Config.SLOT_COUNT do
        local s = t.slots[i]
        if s and type(s.fish) == "number" and Config.FISH[s.fish]
            and type(s.count) == "number" and s.count > 0
            and type(s.maxW) == "number" and type(s.sumW) == "number" then
            self.slots[i] = { fish = s.fish, count = s.count, maxW = s.maxW, sumW = s.sumW }
        else
            self.slots[i] = nil
        end
    end
end

return Inventory
