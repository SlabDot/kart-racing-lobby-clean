--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: EngineAudio
--[[@description:
	Looped engine audio for the OWN kart, built on a simulated engine RPM (0..1) rather
	than raw speed so it reads like a motor. Own-kart cosmetic; no replication. Layers:

	  * RPM model — fast-attack / slow-decay tracking of speed (pinned at redline by boost,
	    free-revved in air). Fast up so revs lead the speed off the line; slow down so a
	    lift winds the engine down instead of snapping with the speedo.
	  * Gear sawtooth — RPM split into NUM_GEARS bands; pitch climbs then snaps down on
	    each upshift. That sawtooth is the character of the engine.
	  * Idle/Drive crossfade — low "Car Idle" bed fades out into the high "Drive Forward"
	    loop as RPM rises (timbre changes, not just pitch). Bed ducks during a stationary
	    burnout (state.revActive) so RevFX owns that moment.
	  * Redline — top-end loop crossfading in above Drive past REDLINE_IN_RPM for the scream.
	  * Engine Air Loop — free-rev whine aloft; all ground layers gate to onGround.
	  * Reverse Engine — rises while reversing. Car Skid Loop — rises while drifting moving.

	Every layer comes from Shared.SoundLibrary via SoundKit (own clone per call); a missing
	library sound just leaves that layer silent.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local MathUtil = require(Shared:WaitForChild("Kart"):WaitForChild("Util"):WaitForChild("MathUtil"))
local SoundKit = require(Shared:WaitForChild("SoundKit"))
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local getLocalFocusPosition = Import("RemoteKartView_FocusPosition")

local EngineAudio = {}

-- Volume/PlaybackSpeed are engine property writes, and the smoothing below converges to a value it
-- then re-writes every frame forever. Below these deltas nothing is audible, so the write is skipped.
local VOL_EPS = 5e-4
local PITCH_EPS = 1e-3
-- Weak-keyed so a detached kart's clones drop out with the sounds themselves.
local wroteVol: { [Sound]: number } = (setmetatable({}, { __mode = "k" }) :: any)
local wrotePitch: { [Sound]: number } = (setmetatable({}, { __mode = "k" }) :: any)

local function setVolume(sound: Sound, v: number)
	local last = wroteVol[sound]
	if last == nil or math.abs(last - v) > VOL_EPS then
		wroteVol[sound] = v
		sound.Volume = v
	end
end

local function setPitch(sound: Sound, p: number)
	local last = wrotePitch[sound]
	if last == nil or math.abs(last - p) > PITCH_EPS then
		wrotePitch[sound] = p
		sound.PlaybackSpeed = p
	end
end

-- Out past its rolloff a kart's engine is silent, so the whole eight-layer update for it is dead
-- work -- and a full grid is mostly out there. Distance is re-checked a few times a second (a kart
-- crosses the band in far longer than that) and the layers are faded out, not cut, on the way past.
local AUDIBLE_CHECK_INTERVAL = 0.2
local AUDIBLE_MARGIN = 20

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
local DRIVE_MAX_VOLUME = 0.65
local DRIVE_IN_RPM = 0.1 -- RPM at which the drive layer starts coming up over the idle bed
-- Per-gear pitch band. Tight on purpose — the gear snaps + idle crossfade do the
-- "feels fast" work, so the sample never has to stretch into chipmunk territory.
local GEAR_PITCH_LOW = 0.85 -- pitch just AFTER an upshift (bottom of a gear)
local GEAR_PITCH_HIGH = 1.35 -- pitch just BEFORE an upshift (top of a gear)
local TOPEND_PITCH_RISE = 0.18 -- global pitch added across the whole rev range, so higher
-- gears still sit higher overall (not a flat repeating sawtooth)
-- Hard ceiling on the stretch, because the three terms above STACK: top of 4th (1.35) + the
-- top-end rise (0.18) + the boost bonus (0.12) reached 1.65, which is the chipmunk territory the
-- band above is meant to avoid. The scream past this point is the Redline layer's job (timbre),
-- not more resampling.
local DRIVE_MAX_PITCH = 1.45

-- ── Redline layer (very top-end — higher/whinier, crossfades ABOVE Drive) ────
-- Past REDLINE_IN_RPM this layer fades UP while Drive fades DOWN, so the timbre
-- shifts into a scream at the top instead of Drive just pitching higher.
local REDLINE_MAX_VOLUME = 0.2 -- subtle top harmonic LAYERED on Drive (not a replacement)
local REDLINE_IN_RPM = 0.86 -- only screams in at the very top of the rev range
local REDLINE_MIN_PITCH = 0.95
local REDLINE_MAX_PITCH = 1.25
local REDLINE_BOOST_PITCH_BONUS = 0.1 -- extra scream while boosting (pinned at redline)

-- ── Idle layer (low-RPM bed — the "Car Idle" loop) ──────────────────────────
local IDLE_MAX_VOLUME = 0.15 -- loudest at a standstill
local IDLE_FADE_RPM = 0.5 -- idle is fully gone by this RPM (drive has taken over)
local IDLE_MIN_PITCH = 0.9
local IDLE_MAX_PITCH = 1.25

-- ── Reverse layer ───────────────────────────────────────────────────────────
local REVERSE_MAX_VOLUME = 0.52
local REVERSE_MIN_PITCH = 0.8
local REVERSE_MAX_PITCH = 1.3

-- ── Skid layer ──────────────────────────────────────────────────────────────
local SKID_MAX_VOLUME = 0.45
local MIN_SKID_SPEED_FRAC = 0.1 -- need some motion for the skid to sound

-- ── Ambient bed (per-kart continuous loop: hover hum / siren) ────────────────
-- Rides the engine rather than sitting flat: barely there at a standstill, full once the kart is
-- actually moving. Ceiling is half what the old fixed level was — a siren mixed at engine volume
-- sat on top of everything else.
local AMBIENT_MIN_VOLUME = 0.04
local AMBIENT_MAX_VOLUME = 0.16
local AMBIENT_RAMP_RPM = 0.55 -- fully up by here, so it peaks well before redline

-- ── Audible field (every engine layer) ──────────────────────────────────────
-- Full volume out to ROLLOFF_MIN, then away to nothing by ROLLOFF_MAX. The min is what keeps the
-- own kart at full level under a chase camera; it is NOT a Roblox default and must be set
-- explicitly, or a per-kart voice inherits 10 and plays quiet (see makeLoop).
local ROLLOFF_MIN = 60
local ROLLOFF_MAX = 90

-- ── Master level ────────────────────────────────────────────────────────────
-- ONE knob over every layer below, which keep their values as the BALANCE between each other.
-- Turn this, not the eight of them. Sound.Volume runs to 10, so >1 is headroom, not a clamp.
local ENGINE_GAIN = 1.3

-- ── Someone ELSE's kart ─────────────────────────────────────────────────────
-- Same engine model, different mix. The own-kart field is deliberately flat out to 60 studs, which
-- for a rival would put a kart across the track at the level of the motor under you — so a remote
-- kart gets a rolloff that actually falls away, and sits back in the mix besides. A FRACTION of
-- ENGINE_GAIN rather than an absolute, so raising the master doesn't quietly bury the rivals.
local REMOTE_GAIN_FRAC = 0.55
local REMOTE_ROLLOFF_MIN = 18
local REMOTE_ROLLOFF_MAX = 150

-- ── Smoothing ───────────────────────────────────────────────────────────────
local VOLUME_TAU = 0.08 -- volume smoothing time-constant (s)
local PITCH_TAU = 0.05 -- pitch smoothing — also softens the gear-shift snap into a quick blip

-- Drive is silent in the air — the dedicated "Engine Air Loop" owns the free-rev
-- whine instead (see the air layer below), so Drive doesn't double up aloft.
local DRIVE_AIR_VOLUME_FRAC = 0 -- fraction of DRIVE_MAX_VOLUME while in the air

-- ── Airborne free-rev loop ("Engine Air Loop") ──────────────────────────────
-- Wheels off the ground = no engine load, so the motor free-revs. This loop owns
-- the sound aloft while every ground layer (idle/drive/redline/skid) ducks out.
local AIR_MAX_VOLUME = 0.52
local AIR_MIN_PITCH = 1.05
local AIR_MAX_PITCH = 1.3

-- One-shot air transitions (pulled from the library; silent if absent).
local LAND_NAME = "Land"
local HOP_NAME = "Hop"
local IMPACT_MAX_VOLUME = 0.78
local MIN_AIR_TIME_FOR_LAND = 0.18 -- ignore stud-step ground flicker over bumps
local HOP_MIN_UP_VEL = 18 -- only a real upward launch hops, not rolling off a ledge

local alpha = MathUtil.expAlpha

-- Resolve the per-kart sound name first, the shared default second, so a kart with no
-- override — or one whose per-kart sound isn't authored yet — falls back to the current
-- engine instead of going silent.
local function makeLoop(perKart: (string | false)?, default: string?, body: BasePart, rollMin: number, rollMax: number): Sound?
	-- `false` is the kart saying it HAS no such layer (the Skate has no engine to idle), so it must not
	-- fall through to the shared default the way an unset name does.
	if perKart == false then
		return nil
	end
	local name = if type(perKart) == "string" then perKart else nil
	local s = (if name then SoundKit.get(name) else nil) or (if default then SoundKit.get(default) else nil)
	if not s then
		return nil
	end
	s.Looped = true
	s.Volume = 0
	-- BOTH ends pinned. The shared engine sounds are authored at a 60-stud min, but the per-kart
	-- voices were scaffolded on Roblox's 10-stud default — and inverse rolloff attenuates by
	-- min/distance past it, so at a ~25-stud chase cam every kart that HAD its own engine played at
	-- ~0.4x the level of the shared fallback it replaced. Setting only the max left that in place.
	s.RollOffMinDistance = rollMin
	s.RollOffMaxDistance = rollMax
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

-- The cap the sim is actually driving toward this frame — GroundedStep's formula, minus the
-- surface multiplier we can't see from here. Measured live because coins, a boost, the sustain
-- ramp and catch-up all RAISE it: against a fixed BaseTopSpeed, everything past stock pinned
-- fwdFrac at 1, so a fast kart sat flat out at redline with every layer at maximum pitch and the
-- engine stopped answering the throttle at all. Leaving surface speedMult out is deliberate — it
-- only ever lowers the cap, and dividing by it would rev the engine UP on grass.
local function liveTopSpeed(state: any, stats: any, base: number): number
	local coinFactor = 1 + (if typeof(state.coins) == "number" then state.coins else 0)
		* (if typeof(stats.CoinTopSpeedBonusPerCoin) == "number" then stats.CoinTopSpeedBonusPerCoin else 0)
	local boostBonus = if (if typeof(state.boostTimer) == "number" then state.boostTimer else 0) > 0
		then (if typeof(state.boostMagnitude) == "number" then state.boostMagnitude else 0)
		else 0
	local sustain = if typeof(state.sustainBonus) == "number" then state.sustainBonus else 0
	local catchup = if typeof(state.catchupBonus) == "number" then state.catchupBonus else 0
	return math.max((base + boostBonus + sustain + catchup) * coinFactor, 1e-3)
end

-- `remote` = someone else's kart, driven off RemoteKartView's replicated state. Drops the two
-- layers that only read from the driver's seat (the redline harmonic and the airborne free-rev
-- whine) and the hop/land one-shots, which CollisionFX already covers out there.
function EngineAudio.attach(kartModel: Model, state: any, stats: any, remote: boolean?): Handle
	local body = kartModel:FindFirstChild("Body") :: BasePart?
	if not body then
		return { detach = function() end }
	end

	local gain = ENGINE_GAIN * (if remote then REMOTE_GAIN_FRAC else 1)
	local rollMin = if remote then REMOTE_ROLLOFF_MIN else ROLLOFF_MIN
	local rollMax = if remote then REMOTE_ROLLOFF_MAX else ROLLOFF_MAX

	local sounds = if typeof(stats.Sounds) == "table" then stats.Sounds else nil
	local idle = makeLoop(sounds and sounds.EngineIdle, IDLE_NAME, body, rollMin, rollMax)
	local drive = makeLoop(sounds and sounds.EngineDrive, DRIVE_NAME, body, rollMin, rollMax)
	local redline = if remote then nil else makeLoop(nil, REDLINE_NAME, body, rollMin, rollMax)
	local air = if remote then nil else makeLoop(nil, AIR_NAME, body, rollMin, rollMax)
	local reverse = makeLoop(sounds and sounds.EngineReverse, REVERSE_NAME, body, rollMin, rollMax)
	local skid = makeLoop(nil, SKID_NAME, body, rollMin, rollMax)
	-- Ambient bed (hover hum / siren). No shared default, so silent unless the kart names one.
	local ambient = makeLoop(sounds and sounds.AmbientLoop, nil, body, rollMin, rollMax)
	if ambient then
		ambient.Volume = AMBIENT_MIN_VOLUME * gain
	end
	if not (idle or drive or redline or air or reverse or skid or ambient) then
		-- Nothing authored in the library yet — nothing to drive.
		return { detach = function() end }
	end

	local baseTopSpeed = if typeof(stats.BaseTopSpeed) == "number" and stats.BaseTopSpeed > 1e-3
		then stats.BaseTopSpeed
		else 138
	local reverseTop = if typeof(stats.ReverseTopSpeed) == "number" and stats.ReverseTopSpeed > 1e-3
		then stats.ReverseTopSpeed
		else 40

	local rpm = 0
	local iVol, dVol, rVol, sVol = 0, 0, 0, 0
	local rlVol, aVol = 0, 0
	local amVol = AMBIENT_MIN_VOLUME * gain
	local dPitch, iPitch, rPitch = GEAR_PITCH_LOW, IDLE_MIN_PITCH, REVERSE_MIN_PITCH
	local rlPitch, aPitch = REDLINE_MIN_PITCH, AIR_MIN_PITCH
	local prevOnGround = true
	local airTime = 0
	local bound = true
	local lastAudibleCheck = 0
	local audible = true
	local silenced = false
	local audibleRange = rollMax + AUDIBLE_MARGIN
	local conn = RunService.Heartbeat:Connect(function(dt)
		if not bound or not body.Parent then
			return
		end

		local clock = os.clock()
		if clock - lastAudibleCheck >= AUDIBLE_CHECK_INTERVAL then
			lastAudibleCheck = clock
			local focus = getLocalFocusPosition()
			audible = focus == nil or (body.Position - focus).Magnitude <= audibleRange
		end
		if not audible then
			-- One pass to fade the layers out, then nothing until it comes back in range.
			if silenced then return end
			silenced = true
			if idle then setVolume(idle, 0) end
			if drive then setVolume(drive, 0) end
			if redline then setVolume(redline, 0) end
			if air then setVolume(air, 0) end
			if reverse then setVolume(reverse, 0) end
			if skid then setVolume(skid, 0) end
			if ambient then setVolume(ambient, 0) end
			iVol, dVol, rVol, sVol, rlVol, aVol, amVol = 0, 0, 0, 0, 0, 0, 0
			return
		end
		silenced = false
		-- Signed: > 0 forward, < 0 reversing.
		local v = if typeof(state.velocity) == "number" then state.velocity else 0
		local onGround = state.onGround ~= false
		-- boostActive, not boostTimer: this pins the RPM floor and adds the scream on top, and coasting
		-- or reversing through the tail of a boost had the engine screaming at a kart slowing down.
		-- liveTopSpeed above deliberately stays on boostTimer -- the CAP really is still raised.
		local boosting = state.boostActive == true
		local topSpeed = liveTopSpeed(state, stats, baseTopSpeed)
		local fwdFrac = math.clamp(v / topSpeed, 0, 1)
		local revFrac = math.clamp(-v / reverseTop, 0, 1)
		local a = alpha(dt, VOLUME_TAU)
		local pa = alpha(dt, PITCH_TAU)

		-- Air transitions: a Hop on a real upward launch, a Land on a real touchdown
		-- (impact scaled by how long it was airborne). MIN_AIR_TIME filters the
		-- one-frame ground flicker the integrator throws over stud steps / bumps.
		if onGround then
			if not remote and not prevOnGround and airTime >= MIN_AIR_TIME_FOR_LAND then
				local impact = math.clamp(airTime / 0.6, 0.3, 1)
				SoundKit.play(LAND_NAME, body, IMPACT_MAX_VOLUME * impact)
			end
			airTime = 0
		else
			if prevOnGround and not remote then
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
				then IDLE_MAX_VOLUME * gain * (1 - idleFrac)
				else 0
			iVol = iVol + (idleTarget - iVol) * a
			iPitch = iPitch + ((IDLE_MIN_PITCH + (IDLE_MAX_PITCH - IDLE_MIN_PITCH) * idleFrac) - iPitch) * pa
			setVolume(idle, iVol)
			setPitch(idle, iPitch)
		end

		-- ── Drive layer (high-RPM tone, gear sawtooth) ──────────────────────
		if drive then
			local vTarget
			if not onGround then
				vTarget = DRIVE_MAX_VOLUME * gain * DRIVE_AIR_VOLUME_FRAC
			elseif v < 0 then
				vTarget = 0
			else
				-- Comes up over the idle bed past DRIVE_IN_RPM and STAYS full through the top —
				-- Redline layers ON TOP of it (same motor screaming), not a swap, so the
				-- engine never changes character at redline.
				vTarget = DRIVE_MAX_VOLUME * gain
					* math.clamp((rpm - DRIVE_IN_RPM) / (1 - DRIVE_IN_RPM), 0, 1)
			end
			local pTarget = math.min(gearPitch(rpm) + (if boosting then BOOST_PITCH_BONUS else 0), DRIVE_MAX_PITCH)
			dVol = dVol + (vTarget - dVol) * a
			dPitch = dPitch + (pTarget - dPitch) * pa
			setVolume(drive, dVol)
			setPitch(drive, dPitch)
		end

		-- ── Redline layer (very top-end — owns the scream above REDLINE_IN_RPM) ─
		if redline then
			-- Ground + forward only; airborne free-rev is owned by the air loop.
			local vTarget = if onGround and v >= 0 then REDLINE_MAX_VOLUME * gain * redlineFrac else 0
			local pTarget = REDLINE_MIN_PITCH
				+ (REDLINE_MAX_PITCH - REDLINE_MIN_PITCH) * redlineFrac
				+ (if boosting then REDLINE_BOOST_PITCH_BONUS else 0)
			rlVol = rlVol + (vTarget - rlVol) * a
			rlPitch = rlPitch + (pTarget - rlPitch) * pa
			setVolume(redline, rlVol)
			setPitch(redline, rlPitch)
		end

		-- ── Reverse layer ───────────────────────────────────────────────────
		if reverse then
			-- Reverse only makes sense with traction on the ground.
			local vTarget = if onGround then REVERSE_MAX_VOLUME * gain * revFrac else 0
			local pTarget = REVERSE_MIN_PITCH + (REVERSE_MAX_PITCH - REVERSE_MIN_PITCH) * revFrac
			rVol = rVol + (vTarget - rVol) * a
			rPitch = rPitch + (pTarget - rPitch) * pa
			setVolume(reverse, rVol)
			setPitch(reverse, rPitch)
		end

		-- ── Skid layer ──────────────────────────────────────────────────────
		if skid then
			-- No tyre contact in the air → no skid.
			local skidding = onGround
				and state.drift == true
				and math.abs(v) >= MIN_SKID_SPEED_FRAC * topSpeed
			local target = if skidding then SKID_MAX_VOLUME * gain else 0
			sVol = sVol + (target - sVol) * a
			setVolume(skid, sVol)
		end

		-- ── Airborne free-rev loop (wheels unloaded → the engine free-revs) ──
		if air then
			-- Only aloft; every ground layer (idle/drive/redline/skid) is gated to
			-- onGround, so they duck to silence and this owns the sound in the air.
			local vTarget = if not onGround then AIR_MAX_VOLUME * gain else 0
			-- Pitch rides the (high) air RPM so it reads as a free-rev whine.
			local pTarget = AIR_MIN_PITCH + (AIR_MAX_PITCH - AIR_MIN_PITCH) * math.clamp(rpm, 0, 1)
			aVol = aVol + (vTarget - aVol) * a
			aPitch = aPitch + (pTarget - aPitch) * pa
			setVolume(air, aVol)
			setPitch(air, aPitch)
		end

		-- ── Ambient bed (hover hum / siren) ─────────────────────────────────
		if ambient then
			-- Reverse counts as driving: revFrac, not just rpm, which reverse pins near idle.
			local drivenFrac = math.clamp(math.max(rpm, revFrac) / AMBIENT_RAMP_RPM, 0, 1)
			local target = (AMBIENT_MIN_VOLUME + (AMBIENT_MAX_VOLUME - AMBIENT_MIN_VOLUME) * drivenFrac) * gain
			amVol = amVol + (target - amVol) * a
			setVolume(ambient, amVol)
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
		if ambient then ambient:Destroy() end
	end

	return { detach = detach }
end

return EngineAudio
