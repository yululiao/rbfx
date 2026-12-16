--
-- EditorScripts/BakeImage/init.lua —— 通用离线烘焙模块（编辑器侧，不进游戏）。
--
-- 把一个 .scene 场景或 .prefab 预制体渲染成一张 PNG。本文件在 EditorScripts
-- 的子目录里，是模块不是插件：由别的插件 require("BakeImage/init") 使用，
-- 项目打开时不会自动执行。
--
-- API：BakeImage.bake{ ... }（异步：事件驱动，烘完调 onDone）
--   input        资源路径，.scene 或 .prefab（必填）
--   output       输出 PNG：相对项目 Data/ 目录（如 "UI/CityMap.png"）或
--                绝对路径；目录必须已存在（默认 Data/<输入名>.png）
--   size         正方形分辨率边长（默认 2048）
--   bounds       显式俯视世界范围 {left, right, topZ, bottomZ}（XZ 矩形；
--                方形时精确覆盖，margin 不生效）。不给则自动取几何包围盒
--   pitch        俯角度数，90 = 垂直向下（默认：场景 90、预制体 45）
--   yaw          绕竖直轴朝向（度；默认：场景 0、预制体 30）
--   margin       自动包围盒边距系数（默认 1.15）
--   onDone       function(ok, message) 完成回调
--   exitWhenDone true 则烘完退出编辑器（无人值守）
--
-- 机制（FlipbookBaker 同款）：临时场景 + 正交相机渲到 SURFACE_MANUALUPDATE
-- 渲染目标，每个引擎帧 QueueUpdate 一帧；首帧只有天空色（新加载材质/PSO
-- 要一帧预热），丢弃前几帧、保存预热后的帧。EndViewRender 里读回像素存 PNG。
--
-- 方向约定：rbfx 相机沿节点 +Z 看（Frustum::Define 的近平面在 local +Z），
-- 所以 Quaternion(俯角, RIGHT) 向下俯视、局部 +Y = 图上方向；俯视 + yaw=0
-- 时图上 = +Z、图右 = +X。.scene 沿用场景自己的 Zone/天空；.prefab 临时
-- 搭场景实例化预制体（自带材质，但要补环境光/方向光），Zone 雾色 alpha=0
-- → 前向管线用它清屏，得到透明背景。
--

local BakeImage = {}

-- 首帧只有天空色：新加载的材质/PSO 要一帧预热，几何第二帧才出现
local WARMUP_FRAMES = 3

-- 自动取包围盒时统计的 Drawable 类型（只列 Lua 绑定已注册、有真实几何的；
-- 排除 Zone/Light 无几何、Skybox 范围失真）
local GEOMETRY_TYPES = {
    "StaticModel", "AnimatedModel", "StaticModelGroup",
    "InstancedVATModel", "InstancedBoneModel", "BillboardSet",
    "ParticleEmitter", "DecalSet", "RibbonTrail",
}

local busy = false

local function log(msg) Editor.log("BakeImage: " .. msg) end
local function logErr(msg) Editor.logError("BakeImage: " .. msg) end

-- 相对路径按项目 Data/ 解析（Editor.getProjectDataPath() 自带尾斜杠）
local function resolveOutputPath(output)
    if output:match("^%a:[/\\]") or output:sub(1, 1) == "/" or output:sub(1, 1) == "\\" then
        return output
    end
    return Editor.getProjectDataPath() .. output
end

local function defaultOutput(input)
    local name = input:match("([^/\\]+)$") or "BakeImage"
    name = name:match("^(.+)%.[^./\\]+$") or name
    return resolveOutputPath(name .. ".png")
end

-- 场景里所有几何的并集包围盒（自动取景用）
local function sceneWorldBounds(scene)
    local merged = nil
    for _, typeName in ipairs(GEOMETRY_TYPES) do
        local okN, nodes = pcall(function() return scene:GetChildrenWithComponent(typeName, true) end)
        if okN and nodes then
            for _, node in ipairs(nodes) do
                local okC, drawable = pcall(function() return node:GetComponent(typeName) end)
                if okC and drawable then
                    local okB, box = pcall(function() return drawable:GetWorldBoundingBox() end)
                    if okB and box then
                        merged = merged and merged:Merged(box) or box
                    end
                end
            end
        end
    end
    return merged
