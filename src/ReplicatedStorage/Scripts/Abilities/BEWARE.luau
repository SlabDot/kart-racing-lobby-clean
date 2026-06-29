--!strict
--@title: Abilities.BEWARE
-- Drops a collidable wall (Track collision group) behind the caster.

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local MatchScene = require(script.Parent.Parent:WaitForChild("MatchScene"))

local CONFIG = {
	SpawnBehind = 14,
	PopupTime = 0.35,
	Lifetime = 8,
	DescentTime = 0.4,
	WallSize = Vector3.new(18, 18, 1),
	TrimSize = Vector3.new(17, 17, 0.6),
	WallRise = 5,
	WallCollisionGroup = "Track",
	WallModelPath = "Models/BewareDefault",
	WallModelYawOffsetDeg = 90, -- broad face blocks across the track
	VfxPath = "VFX/Beware",
	WallColor = Color3.fromRGB(170, 75, 50),
	TrimColor = Color3.fromRGB(110, 50, 35),
	Cooldown = 10.0,
}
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

	Preview = function(kart, kit, ctx)
		-- wall + VFX go IN FRONT of the kart (at its true front); the 3/4 freeze keeps both in view
		if not kit.dropModel("Models/BewareDefault", "kartfront", 2.0) then
			kit.prop({ size = Vector3.new(18, 18, 1), color = CONFIG.WallColor, material = Enum.Material.Brick, back = -14, life = 2.0 })
		end
		kit.vfx("Beware", "front")
		kit.sound("Spawn", 0.85)
		-- One motion at a time (latest-wins): jolt from the slam, then settle into a lean-back.
		kit.shake(1.6, 0.3)
		task.delay(0.3, function()
			kit.lean(6, 0, 0.15, 0.6)
		end)
	end,

	Steps = {},

	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart, body = Karts.onActivatedSetup(ownerId, kartModel)
		if not kart or not body then return end

		local behind = body.CFrame.RightVector
		local behindFlat = Vector3.new(behind.X, 0, behind.Z)
		if behindFlat.Magnitude < 0.01 then behindFlat = Vector3.new(0, 0, -1) end
		behindFlat = behindFlat.Unit

		-- root = parent/despawn handle; primary = collidable part we tween.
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

		-- Rise distance = wall height, so it starts fully underground and sinks fully on retract.
		local riseDist = primary.Size.Y
		local centerPos = body.Position + behindFlat * CONFIG.SpawnBehind + Vector3.new(0, CONFIG.WallRise, 0)
		local finalCFrame = CFrame.lookAt(centerPos, centerPos + behindFlat)
		local startCFrame = finalCFrame - Vector3.new(0, riseDist, 0)

		primary.CFrame = startCFrame * spin
		root.Parent = MatchScene.localVfxParent()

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
