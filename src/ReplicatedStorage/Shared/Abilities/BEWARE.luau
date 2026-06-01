--!strict
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")

local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))

-- Tunables. Wall HEIGHT matters for detection, not just looks: the kart
-- wall-sweep (Kart/WallClassify.isWall) only treats a part as a wall when
-- its top rises >= MIN_WALL_HEIGHT_ABOVE_KART (5) studs above the kart's
-- Y -- anything shorter is classified as a drive-over curb and the kart
-- passes straight through it. The old 6-tall wall centered just above the
-- kart topped out ~4 studs up, under the threshold, so karts drove over
-- it. WallRise lifts the center so the bottom sinks into the ground and
-- the top clears the threshold with margin.
local CONFIG = {
	-- Studs behind the activator's own kart to drop the wall. No targeting:
	-- it's a defensive trap planted behind you to block whoever's chasing.
	SpawnBehind = 14,
	PopupTime = 0.35,
	Lifetime = 8,
	DescentTime = 0.4,
	ReticleTime = 0.55,

	WallSize = Vector3.new(18, 18, 1),
	TrimSize = Vector3.new(17, 17, 0.6),
	WallRise = 5,
	-- Static blocking-geometry group so the wall reads to the kart's collision
	-- detection exactly like authored track walls (the overlap probe queries
	-- the "Probes" group, which collides with "Track"). The forward sweep is
	-- group-agnostic raycast, so this is belt-and-suspenders on top of HEIGHT.
	WallCollisionGroup = "Track",

	WallColor = Color3.fromRGB(170, 75, 50),
	TrimColor = Color3.fromRGB(110, 50, 35),

	Cooldown = 10.0,
}

-- Back-compat locals so the existing body reads cleanly.
local SPAWN_BEHIND = CONFIG.SpawnBehind
local POPUP_TIME = CONFIG.PopupTime
local LIFETIME = CONFIG.Lifetime
local DESCENT_TIME = CONFIG.DescentTime
local RETICLE_TIME = CONFIG.ReticleTime
local WALL_SIZE = CONFIG.WallSize
local TRIM_SIZE = CONFIG.TrimSize
local WALL_RISE = CONFIG.WallRise
local WALL_COLLISION_GROUP = CONFIG.WallCollisionGroup

local OMINOUS = Color3.fromRGB(180, 30, 30)
local DEEP_PURPLE = Color3.fromRGB(60, 10, 60)

-- Ominous reticle billboard that hovers above the wall, scaling in,
-- then pulses red, then dissolves -- a "BEWARE" sign on the obstacle.
-- Procedural fallback used when the artist hasn't authored a Reticle
-- asset under BEWARE/VFX/Reticle.
local function spawnReticle(targetBody: BasePart, skinId: string?)
	if Assets.spawnVFX("BEWARE", "Reticle", targetBody, CFrame.new(), RETICLE_TIME, skinId) then
		return
	end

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

	-- Pulse: alternate textcolor between red and dark, scaling the
	-- billboard for a heartbeat effect.
	local pulse = TweenInfo.new(0.18, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, 2, true)
	TweenService:Create(lbl, pulse, { TextTransparency = 0.4 }):Play()
	TweenService:Create(bb, TweenInfo.new(RETICLE_TIME, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Size = UDim2.fromOffset(220, 220),
	}):Play()
	Debris:AddItem(bb, RETICLE_TIME)
end

local function darkPulse(pos: Vector3, skinId: string?)
	if Assets.spawnVFX("BEWARE", "DarkPulse", workspace, CFrame.new(pos), 0.8, skinId) then
		return
	end
	VFX.burstSphere(pos, OMINOUS, 1.5, 9, 0.45)
	VFX.burstRing(pos, DEEP_PURPLE, 1, 13, 0.55)
	-- Why: secondary inner burst sells the "impact" beat against the ring.
	task.delay(0.08, function()
		VFX.burstSphere(pos, Color3.fromRGB(20, 0, 0), 0.8, 5, 0.35)
	end)