end

-- 烘 .prefab 的临时场景：实例化预制体（自带材质，但没有 Zone/灯光，要补），
-- 雾色 alpha=0 → 前向管线用有效雾色清屏，得到透明背景
local function buildPrefabScene(prefab)
    local scene = CreateScene()
    scene:CreateComponent("Octree")

    local root = scene:CreateChild("BakePrefabRoot")
    if not root:InstantiatePrefab(prefab, Vector3(0.0, 0.0, 0.0), Quaternion(1.0, 0.0, 0.0, 0.0)) then
        return nil, nil
    end

    local box = sceneWorldBounds(scene)
    if not box then
        return nil, nil
    end

    local center = box:Center()
    local size = box:Size()
    local radius = math.max(math.max(size.x, size.y), size.z) * 0.5

    local zoneNode = scene:CreateChild("BakeZone")
    zoneNode:SetPosition(center)
    local zone = zoneNode:CreateComponent("Zone")
    zone:SetBoundingBox(BoundingBox(-radius * 2.0, radius * 2.0))
    zone:SetAmbientColor(Color(0.9, 0.9, 0.9))
    zone:SetFogColor(Color(0.0, 0.0, 0.0, 0.0))
    zone:SetFogStart(radius * 4.0)
    zone:SetFogEnd(radius * 8.0)

    local lightNode = scene:CreateChild("BakeLight")
    lightNode:SetDirection(Vector3(0.4, -1.0, 0.5))
    local light = lightNode:CreateComponent("Light")
    light:SetLightType(0)   -- 0 = LIGHT_DIRECTIONAL
    light:SetCastShadows(false)
    light:SetColor(Color(0.7, 0.7, 0.7))

    return scene, box
end

