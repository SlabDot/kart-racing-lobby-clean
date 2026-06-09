--!strict
--@title: Abilities.BlackHole
--[[
	Suction + fling stay in OnServerActivated, not effect steps: the pull targets an
	OFFSET throat (12 behind + 2 up), not the caster body, and Phase 2 flings ONLY the
	survivors still within LaunchRadius at the deadline — a deferred, position-gated pass
	with no step equivalent.

	Cosmetics are AUTHORED ONLY — no procedural fallback. The distortion aura
	(Models/BlackholeAura) + every node in the VFX folder are spawned at the throat with
	their emitters/highlights switched on, and Sounds/Hum loops. If an asset is missing,
	that piece simply doesn't appear.
]]

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local RunService = game:GetService("RunService")
local Players = game:GetService("Players")
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Scope = require(script.Parent.Util:WaitForChild("Scope"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))

local ABILITY_ID = "BlackHole"
local CONFIG = {
	SuctionDuration = 4.0,
	CollapseDuration = 0.5,
	LaunchRadius = 34,
	LaunchOutSpeed = 65,
	LaunchUpSpeed = 58,
	HoleBehindStuds = 12,
	HoleLiftStuds = 2,
	-- Screen distortion + FOV "spaghettification" warp, ramped by how close the AFFECTED
	-- kart is to the throat (not the camera) — so it hits whenever you're caught, even
	-- looking away.
	DistortRadius = 55, -- distance at which the distortion starts ramping in
	DistortMaxBlur = 24, -- BlurEffect size at the centre
	DistortMaxFov = 35, -- extra degrees of FOV at the centre (the stretch/warp)
	GrowStartScale = 0.05, -- particle sizes start at this fraction of full…
	GrowTime = 1.5, -- …and ramp up to full over this many seconds
}

-- Shared throat placement: offset behind + above the kart body. These karts drive
-- along body-local -X, so the REAR is +RightVector (LookVector is the SIDE — using it
-- put the hole off to the left). Spawn it behind the kart.
local function holePosition(body: BasePart): Vector3
	return body.Position + body.CFrame.RightVector * CONFIG.HoleBehindStuds + Vector3.new(0, CONFIG.HoleLiftStuds, 0)
end

