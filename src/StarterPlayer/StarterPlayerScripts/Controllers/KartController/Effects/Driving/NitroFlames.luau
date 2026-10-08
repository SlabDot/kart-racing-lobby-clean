--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: NitroFlames
--[[@description:
	Per-kart pipe-flame controller, driven by kart STATE, not any one ability. A boost that is
	actually being applied (state.boostActive) burns the nitro VFX in the skin's colours; a drift instead
	burns a small steady jet that goes blue once the charge is worth releasing, and the boost
	that follows within RELEASE_WINDOW wears that blue. The chosen VFX is cloned+welded onto
	both pipe mounts (PipeLeft / PipeRight); when it ends the emitters cut and the clones
	burn out.
]]

local RunService = game:GetService("RunService")
local Debris = game:GetService("Debris")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local AbilUtil = Shared:WaitForChild("Abilities"):WaitForChild("Util")
local KartController = script:FindFirstAncestor("KartController")

local Assets = require(AbilUtil:WaitForChild("Assets"))
local AbilityConfigs = require(game:GetService("ReplicatedStorage").Scripts.Abilities)
local Karts = require(AbilUtil:WaitForChild("Karts"))
local Types = require(Shared:WaitForChild("Kart"):WaitForChild("Types"))
local VfxGate = require(KartController.Effects.VfxGate)

local NitroFlames = {}

export type Handle = { detach: () -> () }

-- Every kart binds its own render step, so the names have to be unique.
local nextBindId = 0

-- Left + right exhaust mounts on the kart (authored attachments, named per the model).
local MOUNTS = { "PipeLeft", "PipeRight" }
local SPECTATOR_RATE = 0.6 -- lighter emission on other players' karts
-- A drift is a charge, not a boost: the same flames run as a small steady jet. Rate stays
-- near full (a thinned rate spatters instead of burning) and the size does the shrinking.
local DRIFT_RATE = 0.9
local DRIFT_SIZE = 0.4
local DRIFT_MIN_SPEED = 5
-- A boost landing this soon after a drift IS that drift's release, so it wears the tier's
-- colour instead of the skin's.
local RELEASE_WINDOW = 0.35

-- The charge has exactly TWO looks: the normal warm jet while nothing is banked, and blue once it
-- is. The tier still decides how long the boost runs — it does not get its own hue. Written straight
-- onto the emitters (not through recolourVFX) so crossing into blue is a live recolour of a flame
-- that never stops burning.
local DRIFT_NORMAL = { Color3.fromRGB(255, 245, 215), Color3.fromRGB(255, 190, 90) }
local DRIFT_BLUE = { Color3.fromRGB(190, 225, 255), Color3.fromRGB(60, 120, 255) }
-- One owner for the drift palette: the drift meter on the HUD reads it from here, so the bar and the
-- jet behind the kart can never disagree.
function NitroFlames.driftTint(tier: number): (Color3, Color3)
	local ramp = if tier >= 1 then DRIFT_BLUE else DRIFT_NORMAL
	return ramp[1], ramp[2]
end

-- The release burst: the same blue pushed hot. Tier 0 releases nothing, so it keeps the skin's flames.
local RELEASE_TINT = { Color3.fromRGB(235, 250, 255), Color3.fromRGB(40, 140, 255), Color3.fromRGB(20, 60, 200) }

type Emitter = {
	pe: ParticleEmitter,
	rate: number,
	size: NumberSequence,
	speed: NumberRange,
	stretch: boolean,
}
-- A pipe's emitter carrier plus where it sits in body space; re-driven every frame in attach().
type Plume = { part: BasePart, offset: CFrame }
-- A world-space streak emitter and its authored Acceleration, which the bend is added on top of.
type Streak = { pe: ParticleEmitter, accel: Vector3 }

