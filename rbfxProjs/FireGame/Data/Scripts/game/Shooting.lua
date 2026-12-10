-- Scripts/game/Shooting.lua
--
-- 开火 + 子弹实体。两种开火方式（设置面板可切，默认自动）：
--   * 自动：冷却完毕且射程内有敌人就开火，玩家只需走位。
--   * 手动：同一套索敌/冷却，只多一道闸——右下角开火键按住才扣扳机（SetTriggerHeld）。
--     不是自己瞄准：锁定仍取最近目标，差别只在扣扳机的时机。
-- 子弹是曳光弹：Box.mdl 拉成的细长加色亮芯（LookAt 对准飞行方向）+ 常驻微火花拖尾，
-- 从枪口飞向目标，到达后结算伤害。弹道速度很快（视觉上能看清飞行）。
--
-- 目标选择：Enemy:NearestTarget(主角位置, ATTACK_RANGE) 取最近存活威胁（船/海盗，跳过爆桶）。
-- 装弹：打空 MAG_SIZE 发后自动装弹，装弹期间不开火。

local Config = require("game.Config")
local Sidebar = require("game.Sidebar")

---@class Shooting 开火与子弹管理
local Shooting = {}
Shooting.__index = Shooting

-- 命中不同目标的反馈
local FEEDBACK = {
    pirate = { hit = { fx = "hitFlesh", snd = "hitFlesh" }, kill = { fx = "hitFlesh", snd = "killFlesh" } },
    boat = { hit = { fx = "hitWood", snd = "hitWood" }, kill = { fx = "explosion", snd = "explosion" } },
    bigboat = { hit = { fx = "hitWood", snd = "hitWood" }, kill = { fx = "explosion", snd = "explosion" } },
    barrel = { hit = { fx = "hitWood", snd = "hitWood" }, kill = { fx = "explosion", snd = "explosion" } },
}

local BULLET_SPEED = 60.0  -- m/s，很快但视觉上能看清轨迹

---@param deps { scene: Scene, player: Player, fx: Fx, audio: Audio, hud: any, enemies: any, onScore: fun(result:any, unit:any, headshot:boolean, fromChain:boolean|nil)|nil }
---@return Shooting
function Shooting.Build(deps)
    local self = setmetatable({}, Shooting)
    self.scene = deps.scene
    self.player = deps.player
    self.fx = deps.fx
    self.audio = deps.audio
    self.hud = deps.hud
    self.enemies = deps.enemies
    self.onScore = deps.onScore

    self.ammo = Config.MAG_SIZE
    self.reloading = false
    self.reloadT = 0.0
    self.cooldown = 0.0
    self.bullets = {}   -- 活跃子弹列表
    -- 武器数值（扇形弹丸数 / 单发伤害）：开局 1 发 1 伤，由 game/Grow.lua 经
    -- SetWeaponStats 随成长爬升（main.lua 接线）。放在 bullets 之后、Reset 之前，
    -- 因为 Reset 不清它（重开由 grow:Reset 重新推 1 级形态）。
    self.pellets = 1
    self.damage = 1
    self.pierce = 1   -- 一颗子弹能贯穿的单位数（1=命中即消亡，旧行为）；随 GROWTH 爬升
    -- 开火方式：autoFire 来自 Config（开局默认自动）；triggerHeld 是手动模式下开火键的
    -- 按住态，由 main.lua 每帧喂（core/FireButton.lua 判定）。两者放在这层而不是 HUD：
    -- 开火与否是玩法真相，HUD 只负责按它显隐按钮/写文案。
    self.autoFire = Config.AUTO_FIRE ~= false
    self.triggerHeld = false

    if self.hud and self.hud.SetAmmo then
        self.hud:SetAmmo(self.ammo)
    end
    return self
end