end

return {
	Id = "BEWARE",
	Name = "BEWARE",
	Icon = "🚧",
	Description = "Drops a tall brick wall right behind your kart to block whoever's chasing.",
	Cooldown = CONFIG.Cooldown,
	Config = CONFIG,
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart, body = Karts.onActivatedSetup(ownerId, kartModel)
		if not kart or not body then return end

		-- Per-kart cosmetic skin slot for authored wall/sound variants.
		local skinId = Karts.getSkin(kart, "BEWARE")

		-- Jumpscare sound on cast -- a beat of "oh no" for anyone tailing.
		Assets.playSoundWithFallback("BEWARE", "Jumpscare", body, 0.85, "rbxassetid://138081500", 0.75, skinId)

		-- Place the wall BEHIND the activator's own kart. Visual front is
		-- local -X, so the REAR is local +X = +RightVector (same convention
		-- BalloonBoost's back-mount uses). Strip pitch/roll so the wall
		-- stands vertically regardless of kart tilt.
		local behind = body.CFrame.RightVector
		local behindFlat = Vector3.new(behind.X, 0, behind.Z)
		if behindFlat.Magnitude < 0.01 then
			behindFlat = Vector3.new(0, 0, -1)
		end
		behindFlat = behindFlat.Unit

		local centerPos = body.Position + behindFlat * SPAWN_BEHIND + Vector3.new(0, WALL_RISE, 0)
		-- Face the wall across the chaser's path (look along the kart's
		-- travel axis) so its broad face blocks them, not its thin edge.
		local finalCFrame = CFrame.lookAt(centerPos, centerPos + behindFlat)
		-- Start fully buried (drop by the wall's own height) so the pop-up
		-- rises the whole thing out of the ground, not just a sliver.
		local startCFrame = finalCFrame - Vector3.new(0, WALL_SIZE.Y, 0)

		local wall = Instance.new("Part")
		wall.Name = "BewareWall"
		wall.Size = WALL_SIZE
		wall.Anchored = true
		wall.CanCollide = true
		wall.CanQuery = true
		wall.CollisionGroup = WALL_COLLISION_GROUP
		wall.Material = Enum.Material.Brick
		wall.Color = CONFIG.WallColor
		wall.CFrame = startCFrame
		wall.Parent = workspace

		-- "BEWARE" warning sign hovering over the wall itself.
		spawnReticle(wall, skinId)

		-- Trim part sits ~just in front of the wall face and is slightly smaller
		-- and darker -- gives the wall some readable depth at a glance.
		local trim = Instance.new("Part")
		trim.Name = "BewareWallTrim"
		trim.Size = TRIM_SIZE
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

		TweenService:Create(wall, TweenInfo.new(POPUP_TIME, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
			CFrame = finalCFrame,
		}):Play()
		-- Trim is welded but anchored, so animate it in parallel.
		TweenService:Create(trim, TweenInfo.new(POPUP_TIME, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
			CFrame = finalCFrame * CFrame.new(0, 0, -0.5),
		}):Play()

		-- Dark-pulse burst at the wall's landing site when it finishes
		-- popping up. Coincides with the reticle's final beat.
		task.delay(POPUP_TIME, function()
			if wall.Parent then
				darkPulse(wall.Position, skinId)
			end
		end)

		-- Quick descent in the final stretch so removal isn't a hard pop.
		task.delay(LIFETIME - DESCENT_TIME, function()
			if not wall.Parent then return end
			local sinkTarget = finalCFrame - Vector3.new(0, WALL_SIZE.Y, 0)
			TweenService:Create(wall, TweenInfo.new(DESCENT_TIME, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
				CFrame = sinkTarget,
			}):Play()
			if trim.Parent then
				TweenService:Create(trim, TweenInfo.new(DESCENT_TIME, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
					CFrame = sinkTarget * CFrame.new(0, 0, -0.5),
				}):Play()
			end
		end)
		Debris:AddItem(wall, LIFETIME)
	end,
}
