--
-- EditorScripts/CityMapBake.lua —— CityLife 的城市俯视图自动烘焙（编辑器侧，不进游戏）。
--
-- 项目打开时自动运行：Data/UI/CityMap.png 不存在就烘焙。烘焙本身走通用
-- 模块 BakeImage（EditorScripts/BakeImage/init.lua），这里只填 CityLife
-- 的参数。BAKE_INPUT 环境变量设了说明这轮编辑器是通用命令行烘焙
-- （BakeImageCLI.lua）在跑，让位不重复烘。
--
-- 重烘：删掉 Data/UI/CityMap.png 再打开项目；或无人值守：
--   BAKE_INPUT="Scenes/Default.scene" BAKE_OUTPUT="UI/CityMap.png" \
--   BAKE_BOUNDS="-227.13 377.12 317.13 -287.12" BAKE_EXIT=1 \
--   Editor.exe "D:/GameEngines/rbfx/rbfxProjs/CityLife"
-- 也可沿用 CITYLIFE_BAKE_EXIT=1（走本插件的自动烘焙并退出）。
--
-- 覆盖范围 = main.lua 的 CONFIG.MAP_BOUNDS（正方形），改一处要同步另一处。
-- 当前值 = 手工裁剪后的 CityMap.png 的真实覆盖（与裁剪图逐像素对齐验证过）；
-- 重烘按这个范围渲染，覆盖与裁剪图一致、内容更满。
--

local MAP_BOUNDS = { left = -227.13, right = 377.12, topZ = 317.13, bottomZ = -287.12 }

if os.getenv("BAKE_INPUT") then
    return   -- 通用命令行烘焙（BakeImageCLI.lua）在跑，别抢
end

if GetResource("Texture2D", "UI/CityMap.png") then
    return
end

if not Editor.hasProject() then
    return
end

local BakeImage = require("BakeImage/init")

BakeImage.bake({
    input = "Scenes/Default.scene",
    output = "UI/CityMap.png",
    size = 2048,
    bounds = MAP_BOUNDS,   -- 正方形：俯视精确覆盖，与 main.lua 标记换算一致
    pitch = 90.0,          -- 垂直向下：+Z 图上、+X 图右
    yaw = 0.0,
    exitWhenDone = os.getenv("CITYLIFE_BAKE_EXIT") ~= nil,
})
