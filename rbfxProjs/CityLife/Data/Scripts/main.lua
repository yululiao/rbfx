-- Scripts/main.lua
--
-- CityLife 主角：原神式第三人称控制。
--   * 移动：左下虚拟摇杆（core/Joystick.lua，与 FireGame 同一套手感），方向相对相机，
--     人物平滑转向移动方向（不是锁死面向，摇杆往哪推人就往哪转身跑）；
--     轻推走路、推满跑步（速度随摇杆行程线性变化）。
--   * 视角：未被摇杆/跳跃键占用的指针在屏幕上拖拽即可环绕旋转（yaw/pitch），滚轮缩放距离。
--   * 跳跃：右下跳跃键（core/JumpButton.lua），桌面空格等效。
--   * 小地图：右上角城市俯视图（UI/CityMap.png，真实渲染图，由编辑器侧
--     插件 EditorScripts/CityMapBake.lua 离线烘焙，与游戏运行无关）的局部窗口，
--     以玩家为中心（CONFIG.MM_SPAN 世界单位），黄点固定中心、地图跟人滑动；
--     点小地图开全屏大地图（可拖动平移、双指捏合/滚轮缩放），面板内轻点或
--     面板外新按压关闭，开图时不转视角。
--   * 自动导航：大地图里右键选点弹“导航到此处”按钮，点了就用 Detour
--     NavigationMesh（场景几何离线建网，海面没几何天然不可走）寻路，主角沿
--     路点自动跑到目标；推摇杆/起跳立即取消。目标点在两张地图上都画红点。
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

-- 中文字体（FireGame 同款）：Data/Fonts/NotoSansSC-Regular.otf 是 FULL 字体的
-- 子集（原件在 _font_backup/），fallback=true 同时作为缺字兜底字体。
-- 必须在 HUD 文档加载（SetResource）之前加载。
if rmlUi and not rmlUi:LoadFont("Fonts/NotoSansSC-Regular.otf", true) then
    print("CityLife MARK font load FAILED: Fonts/NotoSansSC-Regular.otf")
