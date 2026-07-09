--!strict
--@title: Abilities.BlackHole
-- Suction pulls targets to an offset throat; a deferred pass flings survivors in LaunchRadius.

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local RunService = game:GetService("RunService")
local Players = game:GetService("Players")
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Scope = require(script.Parent.Util:WaitForChild("Scope"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))
local MatchScene = require(script.Parent.Parent:WaitForChild("MatchScene"))

local ABILITY_ID = "BlackHole"
local CONFIG = {
	SuctionDuration = 4.0,
	CollapseDuration = 0.5,
	LaunchRadius = 34,
	LaunchOutSpeed = 65,
	LaunchUpSpeed = 58,
	HoleBehindStuds = 12,
	HoleLiftStuds = 2,
	-- Distortion ramps by the AFFECTED kart's distance to the throat, not the camera —
	-- so it hits whenever you're caught, even looking away.
	DistortRadius = 55,
	DistortMaxBlur = 24,
	DistortMaxFov = 35, -- extra degrees of FOV at the centre
	GrowStartScale = 0.05, -- particle sizes start at this fraction of full
	GrowTime = 1.5,
}

-- Throat offset behind + above the body. Karts drive along body-local -X, so the REAR
-- is +RightVector (LookVector is the SIDE).
local function holePosition(kart: Model?): Vector3?
	local cf = Karts.getCFrame(kart)
	if not cf then return nil end
	return cf.Position + cf.RightVector * CONFIG.HoleBehindStuds + Vector3.new(0, CONFIG.HoleLiftStuds, 0)
end

-- Toggle every emitter/light in a rig (they ship disabled). Highlights left untouched.
local function setRenderables(root: Instance, on: boolean)
	for _, d in root:GetDescendants() do
		if d:IsA("ParticleEmitter") or d:IsA("Trail") or d:IsA("Beam") or d:IsA("Light") then
			(d :: any).Enabled = on
		end
	end
end

local function scaleSeq(seq: NumberSequence, k: number): NumberSequence
	local kps = {}
	for _, kp in seq.Keypoints do
		table.insert(kps, NumberSequenceKeypoint.new(kp.Time, kp.Value * k, kp.Envelope * k))
	end
	return NumberSequence.new(kps)
end

-- Place an authored cosmetic at the throat: anchored, non-colliding, renderables on.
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

