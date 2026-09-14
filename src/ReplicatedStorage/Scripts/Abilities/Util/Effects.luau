--!strict
--@title: Abilities.Util.Effects
--[[
	Unified server -> client effect channel. The server stamps
	`Effect_<Kind>_<Field>` attributes on a kart Model; the owning client calls
	Effects.apply once per fixedStep to read them, mutate the integrator state, and
	auto-clear expired effects. Per-kind prefixes keep concurrent effects from
	stomping each other's namespace; each kind has its own Until so they expire
	independently. Kinds are registered below (Pull, Vortex, Levitate, Slow, Boost,
	Knockback, Fling, Tumble, Stun, BrakesCut, NoCollide, Teleport, Cloak, ...).
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Kart = Shared:WaitForChild("Kart")
local MathUtil = require(Kart:WaitForChild("Util"):WaitForChild("MathUtil"))
local TopSpeed = require(Kart:WaitForChild("TopSpeed"))

local Karts = require(script.Parent:WaitForChild("Karts"))

local Effects = {}

-- Synced server time. Deadlines are stamped on the server but read on the victim's
-- client, so they MUST use GetServerTimeNow (per-process uptime isn't comparable
-- across machines — a fresh server's small until_ would read as already expired).
local function now(): number
	return workspace:GetServerTimeNow()
end

export type PullMode = "park-front" | "park-behind"

-- Pull tuning (gameplay-shape constants the Magnetizer owns, not per-kart stats).
local PULL_FLOOR_STUDS_SEC = 60
local PULL_FACTOR = 1.6
local PULL_FRONT_PARK_STUDS = 14
local PULL_BEHIND_PARK_STUDS = 10
local PULL_STOP_RADIUS = 4
local PULL_TETHER_BREAK_STUDS = 70
local PULL_YAW_MAX_RATE_RAD = 0.4

-- Vortex (BlackHole suction) tuning. The kart SPIRALS toward a fixed point: radial
-- pull inward + tangential swirl + a yaw tumble, all ramping from rim to throat.
local VORTEX_RADIUS = 42
local VORTEX_INNER = 5
-- Exported because the stamp hits everyone and only the apply gate below knows who is
-- actually gripped — the caster needs the same rim to report a truthful hit.
Effects.VORTEX_RADIUS = VORTEX_RADIUS
-- Radial pull (studs/sec) -- how hard it sucks you toward the center.
local VORTEX_EDGE_SPEED = 40
local VORTEX_CENTER_SPEED = 130
-- Tangential swirl (studs/sec) -- how fast you orbit AROUND the center.
local VORTEX_ORBIT_EDGE = 28
local VORTEX_ORBIT_CENTER = 110
-- Kart yaw tumble (radians/sec) -- the disorienting spin of the chassis.
local VORTEX_SPIN_EDGE = math.rad(70)
local VORTEX_SPIN_CENTER = math.rad(320)
-- Mass beats suction: a GiantMode kart resists the funnel. Scaled off state.hitboxScale rather
-- than a GiantMode-specific flag, so MiniMode (scale < 1) is correspondingly easier to swallow
-- and any future size effect inherits the behaviour for free. Clamped so an extreme scale can't
-- make a kart immovable or fling a tiny one across the map.
local SIZE_PULL_RESIST_MIN = 0.35
local SIZE_PULL_RESIST_MAX = 1.6
local function sizePullResist(state: any): number
	local scale = state.hitboxScale
	if typeof(scale) ~= "number" or scale <= 0 then return 1 end
	return math.clamp(1 / scale, SIZE_PULL_RESIST_MIN, SIZE_PULL_RESIST_MAX)
end

-- Twister (BlackHole's Tornado skin) tuning. NOT a Vortex: a vortex COLLAPSES you to
-- its throat (130 studs/sec of radial pull), which is right for a singularity and wrong
-- for a funnel. This one HOLDS you out on the funnel wall and carries you UP it — the
-- radius eases toward a target instead of shrinking to nothing, so the motion reads as
-- orbiting-and-climbing rather than being swallowed.
local TWISTER_ORBIT_SPEED = 96 -- tangential studs/sec: the whirl itself, the dominant motion
local TWISTER_RADIAL_ALPHA = 0.05 -- how gently the radius eases to the wall (vs Vortex's hard suck)
local TWISTER_WALL_TIGHTEN = 0.45 -- funnel narrows to this fraction of its radius by the top
local TWISTER_RISE_ALPHA = 0.09 -- climb easing; lower than Levitate so the ascent is a haul, not a pop
local TWISTER_SPIN_RAD = math.rad(300) -- chassis yaw while it whirls

-- Levitate (UFO tractor beam) tuning. The victim eases up to BaseY + lift, hangs
-- there with no traction (damps bleed off momentum), and slowly spins.
local LEVITATE_RISE_ALPHA = 0.18
-- Descending TO the hold (caught mid-jump, or the ground below dropping away) eases gentler than the
-- haul up, so the catch reads as the beam taking hold rather than as a yank.
local LEVITATE_HOLD_FALL_ALPHA = 0.08
-- Ceiling on how far the hold may follow the ground up from the take-off height: a long ramp climb
-- still carries the victim, a barrier top or a bridge crossing under the probe does not.
local LEVITATE_MAX_CLIMB = 35
-- Beamed victims keep DRIVING, just badly. The old values (0.9 / 0.85) bled momentum to nothing
-- in well under a second, so the ability was a guaranteed multi-second stop with no counterplay --
-- the single most oppressive thing in the kit. Now momentum only trickles away and speed is capped
-- to a fraction of the victim's own top speed, so being abducted costs you position, not the race.
local LEVITATE_VEL_DAMP = 0.99 -- per tick, and only above the cap, so the slowdown eases in
local LEVITATE_AIRVEL_DAMP = 0.99
local LEVITATE_DRIVE_CAP = 0.7 -- fraction of the victim's BaseTopSpeed allowed while beamed
-- The hold is AIRBORNE, and airborne a kart only answers throttle/steering when `airControl` is set --
-- so capping state.velocity (the GROUND scalar, frozen the moment the wheels leave) capped nothing the
-- victim could feel, and the damp above bled the carried momentum to a standstill. Granting air control
-- is what turns the beam from a freeze into a drag: you still drive, badly, under the cap.
local LEVITATE_AIR_CONTROL = 0.5
local LEVITATE_AIR_WINDOW = 0.25 -- refreshed every tick; the Integrator expires it just after the beam
-- Slow enough to read as "abducted" without making the kart impossible to aim -- at the old 50°/s
-- the spin overwrote yaw faster than a driver could steer, which is what made it feel helpless.
local LEVITATE_SPIN_RAD = math.rad(12)
-- On release we ease the victim back DOWN to its take-off altitude instead of free-falling: a hard drop
-- from the hover height under full gravity punches it through the floor before the collision solver can
-- catch it (the "clips into the ground" on the way down). Settled once within this margin of BaseY.
local LEVITATE_FALL_ALPHA = 0.22
local LEVITATE_SETTLE_STUDS = 0.4

-- BaseY is the TAKE-OFF altitude, but the victim keeps driving while held, so the ground under
-- it can end up higher (ramp, hill, banked track) — easing to the stale Y drives it under the
-- local floor, then the suspension pops it back out ("goes underground then up"). Probe the
-- ground actually beneath the kart and never target below its rest height there.
local SETTLE_PROBE_UP = 2
local SETTLE_PROBE_DIST = 400
local settleProbeParams = RaycastParams.new()
settleProbeParams.FilterType = Enum.RaycastFilterType.Exclude
settleProbeParams.IgnoreWater = true
local function currentRestY(state: any, kartModel: Model, stats: any): number?
	settleProbeParams.FilterDescendantsInstances = { kartModel }
	local origin = state.position + Vector3.new(0, SETTLE_PROBE_UP, 0)
	local hit = workspace:Raycast(origin, Vector3.new(0, -SETTLE_PROBE_DIST, 0), settleProbeParams)
	if not hit then return nil end
	local offset = if typeof(stats.RestingYOffset) == "number" then stats.RestingYOffset else 1.5
	local scale = if typeof(state.hitboxScale) == "number" then state.hitboxScale else 1
	return hit.Position.Y + offset * scale
end
-- Ground-clamped settle target: the recorded altitude, raised to the local rest height if the
-- terrain below is now higher. A LOWER floor keeps baseY — the kart settles at its take-off
-- altitude and the next tick's ground raycast turns that into a normal fall.
local function settleTargetY(state: any, kartModel: Model, stats: any, baseY: number): number
	local restY = currentRestY(state, kartModel, stats)
	return if restY then math.max(baseY, restY) else baseY
end

-- Resolve KartService.Physics.Groups on the SERVER only (CollisionGroup is a
-- replicated Part property, so the server-side swap is visible to clients). Lazy +
-- optional require so a missing module doesn't error.
local Groups: any = nil
local function ensureGroups(): any
	if Groups then return Groups end
	if not RunService:IsServer() then return nil end
	local ServerScriptService = game:GetService("ServerScriptService")
	-- Recursive: KartService sits under Services, not at the service root.
	local kartSvc = ServerScriptService:FindFirstChild("KartService", true)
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

-- REGISTRY. Kinds register into KINDS with an explicit `order`; order matters
-- because each per-tick apply mutates the same integrator `state` and later kinds
-- see earlier writes (e.g. Slow at 40 must run after Boost at 30 so a slow wins; Stun
-- at 70 brakes last). Adding a kind = one register({...}): unique name, an order slot,
-- the attrs it stamps (so Effects.clear can wipe them), an apply(state, kart, stats),
-- and an optional onClear for non-attribute teardown (e.g. NoCollide's group restore).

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

-- Default clear: wipe every attribute the kind declares, then run its optional
-- onClear hook. Callers should NOT touch attrs directly; go through this.
local function clearKind(kart: Model, spec: EffectKind)
	for _, attr in ipairs(spec.attrs) do
		kart:SetAttribute(attr, nil)
	end
	if spec.onClear then
		spec.onClear(kart)
	end
end

-- ONE-SHOT (Knockback / Fling / Teleport) — replication-safe consume.
-- Stamped by the server, consumed by the victim's own client. The client must NOT
-- clear the value attrs (client writes don't replicate up, so an identical re-stamp
-- — e.g. UFO always Up=140 — would be a no-op and silently fail to re-fire). Instead
-- it records the last-consumed `Until` (ConsumedUntil) and re-fires only on a NEW
-- Until. Until = now()+WINDOW on the synced clock, so every stamp is distinct even
-- when the values are constant; using the clock (not a per-machine counter) is also
-- collision-proof when a kart is flung by both the server and its own client.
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

-- One-shot safety window (seconds). Generous vs. replication latency so the victim
-- ticks within it; a stale impulse older than this is dropped, not fired late.
local ONESHOT_WINDOW = 0.5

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
		local srcPos = Karts.getPos(srcKart)
		local srcCF = Karts.getCFrame(srcKart)
		if not (srcKart and srcPos and srcCF) then
			Effects.clear(kartModel, "Pull")
			return
		end

		-- Tether break: source got too far away.
		local srcRelFlat = Vector3.new(
			srcPos.X - state.position.X, 0,
			srcPos.Z - state.position.Z
		)
		if srcRelFlat.Magnitude > PULL_TETHER_BREAK_STUDS then
			Effects.clear(kartModel, "Pull")
			return
		end

		-- Destination relative to source's visual forward (-X). Sign is mode-driven:
		-- park-behind subtracts, park-front adds.
		local srcFwd = -srcCF.RightVector
		local destPos: Vector3
		if mode == "park-behind" then
			destPos = srcPos - srcFwd * PULL_BEHIND_PARK_STUDS
		else
			destPos = srcPos + srcFwd * PULL_FRONT_PARK_STUDS
		end

		-- Pull speed scales with the source kart's current forward Speed (getSpeed: sim state on the
		-- server, the local Speed attr on the client -- Speed is no longer replicated).
		local srcSpeedAbs = math.abs(Karts.getSpeed(srcKart))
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

		-- Yaw bias toward source facing (target = srcYaw + pi from the mesh offset),
		-- rate-capped so the driver's steer still wins.
		local _, srcYaw, _ = srcKart:GetPivot():ToOrientation()
		local yawDelta = MathUtil.shortestArcDelta(state.yaw, srcYaw + math.pi)
		local maxStep = PULL_YAW_MAX_RATE_RAD * stats.FixedDt
		local yawStep = if math.abs(yawDelta) <= maxStep
			then yawDelta
			else (if yawDelta > 0 then maxStep else -maxStep)
		state.yaw = state.yaw + yawStep
	end,
})

-- VORTEX (BlackHole suction). Like Pull but homes toward a FIXED point and SPIRALS
-- in. Stamped on every opponent; the radius gate here (not the stamp) decides who's
-- caught, so a kart driving INTO range mid-window starts orbiting too.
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
		-- The mouth has HEIGHT. Flat XZ alone let the throat reach straight up forever, so a kart
		-- mid-jump was hauled back out of the air; over the lip and it is over the hole.
		if (state.position.Y - pos.Y) > Karts.AIR_DODGE_STUDS then return end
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

		-- A big kart digs in: every component of the funnel is scaled by its size resistance.
		local resist = sizePullResist(state)

		-- Radial suck inward -- only outside the throat, clamped so it can't
		-- overshoot the center in one tick.
		if d > VORTEX_INNER then
			local radial = (VORTEX_EDGE_SPEED + (VORTEX_CENTER_SPEED - VORTEX_EDGE_SPEED) * closeness) * dt * resist
			radial = math.min(radial, d - VORTEX_INNER)
			state.position = state.position + inward * radial
		end
		-- Tangential orbit -- always (even at the throat, so it keeps whirling
		-- tightly until the collapse flings it).
		local orbit = (VORTEX_ORBIT_EDGE + (VORTEX_ORBIT_CENTER - VORTEX_ORBIT_EDGE) * closeness) * dt * resist
		state.position = state.position + tangent * orbit
		-- Chassis tumble -- spin the kart's heading so it whirls in the funnel.
		local spin = (VORTEX_SPIN_EDGE + (VORTEX_SPIN_CENTER - VORTEX_SPIN_EDGE) * closeness) * dt * resist
		state.yaw = state.yaw + spin
		-- Goofy spectacle camera instead of chasing the whirl (see Tumble).
		state.cameraSpectacleUntil = os.clock() + 0.3
	end,
})

-- TWISTER (BlackHole's Tornado skin). Orbits the victim around the funnel axis at a HELD
-- radius while carrying it up — the spiral a vortex can't give, because a vortex's whole
-- job is collapsing to a point. Writes X/Z, Y and yaw itself, so it needs nothing stacked
-- on top. Order 16: right after Vortex, same positional-homing band.
register({
	name = "Twister",
	order = 16,
	attrs = {
		"Effect_Twister_Pos",
		"Effect_Twister_Until",
		"Effect_Twister_Lift",
		"Effect_Twister_Radius",
		"Effect_Twister_Start",
		"Effect_Twister_BaseY",
	},
	apply = function(state: any, kartModel: Model, stats: any)
		local pos = kartModel:GetAttribute("Effect_Twister_Pos")
		local until_ = kartModel:GetAttribute("Effect_Twister_Until")
		local lift = kartModel:GetAttribute("Effect_Twister_Lift")
		local radius = kartModel:GetAttribute("Effect_Twister_Radius")
		local startedAt = kartModel:GetAttribute("Effect_Twister_Start")
		if typeof(pos) ~= "Vector3" or typeof(until_) ~= "number" then return end
		if typeof(lift) ~= "number" or typeof(radius) ~= "number" or typeof(startedAt) ~= "number" then return end

		local baseY = kartModel:GetAttribute("Effect_Twister_BaseY")

		if now() > until_ then
			-- Set down the same way Levitate does: ease back to the take-off altitude, THEN hand
			-- back to the ground. Free-falling from the top of the funnel punches through the floor.
			if typeof(baseY) == "number" then
				baseY = settleTargetY(state, kartModel, stats, baseY)
			end
			if typeof(baseY) == "number" and (state.position.Y - baseY) > LEVITATE_SETTLE_STUDS then
				local newY = state.position.Y + (baseY - state.position.Y) * LEVITATE_FALL_ALPHA
				state.position = Vector3.new(state.position.X, newY, state.position.Z)
				state.verticalVel = 0
				state.onGround = false
				state.justLeftGround = false
				state.cameraFollowAirUntil = os.clock() + 0.3
				return
			end
			Effects.clear(kartModel, "Twister")
			state.verticalVel = 0
			state.onGround = true
			state.justLeftGround = false
			return
		end

		if typeof(baseY) ~= "number" then
			baseY = state.position.Y
			kartModel:SetAttribute("Effect_Twister_BaseY", baseY)
		end

		local dt = stats.FixedDt
		local total = math.max(until_ - startedAt, 1e-3)
		local climb = math.clamp((now() - startedAt) / total, 0, 1)

		local to = Vector3.new(pos.X - state.position.X, 0, pos.Z - state.position.Z)
		local d = to.Magnitude
		local inward = if d > 1e-3 then to / d else Vector3.xAxis
		local tangent = Vector3.new(-inward.Z, 0, inward.X)

		-- HOLD the wall rather than collapse: ease the current radius toward the funnel's, which
		-- narrows as the victim climbs. A kart inside the wall gets pushed back OUT, which is what
		-- keeps it orbiting instead of parking on the axis.
		local targetR = radius * (1 - TWISTER_WALL_TIGHTEN * climb)
		state.position += inward * ((d - targetR) * TWISTER_RADIAL_ALPHA)

		-- The whirl. Constant speed, so it stays fast even as the radius tightens.
		state.position += tangent * (TWISTER_ORBIT_SPEED * dt)

		-- Carried up the funnel. Ground-clamped: the orbit drags the victim across terrain, so the
		-- climb must ride the ground under it, not the take-off altitude.
		local targetY = settleTargetY(state, kartModel, stats, baseY) + lift * climb
		state.position = Vector3.new(
			state.position.X,
			state.position.Y + (targetY - state.position.Y) * TWISTER_RISE_ALPHA,
			state.position.Z
		)

		state.yaw += TWISTER_SPIN_RAD * dt
		state.verticalVel = 0
		state.onGround = false
		state.justLeftGround = false
		state.cameraFollowAirUntil = os.clock() + 0.3
	end,
})

-- LEVITATE (UFO tractor beam). Holds the kart at hover height (BaseY + lift,
-- recorded once on the victim), traction gone, with a lazy spin; on expiry it drops
-- the marker and falls. Order 18: after positional homing, before velocity caps.
register({
	name = "Levitate",
	order = 18,
	attrs = { "Effect_Levitate_Until", "Effect_Levitate_Lift", "Effect_Levitate_BaseY" },
	apply = function(state: any, kartModel: Model, stats: any)
		local until_ = kartModel:GetAttribute("Effect_Levitate_Until")
		local lift = kartModel:GetAttribute("Effect_Levitate_Lift")
		if typeof(until_) ~= "number" or typeof(lift) ~= "number" then return end
		if now() > until_ then
			-- Release: ease the victim back DOWN to its take-off altitude, THEN hand it back to the
			-- ground. Free-falling from the hover height (the old behaviour) drove it through the floor
			-- before the collision solver caught it. BaseY is the recorded lift-off Y (ground + ride
			-- height), so settling there lands it clean.
			local baseY = kartModel:GetAttribute("Effect_Levitate_BaseY")
			if typeof(baseY) == "number" then
				baseY = settleTargetY(state, kartModel, stats, baseY)
			end
			if typeof(baseY) == "number" and (state.position.Y - baseY) > LEVITATE_SETTLE_STUDS then
				local newY = state.position.Y + (baseY - state.position.Y) * LEVITATE_FALL_ALPHA
				state.position = Vector3.new(state.position.X, newY, state.position.Z)
				state.verticalVel = 0
				state.onGround = false
				state.justLeftGround = false
				state.cameraFollowAirUntil = os.clock() + 0.3
				return
			end
			-- Settled at the take-off altitude: hand back to the ground with NO downward velocity and
			-- flagged grounded, so the integrator rests it on the suspension instead of dropping it the
			-- ride-height gap under gravity (which punched it through the floor and rebounded — the
			-- "goes into the ground then back up"). onGround is re-derived from the raycast next tick, so
			-- a kart released mid-air still falls normally.
			Effects.clear(kartModel, "Levitate")
			state.verticalVel = 0
			state.onGround = true
			state.justLeftGround = false
			return
		end

		-- Lock the reference altitude on the first tick of the window: the GROUND under the kart, not
		-- its current Y. A victim caught mid-jump — or already held by an earlier beam — would otherwise
		-- hold `lift` above wherever it happened to be, which is what carried karts off toward the sky.
		local baseY = kartModel:GetAttribute("Effect_Levitate_BaseY")
		if typeof(baseY) ~= "number" then
			baseY = currentRestY(state, kartModel, stats) or state.position.Y
			kartModel:SetAttribute("Effect_Levitate_BaseY", baseY)
		end

		-- Ease to the hover height; cancel the fall and stay airborne. Ground-clamped so a victim
		-- driving uphill while beamed is carried OVER the rise, not dragged into it.
		local groundY = math.min(settleTargetY(state, kartModel, stats, baseY), baseY + LEVITATE_MAX_CLIMB)
		local targetY = groundY + lift
		local alpha = if targetY < state.position.Y then LEVITATE_HOLD_FALL_ALPHA else LEVITATE_RISE_ALPHA
		local newY = state.position.Y + (targetY - state.position.Y) * alpha
		state.position = Vector3.new(state.position.X, newY, state.position.Z)
		state.verticalVel = 0
		state.onGround = false
		state.justLeftGround = false

		-- Poor traction, not zero: momentum trickles off and speed is capped to a fraction of this
		-- kart's OWN top speed (same proportional rule as Disco, so a slow kart isn't punished harder
		-- than a Default). The victim keeps throttle and steering the whole time.
		if typeof(state.velocity) == "number" and typeof(stats.BaseTopSpeed) == "number" then
			local cap = stats.BaseTopSpeed * LEVITATE_DRIVE_CAP
			if state.velocity > cap then
				state.velocity = math.max(cap, state.velocity * LEVITATE_VEL_DAMP)
			end
		end
		-- Air control on a MAX rule so a bigger window (a Jump caught mid-flight) still owns the feel.
		if (state.airControl or 0) < LEVITATE_AIR_CONTROL then
			state.airControl = LEVITATE_AIR_CONTROL
		end
		state.airControlUntil = math.max(state.airControlUntil or 0, os.clock() + LEVITATE_AIR_WINDOW)
		-- A float's speed floor would re-inflate the victim to its launch speed every tick, which is
		-- exactly the cap this is here to enforce: abducted beats ballooning.
		state.airSpeedFloor = nil
		state.airSpeedFloorTarget = nil
		state.airSpeedFloorRate = nil

		-- Drag TOWARD the cap, never below it. Damping unconditionally is what stopped the victim dead;
		-- under the cap the air thrust is left alone, so throttle still gets you moving.
		local airV = state.airHorizontalVel or Vector3.zero
		local horiz = Vector3.new(airV.X, 0, airV.Z)
		local horizSpeed = horiz.Magnitude
		local airCap = if typeof(stats.BaseTopSpeed) == "number" then stats.BaseTopSpeed * LEVITATE_DRIVE_CAP else 0
		if airCap > 0 and horizSpeed > airCap then
			state.airHorizontalVel = horiz.Unit * math.max(airCap, horizSpeed * LEVITATE_AIRVEL_DAMP)
		else
			state.airHorizontalVel = horiz
		end

		-- Lazy abduction drift + a follow-cam so the float reads clearly.
		state.yaw = state.yaw + LEVITATE_SPIN_RAD * stats.FixedDt
		state.cameraFollowAirUntil = os.clock() + 0.3
		-- The saucer holds ~24 studs DIRECTLY overhead, which is ~54° above a camera that only
		-- frames 33° — so the victim heard the beam and never once saw the ship. Tilt up while held.
		state.cameraLookUpUntil = os.clock() + 0.3
	end,
})

-- SPEED FLOOR: clamp velocity up to a minimum each tick.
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

-- BOOST: pumps the kart's boost channel each tick (boostTimer + boostMagnitude raise
-- the top-speed cap, same path NitroBoost uses). Doesn't stomp a higher live boost.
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
			state.boostCapOnly = false
		end
		local remaining = until_ - now()
		if (state.boostTimer or 0) < remaining then
			state.boostTimer = remaining
		end
	end,
})