end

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
    -- 城市地图（UI/CityMap.png 俯视图）覆盖的世界范围：必须是正方形，与
    -- EditorScripts/CityMapBake.lua 同步。玩家标记与手势都按这个范围换算。
    -- 当前值 = 手工裁掉边缘水色后的 900×900 图的真实覆盖（烘焙相机以 bounds
    -- 中心 (75,15) 为中心、覆盖 1375 单位的 2048 全图上 (574,574)-(1474,1474)
    -- 像素区域，1375/2048 世界单位/像素反推，已与出生点局部烘焙模板匹配验证）
    MAP_BOUNDS = { left = -227.13, right = 377.12, topZ = 317.13, bottomZ = -287.12 },
    MM_SPAN = 300.0,                     -- 小地图局部窗口显示的世界范围（越小越放大）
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
-- HUD：摇杆环/帽 + 跳跃键 + 小地图/大地图（纯绘制，pointer-events:none；输入由 Lua 直读）
----------------------------------------------------------------------
local HUD = {
    stickTransform = "translate(0px, 0px)",
    jumpHeld = false,
    mapReady = false,
    mapOpen = false,
    mapImgRml = "",                    -- 大地图全图 <img>，贴图就绪后注入
    mmImgRml = "",                      -- 小地图局部窗口 <img>（尺寸/位置由 data-style 回写）
    mmSize = "140px",                   -- 小地图 img 布局边长（px）
    mmLeft = "0px",                     -- 小地图 img 相对面板左上角的位置（px）
    mmTop = "0px",
    bigMark = "translate(-100px, -100px)",     -- 大地图玩家标记，藏在画面外直到图就绪
    bmW = "",                            -- 大地图面板边长（px），随画布尺寸变
    bmH = "",
    bmView = "translate(0px, 0px) scale(1)",   -- 大地图内容平移/缩放
    navPopup = false,                    -- 大地图右键弹出的“导航到此处”按钮
    navLeft = "0px",                     -- 按钮位置（画布 px）
    navTop = "0px",
    navTarget = false,                   -- 是否显示导航目标红点（小/大地图）
    mmTgtLeft = "-100px",                -- 小地图目标红点位置（面板局部 px）
    mmTgtTop = "-100px",
    bmTgt = "translate(-100px, -100px)", -- 大地图目标红点位置（bm_view 内容 px）
}
local hudComp = scene:CreateComponent("LuaRmlUIComponent")
local OnNavGo   -- 前置声明：“导航到此处”按钮的 data-event-click 处理（导航段赋值）
hudComp:SetHandlers({
    onInit = function(w)
        HUD.w = w
        w:BindReadonlyProperty("stickTransform", function() return HUD.stickTransform end)
        w:BindReadonlyProperty("jumpHeld", function() return HUD.jumpHeld end)
        w:BindReadonlyProperty("mapReady", function() return HUD.mapReady end)
        w:BindReadonlyProperty("mapOpen", function() return HUD.mapOpen end)
        w:BindReadonlyProperty("mapImgRml", function() return HUD.mapImgRml end)
        w:BindReadonlyProperty("mmImgRml", function() return HUD.mmImgRml end)
        w:BindReadonlyProperty("mmSize", function() return HUD.mmSize end)
        w:BindReadonlyProperty("mmLeft", function() return HUD.mmLeft end)
        w:BindReadonlyProperty("mmTop", function() return HUD.mmTop end)
        w:BindReadonlyProperty("bigMark", function() return HUD.bigMark end)
        w:BindReadonlyProperty("bmW", function() return HUD.bmW end)
        w:BindReadonlyProperty("bmH", function() return HUD.bmH end)
        w:BindReadonlyProperty("bmView", function() return HUD.bmView end)
        w:BindReadonlyProperty("navPopup", function() return HUD.navPopup end)
        w:BindReadonlyProperty("navLeft", function() return HUD.navLeft end)
        w:BindReadonlyProperty("navTop", function() return HUD.navTop end)
        w:BindReadonlyProperty("navTarget", function() return HUD.navTarget end)
        w:BindReadonlyProperty("mmTgtLeft", function() return HUD.mmTgtLeft end)
        w:BindReadonlyProperty("mmTgtTop", function() return HUD.mmTgtTop end)
        w:BindReadonlyProperty("bmTgt", function() return HUD.bmTgt end)
        -- 大地图右键弹出的“导航到此处”按钮（#nav_popup 是唯一 pointer-events:auto
        -- 的元素，命中判定由 RmlUi 做，不依赖 Lua 里的矩形换算）
        w:BindEvent("navGo", function()
            if OnNavGo then
                OnNavGo()
            end
        end)
    end,
})
hudComp:SetResource("UI/PlayerHud.rml")

local function DirtyHud(name)
    if HUD.w then
        HUD.w:MarkDirty(name)
    end
end

----------------------------------------------------------------------
-- 城市俯视图：Data/UI/CityMap.png，由编辑器侧插件 EditorScripts/CityMapBake.lua
-- 离线烘焙（项目打开时自动跑，与游戏运行无关）。这里只负责显示：贴图在就
-- 注入 <img>，不在就提示。
----------------------------------------------------------------------
-- img 的 src 相对 RML 文档目录（PlayerHud.rml 在 UI/ 下）解析，所以只写文件名。
-- 小地图的 img 不走 transform 缩放而是布局尺寸：渲染后端会把带 scale 的元素
-- 的 scissor 裁剪矩形一起放大（RmlRenderer TransformScissorRect），图会铺满全屏
local MAP_IMG_RML = '<img src="CityMap.png"/>'
local MM_IMG_RML = '<img src="CityMap.png" data-style-width="mmSize"' ..
    ' data-style-height="mmSize" data-style-left="mmLeft" data-style-top="mmTop"/>'
if GetResource("Texture2D", "UI/CityMap.png") then
    HUD.mapReady = true
    HUD.mapImgRml = MAP_IMG_RML
    HUD.mmImgRml = MM_IMG_RML
    -- 文档已随 SetResource 加载、onInit 已绑定初始值，之后改值必须 MarkDirty
    -- 才会触发 data-if / data-rml 重算，否则小地图永不出现
    DirtyHud("mapReady")
    DirtyHud("mapImgRml")
    DirtyHud("mmImgRml")
else
    print("CityLife city map texture missing: Data/UI/CityMap.png " ..
        "（由 EditorScripts/CityMapBake.lua 烘焙生成）")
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

