--!strict
--@title: Abilities.FreakyFriday

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))
local Scope = require(script.Parent.Util:WaitForChild("Scope"))

local RANGE = 60
local WINDUP = 0.4
local SWAP_TIME = 0.3
local SETTLE = 0.3
local SWIRL_PRIMARY = Color3.fromRGB(255, 100, 200)
local SWIRL_SECONDARY = Color3.fromRGB(130, 70, 255)
local SPARK_COLOR = Color3.fromRGB(255, 220, 120)
local FADE_ATTR = "FreakyFridayOrigTransparency"

local function spawnSwirl(parent: Instance, pos: Vector3, color: Color3, startT: number): (Part, RBXScriptConnection)
	local p = Instance.new("Part")
	p.Shape = Enum.PartType.Cylinder
	p.Size = Vector3.new(0.3, 5, 5)
	p.Material = Enum.Material.Neon
	p.Color = color
	p.Transparency = 0.2
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CFrame = CFrame.new(pos) * CFrame.Angles(0, 0, math.rad(90))
	p.Parent = parent
	local conn
	conn = RunService.Heartbeat:Connect(function()
		if not p.Parent then return end
		local elapsed = os.clock() - startT
		p.CFrame = CFrame.new(p.Position) * CFrame.Angles(0, elapsed * 8, 0) * CFrame.Angles(0, 0, math.rad(90))
	end)
	VFX.burstSphere(pos, color, 1, 6, 0.45)
	VFX.burstRing(pos, color, 0.5, 5, 0.5)
	return p, conn
end

local function fadeOut(model: Model, time: number)
	local ti = TweenInfo.new(time, Enum.EasingStyle.Sine)
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			if d:GetAttribute(FADE_ATTR) == nil then d:SetAttribute(FADE_ATTR, d.Transparency) end
			TweenService:Create(d, ti, { Transparency = 1 }):Play()
		end
	end
end

local function fadeIn(model: Model, time: number)
	local ti = TweenInfo.new(time, Enum.EasingStyle.Sine)
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			local orig = d:GetAttribute(FADE_ATTR)
			local target = if typeof(orig) == "number" then orig else 0
			TweenService:Create(d, ti, { Transparency = target }):Play()
			d:SetAttribute(FADE_ATTR, nil)
		end
	end
end

local function streakBeam(bodyA: BasePart, bodyB: BasePart, color: Color3): (Beam, Attachment, Attachment)
	local attA = Instance.new("Attachment")
	attA.Name = "FreakyFridayBeamA"
	attA.Parent = bodyA
	local attB = Instance.new("Attachment")
	attB.Name = "FreakyFridayBeamB"
	attB.Parent = bodyB
	local beam = Instance.new("Beam")
	beam.Attachment0 = attA
	beam.Attachment1 = attB
	beam.LightEmission = 1
	beam.LightInfluence = 0
	beam.FaceCamera = true
	beam.Width0 = 1.6
	beam.Width1 = 1.6
	beam.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	beam.TextureSpeed = 3
	beam.TextureLength = 2
	beam.Color = ColorSequence.new(color)
	beam.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.1),
		NumberSequenceKeypoint.new(0.5, 0.35),
		NumberSequenceKeypoint.new(1, 0.1),
	})
	beam.Parent = bodyA
	return beam, attA, attB
end

local function settlingSparks(pos: Vector3)
	for _ = 1, 8 do
		local s = Instance.new("Part")
		s.Size = Vector3.new(0.25, 0.25, 0.25)
		s.Shape = Enum.PartType.Ball
		s.Material = Enum.Material.Neon
		s.Color = SPARK_COLOR
		s.Anchored = true
		s.CanCollide = false
		s.CanQuery = false
		s.CanTouch = false
		local off = Vector3.new(math.random(-25, 25) / 10, math.random(0, 30) / 10, math.random(-25, 25) / 10)
		s.CFrame = CFrame.new(pos + off)
		s.Parent = workspace
		TweenService:Create(s, TweenInfo.new(0.5, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
			Transparency = 1,
			Size = Vector3.new(0.05, 0.05, 0.05),
			CFrame = s.CFrame + Vector3.new(0, 1.5, 0),
		}):Play()
		Debris:AddItem(s, 0.6)
	end
end

