--!strict
--@title: Abilities.Util.KartEffects  (v4 — STAGED; move to Abilities/Util to integrate)
--[[
	The "affect EVERYTHING about the kart" effect layer.

	Two distinct surfaces, do not confuse them:

	  SELF  — the caster mutates its OWN predicted KartState from an ability's
	          Apply (the `{ prim="apply", on="driver" }` step). The driver
	          client owns its sim, so these land THIS tick, deterministically.
	          KartEffects.apply.* are ready-made recipe fns you drop straight
	          into a Step's `fn`. No integrator change needed — every field
	          they touch is already honored by the integrator today.

	  VICTIM — you cannot mutate another kart's sim from the server (driver-
	          authoritative). The only legal channel is the SAME one Effects.luau
	          uses: the server STAMPS an `Effect_<Kind>_*` attribute, which
	          replicates down, and the VICTIM's own client consumes it in
	          Effects.apply() (one tick later) to mutate ITS OWN state. This
	          module registers NEW such kinds (KartEffects.install, run once on
	          require) and exposes the matching server setters + Runtime effect
	          kinds so a `{ prim="effect", on="server", kind=... }` step can fire
	          them through the existing pipeline.

	WHAT THE INTEGRATOR ALREADY HONORS (so these work with ZERO integrator edits):
	  state.gravityScale / gravityScaleUntil   — Integrator top-of-step expiry;
	                                              AirborneStep gravMul = gravityScale.
	  state.airControl   / airControlUntil      — Integrator top-of-step expiry;
	                                              AirborneStep yaw-mul + thrust + bend.
	  state.hitboxScale  / hitboxScaleUntil      — Integrator top-of-step expiry;
	                                              scales halfL/W/H + RestingYOffset.
	  state.boostMagnitude / boostTimer          — GroundedStep top-speed channel
	                                              (also the Effects "Boost" kind).
	  state.cameraFollowAirUntil / SpectacleUntil / GiantUntil — KartCamera reads.
	  state.verticalVel, airHorizontalVel, position, yaw, velDirAngle, velocity —
	                                              direct kinematic fields.
	  state.brakesCut    — GroundedStep brake branch (Effects "BrakesCut" kind).

	WHAT NEEDS A NEW INTEGRATOR HOOK (a victim CANNOT be reverse-steered or
	force-low-gravity'd without the integrator reading a state field that does
	not exist yet). Those kinds are registered here AND set a `state.<field>`,
	but until the matching integrator patch lands the field is inert. The exact
	patch for each is in KART_EFFECTS.md and echoed in comments below.

	Require/integration: this file lives next to Effects.luau / Runtime.luau in
	`ReplicatedStorage/Shared/Abilities/Util/` once integrated. It is REQUIRED
	for side effects (it self-installs its kinds on first require). The intended
	require site is Runtime.luau (add `require(script.Parent:WaitForChild(
	"KartEffects")).install()` near the other Util requires) OR any ability that
	uses a victim kart-effect kind — install() is idempotent.
]]

local RunService = game:GetService("RunService")

local Effects = require(script.Parent:WaitForChild("Effects"))

local KartEffects = {}

local function now(): number
	-- Same synced clock Effects.luau / StatusTracker use, so deadlines stamped
	-- on the server are comparable on the victim's client.
	return workspace:GetServerTimeNow()
end