-- 大地图面板边长（画布像素）：占画布短边 85%，变化时经 data-style 灌给 #bm_panel
local BM_PANEL_PX = 0
local function UpdateBmPanelSize()
    local p = math.floor(math.min(canvasW, canvasH) * 0.85 + 0.5)
    if p < 240 then
        p = 240
    end
    if p ~= BM_PANEL_PX then
        BM_PANEL_PX = p
        local s = string.format("%dpx", p)
        if HUD.bmW ~= s then
            HUD.bmW = s
            DirtyHud("bmW")
        end
        if HUD.bmH ~= s then
            HUD.bmH = s
            DirtyHud("bmH")
        end
    end
end
UpdateBmPanelSize()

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
-- 地图：点小地图开大地图。大地图可拖动平移、双指捏合/滚轮缩放
-- （适配倍率的 0.35~10 倍），面板内轻点或面板外新按压关闭。
-- 判定同摇杆/跳跃：直读 Input；开图期间视角拖拽停用。
----------------------------------------------------------------------
-- dp 基础值与 PlayerHud.rml 的 #minimap / #bm_panel 同一套
local MM_BASE = { right = 24.0, top = 24.0, size = 140.0 }
local BM_BASE = { size = 440.0, mark = 20.0 }   -- 大地图内容基准边长（dp），实际显示由 bmView 缩放
local MOUSE_ID = -1

local mapView = { s = 1.0, tx = 0.0, ty = 0.0 }  -- #bm_view 的缩放/平移（面板局部 px）
local mapPtrs = {}       -- 参与大地图手势的指针 id -> { x, y, sx, sy, moved }
local mapPinching = false
local HideNavPopup       -- 前置声明：CloseBigMap 在导航段之前定义

local prevTouchIds = {}
local prevMouseLeft = false

local function MapToggleRectHit(x, y)
    local s = MM_BASE.size * uiScale
    local r = MM_BASE.right * uiScale
    local t = MM_BASE.top * uiScale
    return x >= canvasW - r - s and x <= canvasW - r and y >= t and y <= t + s
end

----------------------------------------------------------------------
-- 自动导航：大地图右键选点 → Detour NavigationMesh 寻路 → 主角沿路点自动跑
----------------------------------------------------------------------
local function MapContentSpan()
    return BM_BASE.size * uiScale
end

local NAV_POPUP = { w = 96.0, h = 32.0, off = 14.0 }  -- 按钮尺寸/偏移（dp 基准，与 rml 同步）
local navPopupDest = nil    -- 右键选中的世界目标 { x, z }
local navMesh = nil         -- 懒建的 NavigationMesh
local nav = { active = false, dest = nil, path = {}, wp = 1 }

-- 面板局部坐标 → 内容坐标 → 图内比例 → 世界坐标（bigMark 的逆变换）；
-- 点不在面板或不在图内容范围内返回 nil
local function BigMapPointToWorld(x, y)
    local ox = (canvasW - BM_PANEL_PX) * 0.5
    local oy = (canvasH - BM_PANEL_PX) * 0.5
    local lx, ly = x - ox, y - oy
    if lx < 0.0 or ly < 0.0 or lx > BM_PANEL_PX or ly > BM_PANEL_PX then
        return nil
    end
    local cx = (lx - mapView.tx) / mapView.s
    local cy = (ly - mapView.ty) / mapView.s
    local bSize = MapContentSpan()
    if cx < 0.0 or cy < 0.0 or cx > bSize or cy > bSize then
        return nil
    end
    local b = CONFIG.MAP_BOUNDS
    local span = math.max(b.right - b.left, b.topZ - b.bottomZ)
    local wx = (b.left + b.right) * 0.5 + (cx / bSize - 0.5) * span
    local wz = (b.topZ + b.bottomZ) * 0.5 + (0.5 - cy / bSize) * span
    return wx, wz
end

-- 世界点 → 大地图屏幕坐标（BigMapPointToWorld 的正变换；bmView 变换顺序
-- 是 translate(tx,ty) scale(s)，屏幕 = 内容比例 × bSize × s + t + 面板原点）
local function WorldToBigMapPoint(wx, wz)
    local b = CONFIG.MAP_BOUNDS
    local span = math.max(b.right - b.left, b.topZ - b.bottomZ)
    local fx = 0.5 + (wx - (b.left + b.right) * 0.5) / span
    local fz = 0.5 - (wz - (b.topZ + b.bottomZ) * 0.5) / span
    local bSize = MapContentSpan()
    local ox = (canvasW - BM_PANEL_PX) * 0.5
    local oy = (canvasH - BM_PANEL_PX) * 0.5
    return ox + mapView.tx + fx * bSize * mapView.s,
        oy + mapView.ty + fz * bSize * mapView.s
