--!strict
--@title: Abilities.BEWARE
--[[
	Drops REAL collidable geometry behind the caster (CanCollide on the "Track" group,
	height tuned to clear the kart wall-sweep threshold) so the chaser's wall-sweep
	bounces off it. Not a Runtime `trap`: that spawns a non-colliding onHit marker.
	The wall placement therefore stays in the OnActivated closure; all cosmetics are
	authored assets (Models/BewareDefault + VFX/Beware), no procedural VFX.
]]

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))

local CONFIG = {
	SpawnBehind = 14,
	PopupTime = 0.35,
	Lifetime = 8,
	DescentTime = 0.4,
	WallSize = Vector3.new(18, 18, 1),
	TrimSize = Vector3.new(17, 17, 0.6),
	WallRise = 5,
	WallCollisionGroup = "Track",
	-- Authored blocker (a brick + warning beam) at AbilityAssets/BEWARE/Models/BewareDefault.
	-- Used if present; otherwise the procedural brick below. Its main part becomes
	-- the Track-group collider; the beam + attachments ride it (so we just move the part).
	WallModelPath = "Models/BewareDefault",
	-- Spin the authored wall so its broad face blocks ACROSS the track. This model's
	-- thin axis is X while the procedural one is Z, so 90° lines them up — flip to
	-- -90 / 0 / 180 if the wall faces the wrong way.
	WallModelYawOffsetDeg = 90,
	-- Authored warning-sign VFX (an Attachment of emitters) at BEWARE/VFX/Beware.
	-- Mounted onto the wall part and switched on for the wall's life. Optional.
	VfxPath = "VFX/Beware",
	WallColor = Color3.fromRGB(170, 75, 50),
	TrimColor = Color3.fromRGB(110, 50, 35),
	Cooldown = 10.0,
}
-- Mount the authored warning-sign VFX (BEWARE/VFX/Beware — an Attachment of
-- emitters) onto the wall part and switch it on for the wall's life. No-op if it
-- isn't authored (the wall just rises without the warning glow).
local function mountBewareVfx(primary: BasePart)
	local vfx = Assets.get("BEWARE", CONFIG.VfxPath)
	if not vfx then return end
	vfx.Parent = primary
	local function enable(d: Instance)
		if d:IsA("ParticleEmitter") then d.Enabled = true end
	end
	enable(vfx)
	for _, d in vfx:GetDescendants() do enable(d) end
end

return Runtime.compile({
	Id = "BEWARE",
	Name = "BEWARE",
	Icon = "🚧",
	Description = "Drops a tall brick wall right behind your kart to block whoever's chasing.",
	Cooldown = CONFIG.Cooldown,
	Shape = "self",

	-- No declarative Steps: all cosmetics are authored assets played in OnActivated
	-- (the Spawn sound + VFX/Beware). The old kind="sound" step had no id and fired
	-- VfxKit's FALLBACK_SOUND (an explosion), so it's gone.
	Steps = {},

	-- The collidable pop-up/descend wall + reticle: a physical blocker with no Runtime primitive.
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart, body = Karts.onActivatedSetup(ownerId, kartModel)
		if not kart or not body then return end

		local behind = body.CFrame.RightVector
		local behindFlat = Vector3.new(behind.X, 0, behind.Z)
		if behindFlat.Magnitude < 0.01 then behindFlat = Vector3.new(0, 0, -1) end
		behindFlat = behindFlat.Unit

		-- Build the blocker: the authored Models/BewareDefault (brick + warning beam)
		-- if present, else a procedural brick + trim. Either way we end with `root`
		-- (to parent / despawn) and `primary` (the collidable part we tween up/down);
		-- any extra authored parts ride `primary` via welds, so we only move the part.
		local root: Instance
		local primary: BasePart
		local spin = CFrame.identity

		local authored = Assets.get("BEWARE", CONFIG.WallModelPath)
		if authored and authored:IsA("Model") then
			local prim = authored.PrimaryPart or authored:FindFirstChildWhichIsA("BasePart")
			if prim then
				authored.PrimaryPart = prim
				for _, d in authored:GetDescendants() do
					if d:IsA("BasePart") then
						d.CanQuery = false
						d.CanTouch = false
						if d ~= prim then
							d.Anchored = false
							d.CanCollide = false
							local w = Instance.new("WeldConstraint")
							w.Part0 = prim
							w.Part1 = d
							w.Parent = d
						end
					end
				end
				prim.Anchored = true
				prim.CanCollide = true
				prim.CanQuery = true
				prim.CollisionGroup = CONFIG.WallCollisionGroup
				root, primary = authored, prim
				spin = CFrame.Angles(0, math.rad(CONFIG.WallModelYawOffsetDeg), 0)
			else
				authored:Destroy()
			end
		end

		if not primary then
			local wall = Instance.new("Part")
			wall.Name = "BewareWall"
			wall.Size = CONFIG.WallSize
			wall.Anchored = true
			wall.CanCollide = true
			wall.CanQuery = true
			wall.CollisionGroup = CONFIG.WallCollisionGroup
			wall.Material = Enum.Material.Brick
			wall.Color = CONFIG.WallColor

			local trim = Instance.new("Part")
			trim.Name = "BewareWallTrim"
			trim.Size = CONFIG.TrimSize
			trim.Anchored = false
			trim.CanCollide = false
			trim.CanQuery = false
			trim.Material = Enum.Material.Brick
			trim.Color = CONFIG.TrimColor
			trim.CFrame = wall.CFrame * CFrame.new(0, 0, -0.5)
			trim.Parent = wall
			local weld = Instance.new("WeldConstraint")
			weld.Part0 = wall
			weld.Part1 = trim
			weld.Parent = trim

			root, primary = wall, wall
		end

		-- Rise distance = the wall's actual height, so it starts fully underground and
		-- sinks fully on retract regardless of authored vs procedural size.
		local riseDist = primary.Size.Y
		local centerPos = body.Position + behindFlat * CONFIG.SpawnBehind + Vector3.new(0, CONFIG.WallRise, 0)
		local finalCFrame = CFrame.lookAt(centerPos, centerPos + behindFlat)
		local startCFrame = finalCFrame - Vector3.new(0, riseDist, 0)

		primary.CFrame = startCFrame * spin
		root.Parent = workspace

		mountBewareVfx(primary)
		Assets.playSound("BEWARE", "Spawn", primary, 0.85)

		TweenService:Create(primary, TweenInfo.new(CONFIG.PopupTime, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
			CFrame = finalCFrame * spin,
		}):Play()

		task.delay(CONFIG.Lifetime - CONFIG.DescentTime, function()
			if not primary.Parent then return end
			TweenService:Create(primary, TweenInfo.new(CONFIG.DescentTime, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
				CFrame = startCFrame * spin,
			}):Play()
		end)
		Debris:AddItem(root, CONFIG.Lifetime)
	end,
})
