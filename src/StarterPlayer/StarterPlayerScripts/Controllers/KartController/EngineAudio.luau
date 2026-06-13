--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: EngineAudio
--[[@description:
	Looped engine audio for the OWN kart, built on a SIMULATED ENGINE RPM (0..1)
	rather than raw ground speed, so it reads like a motor instead of a siren:

	  * RPM model — a fast-attack / slow-decay value tracking forward speed (pinned
	    at redline by boost, free-revved in the air). Fast attack so the revs LEAD
	    the speed off the line; slow decay so a lift winds the engine down instead of
	    snapping with the speedo. These taus ARE the "control based on speed" knob.
	  * Gear sawtooth — RPM is split into NUM_GEARS bands; pitch climbs across a band
	    then SNAPS DOWN on the upshift and climbs again (vrrm-VRRM-vrrm). That sawtooth
	    is the whole character of a kart engine; a single monotonic ramp has none of it.
	  * Idle/Drive crossfade — EngineAudio owns its OWN "Car Idle" clone as the low-RPM
	    bed; it fades OUT into the high "Drive Forward" loop as RPM rises, so the TIMBRE
	    changes with revs, not just pitch. The per-gear pitch band is tight on purpose
	    (vs the old 0.7..1.7 single-sample stretch) so the top end never chipmunks —
	    the gears + crossfade carry the speed read instead. The bed ducks during a
	    stationary burnout (state.revActive) so RevFX's rev owns that moment, no double.
	  * Redline — a top-end "Redline" loop that CROSSFADES IN above Drive past
	    REDLINE_IN_RPM (Drive fades out by the same fraction), so the very top of the
	    rev range shifts into a higher/whinier scream instead of Drive just pitching up.
	  * Engine Air Loop — a free-rev whine while airborne; every ground layer is gated
	    to onGround, so they duck to silence and this owns the sound in the air.
	  * Reverse Engine — a single loop rising while reversing (state.velocity < 0).
	  * Car Skid Loop — rises while drifting on the ground with some speed.

	Own-kart cosmetic; no replication. Every layer is pulled from Shared.SoundLibrary
	through SoundKit (each call returns its OWN clone, so sharing "Car Idle" with RevFX
	is fine), so a missing library sound just leaves that layer silent — same graceful
	contract as RevFX / the ability Assets loader.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local MathUtil = require(Shared:WaitForChild("Kart"):WaitForChild("MathUtil"))
local SoundKit = require(Shared:WaitForChild("SoundKit"))

local EngineAudio = {}

export type Handle = { detach: () -> () }

-- Library sound names (see AbilityAssetManager/SoundManifest LIBRARY).
local IDLE_NAME = "Car Idle" -- low-RPM bed (own clone; RevFX clones its own separately)
local DRIVE_NAME = "Drive Forward" -- high-RPM layer
local REDLINE_NAME = "Redline" -- top-end layer, crossfades in ABOVE Drive (higher/whinier)
local AIR_NAME = "Engine Air Loop" -- free-rev whine while airborne (wheels unloaded)
local REVERSE_NAME = "Reverse Engine"
local SKID_NAME = "Car Skid Loop"

-- ── Engine RPM model (0..1). The audio is built on THIS, not raw speed. ──────
local NUM_GEARS = 4
local RPM_ATTACK_TAU = 0.16 -- revving UP — quick, so revs lead the speed off the line
local RPM_DECAY_TAU = 0.42 -- lifting OFF — slow, so the engine winds down, not snaps
local AIR_RPM = 0.9 -- wheels unloaded in the air → engine free-revs near the top
local REVERSE_RPM_FRAC = 0.12 -- low idle-ish RPM while backing up (reverse layer carries it)
local BOOST_RPM = 1.0 -- boost pins the engine at redline
local BOOST_PITCH_BONUS = 0.12 -- extra pitch on top while boosting (engine screaming)

-- ── Drive layer (high-RPM tone, gear sawtooth) ──────────────────────────────
local DRIVE_MAX_VOLUME = 0.5
local DRIVE_IN_RPM = 0.1 -- RPM at which the drive layer starts coming up over the idle bed
-- Per-gear pitch band. Tight on purpose — the gear snaps + idle crossfade do the
-- "feels fast" work, so the sample never has to stretch into chipmunk territory.
local GEAR_PITCH_LOW = 0.85 -- pitch just AFTER an upshift (bottom of a gear)
local GEAR_PITCH_HIGH = 1.35 -- pitch just BEFORE an upshift (top of a gear)
local TOPEND_PITCH_RISE = 0.18 -- global pitch added across the whole rev range, so higher
-- gears still sit higher overall (not a flat repeating sawtooth)

-- ── Redline layer (very top-end — higher/whinier, crossfades ABOVE Drive) ────
-- Past REDLINE_IN_RPM this layer fades UP while Drive fades DOWN, so the timbre
-- shifts into a scream at the top instead of Drive just pitching higher.
local REDLINE_MAX_VOLUME = 0.15 -- subtle top harmonic LAYERED on Drive (not a replacement)
local REDLINE_IN_RPM = 0.86 -- only screams in at the very top of the rev range
local REDLINE_MIN_PITCH = 0.95
local REDLINE_MAX_PITCH = 1.25
local REDLINE_BOOST_PITCH_BONUS = 0.1 -- extra scream while boosting (pinned at redline)

-- ── Idle layer (low-RPM bed — the "Car Idle" loop) ──────────────────────────
local IDLE_MAX_VOLUME = 0.42 -- loudest at a standstill
local IDLE_FADE_RPM = 0.5 -- idle is fully gone by this RPM (drive has taken over)
local IDLE_MIN_PITCH = 0.9
local IDLE_MAX_PITCH = 1.25

-- ── Reverse layer ───────────────────────────────────────────────────────────
local REVERSE_MAX_VOLUME = 0.4
local REVERSE_MIN_PITCH = 0.8
local REVERSE_MAX_PITCH = 1.3

-- ── Skid layer ──────────────────────────────────────────────────────────────
local SKID_MAX_VOLUME = 0.5
local MIN_SKID_SPEED_FRAC = 0.1 -- need some motion for the skid to sound

-- ── Smoothing ───────────────────────────────────────────────────────────────
local VOLUME_TAU = 0.08 -- volume smoothing time-constant (s)
local PITCH_TAU = 0.05 -- pitch smoothing — also softens the gear-shift snap into a quick blip

-- Drive is silent in the air — the dedicated "Engine Air Loop" owns the free-rev
-- whine instead (see the air layer below), so Drive doesn't double up aloft.
local DRIVE_AIR_VOLUME_FRAC = 0 -- fraction of DRIVE_MAX_VOLUME while in the air

-- ── Airborne free-rev loop ("Engine Air Loop") ──────────────────────────────
-- Wheels off the ground = no engine load, so the motor free-revs. This loop owns
-- the sound aloft while every ground layer (idle/drive/redline/skid) ducks out.
local AIR_MAX_VOLUME = 0.4
local AIR_MIN_PITCH = 1.05
local AIR_MAX_PITCH = 1.3

-- One-shot air transitions (pulled from the library; silent if absent).
local LAND_NAME = "Land"
local HOP_NAME = "Hop"
local IMPACT_MAX_VOLUME = 0.6
local MIN_AIR_TIME_FOR_LAND = 0.18 -- ignore stud-step ground flicker over bumps
local HOP_MIN_UP_VEL = 18 -- only a real upward launch hops, not rolling off a ledge

local alpha = MathUtil.expAlpha

local function makeLoop(name: string, body: BasePart): Sound?
	local s = SoundKit.get(name)
	if not s then
		return nil
	end
	s.Looped = true
	s.Volume = 0
	s.RollOffMaxDistance = 90
	s.Parent = body
	s:Play()
	return s
end

-- RPM (0..1) -> drive playback pitch, with the per-gear sawtooth baked in. The
-- final gear has NO upshift above it, so it rides to the top instead of snapping
-- back; `within` naturally caps at 1 there.
local function gearPitch(rpm: number): number
	local gearF = rpm * NUM_GEARS
	local gear = math.min(math.floor(gearF), NUM_GEARS - 1)
	local within = gearF - gear -- 0..1 across the current gear
	return GEAR_PITCH_LOW + (GEAR_PITCH_HIGH - GEAR_PITCH_LOW) * within + TOPEND_PITCH_RISE * rpm
end

function EngineAudio.attach(kartModel: Model, state: any, stats: any): Handle
	local body = kartModel:FindFirstChild("Body") :: BasePart?
	if not body then
		return { detach = function() end }
	end

	local idle = makeLoop(IDLE_NAME, body)
	local drive = makeLoop(DRIVE_NAME, body)
	local redline = makeLoop(REDLINE_NAME, body)
	local air = makeLoop(AIR_NAME, body)
	local reverse = makeLoop(REVERSE_NAME, body)
	local skid = makeLoop(SKID_NAME, body)
	if not (idle or drive or redline or air or reverse or skid) then
		-- Nothing authored in the library yet — nothing to drive.
		return { detach = function() end }
	end

	local topSpeed = if typeof(stats.BaseTopSpeed) == "number" and stats.BaseTopSpeed > 1e-3
		then stats.BaseTopSpeed
		else 138
	local reverseTop = if typeof(stats.ReverseTopSpeed) == "number" and stats.ReverseTopSpeed > 1e-3
		then stats.ReverseTopSpeed
		else 40

	local rpm = 0
	local iVol, dVol, rVol, sVol = 0, 0, 0, 0
	local rlVol, aVol = 0, 0
	local dPitch, iPitch, rPitch = GEAR_PITCH_LOW, IDLE_MIN_PITCH, REVERSE_MIN_PITCH
	local rlPitch, aPitch = REDLINE_MIN_PITCH, AIR_MIN_PITCH
	local prevOnGround = true
	local airTime = 0
	local bound = true
	local conn = RunService.Heartbeat:Connect(function(dt)
		if not bound or not body.Parent then
			return
		end
		-- Signed: > 0 forward, < 0 reversing.
		local v = if typeof(state.velocity) == "number" then state.velocity else 0
		local onGround = state.onGround ~= false
		local boosting = (if typeof(state.boostTimer) == "number" then state.boostTimer else 0) > 0
		local fwdFrac = math.clamp(v / topSpeed, 0, 1)
		local revFrac = math.clamp(-v / reverseTop, 0, 1)
		local a = alpha(dt, VOLUME_TAU)
		local pa = alpha(dt, PITCH_TAU)

		-- Air transitions: a Hop on a real upward launch, a Land on a real touchdown
		-- (impact scaled by how long it was airborne). MIN_AIR_TIME filters the
		-- one-frame ground flicker the integrator throws over stud steps / bumps.
		if onGround then
			if not prevOnGround and airTime >= MIN_AIR_TIME_FOR_LAND then
				local impact = math.clamp(airTime / 0.6, 0.3, 1)
				SoundKit.play(LAND_NAME, body, IMPACT_MAX_VOLUME * impact)
			end
			airTime = 0
		else
			if prevOnGround then
				local vy = if typeof(state.verticalVel) == "number" then state.verticalVel else 0
				if vy >= HOP_MIN_UP_VEL then
					SoundKit.play(HOP_NAME, body, IMPACT_MAX_VOLUME)
				end
			end
			airTime += dt
		end
		prevOnGround = onGround

		-- ── RPM model ───────────────────────────────────────────────────────
		-- Where the engine "wants" to be this frame, chased with an asymmetric tau:
		-- fast on the way UP (revs lead the speed), slow on the way DOWN (the engine
		-- winds down on a lift instead of snapping with the speedo).
		local rpmTarget
		if not onGround then
			rpmTarget = AIR_RPM
		elseif v < 0 then
			rpmTarget = REVERSE_RPM_FRAC * revFrac
		else
			rpmTarget = fwdFrac
		end
		if boosting then
			rpmTarget = math.max(rpmTarget, BOOST_RPM)
		end
		local rpmTau = if rpmTarget > rpm then RPM_ATTACK_TAU else RPM_DECAY_TAU
		rpm = rpm + (rpmTarget - rpm) * alpha(dt, rpmTau)

		-- How far into the top-end we are — Redline fades UP and Drive fades DOWN
		-- across this, so the two crossfade instead of stacking at the top.
		local redlineFrac = math.clamp((rpm - REDLINE_IN_RPM) / (1 - REDLINE_IN_RPM), 0, 1)

		-- ── Idle bed (low-RPM tone) ─────────────────────────────────────────
		if idle then
			-- Loud at rest, gone once the drive layer owns the sound. Silenced in
			-- reverse and during a stationary burnout (RevFX owns that tone via its
			-- own Car Idle clone — state.revActive) so the two never double up.
			local idleFrac = math.clamp(rpm / IDLE_FADE_RPM, 0, 1)
			local idleTarget = if onGround and v >= 0 and state.revActive ~= true
				then IDLE_MAX_VOLUME * (1 - idleFrac)
				else 0
			iVol = iVol + (idleTarget - iVol) * a
			iPitch = iPitch + ((IDLE_MIN_PITCH + (IDLE_MAX_PITCH - IDLE_MIN_PITCH) * idleFrac) - iPitch) * pa
			idle.Volume = iVol
			idle.PlaybackSpeed = iPitch
		end

		-- ── Drive layer (high-RPM tone, gear sawtooth) ──────────────────────
		if drive then
			local vTarget
			if not onGround then
				vTarget = DRIVE_MAX_VOLUME * DRIVE_AIR_VOLUME_FRAC
			elseif v < 0 then
				vTarget = 0
			else
				-- Comes up over the idle bed past DRIVE_IN_RPM and STAYS full through the top —
				-- Redline layers ON TOP of it (same motor screaming), not a swap, so the
				-- engine never changes character at redline.
				vTarget = DRIVE_MAX_VOLUME
					* math.clamp((rpm - DRIVE_IN_RPM) / (1 - DRIVE_IN_RPM), 0, 1)
			end
			local pTarget = gearPitch(rpm) + (if boosting then BOOST_PITCH_BONUS else 0)
			dVol = dVol + (vTarget - dVol) * a
			dPitch = dPitch + (pTarget - dPitch) * pa
			drive.Volume = dVol
			drive.PlaybackSpeed = dPitch
		end

		-- ── Redline layer (very top-end — owns the scream above REDLINE_IN_RPM) ─
		if redline then
			-- Ground + forward only; airborne free-rev is owned by the air loop.
			local vTarget = if onGround and v >= 0 then REDLINE_MAX_VOLUME * redlineFrac else 0
			local pTarget = REDLINE_MIN_PITCH
				+ (REDLINE_MAX_PITCH - REDLINE_MIN_PITCH) * redlineFrac
				+ (if boosting then REDLINE_BOOST_PITCH_BONUS else 0)
			rlVol = rlVol + (vTarget - rlVol) * a
			rlPitch = rlPitch + (pTarget - rlPitch) * pa
			redline.Volume = rlVol
			redline.PlaybackSpeed = rlPitch
		end

		-- ── Reverse layer ───────────────────────────────────────────────────
		if reverse then
			-- Reverse only makes sense with traction on the ground.
			local vTarget = if onGround then REVERSE_MAX_VOLUME * revFrac else 0
			local pTarget = REVERSE_MIN_PITCH + (REVERSE_MAX_PITCH - REVERSE_MIN_PITCH) * revFrac
			rVol = rVol + (vTarget - rVol) * a
			rPitch = rPitch + (pTarget - rPitch) * pa
			reverse.Volume = rVol
			reverse.PlaybackSpeed = rPitch
		end

		-- ── Skid layer ──────────────────────────────────────────────────────
		if skid then
			-- No tyre contact in the air → no skid.
			local skidding = onGround
				and state.drift == true
				and math.abs(v) >= MIN_SKID_SPEED_FRAC * topSpeed
			local target = if skidding then SKID_MAX_VOLUME else 0
			sVol = sVol + (target - sVol) * a
			skid.Volume = sVol
		end

		-- ── Airborne free-rev loop (wheels unloaded → the engine free-revs) ──
		if air then
			-- Only aloft; every ground layer (idle/drive/redline/skid) is gated to
			-- onGround, so they duck to silence and this owns the sound in the air.
			local vTarget = if not onGround then AIR_MAX_VOLUME else 0
			-- Pitch rides the (high) air RPM so it reads as a free-rev whine.
			local pTarget = AIR_MIN_PITCH + (AIR_MAX_PITCH - AIR_MIN_PITCH) * math.clamp(rpm, 0, 1)
			aVol = aVol + (vTarget - aVol) * a
			aPitch = aPitch + (pTarget - aPitch) * pa
			air.Volume = aVol
			air.PlaybackSpeed = aPitch
		end
	end)

	local function detach()
		if not bound then
			return
		end
		bound = false
		conn:Disconnect()
		if idle then idle:Destroy() end
		if drive then drive:Destroy() end
		if redline then redline:Destroy() end
		if air then air:Destroy() end
		if reverse then reverse:Destroy() end
		if skid then skid:Destroy() end
	end

	return { detach = detach }
end

return EngineAudio