-- One-shot safety window matching Effects.ONESHOT_WINDOW (kept local; Effects
-- doesn't export it). Only used by impulse-style victim kinds (SuperJump fling).
local ONESHOT_WINDOW = 0.5

-- ============================================================================
-- SECTION 1 — SELF recipes (driver Apply). WORK TODAY, no integrator change.
-- ============================================================================
-- Each is `fn(state, act)` matching the `apply` step signature. Drop into a
-- Step: { prim="apply", on="driver", fn = KartEffects.apply.lowGravity(0.3, 4) }
--
-- They mutate the CASTER's own predicted KartState. Because the integrator
-- already honors these fields, no Effects stamp / replication is involved — the
-- caster sees the change on its very next tick.

KartEffects.apply = {}

-- Generic gravity multiplier on SELF for `dur` seconds. < 1 = floaty / moon
-- gravity (hang longer, fall slower); > 1 = heavy (snappy fall). Only takes
-- visible effect while airborne (AirborneStep multiplies stats.Gravity by it),
-- and the integrator clears it on landing OR at the os.clock() deadline,
-- whichever comes first — same lifecycle as Jump / BalloonBoost.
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

-- Air-control multiplier on SELF. 0 = original "throttle/brake inert" air
-- physics; ~1 = ground-feel steering + thrust + flight-path bend mid-air (the
-- AirborneStep airControl block). Cleared on landing or at the deadline.
function KartEffects.apply.airControlMul(mul: number, dur: number?)
	return function(state: any, _act: any)
		state.airControl = mul
		state.airControlUntil = os.clock() + (dur or 5)
	end
end

-- SUPER JUMP on SELF — the exact lift trick Jump/Fling use: nudge up past
-- GroundContactEpsilon (1.5) so next tick reads airborne, then kick verticalVel
-- and (optionally) carry horizontal momentum along travel. Optional floatier
-- gravity + air control for a hang. Pure self; lands today.
function KartEffects.apply.superJump(opts: { impulse: number?, gravityScale: number?, airControl: number?, hangDur: number? }?)
	local o = opts or {}
	local impulse = o.impulse or 100
	return function(state: any, _act: any)
		-- Lift off the floor first (mirrors Jump.Apply / Effects.Fling): without
		-- this the next surface raycast still reads grounded and the grounded
		-- branch zeroes verticalVel, so the jump silently fails.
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

-- TOP-SPEED MULTIPLIER on SELF via the boost channel. The integrator's top
-- speed is (BaseTopSpeed + boostMagnitude + sustainBonus) * coin * surface, so
-- a "x1.5 top speed" is boostMagnitude = BaseTopSpeed * (mul - 1). We don't have
-- stats here in Apply, so accept the absolute boostMagnitude (studs/sec ADDED to
-- the cap) — the same units NitroBoost (52) / drift-nitro (66..120) use. Use
-- topSpeedAdd for a flat add, or compute mul on the caster side from your kart's
-- BaseTopSpeed if you know it. Max-rule so it never shortens a bigger boost.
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

-- FREEZE on SELF = stop dead + can't act. SELF freeze is rarely wanted (you'd
-- freeze yourself), but provided for parity / "rooted in place" gags. It zeroes
-- the kinematic fields directly; there is no timed lock from Apply alone (the
-- driver could just drive off next tick), so pair it with a victim Freeze on the
-- server if you need a held lock. For a held SELF stop, re-fire each tick is not
-- available from Apply, so this is a single-tick hard stop.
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

-- REVERSE-STEER on SELF. The integrator reads the live `input` PARAM, not
-- state.input, for the grounded yaw integration, and `input` is a fresh table
-- each tick — so flipping state.input.steer from Apply does NOT invert this
-- tick's steering and is gone next tick. Therefore SELF reverse-steer is NOT
-- feasible from Apply alone with today's integrator. It needs the same
-- `state.reverseSteerUntil` integrator hook the VICTIM path uses (see Section 3
-- + KART_EFFECTS.md). This stub stamps the self field so that ONCE the
-- integrator patch lands it works for self too; until then it is inert (the
-- integrator ignores the field). Kept so abilities can author against it now.
function KartEffects.apply.reverseSteer(dur: number?)
	return function(state: any, _act: any)
		state.reverseSteerUntil = os.clock() + (dur or 4)
	end
end

-- ============================================================================
-- SECTION 2 — VICTIM kinds that WORK TODAY via Effects.luau (no new kind).
-- ============================================================================
-- These don't need this module at all — they already exist in Effects.luau and
-- are reachable through Runtime's built-in EFFECT registry. Listed here only as
-- the canonical recipe so the doc + callers have one place to look:
--
--   freeze (victim) = slow(0) + stun, fired as TWO server effect steps:
--       { prim="effect", on="server", kind="slow", factor=0, duration=D },
--       { prim="effect", on="server", kind="stun", duration=D },
--   topSpeed buff (victim/ally) = { prim="effect", kind="boost", magnitude=M, duration=D }
--   hard slow (victim)          = { prim="effect", kind="slow", factor=0.4, duration=D }
--   cut brakes (victim)         = { prim="effect", kind="brakesCut", duration=D }
--
-- Provided as a tiny helper that returns the Step list for a victim freeze so
-- callers don't re-derive the slow0+stun pair:
function KartEffects.victimFreezeSteps(duration: number): { any }
	return {
		{ prim = "effect", on = "server", kind = "slow", factor = 0, duration = duration },
		{ prim = "effect", on = "server", kind = "stun", duration = duration },
	}
end

