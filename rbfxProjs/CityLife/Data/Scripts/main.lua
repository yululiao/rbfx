-- Scripts/main.lua
--
-- CityLife 主角：原神式第三人称控制。
--   * 移动：左下虚拟摇杆（core/Joystick.lua，与 FireGame 同一套手感），方向相对相机，
--     人物平滑转向移动方向（不是锁死面向，摇杆往哪推人就往哪转身跑）；
--     轻推走路、推满跑步（速度随摇杆行程线性变化）。
--   * 视角：未被摇杆/跳跃键占用的指针在屏幕上拖拽即可环绕旋转（yaw/pitch），滚轮缩放距离。
--   * 跳跃：右下跳跃键（core/JumpButton.lua），桌面空格等效。
--   * 落地/挡墙/相机防穿墙：场景没有物理碰撞体，全部用 Octree 三角射线（探测时临时
--     屏蔽主角模型的 View Mask，避免射线打到自己）；没探到地面时兜底 y=0 平面。
--
-- 宿主约定（与 FishingGuy/FireGame 相同）：编辑器 GameView Play / LuaGamePlayer 都在
-- C++ 侧注入全局 `scene` 后执行本脚本；场景根节点挂 LuaGameScript 且
-- Script Path = Scripts/main.lua。require 以 Scripts/ 为基准，故写 core.Joystick。

local Joystick = require("core.Joystick")
local JumpButton = require("core.JumpButton")

local input = GetSubsystem("Input")
local rmlUi = GetSubsystem("RmlUI")

-- 可调参数
local CONFIG = {
    SPAWN = Vector3(136.0, 0.0, -63.0), -- 出生点
    WALK_SPEED = 2.0,                    -- 摇杆轻推（行程 50% 以内）的满速
    RUN_SPEED = 5.2,                     -- 摇杆推满的速度
    JUMP_SPEED = 8.0,
    GRAVITY = 22.0,
    TURN_RATE = 14.0,                    -- 人物转向平滑速率（越大转得越快）
    SNAP_UP = 0.35,                      -- 台阶自动上抬高度
    SNAP_DOWN = 0.55,                    -- 下坡/台阶自动贴地高度（更大就自然下落）
    RESPAWN_Y = -60.0,                   -- 掉出世界后回出生点
    MODEL_FLIP_YAW = 0.0,                -- 人物朝向反了（背对前进方向）就改成 180
    MODEL_SCALE = 1.0,                   -- 人物整体缩放
    CAM_DIST = 5.0,                      -- 相机距离
    CAM_DIST_MIN = 2.2,
    CAM_DIST_MAX = 14.0,
    CAM_ZOOM_STEP = 1.2,                 -- 滚轮一格的距离变化
    CAM_HEIGHT = 1.6,                    -- 相机环绕的目标点（人物头上）
    CAM_PITCH = 12.0,                    -- 初始俯角（正=向下看）
    CAM_PITCH_MIN = -80.0,
    CAM_PITCH_MAX = 75.0,
    CAM_SENS = 0.18,                     -- 拖拽转视角：度/画布像素
    CAM_FOLLOW_RATE = 0.0,               -- 顺跑时相机温和回正的速率（0=不自动跟随）
    CAM_LERP = 12.0,                     -- 相机位置跟随平滑速率
    CAM_OCCLUSION_PAD = 0.4,             -- 相机被墙挡住后离墙留的距离
    ANIM_RUN_SPEED = 4.0,                -- Run 动画自然速度对应的移动速度（调步伐快慢）
    ANIM_WALK_SPEED = 1.6,
}

local ANIM_DIR = "Models/hero/FBX/Characters_Sam.fbx.d/Models/Characters_Sam_CharacterArmature"
local ANIM = {
    idle = ANIM_DIR .. "Idle.ani",
    walk = ANIM_DIR .. "Walk.ani",
    run = ANIM_DIR .. "Run.ani",
    jump = ANIM_DIR .. "Jump.ani",
    jumpIdle = ANIM_DIR .. "Jump_Idle.ani",
}