function BakeImage.bake(opts)
    if busy then
        logErr("another bake is already in progress")
        return false
    end

    local input = opts.input
    if not input or input == "" then
        logErr("opts.input is required")
        return false
    end
    local lower = input:lower()
    local isPrefab = lower:sub(-7) == ".prefab"
    local isScene = lower:sub(-6) == ".scene"
    if not isPrefab and not isScene then
        logErr("input must be a .scene or .prefab resource path: " .. input)
        return false
    end

    local engine = GetSubsystem("Engine")

    -- 场景就位（.prefab 临时搭棚实例化，.scene 直接装）
    local scene, prefabBox
    if isPrefab then
        local prefab = GetResource("PrefabResource", input)
        if not prefab then
            logErr("prefab not found: " .. input)
            return false
        end
        scene, prefabBox = buildPrefabScene(prefab)
        if not scene then
            logErr("prefab is empty or has no geometry: " .. input)
            return false
        end
    else
        scene = CreateScene()
        if not scene:LoadXML(input) then
            logErr("failed to load scene: " .. input)
            return false
        end
    end

    -- 取景：
    --   显式 bounds 定 XZ 矩形（方形时精确覆盖，margin 不生效）；几何包围盒
    --   （prefab box / 场景并集 box）补 Y 轴。没有 bounds 就整包自动取 × margin。
    --   相机不按 3×radius 远摆（会跑出场景 Zone 的包围盒 → 落到默认 Zone、
    --   雾 start=end=0 整屏全雾黑），而是沿视轴只离内容一个身位，保持在
    --   场景 Zone 内、内容外；近远裁剪按内容实际距离算。
    local box = prefabBox or sceneWorldBounds(scene)
    local hx, hy, hz, cx, cy, cz, radius
    if opts.bounds then
        local b = opts.bounds
        hx = (b.right - b.left) * 0.5
        hz = (b.topZ - b.bottomZ) * 0.5
        cx = (b.left + b.right) * 0.5
        cz = (b.topZ + b.bottomZ) * 0.5
        if box then
            cy = box:Center().y
            hy = (box.max.y - box.min.y) * 0.5
        else
            cy = 0.0
            hy = math.max(hx, hz)
        end
        radius = math.max(hx, hz)
    else
        if not box then
            logErr("no geometry found in " .. input .. "（或类型不在统计名单），请显式传 bounds")
            return false
        end
        local c = box:Center()
        local s = box:Size()
        hx, hy, hz = s.x * 0.5, s.y * 0.5, s.z * 0.5
        cx, cy, cz = c.x, c.y, c.z
        radius = math.max(math.max(hx, hy), hz) * (opts.margin or 1.15)
    end
    if radius <= 0.0 then
        logErr("degenerate bounds (radius <= 0)")
        return false
    end

    local size = opts.size or 2048
    local pitch = opts.pitch or (isPrefab and 45.0 or 90.0)
    local yaw = opts.yaw or (isPrefab and 30.0 or 0.0)
    local output = opts.output and resolveOutputPath(opts.output) or defaultOutput(input)

    -- 相机：沿节点 +Z 看；Quaternion(俯角, RIGHT) + yaw 绕竖直轴
    local camNode = scene:CreateChild("BakeImageCamera")
    camNode:SetRotation(Quaternion(yaw, Vector3.UP) * Quaternion(pitch, Vector3.RIGHT))
    local forward = camNode:GetDirection()
    -- 内容沿视轴的半轴长；相机离内容一个 0.1×radius 的身位
    local extentAlongView = hx * math.abs(forward.x) + hy * math.abs(forward.y) + hz * math.abs(forward.z)
    local dist = extentAlongView + radius * 0.1
    camNode:SetPosition(Vector3(cx, cy, cz) - forward * dist)
    local cam = camNode:CreateComponent("Camera")
    cam:SetOrthographic(true)
    -- SetOrthoSize 是正交视图的全高（Camera::GetHalfViewSize = orthoSize*0.5），
    -- 不是半高：要覆盖 bounds 跨度 span = 2*radius，必须传 2*radius
    cam:SetOrthoSize(radius * 2.0)
    cam:SetNearClip(math.max(0.01, radius * 0.05))
    cam:SetFarClip(dist + extentAlongView + radius * 0.1)
    cam:SetAutoAspectRatio(false)
    cam:SetAspectRatio(1.0)

    -- 手动更新渲染目标
    local tex = Texture2D()
    -- 28 = TEX_FORMAT_RGBA8_UNORM，2 = TextureFlag.BindRenderTarget
    tex:SetSize(size, size, 28, 2, 1)
    local surface = tex:GetRenderSurface()
    surface:SetViewport(0, CreateViewport(scene, cam))
    surface:SetUpdateMode(0)   -- 0 = SURFACE_MANUALUPDATE

    log(string.format("baking '%s' -> '%s' (%dx%d, pitch %g, yaw %g)",
        input, output, size, size, pitch, yaw))

    busy = true
    local frames = 0
    local finished = false
    -- Update 订阅挂在 Engine 发送方上：只摘自己的，不动同 VM 其他插件的全局订阅
    SubscribeToEvent(engine, "Update", function()
        if not finished then
            surface:QueueUpdate()
        end
    end)
    -- 事件发送方就是渲染目标贴图；MANUALUPDATE 下每帧最多触发一次
    SubscribeToEvent(tex, "EndViewRender", function()
        if finished then
            return
        end
        frames = frames + 1
        if frames <= WARMUP_FRAMES then
            return
        end
        finished = true
        UnsubscribeEvent(engine, "Update")
        UnsubscribeEvent(tex, "EndViewRender")

        local ok = false
        local msg
        local image = tex:GetImage()
        if not image then
            msg = "render target readback failed"
            logErr(msg)
        elseif image:SavePNG(output) then
            ok = true
            msg = "saved " .. output
            log(msg)
        else
            msg = "save failed: " .. output .. "（输出目录必须已存在）"
            logErr(msg)
        end

        surface:SetViewport(0, nil)
        camNode:Remove()
        scene = nil   -- 释放临时场景
        busy = false

        if opts.onDone then
            opts.onDone(ok, msg)
        end
        if ok and opts.exitWhenDone and engine then
            engine:Exit()
        end
    end)
    return true
end

return BakeImage
