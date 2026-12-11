-- Baked against Default.scene's island transform and SEA_Y.
-- Re-run Tools/build_shoreline.py after changing that geometry/transform.
local Config = require("game.Config")
local Shoreline = {}
function Shoreline.Build(parent)
    -- Keep the authored island material if an incomplete package omits dependencies.
    if Config.SHORE_EFFECTS then
        local cache = GetSubsystem("ResourceCache")
        for _, resource in ipairs({
            "Materials/ShoreIsland.xml", "Materials/ShoreWetSand.xml", "Materials/ShoreShallow.xml", "Materials/ShoreFoam.xml",
            "Techniques/FireSand.xml", "Techniques/FireShore.xml",
            "Shaders/GLSL/v2/FireSand.glsl", "Shaders/GLSL/v2/FireShore.glsl",
            "Textures/ShoreDistance.png", "Textures/ShoreFoam.png", "Textures/ShoreFoam.xml",
            "Models/Shoreline/WetSand.mdl", "Models/Shoreline/Shallow.mdl", "Models/Shoreline/Foam.mdl",
        }) do
            if not cache:Exists(resource) then
                print("Shoreline: missing " .. resource .. "; keeping original island material")
                return
            end
        end
    end
    local island = parent:GetScene():GetChild("island", true)
    local islandModel = island and island:GetComponent("StaticModel")
    if islandModel then
        local material = GetResource("Material", Config.SHORE_EFFECTS and "Materials/ShoreIsland.xml" or "Materials/Sand.xml")
        if material then
            if Config.SHORE_EFFECTS then
                material:SetShaderParameter("ShoreFade", Vector4(Config.SEA_Y, Config.SEA_Y + 0.185, 0, 0))
            end
            islandModel:SetMaterial(material)
        end
    end
    if not Config.SHORE_EFFECTS then return end
    local root = parent:CreateChild("Shoreline")
    for _, name in ipairs({"WetSand", "Shallow", "Foam"}) do
        local model = GetResource("Model", "Models/Shoreline/" .. name .. ".mdl")
        local material = GetResource("Material", "Materials/Shore" .. name .. ".xml")
        if model and material then
            local node = root:CreateChild(name)
            node:SetVar("noShoot", true)
            local drawable = node:CreateComponent("StaticModel")
            drawable:SetModel(model)
            drawable:SetMaterial(material)
            drawable:SetCastShadows(false)
        end
    end
    return root
end
return Shoreline