-- SLOW: multiplies velocity by the factor (clamped to [0,1]) each tick — re-applied
-- because the integrator would otherwise accelerate back to top speed between ticks.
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
		-- Cap forward velocity only; reverse (velocity < 0) is left alone so the
		-- multiply doesn't "slow" a backing-up kart in the wrong sign sense.
		local f = math.clamp(factor, 0, 1)
		if state.velocity > 0 then
			state.velocity = state.velocity * f
		end
	end,
})

-- SPEED CAP: hold velocity under `factor x this kart's OWN BaseTopSpeed`. The counterpart to Slow,
-- and the one to reach for when an ability means "you're slower", not "you're stopped": Slow
-- multiplies velocity every tick, so it compounds against the integrator's acceleration and settles
-- a driving kart near a standstill whatever the factor reads as. A cap just holds a ceiling — the
-- victim keeps driving, they just can't keep up. Order 45 so it lands after Slow and after Boost:
-- you can't nitro out from under it.
register({
	name = "SpeedCap",
	order = 45,
	attrs = { "Effect_SpeedCap_Factor", "Effect_SpeedCap_Until" },
	apply = function(state: any, kartModel: Model, stats: any)
		local factor = kartModel:GetAttribute("Effect_SpeedCap_Factor")
		local until_ = kartModel:GetAttribute("Effect_SpeedCap_Until")
		if typeof(factor) ~= "number" or typeof(until_) ~= "number" then return end
		if now() > until_ then
			Effects.clear(kartModel, "SpeedCap")
			return
		end
		if typeof(stats.BaseTopSpeed) ~= "number" then return end
		-- A FRACTION of the victim's own top speed, so a slow kart and a fast one are throttled by the
		-- same proportion (same rule as Disco and Levitate).
		local cap = stats.BaseTopSpeed * math.max(factor, 0)
		if state.velocity > cap then
			state.velocity = cap
		end
	end,
})

