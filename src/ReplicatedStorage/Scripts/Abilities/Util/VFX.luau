--!strict
--@title: Abilities.Util.VFX
-- One-shot visual / audio primitives shared across abilities. All auto-clean via Debris.

local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")

local MatchScene = require(script.Parent.Parent.Parent:WaitForChild("MatchScene"))
local AbilitySweep = require(script.Parent:WaitForChild("AbilitySweep"))
local SoundKit = require(script.Parent.Parent.Parent:WaitForChild("SoundKit"))

local VFX = {}

function VFX.burstSphere(pos: Vector3, color: Color3, fromSize: number, toSize: number, duration: number): BasePart
	local part = Instance.new("Part")
	part.Shape = Enum.PartType.Ball
	part.Size = Vector3.new(fromSize, fromSize, fromSize)
	part.Material = Enum.Material.Neon
	part.Color = color
	part.CFrame = CFrame.new(pos)
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	AbilitySweep.mark(part)
	part.Parent = MatchScene.localVfxParent()
	TweenService:Create(part, TweenInfo.new(duration, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Size = Vector3.new(toSize, toSize, toSize),
		Transparency = 1,
	}):Play()
	Debris:AddItem(part, duration + 0.1)
	return part
end

function VFX.burstRing(pos: Vector3, color: Color3, fromRadius: number, toRadius: number, duration: number): BasePart
	local part = Instance.new("Part")
	part.Shape = Enum.PartType.Cylinder
	part.Material = Enum.Material.Neon
	part.Color = color
	-- Cylinder long axis is local X; rotate so it aligns with world Y (lies flat).
	part.CFrame = CFrame.new(pos) * CFrame.Angles(0, 0, math.rad(90))
	part.Size = Vector3.new(0.3, fromRadius * 2, fromRadius * 2)
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	AbilitySweep.mark(part)
	part.Parent = MatchScene.localVfxParent()
	TweenService:Create(part, TweenInfo.new(duration, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Size = Vector3.new(0.3, toRadius * 2, toRadius * 2),
		Transparency = 1,
	}):Play()
	Debris:AddItem(part, duration + 0.1)
	return part
end

function VFX.kartFlash(model: Model, color: Color3, duration: number)
	local originals: { [BasePart]: Color3 } = {}
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			originals[d] = d.Color
			d.Color = color
		end
	end
	task.delay(duration, function()
		for p, orig in originals do
			if p.Parent then p.Color = orig end
		end
	end)
end

-- Roblox's default falloff (min 10 studs, Inverse) is intimate-object range: a rocket 60 studs up the
-- track lands at a sixth of its volume. Abilities are fought at race spacing, so their range is
-- widened -- but SET, not raised: Roblox's default RollOffMaxDistance is 10000, so a raise-only max
-- was a no-op on every authored Sound and each one carried across the whole map, which is why a
-- race sounded like every ability was cast next to you. Past MAX a cast is silent.
-- The gain is on top of that: engine + tyre loops sit under the camera and drown a one-shot fired
-- from another kart. Clamped because Volume past ~3 clips into distortion.
local SOUND_MIN_STUDS = 40 -- full volume out to here
local SOUND_MAX_STUDS = 500
local SOUND_GAIN = 2.2
local SOUND_MAX_VOLUME = 3

-- Ability loudness lives here, not at the call sites: `volume` there stays a relative mix value.
function VFX.gain(volume: number): number
	return math.min(volume * SOUND_GAIN, SOUND_MAX_VOLUME)
end

function VFX.tuneSound(inst: Instance): Instance
	local function apply(s: Sound)
		s.RollOffMode = Enum.RollOffMode.InverseTapered
		s.RollOffMinDistance = SOUND_MIN_STUDS
		s.RollOffMaxDistance = SOUND_MAX_STUDS
		s.Volume = VFX.gain(s.Volume)
	end
	if inst:IsA("Sound") then
		apply(inst)
	end
	for _, d in inst:GetDescendants() do
		if d:IsA("Sound") then
			apply(d)
		end
	end
	return inst
end

function VFX.playSound(parent: Instance, soundId: string, volume: number)
	local s = Instance.new("Sound")
	s.SoundId = soundId
	s.Volume = volume
	VFX.tuneSound(s)
	AbilitySweep.mark(s)
	SoundKit.route(s) -- the raw-id fallbacks (Shockwave, TNTDrop, SlimeThrow) obey the SFX slider too
	s.Parent = parent
	s:Play()
	Debris:AddItem(s, 5)