return Runtime.compile({
	Id = "BlackHole",
	Name = "Black Hole",
	Icon = "🕳️",
	Image = "rbxassetid://121319091771472",
	Description = "Drops a singularity behind you that sucks in racers, then flings them.",
	Cooldown = 24.0,
	Shape = "self",

	Steps = {},

	OnServerActivated = function(ownerId: number)
		local activator = Karts.findByOwner(ownerId)
		local holePos = holePosition(activator)
		if not holePos then return end

		for _, opp in Karts.opponents(ownerId) do
			Effects.singularity(opp.kart, holePos, CONFIG.SuctionDuration)
		end

		task.delay(CONFIG.SuctionDuration, function()
			for _, opp in Karts.opponents(ownerId) do
				if not opp.body.Parent then continue end
				Effects.clear(opp.kart, "Vortex")
				local away = (Karts.getPos(opp.kart) or opp.body.Position) - holePos
				local flat = Vector3.new(away.X, 0, away.Z)
				if flat.Magnitude > CONFIG.LaunchRadius then continue end
				local dir = if flat.Magnitude > 1e-3 then flat.Unit else Vector3.new(1, 0, 0)
				Effects.fling(opp.kart, dir, CONFIG.LaunchOutSpeed, CONFIG.LaunchUpSpeed)
			end
		end)
	end,

	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local activator = kartModel or Karts.findByOwner(ownerId)
		local holePos = holePosition(activator)
		if not holePos then return end

		local skinId = Karts.getSkin(activator, ABILITY_ID)
		local scope = Scope.new()

		local spawned: { Instance } = {}

		-- One holder so a single ScaleTo grows the whole hole as it forms.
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

		add(Assets.get(ABILITY_ID, "Models/BlackholeAura", skinId))
		local vfxFolder = Assets.getFolder(ABILITY_ID, "VFX")
		if vfxFolder then
			for _, child in vfxFolder:GetChildren() do
				add(child:Clone())
			end
		end

		holder.Parent = MatchScene.localVfxParent()
		scope:Add(holder)

		-- Ramp every emitter's particle SIZE up over GrowTime; ScaleTo doesn't reliably
		-- shrink particle sizes (the dominant visual), so we size-ramp the emitters.
		local growEmitters: { { e: ParticleEmitter, base: NumberSequence } } = {}
		for _, d in holder:GetDescendants() do
			if d:IsA("ParticleEmitter") then
				table.insert(growEmitters, { e = d, base = d.Size })
				d.Size = scaleSeq(d.Size, CONFIG.GrowStartScale)
			end
		end
		local growElapsed = 0
		local growSampleAccum = 0
		local GROW_UPDATE = 1 / 15 -- scaleSeq rebuilds a NumberSequence per emitter; 15 Hz is a smooth ramp
		local growConn: RBXScriptConnection
		growConn = RunService.Heartbeat:Connect(function(dt)
			growElapsed += dt
			local a = math.clamp(growElapsed / CONFIG.GrowTime, 0, 1)
			growSampleAccum += dt
			if growSampleAccum >= GROW_UPDATE or a >= 1 then
				growSampleAccum = 0
				local f = CONFIG.GrowStartScale + (1 - CONFIG.GrowStartScale) * a
				for _, rec in growEmitters do
					if rec.e.Parent then
						rec.e.Size = scaleSeq(rec.base, f)
					end
				end
			end
			if a >= 1 then
				growConn:Disconnect()
			end
		end)
		scope:Add(growConn)

		-- Parent the hum to a spawned part so it's positional; not Assets.playSound, whose
		-- Debris timer would cut a looped sound short.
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

		-- Local "gravitational lensing": ramp blur + grade + FOV warp by how close THIS
		-- client's kart is to the throat. The caster isn't pulled, so they don't get it.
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
			local lastT = -1
			scope:Connect(RunService.RenderStepped, function()
				local myBody = Karts.getBody(localKart)
				if not myBody then return end
				local d = ((Karts.getPos(localKart) or myBody.Position) - holePos).Magnitude
				local t = 1 - math.clamp(d / CONFIG.DistortRadius, 0, 1)
				-- Skip the property + attribute writes when the distortion hasn't meaningfully moved (far
				-- from the hole, or stationary), so we're not re-stamping identical values every frame.
				if math.abs(t - lastT) < 0.002 then return end
				lastT = t
				blur.Size = t * CONFIG.DistortMaxBlur
				cc.Brightness = -0.25 * t
				cc.Contrast = 0.35 * t
				cc.Saturation = -0.7 * t
				if localKart then
					localKart:SetAttribute("BlackHoleWarpFov", t * CONFIG.DistortMaxFov)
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

	Preview = function(kart, kit, ctx)
		local pull = CONFIG.SuctionDuration
		-- The singularity forms AT THE KART (centre), scaled down so the 42-stud RocksEffect fits the
		-- showroom instead of swallowing the camera.
		kit.sound("Hum", 1.0)
		-- Hide the showroom kart for the whole pull so the singularity + the three orbiting mini karts
		-- own the shot; it fades back in as the horizon collapses. (Fade BEFORE the VFX mounts so the
		-- singularity's host part isn't caught by the fade.)
		kit.fade(1, 0.2, pull)
		-- Play just the BlackHole CORE (its emitters are authored 30-68 studs — full size swallows the
		-- camera; 0.5 keeps it a big visible singularity). Sit it a bit ABOVE the kart centre so it reads
		-- as the middle of the orbiting mini karts rather than low on the kart. RocksEffect debris skipped.
		local cf, size = kart:GetBoundingBox()
		local LIFT = size.Y * 0.9 -- how far above the kart centre the singularity + the orbit sit
		kit.vfxAt("BlackHole", CFrame.new(cf.Position + Vector3.new(0, LIFT, 0)), pull, 0.5)

		-- Three mini karts caught in the singularity's orbit, spiralling in as it winds up, then flung
		-- out when the horizon collapses — the showcase read of what the ability does to a pack. They
		-- orbit at the SAME lift so the singularity sits in the middle of the pack.
		kit.orbiters({ count = 3, scale = 0.3, dur = pull, up = LIFT })

		-- Collapse: just the jolt. The authored VFX carries the visuals — no procedural purple
		-- flash/ring on top of it.
		task.delay(pull, function()
			kit.shake(2.6, CONFIG.CollapseDuration + 0.2)
		end)
	end,
})
