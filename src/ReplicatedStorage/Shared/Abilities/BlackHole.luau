--!strict
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")
local Debris = game:GetService("Debris")

local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Scope = require(script.Parent.Util:WaitForChild("Scope"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))

local SUCTION_DURATION = 4.0
local COLLAPSE_DURATION = 0.5
-- Only karts within LAUNCH_RADIUS of the hole at collapse get flung. The
-- suction radius itself now lives in Effects' Vortex kind (server-stamped,
-- radius-gated each tick), so it isn't duplicated here.
local LAUNCH_RADIUS = 34
-- Fling velocities (studs/sec): outward shove + upward kick at collapse. Tuned
-- big -- after being whirled into the throat, the collapse should YEET the
-- victims up and out for a dramatic payoff (they keep air control on the way).
local LAUNCH_OUT_SPEED = 65
local LAUNCH_UP_SPEED = 58

-- Where the hole sits relative to the activator: 12 studs behind, 2 up so
-- it hovers at kart-eye-level. Shared by the server gameplay stamp and the
-- per-client visual so both land in the same spot.
local function holePosition(body: BasePart): Vector3
	return body.Position - body.CFrame.LookVector * 12 + Vector3.new(0, 2, 0)
end

local CORE_COLOR = Color3.fromRGB(40, 20, 80)
local DISC_COLOR = Color3.fromRGB(170, 70, 230)

-- Procedural fallback vortex: stacked translucent neon discs that spin
-- at varying rates. Looks like a layered accretion disc + event horizon.
-- Returns the holder Part (caller welds it / parents it).
local function buildProceduralVortex(scope: any, holePos: Vector3): BasePart
	local holder = Instance.new("Part")
	holder.Name = "BlackHoleVortexHolder"
	holder.Size = Vector3.new(0.1, 0.1, 0.1)
	holder.Transparency = 1
	holder.Anchored = true
	holder.CanCollide = false
	holder.CanQuery = false
	holder.CanTouch = false
	holder.Massless = true
	holder.CFrame = CFrame.new(holePos)
	holder.Parent = workspace
	scope:Add(holder)

	-- Three discs of increasing radius, decreasing opacity, opposite
	-- spin per layer for that "things are wrong here" parallax.
	local discs: { { part: BasePart, rate: number } } = {}
	local sizes = { 6, 11, 16 }
	local transparencies = { 0.1, 0.4, 0.7 }
	local rates = { 8, -5, 12 }
	for i = 1, 3 do
		local d = Instance.new("Part")
		d.Shape = Enum.PartType.Cylinder
		d.Material = Enum.Material.Neon
		d.Color = if i == 1 then CORE_COLOR else DISC_COLOR
		d.Transparency = transparencies[i]
		d.Size = Vector3.new(0.6, sizes[i] * 2, sizes[i] * 2)
		d.Anchored = true
		d.CanCollide = false
		d.CanQuery = false
		d.CanTouch = false
		d.Massless = true
		d.CFrame = CFrame.new(holePos) * CFrame.Angles(0, 0, math.rad(90))
		d.Parent = workspace
		scope:Add(d)
		table.insert(discs, { part = d, rate = rates[i] })
	end

	-- Inflow particles streaming toward the center.
	local att = Instance.new("Attachment")
	att.Parent = holder
	local pe = Instance.new("ParticleEmitter")
	pe.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	pe.Color = ColorSequence.new(DISC_COLOR)
	pe.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.2),
		NumberSequenceKeypoint.new(1, 1),
	})
	pe.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1.4),
		NumberSequenceKeypoint.new(1, 0.1),
	})
	pe.Lifetime = NumberRange.new(0.6, 1.0)
	pe.Rate = 80
	pe.Speed = NumberRange.new(0, 0)
	pe.SpreadAngle = Vector2.new(180, 180)
	pe.LightEmission = 0.6
	-- Acceleration toward center is faked: emit ring-wide and let
	-- short lifetimes shrink them; Drag pulls them in.
	pe.Drag = 5
	pe.EmissionDirection = Enum.NormalId.Top
	pe.Parent = att

	-- Spin connection. Scope owns the disconnect.
	local spin = 0
	scope:Connect(RunService.Heartbeat, function(dt: number)
		if not holder.Parent then return end
		spin += dt
		for _, layer in discs do
			if layer.part.Parent then
				layer.part.CFrame = CFrame.new(holePos)
					* CFrame.Angles(0, spin * layer.rate, 0)
					* CFrame.Angles(0, 0, math.rad(90))
			end
		end
	end)

	return holder
end