--- 每帧：冷却/装弹计时 + 自动开火判定 + 子弹更新。
---@param dt number
function Shooting:Update(dt)
    -- 冷却与装弹
    if self.cooldown > 0.0 then
        self.cooldown = self.cooldown - dt
        if self.cooldown < 0.0 then self.cooldown = 0.0 end
    end
    if self.reloading then
        self.reloadT = self.reloadT - dt
        if self.reloadT <= 0.0 then
            self.reloading = false
            self.ammo = Config.MAG_SIZE
            if self.hud and self.hud.SetAmmo then
                self.hud:SetAmmo(self.ammo)
            end
        end
    end

    -- 弹丸 CD 环（手动开火时开火键外圈）：只表达“装弹中”这一件事——弹匣没空时环恒满，
    -- 打空那一瞬清零、随 RELOAD_TIME 重新长回满。不跟两发之间的 FIRE_COOLDOWN 走：那个
    -- 只有0.22s，环每发抽一下看着像在跳帧，而且它本来就不是玩家需要等的那个状态。
    if self.hud and self.hud.SetFireCd then
        local cd = 1.0
        if self.reloading then
            cd = 1.0 - math.max(0.0, self.reloadT) / Config.RELOAD_TIME
        end
        self.hud:SetFireCd(cd)
    end

    -- 扣扳机判定：自动模式无条件放行；手动模式只看开火键是否按着。射程内没目标时
    -- 手动按住也不耗弹（不空放），与自动模式“没目标不开枪”同一语义。
    if self.cooldown <= 0.0 and not self.reloading then
        if self.ammo <= 0 then
            self:StartReload()
        elseif self.autoFire or self.triggerHeld then
            local origin = self.player:GetFireOrigin()   -- 一律枪口：船上人物是船子节点，ShootingPos 世界坐标自动随船
            local unit, pos = self.enemies:NearestTarget(origin, Config.ATTACK_RANGE)
            if unit and pos then
                self:FireAt(unit, pos)
            end
        end
    end

    -- 子弹飞行更新
    self:UpdateBullets(dt)
end

function Shooting:StartReload()
    if self.reloading or self.ammo >= Config.MAG_SIZE then return end
    self.reloading = true
    self.reloadT = Config.RELOAD_TIME
    self.audio:Play("reload")
end

--- 切换开火方式（设置面板那颗反向切换按钮）。切回自动时顺手清掉按住态：手动模式下
--- 一直按着的手指，切回自动后手柄还在屏幕上，不清就是“按钮没了却仍在开火”的错觉。
---@param auto boolean
function Shooting:SetAutoFire(auto)
    self.autoFire = auto and true or false
    if self.autoFire then
        self.triggerHeld = false
    end
end

---@return boolean 当前是否自动开火
function Shooting:IsAutoFire()
    return self.autoFire
end

--- 手动模式的开火键按住态（main.lua 每帧喂）。自动模式下忽略写入。
---@param held boolean
function Shooting:SetTriggerHeld(held)
    self.triggerHeld = (held and not self.autoFire) and true or false
end

--- 成长系统推来的武器数值：扇形弹丸数 + 单发伤害 + 穿透。由 game/Grow.lua 的 onWeapon
--- 经 main.lua 调用（开局一次 + 每次升级）。弹匣容量不变（扇形一次只扣 1 发）。
---@param pellets number
---@param damage number
---@param pierce number|nil
function Shooting:SetWeaponStats(pellets, damage, pierce)
    self.pellets = pellets or 1
    self.damage = damage or 1
    self.pierce = pierce or 1
end

