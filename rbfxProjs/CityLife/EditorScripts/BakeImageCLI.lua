--
-- EditorScripts/BakeImageCLI.lua —— 通用命令行烘焙插件（编辑器侧，不进游戏）。
--
-- 把通用模块 BakeImage（EditorScripts/BakeImage/init.lua）暴露成环境变量
-- 驱动的无人值守烘焙，任何项目可用：把 BakeImage/ 目录和本文件复制进
-- 项目的 EditorScripts/，然后
--   BAKE_INPUT="Scenes/Default.scene" BAKE_OUTPUT="UI/CityMap.png" \
--   BAKE_BOUNDS="-1300 1450 1390 -1360" BAKE_EXIT=1 \
--   Editor.exe <项目目录>        （项目路径是位置参数，不带 --project）
-- 烘完输出 PNG 并退出编辑器。BAKE_INPUT 不设时本插件不干活，纯躺平。
--
-- 参数（除 BAKE_INPUT 外全部可选）：
--   BAKE_INPUT     .scene 或 .prefab 的资源路径（必填）
--   BAKE_OUTPUT    输出 PNG：相对项目 Data/ 或绝对路径（默认 Data/<输入名>.png，
--                  目录必须已存在）
--   BAKE_SIZE      正方形分辨率（默认 2048）
--   BAKE_BOUNDS    俯视世界范围 "left right topZ bottomZ"（空格分隔；
--                  不给则自动取几何包围盒）
--   BAKE_PITCH     俯角度数（默认：场景 90 = 垂直向下、预制体 45）
--   BAKE_YAW       绕竖直轴朝向（默认：场景 0、预制体 30）
--   BAKE_MARGIN    自动包围盒边距系数（默认 1.15）
--   BAKE_EXIT      非空则烘完退出编辑器
--

local BakeImage = require("BakeImage/init")

local input = os.getenv("BAKE_INPUT")
if not input or input == "" then
    return
end

if not Editor.hasProject() then
    return
end

local function envNumber(name)
    local v = os.getenv(name)
    if v == nil or v == "" then
        return nil
    end
    local n = tonumber(v)
    if n == nil then
        Editor.logError("BakeImageCLI: " .. name .. " is not a number: " .. v)
    end
    return n
end

local bounds = nil
local bv = os.getenv("BAKE_BOUNDS")
if bv and bv ~= "" then
    local l, r, t, b = bv:match("^%s*([%-%d%.]+)%s+([%-%d%.]+)%s+([%-%d%.]+)%s+([%-%d%.]+)%s*$")
    if l then
        bounds = { left = tonumber(l), right = tonumber(r), topZ = tonumber(t), bottomZ = tonumber(b) }
    else
        Editor.logError("BakeImageCLI: bad BAKE_BOUNDS '" .. bv .. "'（要 'left right topZ bottomZ'）")
        return
    end
end

local opts = {
    input = input,
    bounds = bounds,
    size = envNumber("BAKE_SIZE"),
    pitch = envNumber("BAKE_PITCH"),
    yaw = envNumber("BAKE_YAW"),
    margin = envNumber("BAKE_MARGIN"),
    exitWhenDone = os.getenv("BAKE_EXIT") ~= nil,
}
local output = os.getenv("BAKE_OUTPUT")
if output and output ~= "" then
    opts.output = output
end

if not BakeImage.bake(opts) then
    local engine = GetSubsystem("Engine")
    if engine and opts.exitWhenDone then
        engine:Exit()
    end
end