end

-- 把弹窗放到目标点（世界）旁：随地图平移/缩放每帧跟着走，夹在面板内
local function PositionNavPopup(x, y)
    local w = NAV_POPUP.w * uiScale
    local h = NAV_POPUP.h * uiScale
    local ox = (canvasW - BM_PANEL_PX) * 0.5
    local oy = (canvasH - BM_PANEL_PX) * 0.5
    local px = math.max(ox, math.min(ox + BM_PANEL_PX - w, x + NAV_POPUP.off * uiScale))
    local py = math.max(oy, math.min(oy + BM_PANEL_PX - h, y + NAV_POPUP.off * uiScale))
    local ml = string.format("%.2fpx", px)
    local mt = string.format("%.2fpx", py)
    if HUD.navLeft ~= ml or HUD.navTop ~= mt then
        HUD.navLeft, HUD.navTop = ml, mt
        DirtyHud("navLeft")
        DirtyHud("navTop")
    end
end

local function ShowNavPopup(x, y, wx, wz)
    navPopupDest = { x = wx, z = wz }
    if not HUD.navPopup then
        HUD.navPopup = true
        DirtyHud("navPopup")
    end
    PositionNavPopup(x, y)
end
HideNavPopup = function()
    navPopupDest = nil
    if HUD.navPopup then
        HUD.navPopup = false
        DirtyHud("navPopup")
    end
end

-- 懒建导航网格：场景几何体素化成 Detour 网格（海面没几何，天然不可走）。
-- 全城一次性建好，首次导航时可能卡几秒。
-- rbfx 的 NavigationMesh 只从 Navigable 组件收几何（没有全场景兜底），
-- 所以场景根上要补一个 recursive 的 Navigable 把整个城市圈进来。
local function EnsureNavMesh()
    if navMesh then
        return navMesh
    end
    if not scene:GetComponent("Navigable") then
        scene:CreateComponent("Navigable")
    end
    local t0 = os.clock()
    navMesh = scene:GetComponent("NavigationMesh") or scene:CreateComponent("NavigationMesh")
    navMesh:SetTileSize(128)
    navMesh:SetCellSize(0.25)
    navMesh:SetCellHeight(0.2)
    navMesh:SetAgentHeight(1.9)      -- 主角身高（头底要留出头顶空间）
    navMesh:SetAgentRadius(0.45)     -- 主角半径：树干/灯柱这类细障碍被腐蚀掉
    navMesh:SetAgentMaxClimb(0.75)   -- 允许的路缘/台阶高度（SNAP_UP 的放宽版）
    navMesh:SetAgentMaxSlope(55.0)   -- 允许的坡度：桥面/坡道可走
    if not navMesh:Rebuild() then
        print("CityLife MARK navmesh rebuild failed")
        navMesh = nil
        return nil
    end
    print(string.format("CityLife navmesh built in %.2fs", os.clock() - t0))
    return navMesh
end