return {
	Id = "BlackHole",
	Name = "Black Hole",
	Icon = "🕳️",
	Description = "Drops a singularity behind you that sucks in racers, then flings them.",
	Cooldown = 18.0,
	-- Authoritative gameplay. Stamp a Vortex pull (toward the hole) on every
	-- opponent for the suction window; each victim's own integrator reads the
	-- stamp and drags itself in, radius-gated per tick. At the deadline, fling
	-- whoever's still near the throat up and outward. Runs once on the server;
	-- the attribute writes replicate so every client's sim agrees.
	OnServerActivated = function(ownerId: number)
		local activator = Karts.findByOwner(ownerId)
		local body = Karts.getBody(activator)
		if not body then return end
		local holePos = holePosition(body)

		for _, opp in Karts.opponents(ownerId) do
			Effects.singularity(opp.kart, holePos, SUCTION_DURATION)
		end

		task.delay(SUCTION_DURATION, function()
			for _, opp in Karts.opponents(ownerId) do
				if not opp.body.Parent then continue end
				-- Clear the pull first so this tick is a clean launch, not a
				-- tug-of-war between Vortex (order 15) and Fling (order 65).
				Effects.clear(opp.kart, "Vortex")
				local away = opp.body.Position - holePos
				local flat = Vector3.new(away.X, 0, away.Z)
				if flat.Magnitude > LAUNCH_RADIUS then continue end
				-- Degenerate (kart sitting on the throat): pick an arbitrary
				-- horizontal so it still gets thrown somewhere.
				local dir = if flat.Magnitude > 1e-3 then flat.Unit else Vector3.new(1, 0, 0)
				Effects.fling(opp.kart, dir, LAUNCH_OUT_SPEED, LAUNCH_UP_SPEED)
			end
		end)
	end,
	OnActivated = function(ownerId: number, _abilityId: string, _kartModel: Model?)
		local activator = Karts.findByOwner(ownerId)
		local body = Karts.getBody(activator)
		if not body then return end

		local scope = Scope.new()

		-- Same spot the server stamps the Vortex pull toward (behind the kart).
		local holePos = holePosition(body)

		-- Asset model first; on miss, build the procedural layered vortex.
		local assetVortex = Assets.get("BlackHole", "Models/Vortex")
		local vortexAnchor: BasePart? = nil
		if assetVortex then
			if assetVortex:IsA("Model") then
				if assetVortex.PrimaryPart then
					assetVortex:PivotTo(CFrame.new(holePos))
				end
				assetVortex.Parent = workspace
				scope:Add(assetVortex)
			elseif assetVortex:IsA("BasePart") then
				assetVortex.Anchored = true
				assetVortex.CanCollide = false
				assetVortex.CanQuery = false
				assetVortex.CanTouch = false
				assetVortex.CFrame = CFrame.new(holePos)
				assetVortex.Parent = workspace
				scope:Add(assetVortex)
				vortexAnchor = assetVortex
			else
				assetVortex.Parent = workspace
				scope:Add(assetVortex)
			end
		else
			vortexAnchor = buildProceduralVortex(scope, holePos)
		end

		-- Sustained ambient hum: asset Sound preferred. Fallback uses a
		-- low-pitched looped sound on a temp anchor at the hole so it
		-- spatializes from the right place.
		local humAnchor = vortexAnchor or (function()
			local a = Instance.new("Part")
			a.Size = Vector3.new(0.1, 0.1, 0.1)
			a.Transparency = 1
			a.Anchored = true
			a.CanCollide = false
			a.CanQuery = false
			a.CanTouch = false
			a.CFrame = CFrame.new(holePos)
			a.Parent = workspace
			scope:Add(a)
			return a
		end)()
		if not Assets.playSound("BlackHole", "Hum", humAnchor, 0.8) then
			local hum = Instance.new("Sound")
			hum.SoundId = "rbxassetid://9046447293"
			hum.Volume = 0.6
			hum.Looped = true
			hum.RollOffMaxDistance = 80
			hum.Parent = humAnchor
			hum:Play()
			scope:Add(hum)
		end

		-- Gameplay (suction + fling) is server-driven via Effects; this client
		-- path only owns the visuals. At the suction deadline, collapse them.
		task.delay(SUCTION_DURATION, function()
			-- Collapse visuals: fade every BasePart we spawned inside the
			-- scope. Scope:Clean will Destroy them when the timer hits.
			for _, item in (scope :: any).items do
				if typeof(item) == "Instance" and item:IsA("BasePart") then
					TweenService:Create(
						item,
						TweenInfo.new(0.3, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
						{ Size = Vector3.new(0.1, 0.1, 0.1), Transparency = 1 }
					):Play()
				end
			end

			task.delay(COLLAPSE_DURATION, function()
				scope:Clean()
			end)
		end)
	end,
}
