--!strict
--@title: Abilities.BEWARE
--[[
	Drops REAL collidable geometry behind the caster (CanCollide on the "Track" group,
	height tuned to clear the kart wall-sweep threshold) so the chaser's wall-sweep
	bounces off it. Not a Runtime `trap`: that spawns a non-colliding onHit marker.
	The wall placement + reticle therefore stay in the OnActivated closure.
]]

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")
local Karts = require(script.Parent.Util:WaitForChild("Karts"))

local CONFIG = {
	SpawnBehind = 14,
	PopupTime = 0.35,
	Lifetime = 8,
	DescentTime = 0.4,
	ReticleTime = 0.55,
	WallSize = Vector3.new(18, 18, 1),
	TrimSize = Vector3.new(17, 17, 0.6),
	WallRise = 5,
	WallCollisionGroup = "Track",
	WallColor = Color3.fromRGB(170, 75, 50),
	TrimColor = Color3.fromRGB(110, 50, 35),
	Cooldown = 10.0,
}
local OMINOUS = Color3.fromRGB(180, 30, 30)
local DEEP_PURPLE = Color3.fromRGB(60, 10, 60)

local function spawnReticle(targetBody: BasePart)
	local bb = Instance.new("BillboardGui")
	bb.Name = "BewareReticle"
	bb.Size = UDim2.fromOffset(160, 160)
	bb.StudsOffset = Vector3.new(0, 6, 0)
	bb.AlwaysOnTop = true
	bb.LightInfluence = 0
	bb.Adornee = targetBody
	local lbl = Instance.new("TextLabel")
	lbl.Size = UDim2.fromScale(1, 1)
	lbl.BackgroundTransparency = 1
	lbl.Text = "⚠ BEWARE ⚠"
	lbl.TextScaled = true
	lbl.Font = Enum.Font.GothamBlack
	lbl.TextColor3 = Color3.fromRGB(255, 60, 60)
	lbl.TextStrokeTransparency = 0
	lbl.TextStrokeColor3 = Color3.fromRGB(0, 0, 0)
	lbl.Parent = bb
	bb.Parent = targetBody
	local pulse = TweenInfo.new(0.18, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, 2, true)
	TweenService:Create(lbl, pulse, { TextTransparency = 0.4 }):Play()
	TweenService:Create(bb, TweenInfo.new(CONFIG.ReticleTime, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Size = UDim2.fromOffset(220, 220),
	}):Play()
	Debris:AddItem(bb, CONFIG.ReticleTime)
end

-- Dark pulse at the wall landing site (kept in-closure: draws at the wall, not the caster body).
local function darkPulse(pos: Vector3)
	local VFX = require(script.Parent.Util:WaitForChild("VFX"))
	VFX.burstSphere(pos, OMINOUS, 1.5, 9, 0.45)
	VFX.burstRing(pos, DEEP_PURPLE, 1, 13, 0.55)
	task.delay(0.08, function()
		VFX.burstSphere(pos, Color3.fromRGB(20, 0, 0), 0.8, 5, 0.35)
	end)
end

return Runtime.compile({
	Id = "BEWARE",
	Name = "BEWARE",
	Icon = "🚧",
	Description = "Drops a tall brick wall right behind your kart to block whoever's chasing.",
	Cooldown = CONFIG.Cooldown,
	Shape = "self",

	Steps = {
		{ prim = "vfx", on = "client", kind = "sound", at = "caster", volume = 0.85 },
	},

	-- The collidable pop-up/descend wall + reticle: a physical blocker with no Runtime primitive.
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart, body = Karts.onActivatedSetup(ownerId, kartModel)
		if not kart or not body then return end

		local behind = body.CFrame.RightVector
		local behindFlat = Vector3.new(behind.X, 0, behind.Z)
		if behindFlat.Magnitude < 0.01 then behindFlat = Vector3.new(0, 0, -1) end
		behindFlat = behindFlat.Unit

		local centerPos = body.Position + behindFlat * CONFIG.SpawnBehind + Vector3.new(0, CONFIG.WallRise, 0)
		local finalCFrame = CFrame.lookAt(centerPos, centerPos + behindFlat)
		local startCFrame = finalCFrame - Vector3.new(0, CONFIG.WallSize.Y, 0)

		local wall = Instance.new("Part")
		wall.Name = "BewareWall"
		wall.Size = CONFIG.WallSize
		wall.Anchored = true
		wall.CanCollide = true
		wall.CanQuery = true
		wall.CollisionGroup = CONFIG.WallCollisionGroup
		wall.Material = Enum.Material.Brick
		wall.Color = CONFIG.WallColor
		wall.CFrame = startCFrame
		wall.Parent = workspace

		spawnReticle(wall)

		local trim = Instance.new("Part")
		trim.Name = "BewareWallTrim"
		trim.Size = CONFIG.TrimSize
		trim.Anchored = true
		trim.CanCollide = false
		trim.CanQuery = false
		trim.Material = Enum.Material.Brick
		trim.Color = CONFIG.TrimColor
		trim.CFrame = startCFrame * CFrame.new(0, 0, -0.5)
		trim.Parent = wall
		local weld = Instance.new("WeldConstraint")
		weld.Part0 = wall
		weld.Part1 = trim
		weld.Parent = trim

		TweenService:Create(wall, TweenInfo.new(CONFIG.PopupTime, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
			CFrame = finalCFrame,
		}):Play()
		TweenService:Create(trim, TweenInfo.new(CONFIG.PopupTime, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
			CFrame = finalCFrame * CFrame.new(0, 0, -0.5),
		}):Play()

		task.delay(CONFIG.PopupTime, function()
			if wall.Parent then darkPulse(wall.Position) end
		end)

		task.delay(CONFIG.Lifetime - CONFIG.DescentTime, function()
			if not wall.Parent then return end
			local sinkTarget = finalCFrame - Vector3.new(0, CONFIG.WallSize.Y, 0)
			TweenService:Create(wall, TweenInfo.new(CONFIG.DescentTime, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
				CFrame = sinkTarget,
			}):Play()
			if trim.Parent then
				TweenService:Create(trim, TweenInfo.new(CONFIG.DescentTime, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
					CFrame = sinkTarget * CFrame.new(0, 0, -0.5),
				}):Play()
			end
		end)
		Debris:AddItem(wall, CONFIG.Lifetime)
	end,
})
