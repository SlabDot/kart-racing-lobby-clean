--!strict
--@title: Abilities.Util.KartEffects
--[[
	Kart effect layer with two surfaces. SELF: driver mutates its own predicted KartState
	from an Apply step (KartEffects.apply.*); lands this tick. VICTIM: server stamps an
	`Effect_<Kind>_*` attribute that replicates to the victim's client, which consumes it.
	A few kinds set a state field the integrator doesn't read yet, so they stay inert.
]]

local RunService = game:GetService("RunService")

local Effects = require(script.Parent:WaitForChild("Effects"))

local KartEffects = {}

local function now(): number
	-- Same synced clock Effects.luau / StatusTracker use, so server-stamped deadlines
	-- are comparable on the victim's client.
	return workspace:GetServerTimeNow()
end

-- Matches Effects.ONESHOT_WINDOW (not exported). Used by impulse victim kinds (SuperJump).
local ONESHOT_WINDOW = 0.5

-- Hitbox scale past which the chase camera pulls back (GiantMode's own threshold is its 1.8 cast).
local CAMERA_PULLBACK_SCALE = 1.25

-- SECTION 1 — SELF recipes (driver Apply). Each is `fn(state, act)` matching the `apply`
-- step. Mutate the CASTER's own predicted KartState; the integrator honors these fields,
-- so the caster sees the change next tick (no replication). Land today.

KartEffects.apply = {}

-- Gravity multiplier on SELF. < 1 = floaty (hang longer); > 1 = heavy. Only visible while
-- airborne; integrator clears it on landing OR at the os.clock() deadline, whichever first.
function KartEffects.apply.gravityScale(scale: number, dur: number)
	return function(state: any, _act: any)
		state.gravityScale = scale
		state.gravityScaleUntil = os.clock() + dur
	end
end

-- Convenience presets.
function KartEffects.apply.lowGravity(dur: number?)
	return KartEffects.apply.gravityScale(0.3, dur or 4)
end
function KartEffects.apply.highGravity(dur: number?)
	return KartEffects.apply.gravityScale(1.6, dur or 4)
end

-- Air-control multiplier on SELF. 0 = throttle/brake inert; ~1 = ground-feel steering +
-- thrust mid-air. Cleared on landing or at the deadline.
function KartEffects.apply.airControlMul(mul: number, dur: number?)
	return function(state: any, _act: any)
		state.airControl = mul
		state.airControlUntil = os.clock() + (dur or 5)
	end
end

-- SUPER JUMP on SELF — the Jump/Fling lift trick: nudge up past GroundContactEpsilon (1.5)
-- so next tick reads airborne, then kick verticalVel and optionally carry horizontal
-- momentum. Optional floatier gravity + air control for a hang.
function KartEffects.apply.superJump(opts: { impulse: number?, gravityScale: number?, airControl: number?, hangDur: number? }?)
	local o = opts or {}
	local impulse = o.impulse or 100
	return function(state: any, _act: any)
		-- Lift off the floor first (mirrors Jump.Apply / Effects.Fling): otherwise the next
		-- raycast reads grounded and the grounded branch zeroes verticalVel — jump fails.
		state.position = state.position + Vector3.new(0, 4, 0)
		state.onGround = false
		state.justLeftGround = true
		state.verticalVel = math.max(state.verticalVel or 0, impulse)
		if o.gravityScale then
			state.gravityScale = o.gravityScale
			state.gravityScaleUntil = os.clock() + (o.hangDur or 8)
		end
		if o.airControl then
			state.airControl = o.airControl
			state.airControlUntil = os.clock() + (o.hangDur or 8)
		end
		-- Camera tracks altitude so a big hop isn't framed at ground level.
		state.cameraFollowAirUntil = os.clock() + (o.hangDur or 8)
	end
end

-- TOP-SPEED add on SELF via the boost channel. boostMagnitude is studs/sec ADDED to the
-- cap (same units as NitroBoost). Max-rule so it never shortens a bigger boost.
function KartEffects.apply.topSpeedAdd(boostMagnitude: number, dur: number?)
	return function(state: any, _act: any)
		if boostMagnitude > (state.boostMagnitude or 0) then
			state.boostMagnitude = boostMagnitude
		end
		local d = dur or 4
		if d > (state.boostTimer or 0) then
			state.boostTimer = d
		end
	end
end

-- FREEZE on SELF: single-tick hard stop (zeroes kinematic fields). No timed lock from
-- Apply alone — pair with a victim Freeze on the server if you need a held lock.
function KartEffects.apply.freezeOnce()
	return function(state: any, _act: any)
		state.velocity = 0
		state.verticalVel = 0
		state.airHorizontalVel = nil
		if typeof(state.input) == "table" then
			state.input.throttle = false
			state.input.brake = false
			state.input.steer = 0
		end
	end
end

-- REVERSE-STEER on SELF. Not feasible from Apply alone (integrator reads the live `input`
-- param, a fresh table each tick). Needs the `state.reverseSteerUntil` integrator hook the
-- victim path uses; inert until that exists. Kept so abilities can author against it now.
function KartEffects.apply.reverseSteer(dur: number?)
	return function(state: any, _act: any)
		state.reverseSteerUntil = os.clock() + (dur or 4)
	end
end

-- SECTION 2 — VICTIM kinds that work today via Effects.luau (no new kind): freeze =
-- slow(0)+stun, boost, slow, brakesCut, all reachable as { prim="effect", ... } steps.
-- Helper returns the Step list for a victim freeze so callers don't re-derive slow0+stun:
function KartEffects.victimFreezeSteps(duration: number): { any }
	return {
		{ prim = "effect", on = "server", kind = "slow", factor = 0, duration = duration },
		{ prim = "effect", on = "server", kind = "stun", duration = duration },
	}
end

-- SECTION 3 — VICTIM kinds that need a new integrator hook. The stamp + replicate +
-- victim-consume half lives here (registered into Effects.luau's per-tick apply loop);
-- the integrator reading the field is a separate per-kind hook. Inert until it exists.

local installed = false

function KartEffects.install()
	if installed then return end
	installed = true

	-- If Effects.register isn't exposed we warn + no-op; the server setters
	-- in Section 4 still work without this — only the victim-side consume needs it.
	local register = (Effects :: any).register
	if type(register) ~= "function" then
		warn("[KartEffects] Effects.register not exposed — expose it or paste the kinds from KART_EFFECTS.md into Effects.luau (server setters still usable).")
		return
	end

	-- ── VICTIM: forced GRAVITY scale ─────────────────────────────────────────
	-- Integrator honors gravityScale in AirborneStep but CLEARS it on landing and at the
	-- deadline, so the airborne case works today; a hook is only needed to persist a window
	-- past the landing-clear (rare).
	register({
		name = "KartGravity",
		order = 22, -- after positional homing, before speed caps
		attrs = { "Effect_KartGravity_Scale", "Effect_KartGravity_Until" },
		apply = function(state: any, kartModel: Model, _stats: any)
			local scale = kartModel:GetAttribute("Effect_KartGravity_Scale")
			local until_ = kartModel:GetAttribute("Effect_KartGravity_Until")
			if typeof(scale) ~= "number" or typeof(until_) ~= "number" then return end
			if now() > until_ then
				Effects.clear(kartModel, "KartGravity")
				return
			end
			-- Re-stamp the os.clock deadline a hair ahead so the integrator's auto-expiry
			-- doesn't drop it mid-window between our ticks.
			state.gravityScale = scale
			state.gravityScaleUntil = os.clock() + 0.2
		end,
	})

	-- VICTIM: forced AIR-CONTROL multiplier. Same shape as gravity; honored today.
	register({
		name = "KartAirControl",
		order = 23,
		attrs = { "Effect_KartAirControl_Mul", "Effect_KartAirControl_Until" },
		apply = function(state: any, kartModel: Model, _stats: any)
			local mul = kartModel:GetAttribute("Effect_KartAirControl_Mul")
			local until_ = kartModel:GetAttribute("Effect_KartAirControl_Until")
			if typeof(mul) ~= "number" or typeof(until_) ~= "number" then return end
			if now() > until_ then
				Effects.clear(kartModel, "KartAirControl")
				return
			end
			state.airControl = mul
			state.airControlUntil = os.clock() + 0.2
		end,
	})

	-- VICTIM: REVERSE-STEER. Needs an integrator hook: flip input.steer's sign once at the
	-- top of Integrator.step while os.clock() < state.reverseSteerUntil. Inert without it.
	register({
		name = "ReverseSteer",
		order = 24,
		attrs = { "Effect_ReverseSteer_Until" },
		apply = function(state: any, kartModel: Model, _stats: any)
			local until_ = kartModel:GetAttribute("Effect_ReverseSteer_Until")
			if typeof(until_) ~= "number" then
				if kartModel:GetAttribute("Effect_ReverseSteer_Until") ~= nil then
					Effects.clear(kartModel, "ReverseSteer")
				end
				state.reverseSteerUntil = nil
				return
			end
			if now() > until_ then
				Effects.clear(kartModel, "ReverseSteer")
				state.reverseSteerUntil = nil
				return
			end
			-- os.clock() deadline so the integrator can compare locally (no synced clock
			-- handy at that hot path).
			state.reverseSteerUntil = os.clock() + 0.2
		end,
	})

	-- VICTIM: SuperJump (forced launch). Functionally Effects.fling with up>>out; works
	-- today through Fling. Distinct kind only so it reads as "bounced" not "flung".
	register({
		name = "KartSuperJump",
		order = 66, -- alongside Fling
		attrs = {
			"Effect_KartSuperJump_Up", "Effect_KartSuperJump_Out",
			"Effect_KartSuperJump_Dir", "Effect_KartSuperJump_Until",
			"Effect_KartSuperJump_ConsumedUntil",
		},
		apply = function(state: any, kartModel: Model, _stats: any)
			local until_ = kartModel:GetAttribute("Effect_KartSuperJump_Until")
			if typeof(until_) ~= "number" then return end
			if kartModel:GetAttribute("Effect_KartSuperJump_ConsumedUntil") == until_ then return end
			if now() > until_ then
				kartModel:SetAttribute("Effect_KartSuperJump_ConsumedUntil", until_)
				return
			end
			local up = kartModel:GetAttribute("Effect_KartSuperJump_Up")
			local out = kartModel:GetAttribute("Effect_KartSuperJump_Out")
			local dir = kartModel:GetAttribute("Effect_KartSuperJump_Dir")
			if typeof(up) ~= "number" then return end
			-- Lift past GroundContactEpsilon (1.5), same take-off trick as Fling.
			state.position = state.position + Vector3.new(0, 2.5, 0)
			if typeof(dir) == "Vector3" and typeof(out) == "number" then
				local flat = Vector3.new(dir.X, 0, dir.Z)
				if flat.Magnitude > 1e-3 then
					state.airHorizontalVel = (state.airHorizontalVel or Vector3.zero) + flat.Unit * out
				end
			end
			state.verticalVel = math.max(state.verticalVel or 0, up)
			state.onGround = false
			state.justLeftGround = true
			state.cameraFollowAirUntil = os.clock() + 1.5
			kartModel:SetAttribute("Effect_KartSuperJump_ConsumedUntil", until_)
		end,
	})

	-- VICTIM: HITBOX SCALE. Integrator already honors hitboxScale (scales half-extents +
	-- RestingYOffset, auto-expires), so a victim shrink/grow works today, no patch.
	register({
		name = "KartHitbox",
		order = 12, -- early: size affects collision sweeps this tick
		attrs = { "Effect_KartHitbox_Scale", "Effect_KartHitbox_Until" },
		apply = function(state: any, kartModel: Model, _stats: any)
			local scale = kartModel:GetAttribute("Effect_KartHitbox_Scale")
			local until_ = kartModel:GetAttribute("Effect_KartHitbox_Until")
			if typeof(scale) ~= "number" or typeof(until_) ~= "number" then return end
			if now() > until_ then
				Effects.clear(kartModel, "KartHitbox")
				return
			end
			state.hitboxScale = scale
			state.hitboxScaleUntil = os.clock() + 0.2
			-- A grown kart no longer fits the stock framing, so borrow GiantMode's pull-back.
			if scale > CAMERA_PULLBACK_SCALE then
				state.cameraGiantUntil = os.clock() + 0.2
			end
		end,
	})
end

-- ============================================================================
-- SECTION 4 — SERVER SETTERS for the victim kinds above.
-- ============================================================================
-- Stamp the replicated attribute on the victim kart Model. MUST run on the
-- server (driver-authoritative; client SetAttribute doesn't replicate up).
-- These mirror Effects.slow / Effects.fling etc. Each is hostile, so it should
-- respect immunity the same way Effects does — we gate on Effects.isImmune.

local function hostileGate(kart: Model): boolean
	-- Beneficial kinds (a SELF buff routed through a victim setter, e.g. an ally
	-- low-gravity) should bypass; callers pass nothing hostile through here that
	-- an immune kart should still receive. Keep it simple: gate all of these,
	-- matching Effects' hostile set. Flip per-call if you add ally variants.
	return Effects.isImmune(kart)
end

function KartEffects.forceGravityScale(kart: Model, scale: number, durationSec: number)
	if hostileGate(kart) then return end
	kart:SetAttribute("Effect_KartGravity_Scale", scale)
	kart:SetAttribute("Effect_KartGravity_Until", now() + durationSec)
end

function KartEffects.forceAirControl(kart: Model, mul: number, durationSec: number)
	if hostileGate(kart) then return end
	kart:SetAttribute("Effect_KartAirControl_Mul", mul)
	kart:SetAttribute("Effect_KartAirControl_Until", now() + durationSec)
end

function KartEffects.reverseSteer(kart: Model, durationSec: number)
	if hostileGate(kart) then return end
	kart:SetAttribute("Effect_ReverseSteer_Until", now() + durationSec)
end

function KartEffects.forceHitboxScale(kart: Model, scale: number, durationSec: number)
	-- Shrinking a victim's hitbox could be beneficial (harder to hit), growing
	-- it punitive — left ungated by default; gate at the call site if needed.
	kart:SetAttribute("Effect_KartHitbox_Scale", scale)
	kart:SetAttribute("Effect_KartHitbox_Until", now() + durationSec)
end

function KartEffects.superJump(kart: Model, up: number, out: number?, dir: Vector3?)
	if hostileGate(kart) then return end
	kart:SetAttribute("Effect_KartSuperJump_Up", up)
	kart:SetAttribute("Effect_KartSuperJump_Out", out or 0)
	kart:SetAttribute("Effect_KartSuperJump_Dir", dir or Vector3.zero)
	-- Until is the stamp identity (fresh synced-clock value each cast) so an
	-- identical re-cast still re-fires — the freshOneShot pattern from Effects.
	kart:SetAttribute("Effect_KartSuperJump_Until", now() + ONESHOT_WINDOW)
end

-- ============================================================================
-- SECTION 5 — Runtime effect-kind registration.
-- ============================================================================
-- Register the victim kinds as Runtime EFFECT kinds so a
-- `{ prim="effect", on="server", kind=... }` step fires them through the normal
-- pipeline (Runtime applies these on the SERVER over the resolved victims, with
-- force-cast awareness). fn signature is (kartModel, body, entry, ctx).
--
-- Call KartEffects.registerRuntime(Runtime) once, after Runtime is required.
-- (Runtime.luau can call this itself near its other requires — see install().)

function KartEffects.registerRuntime(Runtime: any)
	if type(Runtime) ~= "table" or type(Runtime.registerEffect) ~= "function" then
		warn("[KartEffects] registerRuntime: bad Runtime handle")
		return
	end
	-- Make sure the victim-consume kinds are live before exposing the setters.
	KartEffects.install()

	Runtime.registerEffect("kartGravity", function(k, _b, e, _c)
		KartEffects.forceGravityScale(k, e.scale or 0.3, e.duration or 4)
	end)
	Runtime.registerEffect("kartAirControl", function(k, _b, e, _c)
		KartEffects.forceAirControl(k, e.mul or 1, e.duration or 4)
	end)
	Runtime.registerEffect("reverseSteer", function(k, _b, e, _c)
		KartEffects.reverseSteer(k, e.duration or 4)
	end)
	Runtime.registerEffect("kartHitbox", function(k, _b, e, _c)
		KartEffects.forceHitboxScale(k, e.scale or 0.5, e.duration or 6)
	end)
	Runtime.registerEffect("superJump", function(k, b, e, c)
		-- Direction: explicit, else away-from-caster, else kart forward (zero).
		local dir = e.dir
		if typeof(dir) ~= "Vector3" then
			local from = c and c.casterBody and c.casterBody.Position or (c and c.origin)
			if from and b then
				local d = b.Position - from
				dir = Vector3.new(d.X, 0, d.Z)
			else
				dir = Vector3.zero
			end
		end
		KartEffects.superJump(k, e.up or 110, e.out or 20, dir)
	end)
end

return KartEffects