--- 对锁定目标开一枪：扣弹/冷却/kick/人物转向/枪口光/音效，生成子弹实体飞向目标。
---@param unit any
---@param targetPos Vector3
function Shooting:FireAt(unit, targetPos)
    self.ammo = self.ammo - 1
    self.cooldown = Config.FIRE_COOLDOWN
    self.player:SetAimTarget(targetPos)
    self.player:PlayShoot()
    self.pendingShots = self.pendingShots or {}
    self.pendingShots[#self.pendingShots + 1] = Vector3(targetPos.x, targetPos.y, targetPos.z)
    if self.hud and self.hud.SetAmmo then
        self.hud:SetAmmo(self.ammo)
    end
    if self.ammo <= 0 then
        self:StartReload()
    end
end

-- Emit after animation and gun IK; move new bullets on the next update.
function Shooting:FlushPendingShots()
    local pending = self.pendingShots
    self.pendingShots = nil
    if not pending or self.player.dying then return end
    for _, targetPos in ipairs(pending) do
        self:EmitShot(targetPos)
    end
end

function Shooting:EmitShot(targetPos)
    self.audio:Play("shot")
    local muzzle = self.player:NextGunPos()   -- 一律枪口，人与站在地面时一致
    self.fx:Muzzle(muzzle)

    -- 扇形喷出 pellets 颗（一次扳机只扣 1 发弹药）。单发时沿锁定方向直射（与旧手感
    -- 一致）；多发时以锁定方向为中心、在 SCATTER_SPREAD_DEG 张角内左右均匀铺开，
    -- 每颗各自直线飞出、撞到航道上任一敌人即结算（见 UpdateBullets 的扫掠命中）。
    local dist = (targetPos - muzzle):Length()
    local dir = (targetPos - muzzle):Normalized()
    local pellets = self.pellets or 1
    local pierce = self.pierce or 1
    -- 穿透弹要能一路飞过整条航道，故射程用 ATTACK_RANGE（非穿透时维持旧锁点距离）。
    local bulletRange = pierce > 1 and Config.ATTACK_RANGE or dist
    local spread = Config.SCATTER_SPREAD_DEG
    for i = 1, pellets do
        local dx, dy, dz = dir.x, dir.y, dir.z
        if pellets > 1 then
            -- 绕 Y 轴在 XZ 平面旋转（俯视下的左右扇面）；dy 保持直射仰角不变
            local a = math.rad(-spread * 0.5 + spread * (i - 0.5) / pellets)
            local c, s = math.cos(a), math.sin(a)
            dx = dir.x * c - dir.z * s
            dz = dir.x * s + dir.z * c
        end
        local bulletNode = self.scene:CreateChild("Bullet")
        bulletNode:SetPosition(muzzle)
        -- 曳光弹亮芯：Box.mdl（12 三角面）拉成细长条 + 加色发光材质，LookAt 让长轴对准
        -- 飞行方向（旧实现是 54KB 的 Sphere.mdl 实心球，面数高又不像子弹）。
        local flyDir = Vector3(dx, dy, dz)
        bulletNode:LookAt(muzzle + flyDir, Vector3.UP, TS.WORLD)
        local sm = bulletNode:CreateComponent("StaticModel")
        sm:SetModel(GetResource("Model", Config.BOX_MODEL))
        sm:SetMaterial(GetResource("Material", Config.MAT_BULLET_TRACER))
        sm:SetCastShadows(false)
        bulletNode:SetScale(Vector3(Config.BULLET_BOLT_THICK, Config.BULLET_BOLT_THICK, Config.BULLET_BOLT_LEN))
        if Config.BULLET_TRAIL then
            -- 微火花拖尾：常驻发射器（relative=false 把火星留在世界空间），随子弹 Remove 自动消失
            local trail = bulletNode:CreateComponent("ParticleEmitter")
            trail:SetEffect(GetResource("ParticleEffect", Config.FxTrail.bullet))
        end
        table.insert(self.bullets, {
            node = bulletNode,
            dir = Vector3(dx, dy, dz),
            speed = BULLET_SPEED,
            traveled = 0.0,
            maxDist = bulletRange,
            hitsLeft = pierce,   -- 还能结算几个单位（降到 0 就销毁这颗子弹）
            hit = {},            -- 本颗已命中过的单位集合，防穿透时对同一单位逐帧重复结算
        })
    end

end

--- 子弹飞行与扫掠命中。子弹每帧沿方向推进后，检查航道上是否有未命中过的敌人进入
--- BULLET_HIT_RADIUS——撞到即结算。穿透（hitsLeft>1）时不销毁、继续飞，靠 b.hit 集记
--- 得避免同一单位被重复结算；hitsLeft 耗尽或飞满射程才销毁。于是扇形 + 穿透 =
--- 一次喷出的多颗子弹各串穿一整条线上的敌人（命中广度 × 贯穿深度的乘积）。
--- 无物理模块，故用距离遍历而非射线查询。
---@param dt number
function Shooting:UpdateBullets(dt)
    local r2 = Config.BULLET_HIT_RADIUS * Config.BULLET_HIT_RADIUS
    local units = self.enemies:GetUnits()
    for i = #self.bullets, 1, -1 do
        local b = self.bullets[i]
        local step = b.speed * dt
        local pos = b.node:GetPosition()
        local np = pos + b.dir * step
        b.node:SetPosition(np)
        b.traveled = b.traveled + step

        -- 扫掠：撞到航道上第一个“本颗还未命中过”的非爆桶单位即结算（爆桶不自动当靶，
        -- 保留“只在连锁中炸”的语义）。用 XZ 水平距离（与 NearestTarget 同口径）：子弹平飞
        -- 在枪口高度、敌人节点常记在脚底，若算进 dy 会白白吃掉半径导致漏判。
        local hitUnit = nil
        for _, u in ipairs(units) do
            if u.alive and u.node and u.kind ~= "barrel" and not b.hit[u] then
                local up = u.position
                local ddx = up.x - np.x
                local ddz = up.z - np.z
                if ddx * ddx + ddz * ddz <= r2 then
                    hitUnit = u
                    break
                end
            end
        end

        if hitUnit then
            self:DamageUnit(hitUnit, np, false)
            b.hit[hitUnit] = true
            b.hitsLeft = (b.hitsLeft or 1) - 1
            if b.hitsLeft <= 0 then
                b.node:Remove()
                table.remove(self.bullets, i)
            end
        elseif b.traveled >= b.maxDist then
            -- 未命中且飞满射程 → 销毁（落空的散射弹视觉上就是“喷过头”）
            b.node:Remove()
            table.remove(self.bullets, i)
        end
    end
end

--- 打中单位：结算伤害 + 反馈。
function Shooting:DamageUnit(unit, hitPos, headshot)
    if not unit.alive then return end
    -- 侧边栏回归增益（game/Sidebar.lua）在伤害唯一入口处乘：无宿主/未生效时倍率恒 1.0。
    local result = unit:TakeDamage((self.damage or 1) * Sidebar.DmgMult(), hitPos, false)
    local fb = FEEDBACK[unit.kind] or FEEDBACK.pirate
    local killed = result and result.killed
    local pick = killed and fb.kill or fb.hit

    self.fx:Spawn(pick.fx, hitPos)
    self.audio:Play(pick.snd)
    if self.hud and self.hud.FlashHit then
        self.hud:FlashHit(killed or headshot)
    end
    if result and result.score and result.score > 0 and self.onScore then
        -- 玩家子弹击杀：fromChain=false，它是唯一允许触发连杀爆炸的来源。
        self.onScore(result, unit, headshot, false)
    end
end

---@return number ammo, boolean reloading
function Shooting:GetAmmoState()
    return self.ammo, self.reloading
end

--- 新一局：补满弹药、清装弹、清理残留子弹。开火方式跨局保留（玩家在设置里选过就
--- 一直是那个），只清按住态。
function Shooting:Reset()
    self.pendingShots = nil
    self.ammo = Config.MAG_SIZE
    self.reloading = false
    self.reloadT = 0.0
    self.cooldown = 0.0
    self.triggerHeld = false
    for _, b in ipairs(self.bullets) do
        b.node:Remove()
    end
    self.bullets = {}
    if self.hud and self.hud.SetAmmo then
        self.hud:SetAmmo(self.ammo)
    end
end

return Shooting