-- DRAIN: SpeedCap measured against what the kart can do RIGHT NOW (boost, sustain, draft included),
-- eased in and out, so a kart at full pace or on nitro loses the same share instead of hitting a wall.
local DRAIN_IN_SECONDS = 0.5
local DRAIN_OUT_SECONDS = 0.8
register({
	name = "Drain",
	order = 45,
	attrs = { "Effect_Drain_Factor", "Effect_Drain_Start", "Effect_Drain_Until" },
	apply = function(state: any, kartModel: Model, stats: any)
		local factor = kartModel:GetAttribute("Effect_Drain_Factor")
		local start = kartModel:GetAttribute("Effect_Drain_Start")
		local until_ = kartModel:GetAttribute("Effect_Drain_Until")
		if typeof(factor) ~= "number" or typeof(start) ~= "number" or typeof(until_) ~= "number" then return end
		local t = now()
		if t > until_ then
			Effects.clear(kartModel, "Drain")
			return
		end
		local envelope = math.min((t - start) / DRAIN_IN_SECONDS, (until_ - t) / DRAIN_OUT_SECONDS, 1)
		if envelope <= 0 then return end
		local live = TopSpeed.live(state, stats)
		if live <= 0 then return end
		local cap = live * (1 - (1 - math.clamp(factor, 0, 1)) * envelope)
		if state.velocity > cap then
			state.velocity = cap
		end
	end,
})

