--
-- core/JumpButton.lua —— 跳跃键输入节点（仿 FireGame 的 core/FireButton：纯 Lua 判定）
--
-- 视觉在 Data/UI/PlayerHud.rml 的 #jump_ring（pointer-events:none 的纯绘制件），
-- 输入由本模块直接读 Input：触摸优先，桌面/编辑器 Play 用鼠标左键顶上，
-- 另外桌面可用空格键。RmlUi 的 mouseup 派发给"抬起那一刻指针下的元素"，
-- 手指滑出圆外再抬起会收不到，所以不走 RML 事件。
--

---@class JumpButton 圆形判定区的跳跃键
local JumpButton = {}
JumpButton.__index = JumpButton

local MOUSE_ID = -1

--- 构造。cx/cy/grab 均为画布像素。
---@param config? { cx?: number, cy?: number, grab?: number }
---@return self
function JumpButton:New(config)
    config = config or {}
    local self = setmetatable({}, JumpButton)
    self.cx_ = config.cx or 0.0
    self.cy_ = config.cy or 0.0
    self.grab_ = config.grab or 90.0
    self.ptrId_ = nil
    self.held_ = false
    self.justPressed_ = false
    return self
end

function JumpButton:SetCenter(cx, cy)
    self.cx_ = cx
    self.cy_ = cy
end

function JumpButton:InArea(x, y)
    local ox = x - self.cx_
    local oy = y - self.cy_
    return math.sqrt(ox * ox + oy * oy) <= self.grab_
end

--- 每帧采样。excludeId 是摇杆已锁定的指针，不抢。
---@param input Input
---@param excludeId number|nil
function JumpButton:Update(input, excludeId)
    local held = false
    local numTouches = input:GetNumTouches()
    for i = 0, numTouches - 1 do
        local touch = input:GetTouch(i)
        if touch then
            local x = touch.position.x
            local y = touch.position.y
            if touch.touchID == self.ptrId_ then
                held = true
            elseif touch.touchID ~= excludeId and not held and self:InArea(x, y) then
                self.ptrId_ = touch.touchID
                held = true
            end
        end
    end

    if not held then
        local MOUSEB_LEFT = MOUSEB and MOUSEB.LEFT or 0
        if input:GetMouseButtonDown(MOUSEB_LEFT) then
            local mouse = input:GetMousePosition()
            if self.ptrId_ == MOUSE_ID then
                held = true
            elseif self.ptrId_ == nil and excludeId ~= MOUSE_ID and self:InArea(mouse.x, mouse.y) then
                self.ptrId_ = MOUSE_ID
                held = true
            end
        end
    end

    if not held then
        self.ptrId_ = nil
    end

    -- 空格是桌面的等效按键（与触摸/鼠标按下取"或"）
    if input:GetKeyDown(KEY.SPACE) then
        held = true
    end

    self.justPressed_ = held and not self.held_
    self.held_ = held
end

function JumpButton:IsHeld()
    return self.held_
end

--- 强制释放指针并复位状态（大地图打开冻结输入用）。
function JumpButton:Release()
    self.ptrId_ = nil
    self.held_ = false
    self.justPressed_ = false
end

--- 本帧是否刚按下（上升沿）。
function JumpButton:JustPressed()
    return self.justPressed_
end

function JumpButton:GetPointerId()
    return self.ptrId_
end

return JumpButton