-- Particle speed scales with the kart so the flame lengthens under power -- but only for the streak
-- emitters. Stretching sparks, glow or crescents just fires debris out the back, so it is opt-in by
-- NAME: an emitter joins the stretch by being called "Lines" (matched case-insensitively, anywhere
-- in the name) in the authored pack.
local STRETCH_MARK = "lines"
local STRETCH_REF = 160
local STRETCH_MAX = 0.3
local STRETCH_STEP = 0.05 -- don't rewrite every emitter for sub-visible changes

-- The Lines/not-Lines split decides how a particle relates to the kart, and the two halves need
-- OPPOSITE treatment.
--
-- Not-Lines is the body of the flame -- glow, sparks, wind -- and must be CONTINUOUS. Emission
-- happens once per frame, so a world-space emitter on a kart doing 250 studs/s lays its particles
-- down in clumps four studs apart: a string of beads, not a jet. Locking them to the part is the
-- only thing that removes the gap outright, because the particles then live in the kart's frame
-- and there is no frame-to-frame spacing to show. (Locking the WHOLE pack is what read as plastic;
-- locking the part that is supposed to sit still on the pipe is just correct.)
--
-- Lines is the one family that should visibly stream away, so it stays in world space with partial
-- inheritance -- and gets its rate pushed up with speed, which is what keeps a trail that IS
-- spaced frame to frame reading as a continuous streak instead of dashes.
local INHERIT_STREAK = 0.65
local STREAK_RATE_MAX = 1.6 -- rate multiplier at STRETCH_REF, filling the gaps between frames

-- A world-space streak flies dead straight while the kart arcs away from it, so a drift reads as
-- two rulers pointing off the corner. Feeding the kart's own LATERAL acceleration (its turning, with
-- the speeding-up/slowing-down component projected out) into the streaks' Acceleration curves them
-- along the same arc the kart is driving. Measured rather than derived from yaw so it needs no sign
-- convention and works the same on a remote kart.
local BEND_GAIN = 0.9
local BEND_TAU = 0.05 -- raw per-frame acceleration is noisy; ease it or the trail twitches
local BEND_MAX = 400 -- a wall bounce is a one-frame velocity spike; don't fire the trail sideways

-- An authored emitter opts OUT of inheriting, for embers/smoke that SHOULD be dropped dead in the
-- air. Everything else is jet flame and rides the kart.
local WORLD_SPACE_ATTR = "WorldSpace"

local function scaleSeq(seq: NumberSequence, k: number): NumberSequence
	local kps = {}
	for _, kp in seq.Keypoints do
		table.insert(kps, NumberSequenceKeypoint.new(kp.Time, kp.Value * k, kp.Envelope * k))
	end
	return NumberSequence.new(kps)
end

-- Which VFX part to mount, and how to tint it. An AUTHORED pack (VFX/<SkinId>) wins outright;
-- otherwise the skin is a COLOUR over the shared DefaultNitro pack, taken from the palette the
-- ability owns. Same resolution the garage Preview runs, so the two can't drift apart.
local function resolveFlames(skin: string?): (string, { Color3 }?)
	if skin and #skin > 0 and Assets.has("NitroBoost", "VFX/" .. skin) then
		return skin, nil
	end
	local palette = AbilityConfigs.get("NitroBoost")
	palette = palette and palette.Config and palette.Config.FlamePalette
	return "DefaultNitro", if skin and palette then palette[skin] else nil
end

-- A kart skin's own boost flame, authored in place on its pipes under VFXContainer.Boost: switched on
-- and off rather than cloned, and never tinted, because the flame IS the skin.
type Authored = { inst: any, rate: number }
local function gatherAuthored(kartModel: Model): { Authored }?
	local container = kartModel:FindFirstChild("VFXContainer")
	local folder = container and container:FindFirstChild("Boost")
	if not folder then
		return nil
	end
	local out: { Authored } = {}
	for _, d in folder:GetDescendants() do
		if d:IsA("ParticleEmitter") or d:IsA("Beam") or d:IsA("Trail") then
			local inst: any = d
			inst.Enabled = false
			table.insert(out, { inst = inst, rate = if d:IsA("ParticleEmitter") then d.Rate else 0 })
		end
	end
	return if #out > 0 then out else nil
