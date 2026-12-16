-- Scripts/game/Save.lua
--
-- 存档：一行一条的文本格式，够平、肉眼可读、坏行单独丢弃。
-- UserStorageRead/Write 是引擎绑定（Source/LuaScript/LuaResourceBindings.cpp）：
-- 抖音真机走 user://（宿主持久目录），桌面/编辑器回退 <文档>/FishingGuy/。
-- 值里不允许换行；对联文字写入前掐掉换行（见 Couplet）。

local Save = {}

local FILE = "FishingGuy/save.json"
local VERSION = 1

function Save.Serialize(state)
    local lines = { "v " .. VERSION }
    if state.gold then
        lines[#lines + 1] = "gold " .. state.gold
    end
    for key, tier in pairs(state.gear or {}) do
        lines[#lines + 1] = "gear " .. key .. " " .. tier
    end
    local cp = state.couplet
    if cp and cp.right and cp.left then
        lines[#lines + 1] = "cp " .. cp.right .. " " .. cp.left
        if type(cp.owned) == "table" and #cp.owned > 0 then
            lines[#lines + 1] = "cpown " .. table.concat(cp.owned, " ")
        end
    end
    for i = 1, state.slotCount or 0 do
        local s = state.slots and state.slots[i]
        if s then
            lines[#lines + 1] = string.format(
                "slot %d fish %d count %d max %.2f sum %.2f",
                i, s.fish, s.count, s.maxW, s.sumW)
        end
    end
    return table.concat(lines, "\n")
end

--- 解析存档文本；版本不符或空档返回 nil。字段级校验交给 Inventory/Shop 的 LoadState。
function Save.Parse(text)
    if type(text) ~= "string" or text == "" then
        return nil
    end
    local state = { gear = {}, slots = {} }
    local version
    for line in text:gmatch("[^\r\n]+") do
        local first = line:match("^(%S+)")
        if first == "v" then
            version = tonumber(line:match("^v%s+(%d+)"))
        elseif first == "gold" then
            local g = tonumber(line:match("^gold%s+(%-?%d+)"))
            if g and g >= 0 then
                state.gold = g
            end
        elseif first == "gear" then
            local key, tier = line:match("^gear%s+(%S+)%s+(%d+)")
            if key and tier then
                state.gear[key] = tonumber(tier)
            end
        elseif first == "cp" then
            local right, left = line:match("^cp%s+(%S+)%s+(%S+)")
            if right and left then
                state.couplet = state.couplet or {}
                state.couplet.right, state.couplet.left = right, left
            end
        elseif first == "cpown" then
            local keys = {}
            for k in line:gmatch("%S+") do
                if k ~= "cpown" then
                    keys[#keys + 1] = k
                end
            end
            state.couplet = state.couplet or {}
            state.couplet.owned = keys
        elseif first == "slot" then
            local i, fish, count, maxW, sumW = line:match(
                "^slot%s+(%d+)%s+fish%s+(%d+)%s+count%s+(%d+)%s+max%s+([%d%.]+)%s+sum%s+([%d%.]+)")
            if i then
                state.slots[tonumber(i)] = {
                    fish = tonumber(fish), count = tonumber(count),
                    maxW = tonumber(maxW), sumW = tonumber(sumW),
                }
            end
        end
    end
    if version ~= VERSION then
        return nil
    end
    return state
end

function Save.Save(state)
    return UserStorageWrite(FILE, Save.Serialize(state))
end

--- 返回 state 表或 nil（没档/读失败）
function Save.Load()
    return Save.Parse(UserStorageRead(FILE))
end

return Save