-- SLIP: the kart is FOULED, not braked — slime down the screen, oil under the tyres. The wheel goes
-- vague (steer input scaled), the nose wanders, and a mild ceiling keeps it off top speed. This is
-- what an obscure-the-driver ability should do: cost you the line through a corner, not the corner.
-- ONE kind rather than three separate stamps, because it is one status — and two steps that each
-- re-acquire their own victim can land half of it, which is a bug nobody would ever reproduce.
-- Order 72: after Stun (70), so a stunned kart's braking is already in before this trims the wheel.
local SLIP_WANDER_FREQ = 2.2 -- rad/sec of the weave; the wander attr is its peak rate
register({
	name = "Slip",
	order = 72,
	attrs = { "Effect_Slip_Steer", "Effect_Slip_Wander", "Effect_Slip_Cap", "Effect_Slip_Until" },
	apply = function(state: any, kartModel: Model, stats: any)
		local until_ = kartModel:GetAttribute("Effect_Slip_Until")
		if typeof(until_) ~= "number" then return end
		if now() > until_ then
			Effects.clear(kartModel, "Slip")
			return
		end

		-- steerSmoothed, NOT state.input.steer: Effects.apply runs AFTER Tick.run, so a write to the
		-- raw input lands once the tick has already steered with it and is overwritten by the next
		-- snapshot — it never reaches the wheel. (That is also why Stun's input zeroing does nothing;
		-- its velocity halving is what actually stuns.) steerSmoothed is what Steering.yawRate reads,
		-- and the integrator re-eases it toward the held key each tick, so scaling it here settles the
		-- driver at this fraction of their real lock instead of fighting them for the wheel.
		local steer = kartModel:GetAttribute("Effect_Slip_Steer")
		if typeof(steer) == "number" and typeof(state.steerSmoothed) == "number" then
			state.steerSmoothed = state.steerSmoothed * math.clamp(steer, 0, 1)
		end

		-- Sway, not spin: the sign flips with the sine so the heading wanders AROUND where the driver
		-- pointed it and they keep control. Phase is per-victim so a slimed pack doesn't weave in
		-- lockstep (the same trick, and the same reason, as Disco).
		local wander = kartModel:GetAttribute("Effect_Slip_Wander")
		if typeof(wander) == "number" and wander > 0 then
			local vid = kartModel:GetAttribute("OwnerUserId")
			local phase = if typeof(vid) == "number" then (vid % 628) / 100 else 0
			state.yaw = state.yaw + math.sin(now() * SLIP_WANDER_FREQ + phase) * wander * stats.FixedDt
		end

		local cap = kartModel:GetAttribute("Effect_Slip_Cap")
		if typeof(cap) == "number" and typeof(stats.BaseTopSpeed) == "number" then
			local ceiling = stats.BaseTopSpeed * math.max(cap, 0)
			if state.velocity > ceiling then
				state.velocity = ceiling
			end
		end
	end,
})

