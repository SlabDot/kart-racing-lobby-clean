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
	  - NoCollide   : swap to "MagnetActive" collision group (server-side)
	                  so the puller / pulled pair don't bump each other
	  - SpeedFloor  : clamp state.velocity to a minimum each tick

	Each kind has its own Until timestamp, so they expire independently.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Kart = Shared:WaitForChild("Kart")
local MathUtil = require(Kart:WaitForChild("MathUtil"))

local Karts = require(script.Parent:WaitForChild("Karts"))

local Effects = {}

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
-- SERVER API
-- ============================================================

function Effects.pull(pulledKart: Model, sourceUserId: number, mode: PullMode, durationSec: number)
	local until_ = os.clock() + durationSec
	pulledKart:SetAttribute("Effect_Pull_SrcId", sourceUserId)
	pulledKart:SetAttribute("Effect_Pull_Until", until_)
	pulledKart:SetAttribute("Effect_Pull_Mode", mode)
end

function Effects.noCollide(kart: Model, durationSec: number)
	local until_ = os.clock() + durationSec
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
		if typeof(stillUntil) == "number" and os.clock() < stillUntil - 0.01 then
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
	local until_ = os.clock() + durationSec
	kart:SetAttribute("Effect_SpeedFloor_Mag", floorSpeed)
	kart:SetAttribute("Effect_SpeedFloor_Until", until_)
end

-- Adds a NitroBoost-style top-speed bonus + boost-timer fuel to the
-- kart's integrator. Use this for sustained buffs like an ally magnet's
-- mutual draft. The integrator's existing boost channel handles the
-- topSpeed math; we just keep state.boostMagnitude / state.boostTimer
-- fed for as long as the effect is active.
function Effects.boost(kart: Model, magnitude: number, durationSec: number)
	local until_ = os.clock() + durationSec
	kart:SetAttribute("Effect_Boost_Mag", magnitude)
	kart:SetAttribute("Effect_Boost_Until", until_)
end

-- Caps the kart's effective velocity at `factor x current top-speed`
-- for `durationSec` seconds. factor < 1 = slowdown (e.g. 0.5 = half
-- speed). factor > 1 also valid (technically a "speed cap raise" if
-- some other system reduced their cap, though typically used for
-- slowdowns). Stomps quietly if a stronger slow is already active.
function Effects.slow(kart: Model, factor: number, durationSec: number)
	local until_ = os.clock() + durationSec
	kart:SetAttribute("Effect_Slow_Factor", factor)
	kart:SetAttribute("Effect_Slow_Until", until_)
end

local function clearPull(kart: Model)
	kart:SetAttribute("Effect_Pull_SrcId", nil)
	kart:SetAttribute("Effect_Pull_Until", nil)
	kart:SetAttribute("Effect_Pull_Mode", nil)
end

local function clearSpeedFloor(kart: Model)
	kart:SetAttribute("Effect_SpeedFloor_Mag", nil)
	kart:SetAttribute("Effect_SpeedFloor_Until", nil)
end

local function clearBoost(kart: Model)
	kart:SetAttribute("Effect_Boost_Mag", nil)
	kart:SetAttribute("Effect_Boost_Until", nil)
end

local function clearSlow(kart: Model)
	kart:SetAttribute("Effect_Slow_Factor", nil)
	kart:SetAttribute("Effect_Slow_Until", nil)
end

local function clearNoCollide(kart: Model)
	kart:SetAttribute("Effect_NoCollide_Until", nil)
	if kart:GetAttribute("Effect_NoCollide_Handled") then
		if RunService:IsServer() then
			local g = ensureGroups()
			if g and typeof(g.restoreKartGroup) == "function" then
				g.restoreKartGroup(kart)
			end
		end
		kart:SetAttribute("Effect_NoCollide_Handled", nil)
	end
end

function Effects.clear(kart: Model, kind: string?)
	if kind == nil or kind == "Boost" then clearBoost(kart) end
	if kind == nil or kind == "Pull" then clearPull(kart) end
	if kind == nil or kind == "NoCollide" then clearNoCollide(kart) end
	if kind == nil or kind == "SpeedFloor" then clearSpeedFloor(kart) end
	if kind == nil or kind == "Slow" then clearSlow(kart) end