end

local function scrub(part: BasePart)
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.Massless = true
end

-- Clone the nitro VFX onto one mount, welded so it rides the kart. Pushes the clone into
-- `roots` and every emitter (with its authored rate/size, the baseline the caller scales
-- from) into `emitters`.
local function mountNitro(
	kart: Model,
	body: BasePart,
	mountName: string,
	vfxName: string,
	roots: { Instance },
	emitters: { Emitter },
	plumes: { Plume },
	streaks: { Streak },
	tint: { Color3 }?
)
	local clone = Assets.get("NitroBoost", "VFX/" .. vfxName)
	if not clone then
		return
	end
	if tint then
		Assets.recolourVFX(clone, tint)
	end
	clone.Name = "_NitroFX"

	-- Position the flame at the kart's real pipe attachment (authored at the rear, +X), falling
	-- back to the Models/Default offset, then a rough rear-corner offset. Orientation is NOT taken
	-- from those attachments: every pipe attachment is authored Look=-Z while kart forward is local
	-- -X (MathUtil.forwardFromYaw), so a raw body.CFrame*offset vents the Back-emitting flames out
	-- the side. Instead aim the clone's front (-Z) down the kart's forward, so Back fires out the rear.
	local pos: Vector3
	local kmount = kart:FindFirstChild(mountName, true)
	if kmount and kmount:IsA("Attachment") then
		pos = kmount.WorldPosition
	else
		local offsetAtt = Assets.get("NitroBoost", "Models/Default/" .. mountName)
		if offsetAtt and offsetAtt:IsA("Attachment") then
			pos = (body.CFrame * offsetAtt.CFrame).Position
			offsetAtt:Destroy()
		else
			if offsetAtt then
				offsetAtt:Destroy()
			end
			local sideSign = if mountName == "PipeLeft" then -1 else 1
			pos = (body.CFrame * CFrame.new(5, -1.5, sideSign * 1.5)).Position
		end
	end
	local placeCF = CFrame.lookAt(pos, pos - body.CFrame.RightVector, body.CFrame.UpVector)

	-- Driven, not welded. The kart body is ANCHORED and CFrame-driven every frame, so (a) a weld
	-- only catches up on the next physics step -- one frame of that at 250 studs/s is a four-stud
	-- gap between pipe and flame -- and (b) an anchored part reports zero velocity, so the
	-- emitters' VelocityInheritance has nothing to read. attach() re-drives CFrame + velocity each
	-- frame instead. The pack's own attachment tree (Wind, sparks...) rides along untouched.
	if clone:IsA("BasePart") then
		scrub(clone)
		clone.Transparency = 1 -- the VFX root is just an emitter carrier (authored as a solid block)
		clone.Anchored = false
		clone.CFrame = placeCF
		clone.Parent = body
		table.insert(plumes, { part = clone, offset = body.CFrame:ToObjectSpace(placeCF) })
	elseif clone:IsA("Attachment") then
		clone.Parent = body
		clone.WorldCFrame = placeCF
	else
		clone.Parent = body
	end

	local function take(pe: ParticleEmitter)
		local isStreak = pe.Name:lower():find(STRETCH_MARK, 1, true) ~= nil
		table.insert(emitters, {
			pe = pe,
			rate = pe.Rate,
			size = pe.Size,
			speed = pe.Speed,
			stretch = isStreak,
		})
		if pe:GetAttribute(WORLD_SPACE_ATTR) == true then
			return
		end
		if isStreak then
			pe.LockedToPart = false
			pe.VelocityInheritance = INHERIT_STREAK
			table.insert(streaks, { pe = pe, accel = pe.Acceleration })
		else
			pe.LockedToPart = true
		end
	end

	if clone:IsA("ParticleEmitter") then
		take(clone)
	end
	for _, d in clone:GetDescendants() do
		if d:IsA("BasePart") then
			scrub(d)
		elseif d:IsA("ParticleEmitter") then
			take(d)
		end
	end
	table.insert(roots, clone)