end

-- ── Authored VFX rigs ────────────────────────────────────────────────────────
-- A "rig" is a BasePart whose ParticleEmitters/Trails/Beams ship Enabled=false with
-- EmitCount/EmitDelay/EmitDuration attributes (the standard VFX-pack convention). It has
-- to be TRIGGERED, not just cloned. spawnRig clones + places one; emitBurst fires the
-- one-shot particles; setTrails toggles the ribbons; playRig does the lot + auto-cleans.

-- Clone a rig template, make it inert, place it, parent it. Does NOT play — caller triggers.
function VFX.spawnRig(template: BasePart, cframe: CFrame, parent: Instance?): BasePart
	local rig = template:Clone()
	rig.Anchored = true
	rig.CanCollide = false
	rig.CanQuery = false
	rig.CanTouch = false
	rig.CFrame = cframe
	AbilitySweep.mark(rig)
	rig.Parent = parent or MatchScene.localVfxParent()
	return rig
end

-- Fire every ParticleEmitter once, honoring its EmitDelay/EmitDuration/EmitCount attrs.
-- Returns the longest time (delay + duration + particle lifetime) so the caller can time
-- cleanup.
function VFX.emitBurst(rig: Instance): number
	local maxLife = 0
	for _, d in rig:GetDescendants() do
		if d:IsA("ParticleEmitter") then
			local delay = tonumber(d:GetAttribute("EmitDelay")) or 0
			local dur = tonumber(d:GetAttribute("EmitDuration")) or 0
			-- Clamped rather than pcall'd: Emit only throws on a nonsense count, and a pcall here cost a
			-- closure per emitter per cast on rigs that carry dozens (BlackHole's is 79 emitters).
			local count = math.clamp(tonumber(d:GetAttribute("EmitCount")) or 15, 0, 1000)
			maxLife = math.max(maxLife, delay + dur + d.Lifetime.Max)
			-- The overwhelmingly common case is a plain one-shot: fire it here rather than paying a
			-- scheduler slot and a closure to do the same thing a frame later.
			if delay <= 0 and dur <= 0 then
				d:Emit(count)
			else
				task.delay(delay, function()
					if not d.Parent then return end
					if dur > 0 then
						d.Enabled = true
						task.delay(dur, function() if d.Parent then d.Enabled = false end end)
					end
					d:Emit(count)
				end)
			end
		end
	end
	return maxLife
end

-- Toggle every Trail / Beam in the rig (the ribbons that ride a moving projectile).
function VFX.setTrails(rig: Instance, enabled: boolean)
	for _, d in rig:GetDescendants() do
		if d:IsA("Trail") or d:IsA("Beam") then
			d.Enabled = enabled
		end
	end
end

-- Stationary one-shot: spawn a rig at cframe, fire it (particles + a trail pulse), auto-clean.
function VFX.playRig(template: BasePart, cframe: CFrame, parent: Instance?): BasePart
	local rig = VFX.spawnRig(template, cframe, parent)
	local life = VFX.emitBurst(rig)
	VFX.setTrails(rig, true)
	task.delay(0.35, function() VFX.setTrails(rig, false) end)
	Debris:AddItem(rig, math.max(life, 0.5) + 0.75)
	return rig
end

-- Use on non-activator karts only (calling on the local kart fights the integrator).
function VFX.knockbackTween(body: BasePart, direction: Vector3, out: number, up: number, outDuration: number, returnDuration: number)
	local origCF = body.CFrame
	local origAnchored = body.Anchored
	body.Anchored = true
	local apex = origCF + direction.Unit * out + Vector3.new(0, up, 0)
	local outT = TweenInfo.new(outDuration, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	local backT = TweenInfo.new(returnDuration, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
	local tweenOut = TweenService:Create(body, outT, { CFrame = apex })
	tweenOut:Play()
	task.delay(outDuration, function()
		if not body.Parent then return end
		local tweenBack = TweenService:Create(body, backT, { CFrame = origCF })
		tweenBack:Play()
		task.delay(returnDuration, function()
			if body.Parent then body.Anchored = origAnchored end
		end)
	end)
end

return VFX