-- Toggle every emitter/light in an authored rig. They ship disabled (the source VFX
-- pack drives them via its own controller, which we don't run), so we switch them on/off.
-- Highlights are deliberately NOT touched — they're left exactly as authored, so the
-- aura's red Highlight stays off unless you turn it on in the model yourself.
local function setRenderables(root: Instance, on: boolean)
	for _, d in root:GetDescendants() do
		if d:IsA("ParticleEmitter") or d:IsA("Trail") or d:IsA("Beam") or d:IsA("Light") then
			(d :: any).Enabled = on
		end
	end
end

-- Scale a NumberSequence's values — used to ramp particle sizes during the grow-in.
local function scaleSeq(seq: NumberSequence, k: number): NumberSequence
	local kps = {}
	for _, kp in seq.Keypoints do
		table.insert(kps, NumberSequenceKeypoint.new(kp.Time, kp.Value * k, kp.Envelope * k))
	end
	return NumberSequence.new(kps)
end

-- Place an authored cosmetic (Model / BasePart) at the throat: anchored, non-colliding,
-- renderables on. Added to `scope` for cleanup. Returns it, or nil if `clone` is nil.
local function placeAuthored(clone: Instance?, holePos: Vector3, parent: Instance): Instance?
	if not clone then
		return nil
	end
	for _, d in clone:GetDescendants() do
		if d:IsA("BasePart") then
			d.Anchored = true
			d.CanCollide = false
			d.CanQuery = false
			d.CanTouch = false
		end
	end
	if clone:IsA("Model") then
		if not clone.PrimaryPart then
			clone.PrimaryPart = clone:FindFirstChildWhichIsA("BasePart")
		end
		if clone.PrimaryPart then
			clone:PivotTo(CFrame.new(holePos))
		else
			clone:MoveTo(holePos)
		end
	elseif clone:IsA("BasePart") then
		clone.Anchored = true
		clone.CanCollide = false
		clone.CanQuery = false
		clone.CanTouch = false
		clone.CFrame = CFrame.new(holePos)
	end
	clone.Parent = parent
	setRenderables(clone, true)
	return clone
end

-- Spaghettification: you can't non-uniformly scale a physics kart, so we clone it
-- (client-local, anchored, no scripts), hide the real kart locally, and each frame
-- stretch the clone's part SPACING along the axis toward the hole — the kart visibly
-- elongates into the singularity. `stretchT` (0..1) drives how far it pulls apart.
-- Returns (update, cleanup).
local SPAGHETTI_MAX_STRETCH = 4.0 -- part-spacing multiplier along the hole axis at the centre
local SPAGHETTI_START_T = 0.1 -- only build once you're at least this pulled in

local function makeSpaghetti(kart: Model, holePos: Vector3): ((number) -> (), () -> ())
	local clone = kart:Clone()
	clone.Name = "_BlackHoleSpaghetti"
	for _, d in clone:GetDescendants() do
		if d:IsA("Script") or d:IsA("LocalScript") or d:IsA("ModuleScript") then
			d:Destroy()
		end
	end
	local clonePivot = clone:GetPivot()
	local parts: { { p: BasePart, rel: CFrame } } = {}
	for _, d in clone:GetDescendants() do
		if d:IsA("BasePart") then
			d.Anchored = true
			d.CanCollide = false
			d.CanQuery = false
			d.CanTouch = false
			d.Massless = true
			table.insert(parts, { p = d, rel = clonePivot:Inverse() * d.CFrame })
		end
	end
	clone.Parent = workspace

	-- Hide the real kart on THIS client only (LocalTransparencyModifier never replicates).
	local hidden: { BasePart } = {}
	for _, d in kart:GetDescendants() do
		if d:IsA("BasePart") then
			d.LocalTransparencyModifier = 1
			table.insert(hidden, d)
		end
	end

	local function update(stretchT: number)
		if not kart.Parent then return end
		local pivotCF = kart:GetPivot()
		local pivotPos = pivotCF.Position
		local toHole = holePos - pivotPos
		local axis = if toHole.Magnitude > 1e-3 then toHole.Unit else Vector3.yAxis
		local stretch = 1 + stretchT * SPAGHETTI_MAX_STRETCH
		for _, rec in parts do
			if rec.p.Parent then
				local baseCF = pivotCF * rec.rel
				local along = (baseCF.Position - pivotPos):Dot(axis)
				rec.p.CFrame = baseCF + axis * (along * (stretch - 1))
			end
		end
	end

	local function cleanup()
		clone:Destroy()
		for _, d in hidden do
			if d.Parent then
				d.LocalTransparencyModifier = 0
			end
		end
	end

	return update, cleanup
end

return Runtime.compile({
	Id = "BlackHole",
	Name = "Black Hole",
	Icon = "🕳️",
	Description = "Drops a singularity behind you that sucks in racers, then flings them.",
	Cooldown = 18.0,
	Shape = "self",

	Steps = {},

	-- Offset throat + Phase-1 suction + deferred Phase-2 radius-gated fling.
	OnServerActivated = function(ownerId: number)
		local activator = Karts.findByOwner(ownerId)
		local body = Karts.getBody(activator)
		if not body then return end
		local holePos = holePosition(body)

		for _, opp in Karts.opponents(ownerId) do
			Effects.singularity(opp.kart, holePos, CONFIG.SuctionDuration)
		end

		task.delay(CONFIG.SuctionDuration, function()
			for _, opp in Karts.opponents(ownerId) do
				if not opp.body.Parent then continue end
				Effects.clear(opp.kart, "Vortex")
				local away = opp.body.Position - holePos
				local flat = Vector3.new(away.X, 0, away.Z)
				if flat.Magnitude > CONFIG.LaunchRadius then continue end
				local dir = if flat.Magnitude > 1e-3 then flat.Unit else Vector3.new(1, 0, 0)
				Effects.fling(opp.kart, dir, CONFIG.LaunchOutSpeed, CONFIG.LaunchUpSpeed)
			end
		end)
	end,

	-- Authored cosmetics only: aura + VFX folder + hum, all at the throat.
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local activator = kartModel or Karts.findByOwner(ownerId)
		local body = Karts.getBody(activator)
		if not body then return end

		local skinId = Karts.getSkin(activator, ABILITY_ID)
		local scope = Scope.new()
		local holePos = holePosition(body)

		local spawned: { Instance } = {}

		-- Everything lives under one holder so a single ScaleTo grows the WHOLE hole
		-- (parts, meshes, particle sizes) from tiny to full as it forms.
		local holder = Instance.new("Model")
		holder.Name = "BlackHoleFX"
		local anchor = Instance.new("Part")
		anchor.Size = Vector3.new(0.2, 0.2, 0.2)
		anchor.Transparency = 1
		anchor.Anchored = true
		anchor.CanCollide = false
		anchor.CanQuery = false
		anchor.CanTouch = false
		anchor.CFrame = CFrame.new(holePos)
		anchor.Parent = holder
		holder.PrimaryPart = anchor

		local function add(clone: Instance?)
			local placed = placeAuthored(clone, holePos, holder)
			if placed then
				table.insert(spawned, placed)
			end
		end

		-- Distortion aura, then every authored VFX node (RocksEffect, BlackHole core, …).
		add(Assets.get(ABILITY_ID, "Models/BlackholeAura", skinId))
		local vfxFolder = Assets.getFolder(ABILITY_ID, "VFX")
		if vfxFolder then
			for _, child in vfxFolder:GetChildren() do
				add(child:Clone())
			end
		end

		holder.Parent = workspace
		scope:Add(holder)

		-- Grow in: ramp every emitter's particle SIZE from tiny to full over GrowTime, so
		-- the hole forms from a speck instead of popping in big. (ScaleTo doesn't reliably
		-- shrink particle sizes — the dominant visual — so we size-ramp the emitters.)
		local growEmitters: { { e: ParticleEmitter, base: NumberSequence } } = {}
		for _, d in holder:GetDescendants() do
			if d:IsA("ParticleEmitter") then
				table.insert(growEmitters, { e = d, base = d.Size })
				d.Size = scaleSeq(d.Size, CONFIG.GrowStartScale)
			end
		end
		local growElapsed = 0
		local growConn: RBXScriptConnection
		growConn = RunService.Heartbeat:Connect(function(dt)
			growElapsed += dt
			local a = math.clamp(growElapsed / CONFIG.GrowTime, 0, 1)
			local f = CONFIG.GrowStartScale + (1 - CONFIG.GrowStartScale) * a
			for _, rec in growEmitters do
				if rec.e.Parent then
					rec.e.Size = scaleSeq(rec.base, f)
				end
			end
			if a >= 1 then
				growConn:Disconnect()
			end
		end)
		scope:Add(growConn)

		-- Hum loop (authored only). Parent to a spawned part so it's positional, and
		-- scope it so it stops on collapse. (Not Assets.playSound — its Debris timer
		-- would cut a looped sound short.)
		local humAnchor: BasePart? = nil
		for _, inst in spawned do
			if inst:IsA("BasePart") then
				humAnchor = inst
				break
			elseif inst:IsA("Model") and inst.PrimaryPart then
				humAnchor = inst.PrimaryPart
				break
			end
		end
		if humAnchor then
			local hum = Assets.get(ABILITY_ID, "Sounds/Hum", skinId)
			if hum and hum:IsA("Sound") then
				hum.Looped = true
				hum.Parent = humAnchor
				hum:Play()
				scope:Add(hum)
			end
		end

		-- Local "gravitational lensing": ramp a blur + dark, desaturated grade AND a FOV
		-- warp by how close THIS client's own kart is to the throat — i.e. how hard it's
		-- being pulled, regardless of where the camera points. The caster isn't pulled, so
		-- they don't get it; only racers affected by the hole do.
		local lp = Players.LocalPlayer
		if RunService:IsClient() and lp and lp.UserId ~= ownerId then
			local localKart = Karts.findByOwner(lp.UserId)
			local Lighting = game:GetService("Lighting")
			local blur = Instance.new("BlurEffect")
			blur.Size = 0
			blur.Parent = Lighting
			local cc = Instance.new("ColorCorrectionEffect")
			cc.Parent = Lighting
			scope:Add(blur)
			scope:Add(cc)
			-- The FOV warp is fed to KartCamera via an attribute; clear it on cleanup.
			scope:Add(function()
				if localKart then localKart:SetAttribute("BlackHoleWarpFov", 0) end
			end)
			local spaghettiUpdate: ((number) -> ())? = nil
			scope:Connect(RunService.RenderStepped, function()
				local myBody = Karts.getBody(localKart)
				if not myBody then return end
				local d = (myBody.Position - holePos).Magnitude
				local t = 1 - math.clamp(d / CONFIG.DistortRadius, 0, 1)
				blur.Size = t * CONFIG.DistortMaxBlur
				cc.Brightness = -0.25 * t
				cc.Contrast = 0.35 * t
				cc.Saturation = -0.7 * t
				if localKart then
					localKart:SetAttribute("BlackHoleWarpFov", t * CONFIG.DistortMaxFov)
				end
				-- Spaghettification: once genuinely caught, swap the kart for a clone that
				-- elongates toward the hole. Built lazily so it costs nothing until pulled in.
				if not spaghettiUpdate and localKart and t > SPAGHETTI_START_T then
					local up, clean = makeSpaghetti(localKart, holePos)
					spaghettiUpdate = up
					scope:Add(clean)
				end
				if spaghettiUpdate then
					spaghettiUpdate(t)
				end
			end)
		end

		-- Collapse: stop the emitters so the particles fade, then free everything.
		task.delay(CONFIG.SuctionDuration, function()
			for _, inst in spawned do
				if inst.Parent then
					setRenderables(inst, false)
				end
			end
			scope:CleanAfter(CONFIG.CollapseDuration)
		end)
	end,
})