end

function NitroFlames.attach(kartModel: Model, state: Types.KartState, isSelf: boolean): Handle
	local vfxName, tint = resolveFlames(Karts.getSkin(kartModel, "NitroBoost"))
	local baseRate = if isSelf then 1 else SPECTATOR_RATE
	local authored = gatherAuthored(kartModel)
	local authoredOn = false
	-- nil = nothing burning; "boost" = a live boost; "drift" = the charge jet. A tier step
	-- recolours in place rather than re-mounting, so the drift flame never breaks.
	local activeKind: string? = nil
	local activeTier = -1
	local roots: { Instance } = {}
	local emitters: { Emitter } = {}
	local plumes: { Plume } = {}
	local streaks: { Streak } = {}
	local activeBody: BasePart? = nil
	-- Tier being charged and when it was last seen, so a boost that lands inside
	-- RELEASE_WINDOW knows which drift released it.
	local lastDriftTier = 0
	local lastDriftAt = -math.huge

	local stretchAt = -1
	-- Rate scale the active flame was mounted with (spectator thinning, drift jet); the streak
	-- density below multiplies this rather than replacing it.
	local activeRate = baseRate

	local function applyStretch(speed: number)
		local frac = math.clamp(math.abs(speed) / STRETCH_REF, 0, 1)
		if math.abs(frac - stretchAt) < STRETCH_STEP then
			return
		end
		stretchAt = frac
		local k = 1 + STRETCH_MAX * frac
		local dense = 1 + (STREAK_RATE_MAX - 1) * frac
		for _, e in emitters do
			if e.stretch then
				e.pe.Speed = NumberRange.new(e.speed.Min * k, e.speed.Max * k)
				e.pe.Rate = e.rate * activeRate * dense
			end
		end
	end

	local function tintDrift(tier: number)
		local soft, hot = NitroFlames.driftTint(tier)
		local seq = ColorSequence.new(soft, hot)
		for _, e in emitters do
			e.pe.Color = seq
		end
	end

	local function startFlames(kind: string, tier: number)
		local body = Karts.getBody(kartModel)
		if not body then
			return
		end
		roots, emitters, plumes, streaks = {}, {}, {}, {}
		activeBody = body
		if kind == "boost" and authored then
			for _, a in authored do
				if a.inst:IsA("ParticleEmitter") then
					a.inst.Rate = a.rate * baseRate
				end
				a.inst.Enabled = true
			end
			authoredOn = true
			activeKind, activeTier = kind, tier
			return
		end
		local colours = tint
		if kind == "boost" and lastDriftTier >= 1 and (os.clock() - lastDriftAt) <= RELEASE_WINDOW then
			colours = RELEASE_TINT
		end
		for _, name in MOUNTS do
			mountNitro(kartModel, body, name, vfxName, roots, emitters, plumes, streaks, if kind == "drift" then nil else colours)
		end
		if #roots == 0 then
			return
		end
		local rate = if kind == "drift" then baseRate * DRIFT_RATE else baseRate
		activeRate = rate
		for _, e in emitters do
			if rate ~= 1 then
				e.pe.Rate = e.rate * rate
			end
			if kind == "drift" then
				e.pe.Size = scaleSeq(e.size, DRIFT_SIZE)
			end
		end
		if kind == "drift" then
			tintDrift(tier)
		end
		activeKind, activeTier = kind, tier
	end

	local function stopFlames()
		if not activeKind then
			return
		end
		activeKind, activeTier = nil, -1
		if authoredOn and authored then
			authoredOn = false
			for _, a in authored do
				a.inst.Enabled = false
			end
		end
		emitters = {}
		-- Nothing drives the plume parts once the flame is off, so park them: an unanchored
		-- carrier would drop away under gravity and drag the burning-out particles with it.
		for _, p in plumes do
			p.part.Anchored = true
		end
		plumes = {}
		streaks = {}
		activeBody = nil
		stretchAt = -1
		-- Cut emission and let the live particles burn out before freeing the clone.
		for _, r in roots do
			if r.Parent then
				if r:IsA("ParticleEmitter") then
					(r :: any).Enabled = false
				end
				for _, d in r:GetDescendants() do
					if d:IsA("ParticleEmitter") then
						d.Enabled = false
					end
				end
				Debris:AddItem(r, 1.2)
			end
		end
		roots = {}
	end

	-- Body position last frame, differenced for the plume velocity. Measured rather than read off
	-- state.velocity so it stays right for a REMOTE kart, whose pose is interpolated and whose
	-- state carries no live sim numbers.
	local lastBodyPos: Vector3? = nil
	local lastVel: Vector3? = nil
	local bend = Vector3.zero

	-- The carrier MUST be placed in the render step, after the pose write (Camera - 2 in
	-- Own/RemoteKartView) and the tilt (Camera - 1). Driving it on Heartbeat -- which runs after the
	-- frame is drawn -- places the flame from the PREVIOUS frame's body CFrame, and the kart then
	-- moves again before the draw: one frame of lag, ~4 studs at 250 studs/s, no matter what
	-- VelocityInheritance says. This is the delay, and no particle tuning can hide it.
	nextBindId += 1
	local bindName = "KartNitroPlume_" .. nextBindId
	RunService:BindToRenderStep(bindName, Enum.RenderPriority.Camera.Value, function(dt: number)
		local body = activeBody
		if not (body and body.Parent) then
			lastBodyPos, lastVel = nil, nil
			return
		end
		local pos = body.Position
		local vel = if lastBodyPos and dt > 1e-4 then (pos - lastBodyPos) / dt else Vector3.zero
		lastBodyPos = pos
		for _, p in plumes do
			p.part.CFrame = body.CFrame * p.offset
			p.part.AssemblyLinearVelocity = vel
		end

		if #streaks > 0 then
			local lateral = Vector3.zero
			local speed = vel.Magnitude
			if lastVel and dt > 1e-4 and speed > 1 then
				local a = (vel - lastVel) / dt
				local dir = vel / speed
				lateral = a - dir * a:Dot(dir) -- drop the throttle/brake part, keep the turn
				if lateral.Magnitude > BEND_MAX then
					lateral = lateral.Unit * BEND_MAX
				end
			end
			lastVel = vel
			local alpha = 1 - math.exp(-dt / BEND_TAU)
			bend = bend + (lateral - bend) * alpha
			local applied = bend * BEND_GAIN
			for _, s in streaks do
				s.pe.Acceleration = s.accel + applied
			end
		else
			lastVel = vel
		end
	end)

	local conn = RunService.Heartbeat:Connect(function(dt: number)
		if not kartModel.Parent then
			stopFlames()
			return
		end
		-- Cross-layer kart (another match): cut its flames so they don't leak.
		if VfxGate.suppressed(kartModel) then
			stopFlames()
			return
		end

		local tier = math.clamp(state.driftTier or 0, 0, 4)
		local wantKind: string?
		if state.boostActive then
			wantKind = "boost"
		elseif state.drift and state.onGround and math.abs(state.velocity) > DRIFT_MIN_SPEED then
			wantKind = "drift"
			lastDriftTier = tier
			lastDriftAt = os.clock()
		end

		if wantKind == activeKind then
			if wantKind == "drift" and tier ~= activeTier then
				tintDrift(tier)
				activeTier = tier
			end
			if wantKind then
				applyStretch(state.velocity or 0)
			end
			return
		end
		stopFlames()
		if wantKind then
			startFlames(wantKind, tier)
			applyStretch(state.velocity or 0)
		end
	end)

	local bound = true
	local function detach()
		if not bound then
			return
		end
		bound = false
		conn:Disconnect()
		RunService:UnbindFromRenderStep(bindName)
		stopFlames()
	end
	return { detach = detach }
end

return NitroFlames