-- NO COLLIDE: swap to the "MagnetActive" collision group (server-side only).
register({
	name = "NoCollide",
	order = 50,
	attrs = { "Effect_NoCollide_Until", "Effect_NoCollide_Handled" },
	apply = function(_state: any, kartModel: Model, _stats: any)
		local until_ = kartModel:GetAttribute("Effect_NoCollide_Until")
		if typeof(until_) ~= "number" then
			-- No active timer but a stale Handled flag -> restore so the group doesn't leak.
			if kartModel:GetAttribute("Effect_NoCollide_Handled") then
				Effects.clear(kartModel, "NoCollide")
			end
			return
		end
		if now() > until_ then
			Effects.clear(kartModel, "NoCollide")
			return
		end
		-- Within the window: only the SERVER swaps the group (CollisionGroup is
		-- replicated). The Handled flag is the one-shot so it doesn't re-stamp every tick.
		if RunService:IsServer() and not kartModel:GetAttribute("Effect_NoCollide_Handled") then
			local g = ensureGroups()
			if g and typeof(g.setKartGroup) == "function" then
				g.setKartGroup(kartModel, "MagnetActive")
				kartModel:SetAttribute("Effect_NoCollide_Handled", true)
			end
		end
	end,
	onClear = function(kart: Model)
		-- Restore the collision group server-side (it's a Part property, not an
		-- attribute the default wipe handles). No-op if the Groups module has no record.
		if RunService:IsServer() then
			local g = ensureGroups()
			if g and typeof(g.restoreKartGroup) == "function" then
				g.restoreKartGroup(kart)
			end
		end
	end,
})

-- KNOCKBACK: one-shot world-space impulse (studs/sec), consumed on the first tick.
-- Applied to airHorizontalVel uniformly so it behaves the same airborne or grounded
-- (friction dissipates it over a few ticks for the "shove" feel).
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
		-- Mark consumed (client-local) instead of clearing the server-owned attrs, so
		-- an identical re-stamp still re-fires.
		markOneShot(kartModel, "Knockback")
	end,
})

-- FLING (BlackHole launch): one-shot launch up AND outward. Unlike Knockback it also
-- kicks verticalVel + marks the kart airborne, so it arcs like a ramp jump. Out/up are
-- velocities (studs/sec) set directly on the air-physics fields. Consumed first tick.

-- Pre-launch nudge so a ground Fling takes off; must exceed GroundContactEpsilon (1.5).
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
			local airHV = (state.airHorizontalVel or Vector3.zero) + flat.Unit * out
			state.airHorizontalVel = airHV
			-- Re-seed groundVel3D too, or this shove is discarded outright. Flinging a GROUNDED
			-- kart makes the Integrator recompute justLeftGround as true, and AirborneStep's
			-- takeoff block then hard-assigns airHorizontalVel from groundVel3D -- the line above,
			-- overwritten a few microseconds later. It only ever looked like it worked because a
			-- moving victim's own momentum stood in for the shove; a stopped one just popped
			-- vertically. groundVel3D is the documented takeoff seed, so writing it here is what
			-- makes an ability launch survive the handoff. Y stays 0: verticalVel below owns the lift.
			state.groundVel3D = Vector3.new(airHV.X, 0, airHV.Z)
		end
		-- Lift off the floor BEFORE handing to the air branch, else the next raycast
		-- still reads grounded and the grounded branch zeroes verticalVel (the launch
		-- never leaves the ground, only spins).
		state.position = state.position + Vector3.new(0, FLING_LIFT_STUDS, 0)
		-- Kick straight up and hand control to the air integrator.
		state.verticalVel = math.max(state.verticalVel or 0, up)
		state.onGround = false
		state.justLeftGround = true
		markOneShot(kartModel, "Fling")
	end,
})

-- TUMBLE (comedic helicopter spin): spins the kart's heading for a window. Mid-air it
-- only twirls the chassis (yaw is decoupled from trajectory) so it doesn't wreck a
-- Fling arc; on the ground it donuts. Pairs with Fling for "bomb yeet + helicopter".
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
		-- Camera goes goofy-spectacle instead of chasing the spin (os.clock() is the
		-- client-local clock KartCamera reads; refreshed each tick so it lingers ~0.3s).
		state.cameraSpectacleUntil = os.clock() + 0.3
	end,
})