----------------------------------------------------------------------
-- 相机：复用场景里的 MainCamera（正交俯瞰改回透视）
----------------------------------------------------------------------
local camNode = scene:GetChild("MainCamera", true)
if not camNode then
    camNode = scene:CreateChild("MainCamera")
    camNode:CreateComponent("Camera")
end
local camera = camNode:GetComponent("Camera")
camera:SetOrthographic(false)
camera:SetFov(50.0)
camera:SetNearClip(0.1)
SetViewport(0, scene, camera)

----------------------------------------------------------------------
-- 主角：出生点实例化 Sam 预制体（FireGame 同款做法：InstantiatePrefab 把 prefab
-- 根节点实例化成真实子树，AnimationController 建在与 AnimatedModel 同节点的
-- 实例根上；动画用 PlayExclusive 按资源名播）
----------------------------------------------------------------------
local octree = scene:GetComponent("Octree")

local heroNode = scene:GetChild("Player", true)
if not heroNode then
    heroNode = scene:CreateChild("Player")
end
heroNode:SetPosition(CONFIG.SPAWN)
heroNode:SetScale(CONFIG.MODEL_SCALE)

local modelNode = nil
local modelKids = heroNode:GetChildrenWithComponent("AnimatedModel", true)
if modelKids and modelKids[1] then
    modelNode = modelKids[1]          -- 重进 Play 时复用已有实例，避免叠一份
else
    local prefab = GetResource("PrefabResource", "Models/hero/Characters_Sam.prefab")
    if prefab then
        modelNode = heroNode:InstantiatePrefab(prefab, Vector3.ZERO, Quaternion.IDENTITY)
        if modelNode and CONFIG.MODEL_FLIP_YAW ~= 0.0 then
            modelNode:SetRotation(Quaternion(CONFIG.MODEL_FLIP_YAW, Vector3.UP) * modelNode:GetRotation())
        end
    else
        print("CityLife MARK prefab resource missing: Models/hero/Characters_Sam.prefab")
    end
end

local animCtrl = nil
if modelNode then
    animCtrl = modelNode:GetComponent("AnimationController")
    if not animCtrl then
        animCtrl = modelNode:CreateComponent("AnimationController")
    end
else
    print("CityLife MARK hero model instantiation failed (no modelNode)")
end

-- 动画资源路径启动时校验一次（PlayExclusive 按名字播，路径错了要能看见）
for _, path in pairs(ANIM) do
    if not GetResource("Animation", path) then
        print("CityLife MARK animation resource missing: " .. path)
    end
end

-- 射线检测时排除主角，保留子树检查作为兜底。
local heroModel = modelNode and modelNode:GetComponent("AnimatedModel")
local function IsSelfHit(hit)
    if not hit or not hit.drawable then
        return false
    end
    local node = hit.drawable:GetNode()
    while node do
        if node == heroNode then
            return true
        end
        node = node:GetParent()
    end
    return false
end

local function RaycastIgnoreSelf(ray, maxDist)
    -- 禁用节点会让模型退出八叉树，导致骨骼姿势停止更新。只在查询期间屏蔽模型。
    local mask
    if heroModel then
        mask = heroModel:GetAttribute("View Mask")
        heroModel:SetViewMask(0)
    end
    local hit = octree:RaycastSingle(ray, maxDist)
    if heroModel then
        -- View Mask 的反射属性是有符号 int，SetViewMask 接收 unsigned。
        heroModel:SetViewMask(mask % 0x100000000)
    end
    if hit and IsSelfHit(hit) then
        return nil
    end
    return hit
end