end

-- ============================================================
-- CLIENT-SIDE APPLY (also safe on server)
-- ============================================================

local function applyPull(state: any, kartModel: Model, stats: any)
	local srcId = kartModel:GetAttribute("Effect_Pull_SrcId")
	local until_ = kartModel:GetAttribute("Effect_Pull_Until")
	local mode = kartModel:GetAttribute("Effect_Pull_Mode")
	if typeof(srcId) ~= "number" or typeof(until_) ~= "number" then return end
	if os.clock() > until_ then
		clearPull(kartModel)
		return
	end

	local srcKart = Karts.findByOwner(srcId)
	local srcBody = Karts.getBody(srcKart)
	if not (srcKart and srcBody) then
		clearPull(kartModel)
		return
	end

	-- Tether break: source got too far away.
	local srcRelFlat = Vector3.new(
		srcBody.Position.X - state.position.X, 0,
		srcBody.Position.Z - state.position.Z
	)
	if srcRelFlat.Magnitude > PULL_TETHER_BREAK_STUDS then
		clearPull(kartModel)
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
end

local function applySpeedFloor(state: any, kartModel: Model)
	local mag = kartModel:GetAttribute("Effect_SpeedFloor_Mag")
	local until_ = kartModel:GetAttribute("Effect_SpeedFloor_Until")
	if typeof(mag) ~= "number" or typeof(until_) ~= "number" then return end
	if os.clock() > until_ then
		clearSpeedFloor(kartModel)
		return
	end
	if state.velocity < mag then
		state.velocity = mag
	end
end

-- Pumps the kart's existing boost channel each tick. The integrator
-- treats `state.boostTimer > 0` as an active boost and adds
-- `state.boostMagnitude` to the top-speed cap (same path NitroBoost
-- uses), so we hand both fields the remaining time + the boost amount
-- as long as the effect window is open. Doesn't STOMP a higher
-- existing boost (ally draft on top of a NitroBoost still respects
-- whichever is stronger / longer).
local function applyBoost(state: any, kartModel: Model)
	local mag = kartModel:GetAttribute("Effect_Boost_Mag")
	local until_ = kartModel:GetAttribute("Effect_Boost_Until")
	if typeof(mag) ~= "number" or typeof(until_) ~= "number" then return end
	if os.clock() > until_ then
		clearBoost(kartModel)
		return
	end
	if (state.boostMagnitude or 0) < mag then
		state.boostMagnitude = mag
	end
	local remaining = until_ - os.clock()
	if (state.boostTimer or 0) < remaining then
		state.boostTimer = remaining
	end
end

-- Slowdown effect. Multiplies the kart's current velocity by the
-- factor (clamped to [0, 1] for now -- values >1 are valid in the
-- server API but would unintentionally boost via this path, so we
-- cap here). Re-applied each tick because the integrator's natural
-- acceleration would otherwise push velocity back up to top speed
-- between ticks.
local function applySlow(state: any, kartModel: Model)
	local factor = kartModel:GetAttribute("Effect_Slow_Factor")
	local until_ = kartModel:GetAttribute("Effect_Slow_Until")
	if typeof(factor) ~= "number" or typeof(until_) ~= "number" then return end
	if os.clock() > until_ then
		clearSlow(kartModel)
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
end

local function applyNoCollide(kartModel: Model)
	local until_ = kartModel:GetAttribute("Effect_NoCollide_Until")
	if typeof(until_) ~= "number" then
		-- No active timer but a stale Handled flag from a prior life ->
		-- restore so we don't leak the swapped collision group.
		if kartModel:GetAttribute("Effect_NoCollide_Handled") then
			clearNoCollide(kartModel)
		end
		return
	end
	if os.clock() > until_ then
		clearNoCollide(kartModel)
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
end

function Effects.apply(state: any, kartModel: Model, stats: any)
	applyPull(state, kartModel, stats)
	applySpeedFloor(state, kartModel)
	applyBoost(state, kartModel)
	applySlow(state, kartModel)
	applyNoCollide(kartModel)
end

return Effects