-- DISCO (DiscoFever party aura). Tracks the party's kart (SrcId, live — like Pull) instead of a fixed
-- point, so the aura travels with it. Stamped on everyone, caster included; the radius gate here (not
-- the stamp) decides who's dancing, so a kart driving INTO the party joins in and one driving out
-- stops. Inside, you're wobbled (yaw-only, never freezes travel) and capped to a fraction of your top
-- speed. A CAP, not Effects.slow — slow multiplies velocity every tick and would compound a coasting
-- kart to a dead standstill; a cap just holds a ceiling, and it also outranks Boost, so you can't
-- nitro your way out of the party.
register({
	name = "Disco",
	order = 69, -- straight after Tumble: same yaw-spin family, still ahead of Stun's brake
	attrs = {
		"Effect_Disco_SrcId", "Effect_Disco_Until", "Effect_Disco_Rate", "Effect_Disco_Freq",
		"Effect_Disco_Radius", "Effect_Disco_CapFactor", "Effect_Disco_Pos",
	},
	apply = function(state: any, kartModel: Model, stats: any)
		local srcId = kartModel:GetAttribute("Effect_Disco_SrcId")
		local until_ = kartModel:GetAttribute("Effect_Disco_Until")
		local rate = kartModel:GetAttribute("Effect_Disco_Rate")
		local freq = kartModel:GetAttribute("Effect_Disco_Freq")
		local radius = kartModel:GetAttribute("Effect_Disco_Radius")
		if typeof(srcId) ~= "number" or typeof(until_) ~= "number" or typeof(rate) ~= "number"
			or typeof(freq) ~= "number" or typeof(radius) ~= "number" then
			return
		end
		if now() > until_ then
			Effects.clear(kartModel, "Disco")
			return
		end

		-- Pos = a DETACHED party (drift-cast): the zone is pinned to the world and the caster can
		-- drive out of their own party. No Pos = the aura rides the source kart.
		local centre: Vector3?
		local pinned = kartModel:GetAttribute("Effect_Disco_Pos")
		if typeof(pinned) == "Vector3" then
			centre = pinned
		else
			centre = Karts.getPos(Karts.findByOwner(srcId))
		end
		if not centre then return end

		local flat = Vector3.new(centre.X - state.position.X, 0, centre.Z - state.position.Z)
		if flat.Magnitude > radius then return end -- out of earshot: drive free

		local capFactor = kartModel:GetAttribute("Effect_Disco_CapFactor")
		if typeof(capFactor) == "number" and typeof(stats.BaseTopSpeed) == "number" then
			-- A FRACTION of this kart's own top speed, so a slow kart and a fast one are
			-- throttled by the same proportion rather than one barely noticing a flat number.
			local cap = stats.BaseTopSpeed * capFactor
			if state.velocity > cap then
				state.velocity = cap
			end
		end

		-- SWAY, not spin. Tumble's `yaw += rate*dt` accumulates, so the kart just donuts; here the sign
		-- flips with the sine, so yaw oscillates AROUND the driver's heading and they keep control.
		-- Phase is per-victim (off their own id) so a whole pack doesn't weave in lockstep like a
		-- chorus line. The synced clock keeps a victim's own sway consistent across a rejoin.
		local vid = kartModel:GetAttribute("OwnerUserId")
		local phase = if typeof(vid) == "number" then (vid % 628) / 100 else 0
		state.yaw = state.yaw + math.sin(now() * freq + phase) * rate * stats.FixedDt
		state.cameraSpectacleUntil = os.clock() + 0.3 -- goofy-cam, same as Tumble
	end,
})

-- DAZE (a roll): hands off the wheel, and a speed ceiling easing from From down to From x Keep across the
-- window, so the kart coasts on through its tumble instead of braking to a stop the way Stun does.
register({
	name = "Daze",
	order = 71,
	attrs = { "Effect_Daze_Start", "Effect_Daze_Until", "Effect_Daze_From", "Effect_Daze_Keep" },
	apply = function(state: any, kartModel: Model, _stats: any)
		local start = kartModel:GetAttribute("Effect_Daze_Start")
		local until_ = kartModel:GetAttribute("Effect_Daze_Until")
		local from = kartModel:GetAttribute("Effect_Daze_From")
		local keep = kartModel:GetAttribute("Effect_Daze_Keep")
		if typeof(start) ~= "number" or typeof(until_) ~= "number" or typeof(from) ~= "number"
			or typeof(keep) ~= "number" then
			return
		end
		local t = now()
		if t > until_ then
			Effects.clear(kartModel, "Daze")
			return
		end
		local share = math.clamp((t - start) / math.max(until_ - start, 1e-3), 0, 1)
		local cap = from * (1 - (1 - keep) * share)
		if typeof(state.velocity) == "number" and state.velocity > cap then
			state.velocity = cap
		end
		if typeof(state.input) == "table" then
			state.input.throttle = true
			state.input.steer = 0
			state.input.brake = false
			state.input.drift = false
		end
	end,
})

-- SHOVE (a kart hit): an eased sideways offset handed to the kart's own contact solve, so walls sweep it; steering
-- is dulled while it lands. A stamp first seen after its window is dropped rather than snapped in late.
local SHOVE_STEER_KEEP = 0.6

register({
	name = "Shove",
	order = 73,
	attrs = { "Effect_Shove_Offset", "Effect_Shove_Start", "Effect_Shove_Until" },
	apply = function(state: any, kartModel: Model, _stats: any)
		local offset = kartModel:GetAttribute("Effect_Shove_Offset")
		local start = kartModel:GetAttribute("Effect_Shove_Start")
		local until_ = kartModel:GetAttribute("Effect_Shove_Until")
		if typeof(offset) ~= "Vector3" or typeof(start) ~= "number" or typeof(until_) ~= "number" then
			return
		end
		local t = now()
		if state.shoveStamp ~= start then
			state.shoveStamp, state.shoveApplied = start, 0
			if t > until_ then
				state.shoveApplied = 1
			end
		end
		local share = math.clamp((t - start) / math.max(until_ - start, 1e-3), 0, 1)
		local eased = 1 - (1 - share) * (1 - share)
		local delta = eased - (state.shoveApplied or 0)
		if delta > 0 then
			state.shoveApplied = eased
			state.shoveCarry = (state.shoveCarry or Vector3.zero) + offset * delta
		end
		if t > until_ then
			Effects.clear(kartModel, "Shove")
		elseif typeof(state.steerSmoothed) == "number" then
			state.steerSmoothed = state.steerSmoothed * SHOVE_STEER_KEEP
		end
	end,
})

-- STUN: suppress driver control for a window. Halves forward velocity each tick
-- (glides to a stop over ~3-5 ticks, floored at 0 so it never reverses a forward
-- kart) and zeroes state.input throttle/steer so the driver can't fight the brake.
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
		if typeof(state.velocity) == "number" then
			local v = state.velocity * 0.5
			if state.velocity > 0 and v < 0 then v = 0 end
			state.velocity = v
		end
		if typeof(state.input) == "table" then
			state.input.throttle = 0
			state.input.steer = 0
		end
	end,
})