----------------------------------------------------------------------
-- HUD：摇杆环/帽 + 跳跃键（纯绘制，pointer-events:none；输入由 Lua 直读）
----------------------------------------------------------------------
local HUD = { stickTransform = "translate(0px, 0px)", jumpHeld = false }
local hudComp = scene:CreateComponent("LuaRmlUIComponent")
hudComp:SetHandlers({
    onInit = function(w)
        HUD.w = w
        w:BindReadonlyProperty("stickTransform", function() return HUD.stickTransform end)
        w:BindReadonlyProperty("jumpHeld", function() return HUD.jumpHeld end)
    end,
})
hudComp:SetResource("UI/PlayerHud.rml")

local function DirtyHud(name)
    if HUD.w then
        HUD.w:MarkDirty(name)
    end
end

-- dp 基础值与 PlayerHud.rml 同一套
local STICK_BASE = { inset = 40.0, size = 224.0, travel = 64.0, grab = 260.0 }
local JUMP_BASE = { right = 48.0, bottom = 64.0, size = 140.0, grab = 90.0 }
local STICK, JUMP = {}, {}

-- 画布尺寸必须问 RmlUI 要（编辑器 GameView 的 context 是那块 backbuffer）
local function CanvasSize()
    if rmlUi and rmlUi.GetCanvasSize then
        local size = rmlUi:GetCanvasSize()
        if size.x > 0 and size.y > 0 then
            return size.x, size.y
        end
    end
    local graphics = GetSubsystem("Graphics")
    if graphics and graphics:GetWidth() > 0 and graphics:GetHeight() > 0 then
        return graphics:GetWidth(), graphics:GetHeight()
    end
    return 0.0, 0.0
end

local canvasW, canvasH = CanvasSize()
local uiScale = math.max(0.6, math.min(1.6, math.min(canvasW, canvasH) / 900.0))
if rmlUi then
    rmlUi:SetScale(uiScale)
end

local joystick = nil
local jumpBtn = nil
local look = nil      -- { id, x, y } 视角拖拽指针

local function ApplyLayout(w, h)
    STICK.inset = STICK_BASE.inset * uiScale
    STICK.size = STICK_BASE.size * uiScale
    STICK.travel = STICK_BASE.travel * uiScale
    STICK.grab = STICK_BASE.grab * uiScale
    STICK.cx = STICK.inset + STICK.size * 0.5
    JUMP.right = JUMP_BASE.right * uiScale
    JUMP.bottom = JUMP_BASE.bottom * uiScale
    JUMP.size = JUMP_BASE.size * uiScale
    JUMP.grab = JUMP_BASE.grab * uiScale
    JUMP.cx = w - (JUMP.right + JUMP.size * 0.5)
    JUMP.cy = h - (JUMP.bottom + JUMP.size * 0.5)
end

local function BuildInput()
    ApplyLayout(canvasW, canvasH)
    joystick = Joystick:New({ cx = STICK.cx, cy = canvasH - STICK.cx, radius = STICK.travel, grab = STICK.grab })
    joystick:SetGrabRect(0.0, canvasH * 0.5, canvasW * 0.5, canvasH)
    jumpBtn = JumpButton:New({ cx = JUMP.cx, cy = JUMP.cy, grab = JUMP.grab })
end

BuildInput()

----------------------------------------------------------------------
-- 状态
----------------------------------------------------------------------
local camYaw = 0.0
local camPitch = CONFIG.CAM_PITCH
local camDist = CONFIG.CAM_DIST
local heroYaw = 0.0
local velX, velZ, vy = 0.0, 0.0, 0.0
local grounded = true
local cameraSnapped = false
local fallLogT = 0.0
local usedFallbackGround = false
local curAnim = nil     -- 当前播放的动画 key（状态跳变才换动画，FireGame 同款）

local atan2 = math.atan2 or math.atan

local function AngleDelta(from, to)
    local d = (to - from) % 360.0
    if d > 180.0 then
        d = d - 360.0
    end
    return d
end