local function StartNavigation(wx, wz)
    local mesh = EnsureNavMesh()
    if not mesh then
        return
    end
    local p = heroNode:GetPosition()
    local start = mesh:FindNearestPoint(p, Vector3(2.0, 4.0, 2.0))
    local goal = mesh:FindNearestPoint(Vector3(wx, p.y, wz), Vector3(8.0, 12.0, 8.0))
    local path = mesh:FindPath(start, goal)
    if #path == 0 then
        print(string.format("CityLife MARK no nav path to (%.1f, %.1f)（不可达点，如水面/楼顶）", wx, wz))
        return
    end
    nav.active = true
    nav.path = path
    nav.wp = 1
    nav.dest = Vector3(goal.x, goal.y, goal.z)
    if not HUD.navTarget then
        HUD.navTarget = true
        DirtyHud("navTarget")
    end
    print(string.format("CityLife 导航开始：(%.1f, %.1f) → (%.1f, %.1f)，%d 个路点",
        p.x, p.z, goal.x, goal.z, #path))
end

local function StopNavigation(msg)
    if not nav.active then
        return
    end
    nav.active = false
    nav.dest = nil
    nav.path = {}
    nav.wp = 1
    if HUD.navTarget then
        HUD.navTarget = false
        DirtyHud("navTarget")
    end
    print("CityLife " .. msg)
end

local function CloseBigMap()
    HUD.mapOpen = false
    mapPtrs = {}
    mapPinching = false
    HideNavPopup()
    DirtyHud("mapOpen")
end

-- “导航到此处”按钮（#nav_popup，data-event-click="navGo"，RmlUi 原生命中）
OnNavGo = function()
    local dest = navPopupDest
    if not dest then
        return
    end
    HideNavPopup()
    CloseBigMap()
    StartNavigation(dest.x, dest.z)
end

-- 缩放范围：适配（正好铺满面板）的 0.35~10 倍
local function ClampMapScale(s)
    local s0 = BM_PANEL_PX / MapContentSpan()
    return math.max(s0 * 0.35, math.min(s0 * 10.0, s))
end

-- 绕面板局部坐标 (cx, cy) 缩放 k 倍（该点对应的内容保持在原屏幕位置）
local function ZoomMapAbout(cx, cy, k)
    local newS = ClampMapScale(mapView.s * k)
    local realK = newS / mapView.s
    if realK == 1.0 then
        return
    end
    mapView.tx = cx - (cx - mapView.tx) * realK
    mapView.ty = cy - (cy - mapView.ty) * realK
    mapView.s = newS
end

-- 平移范围：地图内容始终与面板有交集（比面板小就居中）
local function ClampMapPan()
    local span = MapContentSpan() * mapView.s
    if span <= BM_PANEL_PX then
        mapView.tx = (BM_PANEL_PX - span) * 0.5
        mapView.ty = (BM_PANEL_PX - span) * 0.5
    else
        mapView.tx = math.max(BM_PANEL_PX - span, math.min(0.0, mapView.tx))
        mapView.ty = math.max(BM_PANEL_PX - span, math.min(0.0, mapView.ty))
    end
end

local function UpdateMapGesture()
    -- 面板是 flex 居中的正方形，算它在画布上的左上角
    local ox = (canvasW - BM_PANEL_PX) * 0.5
    local oy = (canvasH - BM_PANEL_PX) * 0.5
    local stickId = joystick:GetPointerId()
    local jumpId = jumpBtn:GetPointerId()
    local active = {}     -- 本帧参与手势的指针 id -> { x, y }
    local numTouches = input:GetNumTouches()
    for i = 0, numTouches - 1 do
        local touch = input:GetTouch(i)
        if touch and touch.touchID ~= stickId and touch.touchID ~= jumpId then
            active[touch.touchID] = { x = touch.position.x, y = touch.position.y }
        end
    end
    if input:GetMouseButtonDown(MOUSEB.LEFT) and stickId ~= MOUSE_ID and jumpId ~= MOUSE_ID then
        local m = input:GetMousePosition()
        active[MOUSE_ID] = { x = m.x, y = m.y }
    end

    -- 新指针：落在面板外 → 关图；面板内 → 进入拖动
    for id, pos in pairs(active) do
        if not mapPtrs[id] then
            local inPanel = pos.x >= ox and pos.x <= ox + BM_PANEL_PX
                and pos.y >= oy and pos.y <= oy + BM_PANEL_PX
            if not inPanel then
                CloseBigMap()
                return
            end
            mapPtrs[id] = { x = pos.x, y = pos.y, sx = pos.x, sy = pos.y, moved = false }
        end
    end
    -- 松开的指针：全程没怎么动 → 是轻点，关图
    for id, ptr in pairs(mapPtrs) do
        if not active[id] then
            if not ptr.moved then
                CloseBigMap()
                return
            end
            mapPtrs[id] = nil
        end
    end

    local ids = {}
    for id in pairs(mapPtrs) do
        ids[#ids + 1] = id
    end
    if #ids >= 2 then
        -- 双指捏合：绕质心按距离比缩放，质心位移平移
        local ida, idb = ids[1], ids[2]
        local a, b = mapPtrs[ida], mapPtrs[idb]
        local pa, pb = active[ida], active[idb]
        local d0 = math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2)
        local d1 = math.sqrt((pa.x - pb.x) ^ 2 + (pa.y - pb.y) ^ 2)
        if d0 > 1.0 and d1 > 1.0 then
            local c0x, c0y = (a.x + b.x) * 0.5, (a.y + b.y) * 0.5
            local c1x, c1y = (pa.x + pb.x) * 0.5, (pa.y + pb.y) * 0.5
            ZoomMapAbout(c0x - ox, c0y - oy, d1 / d0)
            mapView.tx = mapView.tx + (c1x - c0x)
            mapView.ty = mapView.ty + (c1y - c0y)
        end
        for _, id in ipairs(ids) do
            local ptr = mapPtrs[id]
            local p = active[id]
            if math.abs(p.x - ptr.sx) + math.abs(p.y - ptr.sy) > 12.0 then
                ptr.moved = true
            end
            ptr.x, ptr.y = p.x, p.y
        end
        mapPinching = true
    elseif #ids == 1 then
        local id = ids[1]
        local ptr = mapPtrs[id]
        local p = active[id]
        if mapPinching then
            -- 双指回到单指：只重置基点，不判轻点（避免捏合完松手误关图）
            ptr.x, ptr.y = p.x, p.y
            ptr.moved = true
            mapPinching = false
        else
            -- 单指/鼠标拖动 = 平移
            mapView.tx = mapView.tx + (p.x - ptr.x)
            mapView.ty = mapView.ty + (p.y - ptr.y)
            if math.abs(p.x - ptr.sx) + math.abs(p.y - ptr.sy) > 12.0 then
                ptr.moved = true
            end
            ptr.x, ptr.y = p.x, p.y
        end
    else
        mapPinching = false
    end

    -- 滚轮缩放：绕指针位置（不在面板内则绕面板中心）
    local wheel = input:GetMouseMoveWheel()
    if wheel ~= 0 then
        local m = input:GetMousePosition()
        local cx, cy = m.x - ox, m.y - oy
        if cx < 0.0 or cy < 0.0 or cx > BM_PANEL_PX or cy > BM_PANEL_PX then
            cx, cy = BM_PANEL_PX * 0.5, BM_PANEL_PX * 0.5
        end
        ZoomMapAbout(cx, cy, 1.2 ^ wheel)
    end
end

local function UpdateMapToggle()
    local mouseLeft = input:GetMouseButtonDown(MOUSEB.LEFT)
    if HUD.mapOpen then
        -- 右键选点：屏幕点 → 世界点（面板/图内），弹“导航到此处”；点外面收掉按钮
        if input:GetMouseButtonPress(MOUSEB.RIGHT) then
            local m = input:GetMousePosition()
            local wx, wz = BigMapPointToWorld(m.x, m.y)
            if wx then
                ShowNavPopup(m.x, m.y, wx, wz)
            else
                HideNavPopup()
            end
        end
        UpdateMapGesture()
        -- 按钮贴着目标点：地图平移/缩放后跟着挪（手势里改了 mapView）
        if HUD.navPopup and navPopupDest then
            local sx, sy = WorldToBigMapPoint(navPopupDest.x, navPopupDest.z)
            PositionNavPopup(sx, sy)
        end
        -- 手势期间也刷新按压状态，避免关图瞬间把还按着的指针当成“新按下”
        local ids = {}
        local numTouches = input:GetNumTouches()
        for i = 0, numTouches - 1 do
            local touch = input:GetTouch(i)
            if touch then
                ids[touch.touchID] = true
            end
        end
        prevTouchIds = ids
        prevMouseLeft = mouseLeft
        return
    end

    -- 图关着：新按下且未被摇杆/跳跃占用的指针，点在小地图矩形里就开图
    local openPress = nil
    local ids = {}
    local numTouches = input:GetNumTouches()
    for i = 0, numTouches - 1 do
        local touch = input:GetTouch(i)
        if touch then
            ids[touch.touchID] = true
            if not prevTouchIds[touch.touchID]
                and touch.touchID ~= joystick:GetPointerId() and touch.touchID ~= jumpBtn:GetPointerId() then
                openPress = { x = touch.position.x, y = touch.position.y }
            end
        end
    end
    if mouseLeft and not prevMouseLeft
        and joystick:GetPointerId() ~= MOUSE_ID and jumpBtn:GetPointerId() ~= MOUSE_ID then
        local m = input:GetMousePosition()
        openPress = { x = m.x, y = m.y }
    end
    prevTouchIds = ids
    prevMouseLeft = mouseLeft

    if openPress and HUD.mapReady and MapToggleRectHit(openPress.x, openPress.y) then
        HUD.mapOpen = true
        DirtyHud("mapOpen")
        -- 开图瞬间还按着的未占用指针全部记为“已拖动”，避免被当成面板外新按压立即关图
        local stickId = joystick:GetPointerId()
        local jumpId = jumpBtn:GetPointerId()
        local numT = input:GetNumTouches()
        for i = 0, numT - 1 do
            local touch = input:GetTouch(i)
            if touch and touch.touchID ~= stickId and touch.touchID ~= jumpId then
                mapPtrs[touch.touchID] = {
                    x = touch.position.x, y = touch.position.y,
                    sx = touch.position.x, sy = touch.position.y, moved = true,
                }
            end
        end
        if mouseLeft and stickId ~= MOUSE_ID and jumpId ~= MOUSE_ID then
            local m = input:GetMousePosition()
            mapPtrs[MOUSE_ID] = { x = m.x, y = m.y, sx = m.x, sy = m.y, moved = true }
        end
    end
end

-- 地图内容回写（图上北 = +Z = 烘焙相机 yaw 0 正前方）：
--   小地图是局部窗口：img 用布局尺寸放大到 MM_SPAN 世界单位、平移到玩家位置
--   居中，黄点固定在窗口中心不动、地图跟着人走（全图 140dp 时点每秒才挪
--   0.26dp，肉眼看不见）。
--   大地图是全图 + 玩家标记按比例位置。
local function UpdateMapMarkers()
    if not HUD.mapReady then
        return
    end
    local p = heroNode:GetPosition()
    local b = CONFIG.MAP_BOUNDS
    -- 烘焙图是以 bounds 中心为中心、边长 = max(X,Z 跨度) 的正方形（正交相机半高取大者），
    -- 世界 → 图比例按中心换算才与图一致；MAP_BOUNDS 是正方形时与按 left/topZ 换算等价
    local spanX = b.right - b.left
    local spanZ = b.topZ - b.bottomZ
    local span = math.max(spanX, spanZ)
    local cx = (b.left + b.right) * 0.5
    local cz = (b.topZ + b.bottomZ) * 0.5
    local fx = 0.5 + (p.x - cx) / span
    local fz = 0.5 - (p.z - cz) / span

    local scale = span / CONFIG.MM_SPAN
    local imgPx = MM_BASE.size * uiScale * scale
    local half = MM_BASE.size * 0.5 * uiScale
    local ms = string.format("%.2fpx", imgPx)
    local ml = string.format("%.2fpx", half - fx * imgPx)
    local mt = string.format("%.2fpx", half - fz * imgPx)
    if HUD.mmSize ~= ms then
        HUD.mmSize = ms
        DirtyHud("mmSize")
    end
    if HUD.mmLeft ~= ml then
        HUD.mmLeft = ml
        DirtyHud("mmLeft")
    end
    if HUD.mmTop ~= mt then
        HUD.mmTop = mt
        DirtyHud("mmTop")
    end

    local bfx = math.max(0.0, math.min(1.0, fx))
    local bfz = math.max(0.0, math.min(1.0, fz))
    local bSize = BM_BASE.size * uiScale
    local bm = string.format("translate(%.2fpx, %.2fpx)",
        bfx * bSize - BM_BASE.mark * 0.5 * uiScale, bfz * bSize - BM_BASE.mark * 0.5 * uiScale)
    if HUD.bigMark ~= bm then
        HUD.bigMark = bm
        DirtyHud("bigMark")
    end

    -- 导航目标红点（红点 10dp/20dp，中心对准目标；小地图按局部窗口同比例定位，
    -- 目标在窗口外时夹到边缘；大地图与玩家标记同款换算）
    if nav.dest then
        local tfx = 0.5 + (nav.dest.x - cx) / span
        local tfz = 0.5 - (nav.dest.z - cz) / span
        local tx = half + (tfx - fx) * imgPx - 5.0 * uiScale
        local ty = half + (tfz - fz) * imgPx - 5.0 * uiScale
        local mmMax = MM_BASE.size * uiScale - 12.0 * uiScale
        tx = math.max(2.0, math.min(mmMax, tx))
        ty = math.max(2.0, math.min(mmMax, ty))
        local tl = string.format("%.2fpx", tx)
        local tt = string.format("%.2fpx", ty)
        if HUD.mmTgtLeft ~= tl then
            HUD.mmTgtLeft = tl
            DirtyHud("mmTgtLeft")
        end
        if HUD.mmTgtTop ~= tt then
            HUD.mmTgtTop = tt
            DirtyHud("mmTgtTop")
        end
        local cbx = math.max(0.0, math.min(1.0, tfx))
        local cbz = math.max(0.0, math.min(1.0, tfz))
        local bt = string.format("translate(%.2fpx, %.2fpx)",
            cbx * bSize - BM_BASE.mark * 0.5 * uiScale, cbz * bSize - BM_BASE.mark * 0.5 * uiScale)
        if HUD.bmTgt ~= bt then
            HUD.bmTgt = bt
            DirtyHud("bmTgt")
        end
    end
end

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
        UpdateBmPanelSize()
    end

    -- 输入采样：大地图打开时冻结游戏输入（原神式开图禁操作）——摇杆/跳跃
    -- 复位且不再认指针，全部指针让给地图手势和“导航到此处”按钮（否则摇杆
    -- 抓取区（左下半屏）与大地图面板左下重叠，点按钮的按压会被摇杆抢走）
    if HUD.mapOpen then
        joystick:Reset()
        jumpBtn:Release()
    else
        jumpBtn:Update(input, joystick:GetPointerId())
        joystick:Update(input, jumpBtn:GetPointerId())
    end
    UpdateMapToggle()
    if HUD.mapOpen then
        look = nil      -- 大地图开着时不转视角
    else
        UpdateLook()
    end

    -- 滚轮缩放相机距离（桌面便利；大地图开着时滚轮给地图缩放用）
    local wheel = input:GetMouseMoveWheel()
    if wheel ~= 0 and not HUD.mapOpen then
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

        -- 主动推摇杆：自动导航让位
        if nav.active then
            StopNavigation("导航取消：手动操作")
        end
    end

    -- 自动导航：摇杆空闲时沿 Detour 路点自动跑（转向/相机回正与摇杆同一套）；
    -- 起跳取消；临近终点减速走近；到点即停。
    if nav.active then
        if jumpBtn:JustPressed() then
            StopNavigation("导航取消：跳跃")
        else
            local p0 = heroNode:GetPosition()
            while true do
                local wp = nav.path[nav.wp]
                if not wp then
                    StopNavigation("已到达目的地")
                    break
                end
                local dx, dz = wp.x - p0.x, wp.z - p0.z
                local d = math.sqrt(dx * dx + dz * dz)
                local isLast = nav.wp >= #nav.path
                if d <= (isLast and 1.2 or 0.6) then
                    if isLast then
                        StopNavigation("已到达目的地")
                        break
                    end
                    nav.wp = nav.wp + 1
                else
                    local speed = CONFIG.RUN_SPEED
                    if isLast and d < 3.0 then
                        speed = CONFIG.WALK_SPEED
                    end
                    local inv = 1.0 / d
                    local mvx, mvz = dx * inv, dz * inv
                    targetX, targetZ = mvx * speed, mvz * speed
                    animState = speed > CONFIG.WALK_SPEED and "run" or "walk"
                    local targetYaw = math.deg(atan2(mvx, mvz))
                    heroYaw = heroYaw + AngleDelta(heroYaw, targetYaw) * math.min(1.0, dt * CONFIG.TURN_RATE)
                    heroNode:SetRotation(Quaternion(heroYaw, Vector3.UP))
                    if CONFIG.CAM_FOLLOW_RATE > 0.0 and math.abs(AngleDelta(camYaw, heroYaw)) < 90.0 then
                        camYaw = camYaw + AngleDelta(camYaw, heroYaw) * math.min(1.0, dt * CONFIG.CAM_FOLLOW_RATE)
                    end
                    break
                end
            end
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
        StopNavigation("导航取消：人物被重置")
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

    UpdateMapMarkers()

    -- 大地图视图回写：关着时保持适配（正好铺满面板），开着时用手势结果并夹紧
    if not HUD.mapOpen then
        mapView.s = BM_PANEL_PX / MapContentSpan()
        mapView.tx, mapView.ty = 0.0, 0.0
    else
        ClampMapPan()
    end
    local view = string.format("translate(%.2fpx, %.2fpx) scale(%.4f)", mapView.tx, mapView.ty, mapView.s)
    if HUD.bmView ~= view then
        HUD.bmView = view
        DirtyHud("bmView")
    end
end

SubscribeToEvent("Update", function(data)
    Update(data.TimeStep)
end)

print(string.format("CityLife player started: spawn=(%.1f, %.1f, %.1f) camera=%s",
    CONFIG.SPAWN.x, CONFIG.SPAWN.y, CONFIG.SPAWN.z, camNode:GetName()))