-- ============================================================================
-- SECTION 3 — VICTIM kinds that NEED A NEW INTEGRATOR HOOK.
-- ============================================================================
-- The stamp + replicate + victim-consume half lives entirely here (registered
-- into Effects.luau's per-tick apply loop via Effects.register, the documented
-- extension point). The OTHER half — the integrator actually READING the state
-- field these kinds set — is a one-line patch per kind. Until that patch lands
-- the kind replicates and sets the field, but the integrator ignores it, so it
-- is INERT and ZERO-BREAK. Exact patches in KART_EFFECTS.md.
--
-- We register through Effects.register so these kinds are pumped by the SAME
-- Effects.apply(state, kartModel, stats) the victim's OwnKartView already calls
-- each fixedStep — no new wire, no new apply call site.

local installed = false

function KartEffects.install()
	if installed then return end
	installed = true

	-- The "add an effect kind" entry point. In the SHIPPED Effects.luau the
	-- `register` helper is module-LOCAL (not exposed) — so this lookup misses and
	-- we warn-once + no-op (zero-break). To go live, either expose it
	-- (`Effects.register = register` at the bottom of Effects.luau) or paste the
	-- four register({...}) blocks below straight into Effects.luau's kind list
	-- (verbatim copies are in KART_EFFECTS.md). The server setters in Section 4
	-- still work without this — only the victim-side CONSUME needs register.
	local register = (Effects :: any).register
	if type(register) ~= "function" then
		warn("[KartEffects] Effects.register not exposed — expose it or paste the kinds from KART_EFFECTS.md into Effects.luau (server setters still usable).")
		return
	end

	-- ── VICTIM: forced GRAVITY scale ─────────────────────────────────────────
	-- Stamps Effect_KartGravity_Scale + _Until; the victim copies it onto
	-- state.gravityScale/gravityScaleUntil each tick. The integrator ALREADY
	-- honors gravityScale in AirborneStep — BUT it also CLEARS gravityScale on
	-- the airborne->grounded edge and at the os.clock deadline. So a grounded
	-- victim never sees it, and even airborne it'd be wiped on landing. The
	-- field carries; whether a forced-low-gravity is meaningful on a victim is a
	-- design call (mostly matters when the victim is also flung/airborne). NO
	-- integrator patch strictly required for the AIRBORNE case (works today);
	-- the patch in the doc is only needed if you want it to PERSIST a chosen
	-- window regardless of the integrator's landing-clear (rare).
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
			-- Push onto the field the integrator reads. Re-stamp the os.clock
			-- deadline a hair ahead so the integrator's own auto-expiry doesn't
			-- drop it mid-window between our ticks.
			state.gravityScale = scale
			state.gravityScaleUntil = os.clock() + 0.2
		end,
	})

	-- ── VICTIM: forced AIR-CONTROL multiplier ───────────────────────────────
	-- Same shape as gravity. Honored by AirborneStep today; carried each tick.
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

	-- ── VICTIM: REVERSE-STEER (controls inversion) ──────────────────────────
	-- NEEDS THE INTEGRATOR PATCH (PATCH #1 in KART_EFFECTS.md). We set
	-- state.reverseSteerUntil; the integrator must flip input.steer's sign ONCE
	-- at the top of Integrator.step (after line 138, before the half-extent
	-- locals) while os.clock() < state.reverseSteerUntil, so every downstream
	-- reader (steerSmoothed easing, drift yaw, wall-override, air yaw) inverts
	-- together. Without the patch the field is inert (replicates + sets, ignored).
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
			-- Carry an os.clock() deadline the integrator can compare locally
			-- (it doesn't have the synced clock handy at that hot path).
			state.reverseSteerUntil = os.clock() + 0.2
		end,
	})

	-- ── VICTIM: SuperJump (forced launch) ───────────────────────────────────
	-- A one-shot up + along-travel launch forced on a victim. This is
	-- functionally Effects.fling with up>>out, and it WORKS TODAY through the
	-- existing Fling kind (no patch). We register a distinct kind only so the
	-- gameplay reads as "bounced into the air" rather than "flung out", with the
	-- one-shot freshOneShot identity pattern Fling uses. If you don't need the
	-- distinct name, just use kind="fling" with up high / out low.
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
			-- Same take-off trick as Fling: lift past GroundContactEpsilon (1.5).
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

	-- ── VICTIM: HITBOX SCALE ─────────────────────────────────────────────────
	-- Stamps Effect_KartHitbox_Scale + _Until; the victim copies onto
	-- state.hitboxScale/hitboxScaleUntil. The integrator ALREADY honors
	-- hitboxScale (it scales the half-extents + RestingYOffset and auto-expires
	-- it). So a victim shrink/grow WORKS TODAY through this kind with no
	-- integrator patch — same as GiantMode/MiniMode do for self.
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