-- BRAKES CUT (CutTheBrakes): sets state.brakesCut for a window (the integrator's
-- brake branch then bypasses brake + reverse input, so the kart can only coast down).
register({
	name = "BrakesCut",
	order = 5,
	attrs = { "Effect_BrakesCut_Until" },
	apply = function(state: any, kartModel: Model, _stats: any)
		local until_ = kartModel:GetAttribute("Effect_BrakesCut_Until")
		if typeof(until_) ~= "number" or now() > until_ then
			-- Inactive/expired: drop the flag (and tidy a stale stamp).
			if until_ ~= nil then Effects.clear(kartModel, "BrakesCut") end
			state.brakesCut = false
			return
		end
		state.brakesCut = true
	end,
})

-- TELEPORT (one-shot hard place-swap; FreakyFriday): the owning client hard-sets its
-- OWN integrator position (+ optional yaw) so the swap sticks (a cosmetic CFrame tween
-- would be overwritten), zeroing momentum. Order 1 so it lands before Pull/Vortex.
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

-- SWAP (FreakyFriday): smoothly GLIDE the integrator position from where the kart was
-- when the swap fired to a target over a window, easing in-out — a "smooth teleport".
-- Unlike Teleport it does NOT zero momentum, so the kart keeps its speed + heading and
-- resumes cruising the instant it arrives. Order 1 so it lands before Pull/Vortex.
-- Weak-keyed: the row is only ever dropped by the expiry branch below, which needs the sim to still
-- be ticking this kart. One destroyed mid-glide never reaches it, and Swap is held out of cleanse.
local swapOrigin: { [Model]: { start: number, from: Vector3 } } =
	setmetatable({}, { __mode = "k" }) :: any
register({
	name = "Swap",
	order = 1,
	attrs = { "Effect_Swap_Target", "Effect_Swap_Start", "Effect_Swap_Dur", "Effect_Swap_Until" },
	apply = function(state: any, kartModel: Model, _stats: any)
		local until_ = kartModel:GetAttribute("Effect_Swap_Until")
		if typeof(until_) ~= "number" or now() > until_ then
			swapOrigin[kartModel] = nil
			return
		end
		local target = kartModel:GetAttribute("Effect_Swap_Target")
		local start = kartModel:GetAttribute("Effect_Swap_Start")
		local dur = kartModel:GetAttribute("Effect_Swap_Dur")
		if typeof(target) ~= "Vector3" or typeof(start) ~= "number" or typeof(dur) ~= "number" or dur <= 0 then
			return
		end
		-- Capture the glide origin on THIS swap's first tick (client-side, so the start
		-- point is the kart's own predicted position — no server-lag snap).
		local rec = swapOrigin[kartModel]
		if not rec or rec.start ~= start then
			rec = { start = start, from = state.position }
			swapOrigin[kartModel] = rec
		end
		local t = math.clamp((now() - start) / dur, 0, 1)
		local e = t * t * (3 - 2 * t) -- smoothstep
		state.position = rec.from:Lerp(target, e)
		-- Velocity + heading untouched: momentum resumes the moment the glide ends.
	end,
})

-- CLOAK (Invisibility): pure untargetable marker, no integrator mutation. While
-- Effect_Cloak_Until is future the kart is skipped by Karts.opponents / Targeting; the
-- render hide is driven by Invisibility.OnActivated. apply only tidies an expired stamp.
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

-- SERVER API (PUBLIC)

-- An immune kart shrugs off HOSTILE effects (we refuse to stamp them); beneficial
-- kinds + the FreakyFriday Teleport are NOT gated. Two sources: Shield's ShieldActive
-- flag and a timed Effect_Immune_Until window. Both stamped server-side (synced clock)
-- so they replicate to every client where trap reactions stamp on the local victim.
-- Every hostile stamp below funnels through here, so a `true` from this is the shield ACTUALLY doing
-- its job -- not a targeting query wondering whether it should bother. That distinction is why
-- Effects.isImmune goes straight to Karts and never through this: a rocket deciding not to lock on is
-- not a hit, and animating one would flash the bubble at anybody who merely looked at it.
-- Stamped as an attribute rather than fired down a remote: every client that can see the kart can see
-- the block, spectators included, with no per-viewer fan-out to get wrong.
local SHIELD_HIT_ATTR = "ShieldHitClock"

local function isImmune(kart: Model): boolean
	if not Karts.isImmune(kart) then
		return false
	end
	if RunService:IsServer() then
		kart:SetAttribute(SHIELD_HIT_ATTR, now())
	end
	return true
end

-- Is this kart currently immune to hostile abilities? A pure query -- see the note above.
function Effects.isImmune(kart: Model): boolean
	return Karts.isImmune(kart)
end

-- Grant a timed immunity window (server-side). Max-rule: never shortens a longer one.
function Effects.grantImmunity(kart: Model, durationSec: number)
	local until_ = now() + durationSec
	local cur = kart:GetAttribute("Effect_Immune_Until")
	if typeof(cur) == "number" and cur > until_ then
		return
	end
	kart:SetAttribute("Effect_Immune_Until", until_)
end

-- Cancel a timed immunity window early. Does NOT touch Shield's ShieldActive flag.
function Effects.clearImmunity(kart: Model)
	kart:SetAttribute("Effect_Immune_Until", nil)
end