----------------------------------------------------------------------
-- 视角：未被摇杆/跳跃键认领的指针拖拽旋转相机（触摸优先，鼠标左键兜底）
----------------------------------------------------------------------
local MOUSE_ID = -1
local function UpdateLook()
    local stickId = joystick:GetPointerId()
    local jumpId = jumpBtn:GetPointerId()
    local sample = nil
    local numTouches = input:GetNumTouches()
    for i = 0, numTouches - 1 do
        local touch = input:GetTouch(i)
        if touch then
            local id = touch.touchID
            if id ~= stickId and id ~= jumpId then
                if look and look.id == id then
                    sample = { id = id, x = touch.position.x, y = touch.position.y }
                elseif not look and not sample then
                    sample = { id = id, x = touch.position.x, y = touch.position.y }
                end
            end
        end
    end
    if not sample and input:GetMouseButtonDown(MOUSEB.LEFT)
        and stickId ~= MOUSE_ID and jumpId ~= MOUSE_ID then
        local m = input:GetMousePosition()
        sample = { id = MOUSE_ID, x = m.x, y = m.y }
    end

    if sample then
        if look and look.id == sample.id then
            camYaw = camYaw + (sample.x - look.x) * CONFIG.CAM_SENS
            camPitch = camPitch + (sample.y - look.y) * CONFIG.CAM_SENS
            camPitch = math.max(CONFIG.CAM_PITCH_MIN, math.min(CONFIG.CAM_PITCH_MAX, camPitch))
        end
        look = sample
    else
        look = nil
    end
end