return Runtime.compile({
	Id = "FreakyFriday",
	Name = "Freaky Friday",
	Icon = "🔄",
	Description = "Swap places with the nearest opponent in range.",
	Cooldown = 20.0,
	Shape = "nearest",
	Range = RANGE,
	requireTarget = true,

	Steps = {
		{ prim = "vfx", on = "client", kind = "burst", at = "victim", color = SWIRL_SECONDARY, from = 1, to = 6, time = 0.45 },
		{ prim = "vfx", on = "client", kind = "ring", at = "victim", color = SWIRL_SECONDARY, from = 0.5, to = 5, time = 0.5 },
		{ prim = "vfx", on = "client", kind = "burst", at = "caster", color = SWIRL_PRIMARY, from = 1, to = 6, time = 0.45 },
		{ prim = "vfx", on = "client", kind = "ring", at = "caster", color = SWIRL_PRIMARY, from = 0.5, to = 5, time = 0.5 },
		{ prim = "vfx", on = "client", kind = "sound", at = "victim", volume = 0.8 },
		{ prim = "vfx", on = "client", kind = "sound", at = "caster", volume = 0.8 },
	},

	-- The swap: teleport caster + victim to each other's runtime position, deferred by
	-- WINDUP. Authoritative (Effects.teleport hard-sets state.position; a client CFrame
	-- tween would be overwritten by the integrator).
	OnServerActivated = function(ownerId: number, ctx: any)
		local activator = Karts.findByOwner(ownerId)
		if not activator then return end
		local actBody = Karts.getBody(activator)
		if not actBody then return end
		local targetKart: Model? = nil
		if ctx and ctx.forcedVictimId then
			targetKart = Karts.findByOwner(ctx.forcedVictimId)
		else
			local nearest = Karts.findNearestOpponent(activator, ownerId, RANGE)
			targetKart = if nearest then nearest.kart else nil
		end
		local targetBody = Karts.getBody(targetKart)
		if not targetKart or not targetBody then return end

		local actPos = actBody.Position
		local tgtPos = targetBody.Position
		task.delay(WINDUP, function()
			if not actBody.Parent or not targetBody.Parent then return end
			Effects.teleport(activator, tgtPos)
			Effects.teleport(targetKart :: Model, actPos)
		end)
	end,

	OnActivated = function(ownerId: number, _abilityId: string, _kartModel: Model?, ctx: any)
		local activator = Karts.findByOwner(ownerId)
		if not activator then return end
		local actBody = Karts.getBody(activator)
		if not actBody then return end

		local bestKart: Model? = nil
		if ctx and ctx.forcedVictimId then
			bestKart = Karts.findByOwner(ctx.forcedVictimId)
		else
			local nearest = Karts.findNearestOpponent(activator, ownerId, RANGE)
			bestKart = if nearest then nearest.kart else nil
		end
		local bestBody = Karts.getBody(bestKart)
		if not bestKart or not bestBody then return end

		local actPos = actBody.Position
		local tgtPos = bestBody.Position
		local scope = Scope.new()
		local syncT = os.clock()
		local swirlA, connA = spawnSwirl(workspace, actPos, SWIRL_PRIMARY, syncT)
		local swirlB, connB = spawnSwirl(workspace, tgtPos, SWIRL_SECONDARY, syncT)
		scope:Add(swirlA)
		scope:Add(swirlB)
		scope:Add(connA)
		scope:Add(connB)

		local beam, beamA, beamB = streakBeam(actBody, bestBody, SWIRL_PRIMARY)
		scope:Add(beam)
		scope:Add(beamA)
		scope:Add(beamB)
		scope:CleanAfter(WINDUP + SWAP_TIME + SETTLE + 0.5)

		fadeOut(activator, WINDUP)
		fadeOut(bestKart, WINDUP)

		local activatorRef = activator
		local targetRef = bestKart
		local actBodyRef = actBody
		local tgtBodyRef = bestBody
		task.delay(WINDUP, function()
			if not actBodyRef.Parent or not tgtBodyRef.Parent then
				scope:Clean()
				return
			end
			task.delay(SWAP_TIME, function()
				if activatorRef.Parent then fadeIn(activatorRef, 0.2) end
				if targetRef.Parent then fadeIn(targetRef, 0.2) end
				if actBodyRef.Parent then settlingSparks(actBodyRef.Position) end
				if tgtBodyRef.Parent then settlingSparks(tgtBodyRef.Position) end
				TweenService:Create(beam, TweenInfo.new(SETTLE, Enum.EasingStyle.Sine), { Width0 = 0, Width1 = 0 }):Play()
				task.delay(SETTLE, function()
					connA:Disconnect()
					connB:Disconnect()
					local fade = TweenInfo.new(0.3, Enum.EasingStyle.Quad)
					if swirlA:IsA("BasePart") then TweenService:Create(swirlA, fade, { Transparency = 1 }):Play() end
					if swirlB:IsA("BasePart") then TweenService:Create(swirlB, fade, { Transparency = 1 }):Play() end
				end)
			end)
		end)
	end,
})