-- Cloak the kart (Invisibility): the authoritative untargetable window (server-side).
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
	-- Idempotent: only swap if not already Handled. A re-call EXTENDS the window.
	if not kart:GetAttribute("Effect_NoCollide_Handled") then
		g.setKartGroup(kart, "MagnetActive")
		kart:SetAttribute("Effect_NoCollide_Handled", true)
	end
	-- Restore server-side (client CollisionGroup writes don't replicate). Re-check the
	-- Until at fire time and bail if the window was extended.
	task.delay(durationSec, function()
		if not kart.Parent then return end
		local stillUntil = kart:GetAttribute("Effect_NoCollide_Until")
		if typeof(stillUntil) == "number" and now() < stillUntil - 0.01 then
			return  -- window extended; the later task.delay runs instead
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

-- Hold the kart under `factor` of its own top speed for the window (0.7 = "a third slower", not
-- "stopped"). See the SpeedCap kind for why this exists alongside slow().
function Effects.speedCap(kart: Model, factor: number, durationSec: number)
	if isImmune(kart) then return end
	kart:SetAttribute("Effect_SpeedCap_Factor", factor)
	kart:SetAttribute("Effect_SpeedCap_Until", now() + durationSec)
end

-- Take `1 - factor` of the kart's live top speed for the window, eased in and out (the Drain kind).
function Effects.drain(kart: Model, factor: number, durationSec: number)
	if isImmune(kart) then return end
	local t = now()
	kart:SetAttribute("Effect_Drain_Factor", factor)
	kart:SetAttribute("Effect_Drain_Start", t)
	kart:SetAttribute("Effect_Drain_Until", t + durationSec)
end

export type SlipOpts = {
	steer: number?, -- driver's steering authority, 0..1 (0.55 = the wheel is over half as sharp)
	wander: number?, -- peak weave, rad/sec
	cap: number?, -- speed ceiling as a fraction of the victim's own BaseTopSpeed
	duration: number,
}

-- Foul the kart: vague steering, a wander, a mild ceiling. See the Slip kind for why the three ride
-- one stamp. Omitted fields simply don't apply, so a pure steering foul is `{ steer = …, duration = … }`.
function Effects.slip(kart: Model, opts: SlipOpts)
	if isImmune(kart) then return end
	kart:SetAttribute("Effect_Slip_Steer", opts.steer)
	kart:SetAttribute("Effect_Slip_Wander", opts.wander)
	kart:SetAttribute("Effect_Slip_Cap", opts.cap)
	kart:SetAttribute("Effect_Slip_Until", now() + opts.duration)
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

-- Orbit `kart` around `centerPos` at `radiusStuds` while carrying it `liftStuds` up over the window.
-- Unlike singularity() this does NOT collapse the victim to the centre — see the Twister kind.
function Effects.twister(kart: Model, centerPos: Vector3, radiusStuds: number, liftStuds: number, durationSec: number)
	if isImmune(kart) then return end
	kart:SetAttribute("Effect_Twister_BaseY", nil)
	kart:SetAttribute("Effect_Twister_Pos", centerPos)
	kart:SetAttribute("Effect_Twister_Radius", radiusStuds)
	kart:SetAttribute("Effect_Twister_Lift", liftStuds)
	kart:SetAttribute("Effect_Twister_Start", now())
	kart:SetAttribute("Effect_Twister_Until", now() + durationSec)
end

-- Tractor-beam lift (UFO): hold the kart `liftStuds` above the ground for `durationSec`, traction
-- gone. Hostile, so immune karts shrug it off. A second beam onto a kart already held EXTENDS the
-- window rather than re-recording BaseY: clearing it mid-hold re-locks at the lifted altitude, and
-- the next lift stacks on top of the last (two casters, or Studio's clamped cooldowns, sent victims
-- to the skybox). The Levitate kind on the victim's own client does the rest.
function Effects.levitate(kart: Model, liftStuds: number, durationSec: number)
	if isImmune(kart) then return end
	local until_ = kart:GetAttribute("Effect_Levitate_Until")
	if not (typeof(until_) == "number" and now() <= until_) then
		kart:SetAttribute("Effect_Levitate_BaseY", nil)
	end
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

export type DiscoOpts = {
	radius: number,
	rate: number, -- peak sway, rad/sec
	freq: number, -- sway oscillation, rad/sec (heading wanders ~rate/freq radians)
	capFactor: number, -- speed ceiling as a fraction of the victim's own BaseTopSpeed
	duration: number,
	pos: Vector3?, -- set = a detached, world-pinned zone; nil = the aura follows sourceUserId's kart
}

-- DiscoFever party aura, centred on `sourceUserId`'s kart and travelling with it. Stamp everyone
-- regardless of distance: the Disco kind's per-tick radius gate decides who's actually dancing, so
-- karts that drive into the party mid-window are caught too.
function Effects.disco(kart: Model, sourceUserId: number, opts: DiscoOpts)
	if isImmune(kart) then return end
	kart:SetAttribute("Effect_Disco_SrcId", sourceUserId)
	kart:SetAttribute("Effect_Disco_Rate", opts.rate)
	kart:SetAttribute("Effect_Disco_Freq", opts.freq)
	kart:SetAttribute("Effect_Disco_Radius", opts.radius)
	kart:SetAttribute("Effect_Disco_CapFactor", opts.capFactor)
	kart:SetAttribute("Effect_Disco_Pos", opts.pos) -- nil clears any previous party's pin
	kart:SetAttribute("Effect_Disco_Until", now() + opts.duration)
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

-- Smooth FreakyFriday glide: ease the kart to `target` over `durationSec`, KEEPING its
-- momentum (unlike teleport, which stops it dead). Not immunity-gated — it's the swap.
function Effects.swap(kart: Model, target: Vector3, durationSec: number)
	local start = now()
	kart:SetAttribute("Effect_Swap_Target", target)
	kart:SetAttribute("Effect_Swap_Start", start)
	kart:SetAttribute("Effect_Swap_Dur", durationSec)
	kart:SetAttribute("Effect_Swap_Until", start + durationSec + 0.1)
end

-- Brake + control-suppress window. Used by explosions, wall collisions,
-- TripMine detonations. While active, the apply path halves velocity
-- per tick (floored at 0) and zeroes state.input if present.
function Effects.stun(kart: Model, durationSec: number)
	if isImmune(kart) then return end
	kart:SetAttribute("Effect_Stun_Until", now() + durationSec)
end

-- Hands off and coasting down to `keep` of `fromSpeed` (a roll). Not immunity-gated: the roll already was.
function Effects.daze(kart: Model, durationSec: number, keep: number, fromSpeed: number)
	local start = now()
	kart:SetAttribute("Effect_Daze_From", fromSpeed)
	kart:SetAttribute("Effect_Daze_Keep", keep)
	kart:SetAttribute("Effect_Daze_Start", start)
	kart:SetAttribute("Effect_Daze_Until", start + durationSec)
end

-- A kart hit's sideways shove (KartHealthService): `offset` studs, landed over `seconds`.
function Effects.shove(kart: Model, offset: Vector3, seconds: number)
	if isImmune(kart) then return end
	local start = now()
	kart:SetAttribute("Effect_Shove_Offset", offset)
	kart:SetAttribute("Effect_Shove_Start", start)
	kart:SetAttribute("Effect_Shove_Until", start + seconds)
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

-- Kinds a cleanse must leave alone: buffs the victim earned themselves, and the two
-- FreakyFriday movers (dropping a Swap mid-glide strands the kart between the two spots).
local CLEANSE_KEEP: { [string]: boolean } = {
	Boost = true, SpeedFloor = true, Cloak = true, NoCollide = true, Teleport = true, Swap = true,
}

-- Drop every hostile effect currently riding `kart`. Shield calls this on raise so the bubble
-- also frees you from what already landed (a UFO lift, a vortex, a stun) rather than only
-- refusing what comes next. Add-on kinds (KartEffects) are covered — we iterate KINDS.
function Effects.cleanseHostile(kart: Model)
	for _, spec in ipairs(KINDS) do
		if not CLEANSE_KEEP[spec.name] then
			clearKind(kart, spec)
		end
	end
end

-- CLIENT-SIDE APPLY (also safe on server)

function Effects.apply(state: any, kartModel: Model, stats: any)
	for _, spec in ipairs(KINDS) do
		spec.apply(state, kartModel, stats)
	end
end

-- Expose the kind-registration entry point so add-on modules (e.g. KartEffects)
-- can register NEW effect kinds that the same Effects.apply loop then pumps —
-- the documented extension point. New kinds are inert until something stamps them.
Effects.register = register

return Effects