----------------------------------------------------------------------
-- 帧循环
----------------------------------------------------------------------
local function Update(dt)
    -- 画布尺寸变化（编辑器拖 GameView）：重算 UI 缩放与控件圆心
    local w, h = CanvasSize()
    if w ~= canvasW or h ~= canvasH then
        canvasW, canvasH = w, h
        local scale = math.max(0.6, math.min(1.6, math.min(w, h) / 900.0))
        if scale ~= uiScale then
            uiScale = scale
            if rmlUi then
                rmlUi:SetScale(uiScale)
            end
        end
        ApplyLayout(w, h)
        joystick:SetCenter(STICK.cx, h - STICK.cx)
        joystick:SetRadius(STICK.travel, STICK.grab)
        joystick:SetGrabRect(0.0, h * 0.5, w * 0.5, h)
        jumpBtn:SetCenter(JUMP.cx, JUMP.cy)
    end

    -- 输入采样：跳跃键先挑（区域小），摇杆排掉它认领的指针
    jumpBtn:Update(input, joystick:GetPointerId())
    joystick:Update(input, jumpBtn:GetPointerId())
    UpdateLook()

    -- 滚轮缩放相机距离（桌面便利）
    local wheel = input:GetMouseMoveWheel()
    if wheel ~= 0 then
        camDist = math.max(CONFIG.CAM_DIST_MIN, math.min(CONFIG.CAM_DIST_MAX, camDist - wheel * CONFIG.CAM_ZOOM_STEP))
    end

    local stickX, stickY = joystick:GetVector()
    local tilt = math.sqrt(stickX * stickX + stickY * stickY)
    if tilt > 1.0 then
        tilt = 1.0
    end

    -- 起跳（上升沿）
    if jumpBtn:JustPressed() and grounded and vy <= 0.0 then
        vy = CONFIG.JUMP_SPEED
        grounded = false
    end

    -- 相机系移动方向 + 摇杆行程→速度（轻推走、推满跑）
    local targetX, targetZ = 0.0, 0.0
    local animState = "idle"
    if tilt > 0.0 then
        local yawQuat = Quaternion(camYaw, Vector3.UP)
        local fwd = yawQuat * Vector3.FORWARD
        local right = yawQuat * Vector3.RIGHT
        local mv = right * stickX + fwd * (-stickY)
        mv = mv:Normalized()
        local speed
        if tilt < 0.5 then
            speed = (tilt / 0.5) * CONFIG.WALK_SPEED
            animState = "walk"
        else
            speed = CONFIG.WALK_SPEED + ((tilt - 0.5) / 0.5) * (CONFIG.RUN_SPEED - CONFIG.WALK_SPEED)
            animState = "run"
        end
        targetX, targetZ = mv.x * speed, mv.z * speed

        -- 人物平滑转向移动方向（原神式：摇杆往哪推人往哪转身）
        local targetYaw = math.deg(atan2(mv.x, mv.z))
        heroYaw = heroYaw + AngleDelta(heroYaw, targetYaw) * math.min(1.0, dt * CONFIG.TURN_RATE)
        heroNode:SetRotation(Quaternion(heroYaw, Vector3.UP))

        -- 相机温和回正（原神式）：只在顺跑（人物背对镜头方向 ±90° 内）时慢慢把
        -- 视角跟到人物背后，迎着镜头跑不打扰；手动拖拽仍直接改 camYaw，叠加不冲突。
        if CONFIG.CAM_FOLLOW_RATE > 0.0 and math.abs(AngleDelta(camYaw, heroYaw)) < 90.0 then
            camYaw = camYaw + AngleDelta(camYaw, heroYaw) * math.min(1.0, dt * CONFIG.CAM_FOLLOW_RATE)
        end
    end

    -- 水平速度平滑（空中操控性降低）
    local accel = grounded and 12.0 or 3.0
    local k = 1.0 - math.exp(-dt * accel)
    velX = velX + (targetX - velX) * k
    velZ = velZ + (targetZ - velZ) * k

    local p = heroNode:GetPosition()
    local newX, newZ = p.x + velX * dt, p.z + velZ * dt

    -- 挡墙滑行：胸口高度沿速度方向探测，命中就把速度去掉法向分量（沿墙滑）
    local hSpeedSq = velX * velX + velZ * velZ
    if hSpeedSq > 0.01 then
        local hSpeed = math.sqrt(hSpeedSq)
        local dir = Vector3(velX / hSpeed, 0.0, velZ / hSpeed)
        local hit = RaycastIgnoreSelf(Ray(Vector3(newX, p.y + 0.9, newZ), dir), 0.6)
        if hit and math.abs(hit.normal.y) < 0.5 then
            local dot = dir:DotProduct(hit.normal)
            if dot < 0.0 then
                local slide = dir - hit.normal * dot
                if slide:LengthSquared() > 0.0001 then
                    slide = slide:Normalized()
                    velX, velZ = slide.x * hSpeed, slide.z * hSpeed
                    newX, newZ = p.x + velX * dt, p.z + velZ * dt
                end
            end
        end
    end

    -- 垂直：重力 + 射线贴地（没探到地面就兜底 y=0）
    vy = vy - CONFIG.GRAVITY * dt
    local newY = p.y + vy * dt
    local planeSpeed = math.sqrt(velX * velX + velZ * velZ)

    local hit = RaycastIgnoreSelf(Ray(Vector3(newX, newY + 1.9, newZ), Vector3.DOWN), 4.4)
    grounded = false
    local landed = false
    if hit then
        local dy = hit.position.y - newY
        local snapDown = CONFIG.SNAP_DOWN + math.max(0.0, -vy * dt)
        if vy <= 0.0 and dy <= CONFIG.SNAP_UP and dy >= -snapDown then
            newY = hit.position.y
            vy = 0.0
            grounded = true
            landed = true
        end
    end
    -- 兜底地面：射线没给出可落点（含误报）时落到 y=0 平面，保证绝不会穿世界下坠
    if not landed and vy <= 0.0 and newY <= 0.0 then
        newY = 0.0
        vy = 0.0
        grounded = true
        if not usedFallbackGround then
            usedFallbackGround = true
            if hit then
                print(string.format("CityLife MARK ground fallback: ray hit unusable %s at y=%.2f, landing at y=0",
                    hit.drawable and hit.drawable:GetTypeName() or "?", hit.position.y))
            else
                print("CityLife MARK ground fallback: no ray hit, landing at y=0")
            end
        end
    end

    -- 诊断：长时间悬空时每秒打印地面射线命中的是什么
    if not grounded then
        fallLogT = fallLogT + dt
        if fallLogT >= 1.0 then
            fallLogT = 0.0
            if hit then
                local n = hit.drawable and hit.drawable:GetNode()
                local typeName = hit.drawable and hit.drawable:GetTypeName() or "?"
                print(string.format("CityLife MARK airborne: hit %s on '%s' at y=%.2f (char y=%.2f)",
                    typeName, n and n:GetName() or "?", hit.position.y, newY))
            else
                print(string.format("CityLife MARK airborne: no ground hit (char y=%.2f)", newY))
            end
        end
    else
        fallLogT = 0.0
    end

    -- 掉出世界回出生点
    if newY < CONFIG.RESPAWN_Y then
        newX, newY, newZ = CONFIG.SPAWN.x, CONFIG.SPAWN.y, CONFIG.SPAWN.z
        velX, velZ, vy = 0.0, 0.0, 0.0
        grounded = true
        cameraSnapped = false
    end

    heroNode:SetPosition(Vector3(newX, newY, newZ))

    -- 相机：环绕人物头顶目标点，射线防穿墙
    local target = Vector3(newX, newY + CONFIG.CAM_HEIGHT, newZ)
    local dirQuat = Quaternion(camYaw, Vector3.UP) * Quaternion(camPitch, Vector3.RIGHT)
    local back = dirQuat * Vector3.BACK
    local dist = camDist
    local occ = RaycastIgnoreSelf(Ray(target, back), camDist + CONFIG.CAM_OCCLUSION_PAD)
    if occ then
        dist = math.max(CONFIG.CAM_DIST_MIN, occ.distance - CONFIG.CAM_OCCLUSION_PAD)
    end
    local desired = target + back * dist
    if not cameraSnapped then
        camNode:SetWorldPosition(desired)
        cameraSnapped = true
    else
        local lerpK = 1.0 - math.exp(-dt * CONFIG.CAM_LERP)
        camNode:SetWorldPosition(camNode:GetWorldPosition():Lerp(desired, lerpK))
    end
    camNode:SetWorldRotation(dirQuat)

    -- 动画状态机：状态跳变才 PlayExclusive（同层其余动画自动淡出），平时不动。
    -- 动画只归这一个出口管，按资源名播放。
    if animCtrl then
        local want, looped
        if not grounded then
            if vy > 1.0 then
                want, looped = "jump", false
            else
                want, looped = "jumpIdle", true
            end
        elseif planeSpeed > 0.1 then
            if animState == "run" then
                want, looped = "run", true
            else
                want, looped = "walk", true
            end
        else
            want, looped = "idle", true
        end
        if want ~= curAnim then
            curAnim = want
            animCtrl:PlayExclusive(ANIM[want], 0, looped, 0.15)
        end
        -- 步频跟实际速度（步伐与位移对得上，不走太快/太慢）
        if want == "run" then
            animCtrl:SetSpeed(ANIM.run, planeSpeed / CONFIG.ANIM_RUN_SPEED)
        elseif want == "walk" then
            animCtrl:SetSpeed(ANIM.walk, planeSpeed / CONFIG.ANIM_WALK_SPEED)
        end
    end

    -- HUD 回写：帽位置 + 跳跃键高亮
    local transform = string.format("translate(%.3fpx, %.3fpx)", stickX * STICK.travel, stickY * STICK.travel)
    if HUD.stickTransform ~= transform then
        HUD.stickTransform = transform
        DirtyHud("stickTransform")
    end
    local jumpHeld = jumpBtn:IsHeld()
    if HUD.jumpHeld ~= jumpHeld then
        HUD.jumpHeld = jumpHeld
        DirtyHud("jumpHeld")
    end
end

SubscribeToEvent("Update", function(data)
    Update(data.TimeStep)
end)

print(string.format("CityLife player started: spawn=(%.1f, %.1f, %.1f) camera=%s",
    CONFIG.SPAWN.x, CONFIG.SPAWN.y, CONFIG.SPAWN.z, camNode:GetName()))
