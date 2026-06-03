--!strict
--@title: Abilities.Util.Effects
--[[
	Unified server -> client effect channel.

	The server stamps `Effect_<Kind>_<Field>` attributes on a kart Model
	to declare "this kart has effect X for N seconds." The owning client
	calls `Effects.apply` once per fixedStep (right after Tick.run) and
	the framework reads those attributes, mutates the integrator state
	this tick, and auto-clears expired effects.

	Naming convention exists so multiple concurrent effects don't stomp
	each other's attribute namespace -- the previous magnet code used
	bare `MagnetPullSrcId` / `MagnetNoCollideUntil` etc. and any new
	ability would have to invent its own prefixes. Effect_Pull_* etc.
	cleanly partitions per-kind.

	Effect kinds:
	  - Pull        : home this kart toward a source kart (Magnetizer)
	  - Vortex      : home this kart toward a fixed world point (BlackHole
	                  suction); radius-gated each tick
	  - Levitate    : lift this kart to a hover height and hold it there with
	                  traction gone (UFO tractor beam); falls on expiry
	  - NoCollide   : swap to "MagnetActive" collision group (server-side)
	                  so the puller / pulled pair don't bump each other
	  - SpeedFloor  : clamp state.velocity to a minimum each tick
	  - Boost       : feed the integrator's top-speed boost channel
	  - Slow        : multiplicative cap on forward velocity each tick
	  - Knockback   : one-shot translational impulse (consumed first tick)
	  - Fling       : one-shot launch up + outward (BlackHole collapse)
	  - Tumble      : spin the kart's heading for a window (comedic helicopter)
	  - Stun        : suppress throttle / decay velocity for a window
	  - BrakesCut   : disable brake/reverse input for a window (CutTheBrakes)

	Each kind has its own Until timestamp, so they expire independently.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Kart = Shared:WaitForChild("Kart")
local MathUtil = require(Kart:WaitForChild("MathUtil"))

local Karts = require(script.Parent:WaitForChild("Karts"))

local Effects = {}

-- Synchronized server time. Effect deadlines are stamped on one machine
-- (usually the SERVER, in OnServerActivated) and read on another (the VICTIM's
-- client, in Effects.apply). now() is per-process uptime and is NOT
-- comparable across machines: a freshly-booted server stamps a small `until_`
-- that a client whose app has been open a while reads as already expired, so
-- the effect (e.g. BlackHole suction) never applies. GetServerTimeNow() reports
-- the same synced clock on the server and every client, so deadlines line up.
local function now(): number
	return workspace:GetServerTimeNow()
end

export type PullMode = "park-front" | "park-behind"

-- Pull tuning. Kept module-local (not stats) because these are gameplay
-- shape constants the Magnetizer ability owns, not per-kart values.
local PULL_FLOOR_STUDS_SEC = 60
local PULL_FACTOR = 1.6
local PULL_FRONT_PARK_STUDS = 14
local PULL_BEHIND_PARK_STUDS = 10
local PULL_STOP_RADIUS = 4
local PULL_TETHER_BREAK_STUDS = 70
local PULL_YAW_MAX_RATE_RAD = 0.4

-- Vortex (BlackHole suction) tuning. The kart gets dragged toward a fixed
-- world point, but NOT in a straight line -- it SPIRALS: a radial pull inward
-- plus a tangential swirl around the center, so it orbits the singularity like
-- an accretion disc and whips faster the closer it gets (angular-momentum
-- feel), while a yaw tumble spins the kart so the driver is dizzy and fighting
-- for control. All three ramp from EDGE (rim) to CENTER (throat). The driver
-- keeps enough thrust to resist at the rim but is helpless near the throat.
local VORTEX_RADIUS = 52
local VORTEX_INNER = 5
-- Radial pull (studs/sec) -- how hard it sucks you toward the center.
local VORTEX_EDGE_SPEED = 40
local VORTEX_CENTER_SPEED = 130
-- Tangential swirl (studs/sec) -- how fast you orbit AROUND the center.
local VORTEX_ORBIT_EDGE = 28
local VORTEX_ORBIT_CENTER = 110
-- Kart yaw tumble (radians/sec) -- the disorienting spin of the chassis.
local VORTEX_SPIN_EDGE = math.rad(70)
local VORTEX_SPIN_CENTER = math.rad(320)

-- Levitate (UFO tractor beam) tuning. The victim eases up to BaseY + lift, hangs
-- there with no traction, and slowly spins ("abducted"). RISE_ALPHA is the
-- per-tick approach to the hover height; the damps bleed off ground/air momentum
-- so the driver can't steer out; SPIN is the lazy helpless rotation.
local LEVITATE_RISE_ALPHA = 0.18
local LEVITATE_VEL_DAMP = 0.9
local LEVITATE_AIRVEL_DAMP = 0.85
local LEVITATE_SPIN_RAD = math.rad(50)

-- Resolve KartService.Physics.Groups on the SERVER only. CollisionGroup
-- is a Part property that replicates, so the server-side group swap is
-- visible to clients without the client needing to query PhysicsService.
-- Lazy/optional require so we don't error if Agent 2's module isn't in
-- the tree yet during the staged refactor.
local Groups: any = nil
local function ensureGroups(): any
	if Groups then return Groups end
	if not RunService:IsServer() then return nil end
	local ServerScriptService = game:GetService("ServerScriptService")
	local kartSvc = ServerScriptService:FindFirstChild("KartService")
	if not kartSvc then return nil end
	local physics = kartSvc:FindFirstChild("Physics")
	if not physics then return nil end
	local mod = physics:FindFirstChild("Groups")
	if not mod or not mod:IsA("ModuleScript") then return nil end
	local ok, result = pcall(require, mod)
	if ok and typeof(result) == "table" then
		Groups = result
		return Groups
	end
	return nil
end

-- ============================================================
-- REGISTRY
-- ============================================================
--[[
	Effect kinds are registered into KINDS with an explicit `order`
	number. Order matters because each per-tick `apply` mutates the
	same integrator `state` table and later kinds observe the result of
	earlier ones:

	  10 Pull        -- moves state.position toward source kart first,
	                    so velocity-based kinds see the new position.
	  20 SpeedFloor  -- clamps state.velocity UP to a minimum.
	  30 Boost       -- raises the top-speed cap via boost channel.
	  40 Slow        -- multiplicative cap DOWN; must run after Boost so
	                    a slow always wins over a boost on this tick.
	  50 NoCollide   -- swaps collision group last; purely a Part property
	                    side-effect, depends on nothing else this tick.
	  60 Knockback   -- one-shot impulse, consumed and cleared in one tick.
	  70 Stun        -- zeroes velocity / throttle; runs last so it brakes
	                    after every other kind has finished writing.

	Adding a new effect kind is a single `register({...})` call:
	  - give it a unique `name`
	  - pick an `order` slot (10..70 are taken; insert in between as needed)
	  - list every attribute name it stamps in `attrs` so Effects.clear
	    can wipe them generically
	  - write `apply(state, kartModel, stats)` -- read attrs, mutate
	    state, auto-call clear() when the Until attr is past
	  - optional `onClear(kart)` for non-attribute teardown (NoCollide
	    restores the collision group). Default tears down `attrs` only.
]]

type EffectKind = {
	name: string,
	order: number,
	attrs: { string },
	apply: (state: any, kartModel: Model, stats: any) -> (),
	onClear: ((kart: Model) -> ())?,
}

local KINDS: { EffectKind } = {}
local KINDS_BY_NAME: { [string]: EffectKind } = {}

local function register(spec: EffectKind)
	table.insert(KINDS, spec)
	KINDS_BY_NAME[spec.name] = spec
	table.sort(KINDS, function(a, b) return a.order < b.order end)
end

-- Default clear: wipe every attribute the kind declares, then run the
-- optional onClear hook for any extra teardown (collision group restore,
-- etc.). Callers should NOT touch attrs directly; go through this.
local function clearKind(kart: Model, spec: EffectKind)
	for _, attr in ipairs(spec.attrs) do
		kart:SetAttribute(attr, nil)
	end
	if spec.onClear then
		spec.onClear(kart)
	end
end

-- ============================================================
-- ONE-SHOT (Knockback / Fling / Teleport) — replication-safe consume
-- ============================================================
-- These impulses are stamped by the SERVER and consumed by the VICTIM's OWN
-- client (driver-authoritative). The victim USED to clear the attributes after
-- consuming — but client-side attribute writes don't replicate back to the
-- server, so the server kept the old values. A second stamp with IDENTICAL
-- values (e.g. UFO always Up=140, Shockwave always Mag=80) was then a no-op
-- from the server's view → it never re-replicated → the victim's client still
-- had its locally-cleared nils → the launch silently failed on every repeat
-- ("I see the VFX but the kart doesn't go up the second time").
--
-- Fix: the client NEVER clears the value attributes; it instead records the
-- `Until` deadline of the stamp it last consumed (`ConsumedUntil`) and only
-- re-fires when a NEW Until appears. `Until = now() + WINDOW` where now() is the
-- SYNCED server clock (GetServerTimeNow), so every stamp event gets a distinct,
-- monotonically-increasing value — even when the *values* are constant, the
-- Until always changes and re-replicates.
--
-- Critically, using the clock-derived Until as the identity (rather than a
-- per-machine integer counter) is collision-proof when a kart is flung by BOTH
-- the server (most abilities) AND its own client (GiantMode's bulldoze fling):
-- a private integer counter on each machine would diverge and a server stamp
-- could land on a Seq the client already consumed; two clock timestamps from
-- distinct stamp events never collide.
local function freshOneShot(kart: Model, kind: string): boolean
	local until_ = kart:GetAttribute("Effect_" .. kind .. "_Until")
	if typeof(until_) ~= "number" then return false end
	-- Already consumed THIS exact stamp.
	if kart:GetAttribute("Effect_" .. kind .. "_ConsumedUntil") == until_ then return false end
	if now() > until_ then
		-- Stale (kart wasn't ticking in time): mark consumed so it never fires late.
		kart:SetAttribute("Effect_" .. kind .. "_ConsumedUntil", until_)
		return false
	end
	return true
end

local function markOneShot(kart: Model, kind: string)
	kart:SetAttribute("Effect_" .. kind .. "_ConsumedUntil", kart:GetAttribute("Effect_" .. kind .. "_Until"))
end

-- One-shot safety window (seconds). Generous vs. attribute replication latency
-- so the victim reliably ticks within it; a stale impulse older than this is
-- dropped instead of firing late.
local ONESHOT_WINDOW = 0.5

-- ============================================================
-- PULL
-- ============================================================

register({
	name = "Pull",
	order = 10,
	attrs = { "Effect_Pull_SrcId", "Effect_Pull_Until", "Effect_Pull_Mode" },
	apply = function(state: any, kartModel: Model, stats: any)
		local srcId = kartModel:GetAttribute("Effect_Pull_SrcId")
		local until_ = kartModel:GetAttribute("Effect_Pull_Until")
		local mode = kartModel:GetAttribute("Effect_Pull_Mode")
		if typeof(srcId) ~= "number" or typeof(until_) ~= "number" then return end
		if now() > until_ then
			Effects.clear(kartModel, "Pull")
			return
		end

		local srcKart = Karts.findByOwner(srcId)
		local srcBody = Karts.getBody(srcKart)
		if not (srcKart and srcBody) then
			Effects.clear(kartModel, "Pull")
			return
		end

		-- Tether break: source got too far away.
		local srcRelFlat = Vector3.new(
			srcBody.Position.X - state.position.X, 0,
			srcBody.Position.Z - state.position.Z
		)
		if srcRelFlat.Magnitude > PULL_TETHER_BREAK_STUDS then
			Effects.clear(kartModel, "Pull")
			return
		end

		-- Destination relative to source's visual forward (-X axis).
		-- park-behind subtracts the slipstream offset, park-front adds the
		-- park-in-front offset. Sign is mode-driven so the same +srcFwd*k
		-- formula handles both cases.
		local srcFwd = -srcBody.CFrame.RightVector
		local destPos: Vector3
		if mode == "park-behind" then
			destPos = srcBody.Position - srcFwd * PULL_BEHIND_PARK_STUDS
		else
			destPos = srcBody.Position + srcFwd * PULL_FRONT_PARK_STUDS
		end

		-- Pull speed scales with source kart's current forward speed (from
		-- the Speed attribute the server pose handler publishes).
		local sourceSpeed = srcKart:GetAttribute("Speed")
		local srcSpeedAbs = if typeof(sourceSpeed) == "number" then math.abs(sourceSpeed) else 0
		local pullSpeed = math.max(PULL_FLOOR_STUDS_SEC, srcSpeedAbs * PULL_FACTOR)
		local toDest = destPos - state.position
		local flat = Vector3.new(toDest.X, 0, toDest.Z)
		local d = flat.Magnitude
		if d > PULL_STOP_RADIUS then
			local step = flat.Unit * (pullSpeed * stats.FixedDt)
			if step.Magnitude > (d - PULL_STOP_RADIUS) then
				step = flat.Unit * (d - PULL_STOP_RADIUS)
			end
			state.position = state.position + step
		end

		-- Yaw bias toward source facing. Mesh authoring offsets yaw by pi
		-- vs render, so target = srcYaw + pi. Rate-capped so the driver's
		-- steer input still wins.
		local _, srcYaw, _ = srcKart:GetPivot():ToOrientation()
		local yawDelta = MathUtil.shortestArcDelta(state.yaw, srcYaw + math.pi)
		local maxStep = PULL_YAW_MAX_RATE_RAD * stats.FixedDt
		local yawStep = if math.abs(yawDelta) <= maxStep
			then yawDelta
			else (if yawDelta > 0 then maxStep else -maxStep)
		state.yaw = state.yaw + yawStep
	end,
})

-- ============================================================
-- VORTEX (BlackHole suction)
-- ============================================================
-- Like Pull, but homes toward a FIXED world point (the singularity) -- and it
-- SPIRALS rather than pulling straight in. Stamped on every opponent for the
-- suction window; the radius gate here -- not the stamp -- decides who actually
-- gets caught, so a kart that drives INTO range mid-window starts orbiting too
-- (a real field, not a one-time snapshot). Horizontal drag (the kart stays on
-- the ground) but the chassis tumbles via yaw so it FEELS like a whirlpool.

register({
	name = "Vortex",
	order = 15,
	attrs = { "Effect_Vortex_Pos", "Effect_Vortex_Until" },
	apply = function(state: any, kartModel: Model, stats: any)
		local pos = kartModel:GetAttribute("Effect_Vortex_Pos")
		local until_ = kartModel:GetAttribute("Effect_Vortex_Until")
		if typeof(pos) ~= "Vector3" or typeof(until_) ~= "number" then return end
		if now() > until_ then
			Effects.clear(kartModel, "Vortex")
			return
		end
		local toHole = Vector3.new(pos.X - state.position.X, 0, pos.Z - state.position.Z)
		local d = toHole.Magnitude
		if d > VORTEX_RADIUS then return end -- outside the rim: no grip yet
		local dt = stats.FixedDt
		-- Closeness 0 at the rim -> 1 at the throat (clamped, since d can dip
		-- below INNER while still swirling). Drives all three intensities.
		local closeness = math.clamp(
			1 - (math.max(d, VORTEX_INNER) - VORTEX_INNER) / (VORTEX_RADIUS - VORTEX_INNER),
			0, 1
		)
		local inward = if d > 1e-3 then toHole / d else Vector3.xAxis
		-- Tangent = inward rotated 90 deg in XZ (consistent swirl direction),
		-- so the position eases AROUND the center instead of straight at it.
		local tangent = Vector3.new(-inward.Z, 0, inward.X)

		-- Radial suck inward -- only outside the throat, clamped so it can't
		-- overshoot the center in one tick.
		if d > VORTEX_INNER then
			local radial = (VORTEX_EDGE_SPEED + (VORTEX_CENTER_SPEED - VORTEX_EDGE_SPEED) * closeness) * dt
			radial = math.min(radial, d - VORTEX_INNER)
			state.position = state.position + inward * radial
		end
		-- Tangential orbit -- always (even at the throat, so it keeps whirling
		-- tightly until the collapse flings it).
		local orbit = (VORTEX_ORBIT_EDGE + (VORTEX_ORBIT_CENTER - VORTEX_ORBIT_EDGE) * closeness) * dt
		state.position = state.position + tangent * orbit
		-- Chassis tumble -- spin the kart's heading so it whirls in the funnel.
		local spin = (VORTEX_SPIN_EDGE + (VORTEX_SPIN_CENTER - VORTEX_SPIN_EDGE) * closeness) * dt
		state.yaw = state.yaw + spin
		-- Goofy spectacle camera instead of chasing the whirl (see Tumble).
		state.cameraSpectacleUntil = os.clock() + 0.3
	end,
})

-- ============================================================
-- LEVITATE  (UFO tractor beam)
-- ============================================================
-- Lifts the kart off the ground and HOLDS it at hover height with its traction
-- gone -- a tractor-beam abduction. Records the lift-off altitude once
-- (Effect_Levitate_BaseY, a client-local marker on the victim) so the hover
-- target is BaseY + lift; eases the kart up to it each tick, cancels the fall,
-- keeps it airborne, bleeds off ground + air momentum so the driver can't steer
-- out, and adds a lazy spin. On expiry it drops the marker and hands the kart
-- back to gravity, so it falls out of the beam. Order 18: after the positional
-- homing kinds (Pull/Vortex) but before the velocity caps.

register({
	name = "Levitate",
	order = 18,
	attrs = { "Effect_Levitate_Until", "Effect_Levitate_Lift", "Effect_Levitate_BaseY" },
	apply = function(state: any, kartModel: Model, stats: any)
		local until_ = kartModel:GetAttribute("Effect_Levitate_Until")
		local lift = kartModel:GetAttribute("Effect_Levitate_Lift")
		if typeof(until_) ~= "number" or typeof(lift) ~= "number" then return end
		if now() > until_ then
			-- Release: drop the baseline and let gravity pull it back down.
			Effects.clear(kartModel, "Levitate")
			state.onGround = false
			state.justLeftGround = true
			return
		end

		-- Lock in the take-off altitude on the first tick of the window.
		local baseY = kartModel:GetAttribute("Effect_Levitate_BaseY")
		if typeof(baseY) ~= "number" then
			baseY = state.position.Y
			kartModel:SetAttribute("Effect_Levitate_BaseY", baseY)
		end

		-- Ease up to the hover height; cancel the fall and stay airborne.
		local targetY = baseY + lift
		local newY = state.position.Y + (targetY - state.position.Y) * LEVITATE_RISE_ALPHA
		state.position = Vector3.new(state.position.X, newY, state.position.Z)
		state.verticalVel = 0
		state.onGround = false
		state.justLeftGround = false

		-- No traction while suspended: bleed off forward + air momentum.
		if typeof(state.velocity) == "number" then
			state.velocity = state.velocity * LEVITATE_VEL_DAMP
		end
		state.airHorizontalVel = (state.airHorizontalVel or Vector3.zero) * LEVITATE_AIRVEL_DAMP

		-- Lazy abduction spin + a follow-cam so the helpless float reads clearly.
		state.yaw = state.yaw + LEVITATE_SPIN_RAD * stats.FixedDt
		state.cameraFollowAirUntil = os.clock() + 0.3
	end,
})

-- ============================================================
-- SPEED FLOOR
-- ============================================================

register({
	name = "SpeedFloor",
	order = 20,
	attrs = { "Effect_SpeedFloor_Mag", "Effect_SpeedFloor_Until" },
	apply = function(state: any, kartModel: Model, _stats: any)
		local mag = kartModel:GetAttribute("Effect_SpeedFloor_Mag")
		local until_ = kartModel:GetAttribute("Effect_SpeedFloor_Until")
		if typeof(mag) ~= "number" or typeof(until_) ~= "number" then return end
		if now() > until_ then
			Effects.clear(kartModel, "SpeedFloor")
			return
		end
		if state.velocity < mag then
			state.velocity = mag
		end
	end,
})

-- ============================================================
-- BOOST
-- ============================================================
-- Pumps the kart's existing boost channel each tick. The integrator
-- treats `state.boostTimer > 0` as an active boost and adds
-- `state.boostMagnitude` to the top-speed cap (same path NitroBoost
-- uses), so we hand both fields the remaining time + the boost amount
-- as long as the effect window is open. Doesn't STOMP a higher
-- existing boost (ally draft on top of a NitroBoost still respects
-- whichever is stronger / longer).

register({
	name = "Boost",
	order = 30,
	attrs = { "Effect_Boost_Mag", "Effect_Boost_Until" },
	apply = function(state: any, kartModel: Model, _stats: any)
		local mag = kartModel:GetAttribute("Effect_Boost_Mag")
		local until_ = kartModel:GetAttribute("Effect_Boost_Until")
		if typeof(mag) ~= "number" or typeof(until_) ~= "number" then return end
		if now() > until_ then
			Effects.clear(kartModel, "Boost")
			return
		end
		if (state.boostMagnitude or 0) < mag then
			state.boostMagnitude = mag
		end
		local remaining = until_ - now()
		if (state.boostTimer or 0) < remaining then
			state.boostTimer = remaining
		end
	end,
})

-- ============================================================
-- SLOW
-- ============================================================
-- Slowdown effect. Multiplies the kart's current velocity by the
-- factor (clamped to [0, 1] for now -- values >1 are valid in the
-- server API but would unintentionally boost via this path, so we
-- cap here). Re-applied each tick because the integrator's natural
-- acceleration would otherwise push velocity back up to top speed
-- between ticks.

register({
	name = "Slow",
	order = 40,
	attrs = { "Effect_Slow_Factor", "Effect_Slow_Until" },
	apply = function(state: any, kartModel: Model, _stats: any)
		local factor = kartModel:GetAttribute("Effect_Slow_Factor")
		local until_ = kartModel:GetAttribute("Effect_Slow_Until")
		if typeof(factor) ~= "number" or typeof(until_) ~= "number" then return end
		if now() > until_ then
			Effects.clear(kartModel, "Slow")
			return
		end
		-- Multiplicative cap on forward velocity. Reverse motion is left
		-- alone (state.velocity < 0 means backing up -- the slow factor
		-- would have to be applied as `velocity * factor` only when
		-- velocity > 0; otherwise multiplying a negative reverse speed
		-- would also "slow" it in the wrong sign sense).
		local f = math.clamp(factor, 0, 1)
		if state.velocity > 0 then
			state.velocity = state.velocity * f
		end
	end,
})

-- ============================================================
-- NO COLLIDE
-- ============================================================

register({
	name = "NoCollide",
	order = 50,
	attrs = { "Effect_NoCollide_Until", "Effect_NoCollide_Handled" },
	apply = function(_state: any, kartModel: Model, _stats: any)
		local until_ = kartModel:GetAttribute("Effect_NoCollide_Until")
		if typeof(until_) ~= "number" then
			-- No active timer but a stale Handled flag from a prior life ->
			-- restore so we don't leak the swapped collision group.
			if kartModel:GetAttribute("Effect_NoCollide_Handled") then
				Effects.clear(kartModel, "NoCollide")
			end
			return
		end
		if now() > until_ then
			Effects.clear(kartModel, "NoCollide")
			return
		end
		-- Within active window: only the SERVER does the actual group swap
		-- (CollisionGroup is a replicated property). The Handled flag is the
		-- one-shot so re-firing the same effect doesn't re-stamp every tick.
		if RunService:IsServer() and not kartModel:GetAttribute("Effect_NoCollide_Handled") then
			local g = ensureGroups()
			if g and typeof(g.setKartGroup) == "function" then
				g.setKartGroup(kartModel, "MagnetActive")
				kartModel:SetAttribute("Effect_NoCollide_Handled", true)
			end
		end
	end,
	onClear = function(kart: Model)
		-- The default attribute wipe already cleared Until + Handled. We
		-- still need to restore the collision group server-side because
		-- that's a Part property, not an attribute. Read the (now nil)
		-- Handled by querying group state via the Groups module if it has
		-- a record; otherwise the restore is a no-op.
		if RunService:IsServer() then
			local g = ensureGroups()
			if g and typeof(g.restoreKartGroup) == "function" then
				g.restoreKartGroup(kart)
			end
		end
	end,
})

-- ============================================================
-- KNOCKBACK
-- ============================================================
-- One-shot translational impulse. Direction is world-space; magnitude
-- is studs/sec. Consumed and cleared on the first apply tick after the
-- server stamps the attrs (the 0.1s Until gate is just a safety leash
-- so a kart that doesn't tick during that window still self-cleans).
--
-- Applied to `state.airHorizontalVel` so the impulse survives an
-- airborne kart's ballistic frame; if the kart is grounded the
-- integrator's friction will dissipate it within a handful of ticks
-- which gives the explosion / collision its "shove" feel. Picking
-- airHorizontalVel uniformly keeps the gameplay shape predictable
-- (same impulse, same observable behavior regardless of contact).

register({
	name = "Knockback",
	order = 60,
	attrs = {
		"Effect_Knockback_Dir", "Effect_Knockback_Mag", "Effect_Knockback_Until",
		"Effect_Knockback_ConsumedUntil",
	},
	apply = function(state: any, kartModel: Model, stats: any)
		if not freshOneShot(kartModel, "Knockback") then return end
		local dir = kartModel:GetAttribute("Effect_Knockback_Dir")
		local mag = kartModel:GetAttribute("Effect_Knockback_Mag")
		if typeof(dir) ~= "Vector3" or typeof(mag) ~= "number" then return end
		if dir.Magnitude > 0 then
			local impulse = dir.Unit * (mag * stats.FixedDt)
			state.airHorizontalVel = (state.airHorizontalVel or Vector3.zero) + impulse
		end
		-- One-shot consumed: mark the Seq (client-local) instead of clearing the
		-- server-owned value attrs, so an identical re-stamp still re-fires.
		markOneShot(kartModel, "Knockback")
	end,
})

-- ============================================================
-- FLING (BlackHole launch)
-- ============================================================
-- One-shot launch that throws the kart up AND outward -- the black hole's
-- collapse spitting racers out. Unlike Knockback (horizontal shove only),
-- Fling also kicks verticalVel and marks the kart airborne, so it arcs like
-- a ramp jump instead of skidding. Out speed and up speed are velocities in
-- studs/sec, set directly on the air-physics fields (same shape Jump /
-- BalloonBoost use), not impulse*dt. Consumed on the first apply tick.

-- Pre-launch nudge so a Fling from the ground actually takes off (see apply).
-- Must exceed the integrator's GroundContactEpsilon (1.5).
local FLING_LIFT_STUDS = 2.5

register({
	name = "Fling",
	order = 65,
	attrs = {
		"Effect_Fling_Dir", "Effect_Fling_Out", "Effect_Fling_Up", "Effect_Fling_Until",
		"Effect_Fling_ConsumedUntil",
	},
	apply = function(state: any, kartModel: Model, _stats: any)
		if not freshOneShot(kartModel, "Fling") then return end
		local dir = kartModel:GetAttribute("Effect_Fling_Dir")
		local out = kartModel:GetAttribute("Effect_Fling_Out")
		local up = kartModel:GetAttribute("Effect_Fling_Up")
		if typeof(dir) ~= "Vector3" or typeof(out) ~= "number" or typeof(up) ~= "number" then
			return
		end
		local flat = Vector3.new(dir.X, 0, dir.Z)
		if flat.Magnitude > 1e-3 then
			state.airHorizontalVel = (state.airHorizontalVel or Vector3.zero) + flat.Unit * out
		end
		-- Lift the kart a hair off the floor BEFORE handing it to the air
		-- branch. Without this the next surface raycast still reads "grounded"
		-- (the kart hasn't risen yet), so the grounded branch zeroes verticalVel
		-- and ignores airHorizontalVel -- the launch never leaves the ground (it
		-- only spins). 2.5 > GroundContactEpsilon (1.5), same trick Jump /
		-- BalloonBoost use to actually take off.
		state.position = state.position + Vector3.new(0, FLING_LIFT_STUDS, 0)
		-- Kick straight up and hand control to the air integrator.
		state.verticalVel = math.max(state.verticalVel or 0, up)
		state.onGround = false
		state.justLeftGround = true
		markOneShot(kartModel, "Fling")
	end,
})

-- ============================================================
-- TUMBLE  (comedic helicopter spin)
-- ============================================================
-- Spins the kart's heading at a fixed rate for a window -- a dizzy
-- helicopter/donut. Mid-AIR this only twirls the chassis (the air branch
-- decouples yaw from trajectory), so it's a pure visual gag that doesn't wreck
-- a Fling arc; on the GROUND it makes the kart spin out / donut. Pairs with
-- Fling for "bomb yeet + helicopter". Reusable for any spin-out gag.

register({
	name = "Tumble",
	order = 68,
	attrs = { "Effect_Tumble_Rate", "Effect_Tumble_Until" },
	apply = function(state: any, kartModel: Model, stats: any)
		local rate = kartModel:GetAttribute("Effect_Tumble_Rate")
		local until_ = kartModel:GetAttribute("Effect_Tumble_Until")
		if typeof(rate) ~= "number" or typeof(until_) ~= "number" then return end
		if now() > until_ then
			Effects.clear(kartModel, "Tumble")
			return
		end
		state.yaw = state.yaw + rate * stats.FixedDt
		-- Tell the camera to go goofy-spectacle instead of chasing this spin
		-- (os.clock() = the client-local clock KartCamera reads; refreshed each
		-- tick so it lingers ~0.3s past the last spin).
		state.cameraSpectacleUntil = os.clock() + 0.3
	end,
})

-- ============================================================
-- STUN
-- ============================================================
-- Suppresses driver control for a window. Each tick we halve forward
-- velocity (gentler than a hard zero; the kart still glides to a stop
-- over ~3-5 ticks instead of slamming) and clamp the minimum to 0 so
-- the stun never reverses a kart that was driving forward. Throttle
-- and steer on `state.input` (if present) are zeroed so the driver
-- can't fight the brake.

register({
	name = "Stun",
	order = 70,
	attrs = { "Effect_Stun_Until" },
	apply = function(state: any, kartModel: Model, _stats: any)
		local until_ = kartModel:GetAttribute("Effect_Stun_Until")
		if typeof(until_) ~= "number" then return end
		if now() > until_ then
			Effects.clear(kartModel, "Stun")
			return
		end
		-- Velocity decay. Floor at 0 so a forward-driving kart never
		-- gets pushed backwards by the stun itself.
		if typeof(state.velocity) == "number" then
			local v = state.velocity * 0.5
			if state.velocity > 0 and v < 0 then v = 0 end
			state.velocity = v
		end
		-- Optional input suppression for state shapes that publish one.
		if typeof(state.input) == "table" then
			state.input.throttle = 0
			state.input.steer = 0
		end
	end,
})

-- ============================================================
-- BRAKES CUT (CutTheBrakes)
-- ============================================================
-- Disables the victim's brakes for a window. No velocity math here -- we
-- only set state.brakesCut, and the integrator's brake branch bypasses brake
-- + reverse input while it's true, so the kart can only coast down, never
-- hard-brake. Set every tick from the replicated Until so the flag tracks
-- the window and self-clears; the integrator reads it the following tick.

register({
	name = "BrakesCut",
	order = 5,
	attrs = { "Effect_BrakesCut_Until" },
	apply = function(state: any, kartModel: Model, _stats: any)
		local until_ = kartModel:GetAttribute("Effect_BrakesCut_Until")
		if typeof(until_) ~= "number" or now() > until_ then
			-- Inactive/expired: make sure the flag is down (and tidy a stale stamp).
			if until_ ~= nil then Effects.clear(kartModel, "BrakesCut") end
			state.brakesCut = false
			return
		end
		state.brakesCut = true
	end,
})

-- ============================================================
-- TELEPORT  (one-shot hard place-swap; FreakyFriday)
-- ============================================================
-- Hard-sets the kart's authoritative position (and optional yaw) to a fixed
-- world point on the next apply tick, then consumes itself. This is the
-- driver-authoritative equivalent of the Unstuck server teleport: the owning
-- client moves its OWN integrator state, so the swap actually sticks instead
-- of being a cosmetic CFrame tween that the integrator overwrites. Momentum is
-- zeroed so the kart doesn't shoot off in its pre-swap direction at the new
-- spot. Order 1 so it lands before any same-tick positional effect (Pull /
-- Vortex) reads state.position.

register({
	name = "Teleport",
	order = 1,
	attrs = {
		"Effect_Teleport_Pos", "Effect_Teleport_Yaw", "Effect_Teleport_Until",
		"Effect_Teleport_ConsumedUntil",
	},
	apply = function(state: any, kartModel: Model, _stats: any)
		if not freshOneShot(kartModel, "Teleport") then return end
		local pos = kartModel:GetAttribute("Effect_Teleport_Pos")
		if typeof(pos) ~= "Vector3" then return end
		state.position = pos
		local yaw = kartModel:GetAttribute("Effect_Teleport_Yaw")
		if typeof(yaw) == "number" then
			state.yaw = yaw
			state.velDirAngle = yaw
		end
		-- Zero momentum so the swap is a clean arrival, not a fly-off.
		state.velocity = 0
		state.verticalVel = 0
		state.airHorizontalVel = nil
		markOneShot(kartModel, "Teleport")
	end,
})

-- ============================================================
-- CLOAK  (Invisibility — untargetable marker)
-- ============================================================
-- Pure marker: no integrator mutation. While Effect_Cloak_Until is in the
-- future the kart is UNTARGETABLE — Karts.opponents / Targeting skip it, and
-- CollisionFX / TeammateMarker read it to stay silent. The render hide is
-- driven per-client by Invisibility.OnActivated. apply only tidies the stamp
-- once it expires (runs on the owner's client).

register({
	name = "Cloak",
	order = 80,
	attrs = { "Effect_Cloak_Until" },
	apply = function(_state: any, kartModel: Model, _stats: any)
		local until_ = kartModel:GetAttribute("Effect_Cloak_Until")
		if typeof(until_) == "number" and now() > until_ then
			Effects.clear(kartModel, "Cloak")
		end
	end,
})

-- ============================================================
-- SERVER API (PUBLIC)
-- ============================================================

-- An IMMUNE kart shrugs off HOSTILE effects: we refuse to even stamp them
-- (Slow / Knockback / Fling / Stun / Pull / Vortex / BrakesCut). Beneficial
-- kinds (Boost / SpeedFloor / NoCollide / Cloak) and the FreakyFriday Teleport
-- swap are intentionally NOT gated.
--
-- Immunity has two sources, so abilities other than Shield can grant it:
--   * Shield's `ShieldActive` flag (a held bubble until it breaks), and
--   * a timed `Effect_Immune_Until` window (Effects.grantImmunity) — e.g.
--     NitroBoost's drift-nitro making you untouchable while you plow forward.
-- Both MUST be stamped on the SERVER (where most hostile effects are stamped),
-- so they also replicate to every client where trap reactions stamp on the
-- local victim. Synced clock so the deadline is comparable everywhere.
local function isImmune(kart: Model): boolean
	if kart:GetAttribute("ShieldActive") == true then
		return true
	end
	local until_ = kart:GetAttribute("Effect_Immune_Until")
	return typeof(until_) == "number" and now() <= until_
end

-- Public query: is this kart currently immune to hostile abilities? Useful for
-- targeting (skip immune karts) and for VFX that want to react to a "blocked".
function Effects.isImmune(kart: Model): boolean
	return isImmune(kart)
end

-- Grant a timed ability-immunity window. Any ability can call this (server-side
-- so it replicates). Max-rule: never shortens an already-longer window, so two
-- overlapping grants don't cut each other off.
function Effects.grantImmunity(kart: Model, durationSec: number)
	local until_ = now() + durationSec
	local cur = kart:GetAttribute("Effect_Immune_Until")
	if typeof(cur) == "number" and cur > until_ then
		return
	end
	kart:SetAttribute("Effect_Immune_Until", until_)
end

-- Cancel a timed immunity window early (e.g. a counter-ability that strips
-- immunity). Does NOT touch Shield's separate ShieldActive flag.
function Effects.clearImmunity(kart: Model)
	kart:SetAttribute("Effect_Immune_Until", nil)
end

-- Cloak the kart (Invisibility): the authoritative untargetable window. Stamp
-- on the server so it replicates; server-side targeting reads Effect_Cloak_Until
-- to skip the kart. Synced clock so the deadline is comparable everywhere.
function Effects.cloak(kart: Model, durationSec: number)
	kart:SetAttribute("Effect_Cloak_Until", now() + durationSec)
end

function Effects.pull(pulledKart: Model, sourceUserId: number, mode: PullMode, durationSec: number)
	if isImmune(pulledKart) then return end
	local until_ = now() + durationSec
	pulledKart:SetAttribute("Effect_Pull_SrcId", sourceUserId)
	pulledKart:SetAttribute("Effect_Pull_Until", until_)
	pulledKart:SetAttribute("Effect_Pull_Mode", mode)
end

function Effects.noCollide(kart: Model, durationSec: number)
	local until_ = now() + durationSec
	kart:SetAttribute("Effect_NoCollide_Until", until_)
	if not RunService:IsServer() then return end
	local g = ensureGroups()
	if not (g and typeof(g.setKartGroup) == "function") then return end
	-- Idempotent: only swap if we haven't already stamped Handled for an
	-- active window. A re-call EXTENDS the window without re-swapping.
	if not kart:GetAttribute("Effect_NoCollide_Handled") then
		g.setKartGroup(kart, "MagnetActive")
		kart:SetAttribute("Effect_NoCollide_Handled", true)
	end
	-- Schedule the restore server-side. Client's Effects.apply can't
	-- restore the group (CollisionGroup writes don't replicate from
	-- the client), so we own the timer here. Guard against an extended
	-- window: re-check the Until at fire time and bail if extended.
	task.delay(durationSec, function()
		if not kart.Parent then return end
		local stillUntil = kart:GetAttribute("Effect_NoCollide_Until")
		if typeof(stillUntil) == "number" and now() < stillUntil - 0.01 then
			return  -- window was extended; the later task.delay will run instead
		end
		kart:SetAttribute("Effect_NoCollide_Until", nil)
		if kart:GetAttribute("Effect_NoCollide_Handled") then
			local g2 = ensureGroups()
			if g2 and typeof(g2.restoreKartGroup) == "function" then
				g2.restoreKartGroup(kart)
			end
			kart:SetAttribute("Effect_NoCollide_Handled", nil)
		end
	end)
end

function Effects.speedFloor(kart: Model, floorSpeed: number, durationSec: number)
	local until_ = now() + durationSec
	kart:SetAttribute("Effect_SpeedFloor_Mag", floorSpeed)
	kart:SetAttribute("Effect_SpeedFloor_Until", until_)
end

-- Adds a NitroBoost-style top-speed bonus + boost-timer fuel to the
-- kart's integrator. Use this for sustained buffs like an ally magnet's
-- mutual draft. The integrator's existing boost channel handles the
-- topSpeed math; we just keep state.boostMagnitude / state.boostTimer
-- fed for as long as the effect is active.
function Effects.boost(kart: Model, magnitude: number, durationSec: number)
	local until_ = now() + durationSec
	kart:SetAttribute("Effect_Boost_Mag", magnitude)
	kart:SetAttribute("Effect_Boost_Until", until_)
end

-- Caps the kart's effective velocity at `factor x current top-speed`
-- for `durationSec` seconds. factor < 1 = slowdown (e.g. 0.5 = half
-- speed). factor > 1 also valid (technically a "speed cap raise" if
-- some other system reduced their cap, though typically used for
-- slowdowns). Stomps quietly if a stronger slow is already active.
function Effects.slow(kart: Model, factor: number, durationSec: number)
	if isImmune(kart) then return end
	local until_ = now() + durationSec
	kart:SetAttribute("Effect_Slow_Factor", factor)
	kart:SetAttribute("Effect_Slow_Until", until_)
end

-- One-shot translational impulse picked up on the next integrator tick.
-- direction is world-space (will be unit-normalized at apply time so
-- non-unit vectors are fine); magnitudeStudsSec is in studs/sec and is
-- multiplied by stats.FixedDt at consumption. The 0.1s Until gate is
-- just a safety leash so a kart that fails to tick still self-cleans
-- the attributes -- consumers should not depend on the value.
function Effects.knockback(kart: Model, direction: Vector3, magnitudeStudsSec: number)
	if isImmune(kart) then return end
	kart:SetAttribute("Effect_Knockback_Dir", direction)
	kart:SetAttribute("Effect_Knockback_Mag", magnitudeStudsSec)
	-- Until (synced-clock deadline) is the stamp identity: a fresh value each
	-- cast that re-replicates even when Mag is unchanged. See freshOneShot.
	kart:SetAttribute("Effect_Knockback_Until", now() + ONESHOT_WINDOW)
end

-- Pull a kart toward a FIXED world point each tick for the window (the
-- BlackHole singularity). Stamp every candidate; the apply-side radius gate
-- decides who's actually in range, so the field captures late arrivals too.
function Effects.singularity(kart: Model, holePos: Vector3, durationSec: number)
	if isImmune(kart) then return end
	kart:SetAttribute("Effect_Vortex_Pos", holePos)
	kart:SetAttribute("Effect_Vortex_Until", now() + durationSec)
end

-- Tractor-beam lift (UFO): raise the kart `liftStuds` above its take-off height
-- and hold it there, traction gone, for `durationSec`. Hostile, so immune karts
-- shrug it off. BaseY is cleared so the victim's first apply tick re-records the
-- lift-off altitude; the Levitate kind on the victim's client does the rest.
function Effects.levitate(kart: Model, liftStuds: number, durationSec: number)
	if isImmune(kart) then return end
	kart:SetAttribute("Effect_Levitate_BaseY", nil)
	kart:SetAttribute("Effect_Levitate_Lift", liftStuds)
	kart:SetAttribute("Effect_Levitate_Until", now() + durationSec)
end

-- One-shot launch up + outward (BlackHole collapse). outwardDir is
-- world-space (horizontal component used, unit-normalized at apply);
-- outwardSpeed and upSpeed are velocities in studs/sec set directly on the
-- kart's air-physics fields. The 0.1s Until is a safety leash like Knockback.
function Effects.fling(kart: Model, outwardDir: Vector3, outwardSpeed: number, upSpeed: number)
	if isImmune(kart) then return end
	kart:SetAttribute("Effect_Fling_Dir", outwardDir)
	kart:SetAttribute("Effect_Fling_Out", outwardSpeed)
	kart:SetAttribute("Effect_Fling_Up", upSpeed)
	-- Until is the stamp identity (fresh synced-clock value each cast); the
	-- victim re-fires on a new Until even when Out/Up are constant. See freshOneShot.
	kart:SetAttribute("Effect_Fling_Until", now() + ONESHOT_WINDOW)
end

-- Spin the kart's heading at `radPerSec` for `durationSec` (a dizzy helicopter
-- in the air / donut on the ground). Pair with fling for a comedic bomb yeet.
function Effects.tumble(kart: Model, radPerSec: number, durationSec: number)
	if isImmune(kart) then return end
	kart:SetAttribute("Effect_Tumble_Rate", radPerSec)
	kart:SetAttribute("Effect_Tumble_Until", now() + durationSec)
end

-- One-shot hard place-swap: move the kart's authoritative position to `pos`
-- (and optionally face `yaw`) on its owner's next tick, zeroing momentum.
-- Used by FreakyFriday — stamp both karts at each other's spot. The 0.3s Until
-- is a safety leash (like Fling/Knockback) in case the target's client is
-- mid-hitch when stamped; apply consumes it on the first tick regardless.
function Effects.teleport(kart: Model, pos: Vector3, yaw: number?)
	kart:SetAttribute("Effect_Teleport_Pos", pos)
	kart:SetAttribute("Effect_Teleport_Yaw", yaw) -- nil keeps the kart's current heading
	-- Until is the stamp identity (fresh synced-clock value each cast); a
	-- same-position re-teleport still re-fires. See freshOneShot.
	kart:SetAttribute("Effect_Teleport_Until", now() + ONESHOT_WINDOW)
end

-- Brake + control-suppress window. Used by explosions, wall collisions,
-- TripMine detonations. While active, the apply path halves velocity
-- per tick (floored at 0) and zeroes state.input if present.
function Effects.stun(kart: Model, durationSec: number)
	if isImmune(kart) then return end
	kart:SetAttribute("Effect_Stun_Until", now() + durationSec)
end

-- Disable a kart's brakes for a window (CutTheBrakes). The victim's
-- integrator reads state.brakesCut (set by the BrakesCut kind from this
-- attribute) and ignores brake / reverse input until the deadline, so the
-- kart can only coast down.
function Effects.brakesCut(kart: Model, durationSec: number)
	if isImmune(kart) then return end
	kart:SetAttribute("Effect_BrakesCut_Until", now() + durationSec)
end

function Effects.clear(kart: Model, kind: string?)
	if kind == nil then
		-- Wipe every kind. Iterate KINDS so a future-added effect is
		-- picked up automatically; no per-kind branch needed here.
		for _, spec in ipairs(KINDS) do
			clearKind(kart, spec)
		end
		return
	end
	local spec = KINDS_BY_NAME[kind]
	if spec then
		clearKind(kart, spec)
	end
end

-- ============================================================
-- CLIENT-SIDE APPLY (also safe on server)
-- ============================================================

function Effects.apply(state: any, kartModel: Model, stats: any)
	for _, spec in ipairs(KINDS) do
		spec.apply(state, kartModel, stats)
	end
end

return Effects
