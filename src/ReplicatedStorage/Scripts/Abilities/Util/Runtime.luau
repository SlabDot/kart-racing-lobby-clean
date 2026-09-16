--@title: Abilities.Util.Runtime
--[[
	Unified ability engine. An ability is an ordered list of steps `{ prim, on, ...params }`;
	compile lowers a spec into the four callbacks the catalog loader / AbilityService consume.
	Steps run on one surface: server (effects/status), client (vfx/trap/channel/projectile),
	or driver (caster's own state). Victim resolution routes through Karts.resolveOffensive.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")

local MatchScene = require(script.Parent.Parent.Parent:WaitForChild("MatchScene"))
local ActionFeed = require(script.Parent.Parent.Parent:WaitForChild("ActionFeed"))
local Karts = require(script.Parent:WaitForChild("Karts"))
local Effects = require(script.Parent:WaitForChild("Effects"))
local VfxKit = require(script.Parent:WaitForChild("VfxKit"))
local VFX = require(script.Parent:WaitForChild("VFX"))
local Assets = require(script.Parent:WaitForChild("Assets"))
local Scope = require(script.Parent:WaitForChild("Scope"))
local Traps = require(script.Parent:WaitForChild("Traps"))
local Threat = require(script.Parent:WaitForChild("Threat"))
local Status = require(script.Parent:WaitForChild("StatusTracker"))

local Runtime = {}
local IS_SERVER = RunService:IsServer()

-- How often an armed step re-checks for a target (see step.awaitTarget). Karts close on each other
-- at ~200 studs/s, so a coarser poll would let one drive through the acquisition window.
local AWAIT_POLL = 0.1

-- effect-spec registry: {kind,...} -> existing Effects.* setter
local function flatten(v: Vector3): Vector3
	local f = Vector3.new(v.X, 0, v.Z)
	return if f.Magnitude > 1e-3 then f.Unit else Vector3.new(0, 0, 1)
end

-- Flat travel velocity of a kart. Kart forward is the Body's local -X (-RightVector), NOT LookVector.
local function kartVelocity(kart: Model?): Vector3
	local cf = Karts.getCFrame(kart)
	if not cf then return Vector3.zero end
	return flatten(-cf.RightVector) * Karts.getSpeed(kart)
end

-- How long a projectile launched at `v0` and accelerating at `a` (capped at `vmax`) takes to cover
-- `d` studs. Exported: an ability that stages its own follow-up on impact (SlimeThrow's splat) has
-- to predict the same arrival the integrator will produce, and guessing d/speed stopped being right
-- the moment the shot started accelerating.
function Runtime.timeToTravel(d: number, v0: number, a: number, vmax: number): number
	v0 = math.max(v0, 1)
	if a <= 0 then return d / v0 end
	-- Distance covered while still accelerating; past it the shot is at vmax and travel is linear.
	local tCap = math.max(vmax - v0, 0) / a
	local dCap = v0 * tCap + 0.5 * a * tCap * tCap
	if d <= dCap then
		return (math.sqrt(v0 * v0 + 2 * a * d) - v0) / a
	end
	return tCap + (d - dCap) / math.max(vmax, 1)
end

-- Where to point a shot so it meets a target moving at `targetVel`. Two passes of fixed-point on
-- "time to reach where it'll be by then" -- converges fast for the speed ratios here and, unlike a
-- closed-form solve, degrades to a sane lead rather than NaN when the target is outrunning the shot.
local function interceptPoint(from: Vector3, targetPos: Vector3, targetVel: Vector3,
	v0: number, accel: number, maxSpeed: number): Vector3
	local t = Runtime.timeToTravel((targetPos - from).Magnitude, v0, accel, maxSpeed)
	for _ = 1, 2 do
		t = Runtime.timeToTravel((targetPos + targetVel * t - from).Magnitude, v0, accel, maxSpeed)
	end
	return targetPos + targetVel * t
end

-- Closest approach between two points moving linearly over one frame, expressed in RELATIVE space:
-- `a` and `b` are (projectile - target) at the frame's start and end. Returns the fraction of the
-- frame at closest approach and the distance there.
local function closestApproach(a: Vector3, b: Vector3): (number, number)
	local ab = b - a
	local len2 = ab:Dot(ab)
	local t = if len2 > 1e-8 then math.clamp(-a:Dot(ab) / len2, 0, 1) else 0
	return t, (a + ab * t).Magnitude
end

-- Sizes the projectile's broad-phase scan only -- generous on purpose, it never decides a hit.
local MAX_TARGET_SPEED = 320

local function dirFor(entry: any, victimKart: Model, c: any): Vector3
	if typeof(entry.dir) == "Vector3" then return flatten(entry.dir) end
	local from = if entry.dirFrom == "caster" and c.casterPos then c.casterPos else c.origin
	local vpos = Karts.getPos(victimKart)
	if not from or not vpos then return Vector3.new(0, 0, 1) end
	return flatten(vpos - from)
end

local EFFECT: { [string]: (Model, BasePart, any, any) -> () } = {}
EFFECT.slow = function(k, _b, e, _c) Effects.slow(k, e.factor or 0.5, e.duration or 2) end
EFFECT.stun = function(k, _b, e, _c) Effects.stun(k, e.duration or 1.5) end
EFFECT.tumble = function(k, _b, e, _c) Effects.tumble(k, e.radPerSec or math.rad(360), e.duration or 1) end
EFFECT.brakesCut = function(k, _b, e, _c) Effects.brakesCut(k, e.duration or 1.5) end
EFFECT.boost = function(k, _b, e, _c) Effects.boost(k, e.magnitude or 30, e.duration or 5) end
EFFECT.speedFloor = function(k, _b, e, _c) Effects.speedFloor(k, e.floor or 60, e.duration or 2) end
EFFECT.speedCap = function(k, _b, e, _c) Effects.speedCap(k, e.factor or 0.7, e.duration or 3) end
EFFECT.slip = function(k, _b, e, _c)
	Effects.slip(k, { steer = e.steer, wander = e.wander, cap = e.cap, duration = e.duration or 3 })
end
EFFECT.fling = function(k, _b, e, c) Effects.fling(k, dirFor(e, k, c), e.out or 60, e.up or 80) end
EFFECT.knockback = function(k, _b, e, c) Effects.knockback(k, dirFor(e, k, c), e.speed or 80) end
EFFECT.levitate = function(k, _b, e, _c) Effects.levitate(k, e.lift or 20, e.duration or 1.5) end
EFFECT.pull = function(k, _b, e, c) Effects.pull(k, c.ownerId, e.mode or "park-behind", e.duration or 3) end
EFFECT.vortex = function(k, _b, e, c) if c.origin then Effects.singularity(k, c.origin, e.duration or 3) end end
EFFECT.teleport = function(k, _b, e, _c) if typeof(e.pos) == "Vector3" then Effects.teleport(k, e.pos, e.yaw) end end
EFFECT.cloak = function(k, _b, e, _c) Effects.cloak(k, e.duration or 4) end
EFFECT.noCollide = function(k, _b, e, _c) Effects.noCollide(k, e.duration or 3) end
EFFECT.immune = function(k, _b, e, _c) Effects.grantImmunity(k, e.duration or 3) end

function Runtime.registerEffect(kind: string, fn: (Model, BasePart, any, any) -> ())
	EFFECT[kind] = fn
end

-- Kinds a cast may legitimately land on a teammate (Magnetizer's mutual draft). Everything else
-- stops at the team line — victim lists are already ally-filtered, this is the backstop for
-- steps that resolve their own victim (trap trips, projectile detonations).
local FRIENDLY_SAFE: { [string]: boolean } = {
	boost = true, speedFloor = true, cloak = true, noCollide = true, immune = true,
}

local warnedEffect: { [string]: boolean } = {}
local function applyEffect(victim: any, entry: any, c: any)
	if not FRIENDLY_SAFE[entry.kind] and Karts.isFriendly(c.ownerId, victim.kart) then return end
	-- Shielded victim: nothing lands and nothing is reported. Targeting already skips them, so
	-- this catches the victim-authoritative paths (trap trips, projectile detonations) that
	-- resolve their own victim after the cast, plus any hostile kind whose setter isn't gated.
	if not FRIENDLY_SAFE[entry.kind] and Karts.isImmune(victim.kart) then return end
	-- AIR DODGE, opt-in per step (`airDodge = true`, or studs to override the default). A
	-- ground-level attack must miss a kart that jumped or floated over it, but a server-stamped
	-- effect lands off a victim list with no geometry left to test — so the step table says which
	-- casts are ground-level rather than this guessing from the effect kind.
	if entry.airDodge and not FRIENDLY_SAFE[entry.kind] then
		local limit = if type(entry.airDodge) == "number" then entry.airDodge else Karts.AIR_DODGE_STUDS
		if Karts.airHeight(victim.kart) > limit then return end
	end
	local fn = EFFECT[entry.kind]
	if not fn then
		if not warnedEffect[entry.kind] then
			warnedEffect[entry.kind] = true
			warn(string.format("[Runtime] unknown effect kind %q", tostring(entry.kind)))
		end
		return
	end
	-- A tough kart (Tank) shrugs part of a hostile hit off. Not immunity, which is separate and
	-- all-or-nothing above: the effect still lands, it just doesn't last or bite as hard. The entry
	-- is the ability's own step table and is shared across every victim of this cast, so it is
	-- COPIED rather than scaled in place -- mutating it would permanently nerf the ability for
	-- everyone the moment one tank was hit by it.
	if not FRIENDLY_SAFE[entry.kind] then
		local toughness = victim.kart and victim.kart:GetAttribute("Toughness")
		if typeof(toughness) == "number" and toughness > 0 then
			local keep = 1 - math.clamp(toughness, 0, 0.9)
			local scaled = table.clone(entry)
			if type(scaled.duration) == "number" then
				scaled.duration *= keep
			end
			-- A slow is a speed MULTIPLIER (0.45 = 45% speed), so resisting pulls it back toward 1
			-- rather than scaling it down, which would make the slow worse.
			if type(scaled.factor) == "number" and scaled.factor < 1 then
				scaled.factor = 1 - (1 - scaled.factor) * keep
			end
			if type(scaled.magnitude) == "number" then
				scaled.magnitude *= keep
			end
			entry = scaled
		end
	end
	local ok, err = pcall(fn, victim.kart, victim.body, entry, c)
	if not ok then warn(string.format("[Runtime] effect %q errored: %s", tostring(entry.kind), tostring(err))) end
	-- Every landing funnels through here — server-stamped effects, trap trips and projectile
	-- detonations alike — so the feed sees a hit once, wherever it was resolved.
	ActionFeed.report(c.ownerId, victim.ownerId, c.abilityId)
end

-- victim resolution (force-cast-aware)
local function resolveVictims(ownerId: number, ctx: any, shape: string, range: number): { any }
	if shape == "self" or shape == "trap" then
		local kart = Karts.findByOwner(ownerId)
		local body = Karts.getBody(kart)
		if kart and body then return { { kart = kart, body = body, pos = Karts.getPos(kart) or body.Position, ownerId = ownerId } } end
		return {}
	end
	return Karts.resolveOffensive(ownerId, ctx, shape, range)
end

-- PRIMITIVE REGISTRY  PRIM[name] = { surface, run = (ctx)->() }
local PRIM: { [string]: { surface: string, run: (any) -> (), bots: ((any) -> ())? } } = {}

-- `bots` is a client prim's server copy, landing only on bots: no client applies a hit to one.
function Runtime.registerPrim(name: string, surface: string, run: (any) -> (), bots: ((any) -> ())?)
	PRIM[name] = { surface = surface, run = run, bots = bots }
end

Runtime.registerPrim("effect", "server", function(ctx)
	for _, v in ctx.victims do applyEffect(v, ctx.step, ctx) end
end)

Runtime.registerPrim("status", "server", function(ctx)
	local step = ctx.step
	local onCaster = step.target == "caster"
	local targets = if onCaster then { { kart = ctx.casterKart } } else ctx.victims
	-- Unregistered ids default to "debuff" (StatusTracker's own rule), so a new hostile status
	-- is shield-proof without touching this.
	local meta = Status.meta(step.id)
	local hostile = not onCaster and ((meta and meta.kind) or "debuff") == "debuff"
	for _, v in targets do
		if v.kart and not (hostile and Karts.isImmune(v.kart)) then
			if step.clear then Status.clear(v.kart, step.id) else Status.grant(v.kart, step.id, step.duration or 4) end
		end
	end
end)

Runtime.registerPrim("cleanse", "server", function(ctx)
	local step = ctx.step
	local targets = if step.target == "caster" then { { kart = ctx.casterKart } } else ctx.victims
	for _, v in targets do
		if v.kart then Status.cleanse(v.kart, step.kind or "debuff") end
	end
end)

Runtime.registerPrim("vfx", "client", function(ctx)
	VfxKit.draw(ctx, ctx.step, ctx.victims)
end)

Runtime.registerPrim("apply", "driver", function(ctx)
	if type(ctx.step.fn) == "function" then ctx.step.fn(ctx.state, ctx.act) end
end)

local runSteps -- fwd
local function runSequence(ctx: any, surface: string, botsOnly: boolean?)
	local step = ctx.step
	if step.beats then
		for _, beat in step.beats do
			task.delay(math.max(0, beat.at or 0), function()
				runSteps(beat.steps or {}, ctx, surface, botsOnly)
			end)
		end
	end
	if step.repeatEvery and step.steps then
		local count = step.count or 1
		for i = 0, count - 1 do
			task.delay(i * step.repeatEvery, function()
				runSteps(step.steps, ctx, surface, botsOnly)
			end)
		end
	end
end

Runtime.registerPrim("sequence", "client", function(ctx)
	runSequence(ctx, ctx.step.on or "client")
end, function(ctx)
	runSequence(ctx, "server", true)
end)

-- trap (client): victim-authoritative — the LOCAL victim that drives through it applies
-- the onHit effects to itself. Statuses must NOT be granted here.
Runtime.registerPrim("trap", "client", function(ctx)
	local step = ctx.step
	local casterBody = ctx.casterBody
	if not casterBody then return end
	local cf = Traps.placementBehind(casterBody, step.behindStuds or 5, step.downStuds or 0, ctx.casterKart, ctx.abilityId)
	local container = Instance.new("Model")
	container.Name = "KitTrap"
	local marker = Instance.new("Part")
	marker.Name = "Marker"
	marker.Size = step.size or Vector3.new(3, 1, 3)
	marker.Shape = if step.ball then Enum.PartType.Ball else Enum.PartType.Block
	marker.Color = step.color or Color3.fromRGB(230, 200, 60)
	marker.Material = step.material or Enum.Material.SmoothPlastic
	marker.Anchored = true
	marker.CanCollide = false
	marker.CanQuery = false
	marker.CanTouch = false
	marker.CFrame = cf
	marker.Parent = container
	container.PrimaryPart = marker
	container.Parent = MatchScene.propsFolderForOwner(ctx.ownerId)
	local scope = Scope.new()
	Traps.bindLifecycle(scope, container)
	Traps.watchPoint(scope, ctx.ownerId, container, function()
		return marker.Position
	end, step.radius or 5, {
		destroyOnHit = step.destroyOnHit ~= false,
		onHit = function(victimKart, _hitPos)
			local vbody = Karts.getBody(victimKart)
			if not vbody then return end
			local victim = { kart = victimKart, body = vbody, pos = Karts.getPos(victimKart) or vbody.Position, ownerId = victimKart:GetAttribute("OwnerUserId") }
			local c2 = { ownerId = ctx.ownerId, abilityId = ctx.abilityId, origin = marker.Position, casterBody = casterBody }
			for _, e in (step.onHit or {}) do applyEffect(victim, e, c2) end
		end,
	})
	Traps.lifetime(container, step.lifetime or 30)
end, function(ctx)
	local step = ctx.step
	local kart = ctx.casterKart
	local at = Traps.poseBehind(kart, step.behindStuds or 5, step.downStuds or 0, ctx.abilityId)
	if not (kart and at and step.onHit) then return end
	local point = at.Position
	Traps.watchBots(ctx.ownerId, Karts.layer(kart), step.lifetime or 30, {
		destroyOnHit = step.destroyOnHit ~= false,
		test = Traps.pointTest(point, step.radius or 5),
		onHit = function(victimKart, _hitPos)
			local victim = { kart = victimKart, body = Karts.getBody(victimKart), pos = Karts.getPos(victimKart) or point, ownerId = victimKart:GetAttribute("OwnerUserId") }
			local c2 = { ownerId = ctx.ownerId, abilityId = ctx.abilityId, origin = point, casterBody = ctx.casterBody }
			for _, e in step.onHit do applyEffect(victim, e, c2) end
		end,
	})
end)

-- channel (client): sustained per-tick over a Scope. perTick(ctx, target, dt) receives
-- the NEAREST OPPONENT in range (may be nil).
Runtime.registerPrim("channel", "client", function(ctx)
	local step = ctx.step
	local scope = ctx.scope or Scope.new()
	if type(step.rig) == "function" then pcall(step.rig, ctx, scope) end
	local t = 0
	local duration = step.duration or 4
	local range = step.range or 50
	scope:Connect(RunService.Heartbeat, function(dt)
		t += dt
		if t > duration then return end
		if type(step.perTick) == "function" then
			local target = Karts.findNearestOpponent(ctx.casterKart, ctx.ownerId, range)
			pcall(step.perTick, ctx, target, dt)
		end
	end)
	scope:CleanAfter(duration + 0.5)
end)

-- Where a shot leaves toward: the intercept on its target, else straight out the caster's nose.
local function projectileDir(ctx: any, startPos: Vector3): Vector3
	local step = ctx.step
	local target = ctx.victims[1]
	-- Aim at where the target WILL be, not where it is: a kart crossing at racing speed clears the
	-- blast radius during the shot's own flight time, so an unled shot trails behind it every time.
	-- Homing corrects in flight and doesn't need the lead, but starting pointed at the intercept
	-- costs it nothing. step.lead = false opts a deliberately dumb projectile out.
	if target then
		local live = Karts.getPos(target.kart) or target.pos
		local aim = if step.lead == false
			then live
			else interceptPoint(startPos, live, kartVelocity(target.kart), step.speed or 90, step.accel or 0,
				step.maxSpeed or math.huge)
		return flatten(aim - startPos)
	end
	local cf = Karts.getCFrame(ctx.casterKart)
	return if cf then flatten(-cf.RightVector) else Vector3.new(0, 0, 1)
end

-- The flight and hit test, shared by the drawn shot and the server's bot copy so the two differ only in
-- where each machine sees the karts. `onMove` returning false stops the shot.
local function flyProjectile(ctx: any, startPos: Vector3, dir: Vector3, onMove: ((CFrame) -> boolean)?,
	onDetonate: (Vector3) -> ())
	local step = ctx.step
	-- `speed` is the LAUNCH speed and is integrated per frame. With step.accel the shot leaves slow
	-- enough to read as thrown and still ends up outrunning a boosted kart, instead of having to pick
	-- one or the other with a single constant.
	local speed = step.speed or 90
	local accel = step.accel or 0
	local maxSpeed = step.maxSpeed or math.huge
	local homing = step.homing == true
	local hitRadius = step.hitRadius or 6
	local scope = ctx.scope or Scope.new()
	local turn = math.rad(step.turnRateDeg or 140)
	local maxFlight = step.maxFlightSec or 4
	local pos = startPos
	local flown = 0
	local detonated = false
	-- Where each candidate was at the END of last frame, so this frame's test knows how it moved.
	local prevSeen: { [number]: Vector3 } = {}

	local function detonate(at: Vector3)
		if detonated then return end
		detonated = true
		onDetonate(at)
	end

	scope:Connect(RunService.Heartbeat, function(dt)
		if detonated then return end
		flown += dt
		local oldPos = pos
		-- Trapezoid, not `newSpeed * dt`: under acceleration the end-of-frame speed overstates the
		-- whole step, and that error compounds into the hit test and the scan radius.
		local nextSpeed = if accel > 0 then math.min(speed + accel * dt, maxSpeed) else speed
		local stepLen = (speed + nextSpeed) * 0.5 * dt
		speed = nextSpeed
		-- ONE opponent scan per frame drives both homing and the hit test. The scan has to cover the
		-- whole swept segment plus how far a kart could have moved within it -- scanning only
		-- hitRadius (what this did) meant a target closing faster than that radius per frame was
		-- never even a candidate on the frame it was struck.
		local scanRadius = if homing then 120 else (hitRadius + stepLen + MAX_TARGET_SPEED * dt)
		local candidates = Karts.opponentsInRadius(oldPos, ctx.ownerId, scanRadius)

		if homing then
			local nearest, bestD = nil, math.huge
			for _, opp in candidates do
				local d = (opp.pos - oldPos).Magnitude
				if d < bestD then nearest, bestD = opp, d end
			end
			if nearest then
				local want = flatten(nearest.pos - oldPos)
				dir = flatten(dir:Lerp(want, math.clamp(turn * dt, 0, 1)))
			end
		end
		local newPos = oldPos + dir * stepLen
		pos = newPos
		if onMove and not onMove(CFrame.lookAt(newPos, newPos + dir)) then
			detonated = true
			return
		end

		-- Swept, against every candidate: at racing speed a head-on pair closes further in one frame
		-- than the hit radius is wide, so testing where the projectile ENDED UP misses contacts that
		-- happened mid-frame -- the shot passes clean through. Take the earliest contact, not the
		-- kart that happens to be nearest at the end of the step.
		local hitAt = math.huge
		for _, opp in candidates do
			local endPos = opp.pos
			local wasAt = prevSeen[opp.ownerId] or endPos
			prevSeen[opp.ownerId] = endPos
			local t, dist = closestApproach(oldPos - wasAt, newPos - endPos)
			if dist <= hitRadius and t < hitAt then hitAt = t end
		end
		if hitAt < math.huge then
			detonate(oldPos:Lerp(newPos, hitAt))
		elseif flown >= maxFlight then
			detonate(newPos)
		end
	end)
	scope:CleanAfter(maxFlight + 0.5)
end

-- projectile (client): spawn → integrate → detonate (victim-authoritative AoE).
Runtime.registerPrim("projectile", "client", function(ctx)
	local step = ctx.step
	local casterBody = ctx.casterBody
	if not casterBody then return end
	local startPos = casterBody.Position + Vector3.new(0, 2, 0)
	local dir = projectileDir(ctx, startPos)

	-- A colour skin (no art of its own) recolours the shot: step.skin(skinId) -> { color, tint },
	-- where `color` paints the ball + fallback burst and `tint` is a ramp applied to the authored
	-- proj/hit rigs. The rigs themselves still resolve through the skin overlay first, so a skin
	-- WITH art gets its own pack and simply returns no tint.
	local skinId = Karts.getSkin(ctx.casterKart, ctx.abilityId)
	local skin = if type(step.skin) == "function" then step.skin(skinId) else nil
	local color = (skin and skin.color) or step.color or Color3.fromRGB(255, 160, 40)
	local tint = skin and skin.tint

	local proj = Instance.new("Part")
	proj.Name = "KitProjectile"
	proj.Shape = if step.ball then Enum.PartType.Ball else Enum.PartType.Block
	proj.Size = step.size or Vector3.new(2, 2, 3)
	proj.Color = color
	proj.Material = Enum.Material.Neon
	proj.Anchored = true
	proj.CanCollide = false
	proj.CanQuery = false
	proj.CanTouch = false
	proj.CFrame = CFrame.lookAt(startPos, startPos + dir)
	proj.Parent = MatchScene.vfxFolderForOwner(ctx.ownerId)
	Threat.mark(proj, ctx.ownerId)

	-- Optional authored rig riding the projectile: its launch burst fires once at spawn and
	-- its trail rides the flight. Cloned from AbilityAssets/<id>/VFX/<projVfx>; the plain
	-- ball stays visible as the core. Absent projVfx = unchanged (plain ball only).
	local projRig: BasePart? = nil
	if step.projVfx then
		local tpl = Assets.get(ctx.abilityId, "VFX/" .. step.projVfx, skinId)
		if tpl and tint then Assets.recolourVFX(tpl, tint) end
		if tpl and tpl:IsA("BasePart") then
			projRig = VFX.spawnRig(tpl :: BasePart, proj.CFrame, proj)
			VFX.emitBurst(projRig)
			VFX.setTrails(projRig, true)
		end
	end

	flyProjectile(ctx, startPos, dir, function(cf: CFrame): boolean
		if not proj.Parent then return false end
		proj.CFrame = cf
		if projRig and projRig.Parent then projRig.CFrame = cf end
		return true
	end, function(pos: Vector3)
		if step.onHit then
			Traps.applyLocalAoE(ctx.ownerId, pos, step.blastRadius or 14, function(victimKart)
				local vbody = Karts.getBody(victimKart)
				if not vbody then return end
				local victim = { kart = victimKart, body = vbody, pos = Karts.getPos(victimKart) or vbody.Position, ownerId = victimKart:GetAttribute("OwnerUserId") }
				local c2 = { ownerId = ctx.ownerId, abilityId = ctx.abilityId, origin = pos, casterBody = casterBody }
				for _, e in (step.onHit or {}) do applyEffect(victim, e, c2) end
			end)
		end
		-- Impact: authored rig if given, else the default neon burst.
		local hitTpl = step.hitVfx and Assets.get(ctx.abilityId, "VFX/" .. step.hitVfx, skinId)
		if hitTpl and tint then Assets.recolourVFX(hitTpl, tint) end
		if hitTpl and hitTpl:IsA("BasePart") then
			VFX.playRig(hitTpl :: BasePart, CFrame.new(pos), MatchScene.vfxFolderForOwner(ctx.ownerId))
		else
			VfxKit.draw({ origin = pos, casterBody = casterBody },
				{ kind = "burst", at = "origin", color = color, to = step.blastRadius or 14, time = 0.4 }, {})
		end
		-- Detach the riding rig so its trail fades out instead of vanishing with the ball.
		if projRig then
			VFX.setTrails(projRig, false)
			projRig.Parent = MatchScene.vfxFolderForOwner(ctx.ownerId)
			Debris:AddItem(projRig, 2)
		end
		if proj.Parent then proj:Destroy() end
	end)
end, function(ctx)
	local step = ctx.step
	local from = Karts.getPos(ctx.casterKart)
	if not (from and step.onHit) then return end
	local startPos = from + Vector3.new(0, 2, 0)
	flyProjectile(ctx, startPos, projectileDir(ctx, startPos), nil, function(pos: Vector3)
		local c2 = { ownerId = ctx.ownerId, abilityId = ctx.abilityId, origin = pos, casterBody = ctx.casterBody }
		for _, opp in Karts.opponentsInRadius(pos, ctx.ownerId, step.blastRadius or 14) do
			if Karts.isBot(opp.ownerId) then
				for _, e in step.onHit do applyEffect(opp, e, c2) end
			end
		end
	end)
end)

-- step running + surface dispatch
function runSteps(steps: { any }, baseCtx: any, surface: string, botsOnly: boolean?)
	for _, step in steps do
		local spec = PRIM[step.prim]
		if not spec then
			warn(string.format("[Runtime] unknown primitive %q", tostring(step.prim)))
			continue
		end
		local stepSurface = step.on or spec.surface
		local run = spec.run
		if botsOnly or stepSurface ~= surface then
			if surface ~= "server" or stepSurface == "server" or not spec.bots or step.bots == false then continue end
			run = spec.bots
		end
		if type(step.when) == "function" and not step.when(baseCtx.act) then continue end
		local ctx = setmetatable({ step = step }, { __index = baseCtx })
		-- ARM AND WAIT (step.awaitTarget = seconds). A "nearest" cast resolves its victims once, at
		-- cast time -- so with the pack spread out, which in a real race is most of the time, the
		-- list comes back empty and the whole cast is spent on nothing (or refused outright, if the
		-- ability also sets requireTarget). This holds the step open instead: keep re-resolving until
		-- someone comes into range, then run against them. It is UFO's loiter, generalised -- that
		-- ability hand-rolled the same idea and is the reason it works at race spacing.
		-- Per STEP and per surface on purpose: the server slow and the client projectile each wait on
		-- their own machine and acquire from their own view, exactly as they already resolve.
		-- Only the WAITING case goes off-thread. A step that needs no wait runs synchronously, in
		-- order, exactly as before -- steps that feed each other (status then effect) depend on it.
		local function acquireThenRun(run: () -> ())
			local hold = tonumber(step.awaitTarget)
			if not hold or hold <= 0 or #ctx.victims > 0 or type(baseCtx.reacquire) ~= "function" then
				run()
				return
			end
			task.spawn(function()
				local deadline = os.clock() + hold
				while os.clock() < deadline do
					task.wait(AWAIT_POLL)
					local found = baseCtx.reacquire()
					if #found > 0 then
						ctx.victims = found
						run()
						return
					end
				end
				-- Nobody ever came: the step simply doesn't fire. The caster still paid the cooldown,
				-- same as UFO's saucer climbing back out empty-handed.
			end)
		end
		local function runOne()
			local ok, err = pcall(run, ctx)
			if not ok then warn(string.format("[Runtime] primitive %q errored: %s", tostring(step.prim), tostring(err))) end
		end
		-- Optional wind-up: a step.delay defers this step on its own surface (server or
		-- client), so a cast can telegraph — e.g. throw the ball when the arm reaches release.
		-- May be a FUNCTION of ctx, same as step.when: the windup covers the caster's arm clip, and
		-- a kart with no clip for its grip style has nothing to cover, so it fires on the spot.
		-- Anything non-numeric (including a function that throws) falls through to no delay.
		local raw = step.delay
		if type(raw) == "function" then
			local ok, v = pcall(raw, ctx)
			raw = if ok then v else nil
		end
		local d = tonumber(raw)
		if d and d > 0 then
			task.delay(d, function()
				acquireThenRun(runOne)
			end)
		else
			acquireThenRun(runOne)
		end
	end
end

local function mirrorsBots(step: any): boolean
	local p = PRIM[step.prim]
	if not (p and p.bots) or step.bots == false or (step.on or p.surface) == "server" then return false end
	if step.prim ~= "sequence" then return true end
	for _, s in (step.steps or {}) do
		if mirrorsBots(s) then return true end
	end
	for _, beat in (step.beats or {}) do
		for _, s in (beat.steps or {}) do
			if mirrorsBots(s) then return true end
		end
	end
	return false
end

local function selectSteps(spec: any, act: any): { any }
	if spec.Variants then
		for _, variant in spec.Variants do
			local ok, hit = pcall(variant.match, act)
			if ok and hit then return variant.steps or variant.Steps or {} end
		end
	end
	return spec.Steps or {}
end

local function comboRuns(spec: any, baseCtx: any): { any }
	local out = {}
	if not spec.Combos then return out end
	local casterKart = baseCtx.casterKart
	for _, combo in spec.Combos do
		local needs = combo.needs or {}
		local matchVictims: { any }? = nil
		if needs.victimStatus then
			local filtered = {}
			for _, v in baseCtx.victims do
				if v.kart and Status.active(v.kart, needs.victimStatus) then table.insert(filtered, v) end
			end
			if #filtered > 0 then matchVictims = filtered end
		elseif needs.selfStatus then
			if Status.active(casterKart, needs.selfStatus) then matchVictims = baseCtx.victims end
		elseif needs.modifier then
			if Status.active(casterKart, "Modifier_" .. needs.modifier) then matchVictims = baseCtx.victims end
		end
		if matchVictims then
			table.insert(out, { combo = combo, steps = combo.steps or combo.Steps or {}, victims = matchVictims })
		end
	end
	return out
end

function Runtime.compile(spec: any): any
	local shape = spec.Shape or "self"
	local range = spec.Range or 40

	local ability: any = {
		Id = spec.Id, Name = spec.Name, Icon = spec.Icon, Image = spec.Image,
		Description = spec.Description, Cooldown = spec.Cooldown, Shape = shape,
		-- Kept on the compiled table because a caster that is not a player has to read it: a bot picks
		-- its victim itself and force-casts, which skips CanActivate and with it the range check.
		Range = range,
	}
	if spec.ActiveSeconds ~= nil then ability.ActiveSeconds = spec.ActiveSeconds end
	if spec.ReportsFinish ~= nil then ability.ReportsFinish = spec.ReportsFinish end
	if spec.ActiveShare ~= nil then ability.ActiveShare = spec.ActiveShare end
	if spec.AdminOnly ~= nil then ability.AdminOnly = spec.AdminOnly end
	if spec.Disabled ~= nil then ability.Disabled = spec.Disabled end
	-- Preserve an ability's public `Config` table; compile would otherwise drop it.
	if spec.Config ~= nil then ability.Config = spec.Config end
	-- { Duration, RequiresDrift? }: the battering-ram window this ability earns. SERVER-owned -- the
	-- server stamps RamUntil on the kart at cast, and victims read that, because a client-declared
	-- "I am ramming" bool could simply be pinned true. See docs/anticheat.md.
	if spec.RamWindow ~= nil then ability.RamWindow = spec.RamWindow end
	-- Preserve a co-located Garage PREVIEW fn (kart, kit, ctx) -> (); client-only, run by AbilityPreviews.
	if spec.Preview ~= nil then ability.Preview = spec.Preview end
	-- Optional companion: PreviewInfo(skinId) -> { dur, hold, yaw, frame, beats }, letting an ability
	-- DERIVE its clip length + framing from its own choreography instead of AbilityPreviews holding a
	-- hand-synced second copy. Absent = that ability keeps using the central tables.
	if spec.PreviewInfo ~= nil then ability.PreviewInfo = spec.PreviewInfo end
	-- Optional: { asset, mount, lift, ahead } for the prop this ability WEARS on the podium kart at
	-- rest, so the garage shows the gear before anything is played. See AbilityPreviews.showpiece.
	if spec.ShowPiece ~= nil then ability.ShowPiece = spec.ShowPiece end

	local function buildCtx(ownerId: number, ctxIn: any, surface: string, kartModel: Model?): any
		local act = (ctxIn and ctxIn.act) or {}
		local casterKart = kartModel or Karts.findByOwner(ownerId)
		local casterBody = Karts.getBody(casterKart)
		-- Rewind the whole resolution -- caster and victims alike -- to the instant the caster aimed,
		-- so range and origin are measured against ONE consistent world rather than a caster from now
		-- and victims from then. Server only: the client is already rendering that instant, and
		-- withRewind is inert there (no provider injected). See AbilityService's clampAimTime.
		local aimTime = if IS_SERVER then tonumber(act.aimTime) else nil
		return Karts.withRewind(aimTime, function()
			return {
				ownerId = ownerId, abilityId = spec.Id, act = act,
				forced = ctxIn and ctxIn.forcedVictimId,
				casterKart = casterKart, casterBody = casterBody,
				casterPos = Karts.getPos(casterKart),
				origin = Karts.resolveOrigin(ownerId, ctxIn),
				victims = resolveVictims(ownerId, ctxIn, shape, range),
				-- Re-run the same resolution LATER, for steps that arm and wait (step.awaitTarget).
				-- Deliberately not rewound: a wait is about the world as it becomes, not as it was
				-- when the caster aimed.
				reacquire = function()
					return resolveVictims(ownerId, ctxIn, shape, range)
				end,
				scope = if surface == "client" then Scope.new() else nil,
			}
		end)
	end

	local function dispatch(ownerId: number, ctxIn: any, surface: string, kartModel: Model?)
		local c = buildCtx(ownerId, ctxIn, surface, kartModel)
		runSteps(selectSteps(spec, c.act), c, surface)
		for _, run in comboRuns(spec, c) do
			local cc = setmetatable({ victims = run.victims }, { __index = c })
			runSteps(run.steps, cc, surface)
			if run.combo.consume and surface == "server" and IS_SERVER then
				local needs = run.combo.needs or {}
				local id = needs.victimStatus or needs.selfStatus
				if id then for _, v in run.victims do if v.kart then Status.clear(v.kart, id) end end end
				if needs.modifier then Status.clear(c.casterKart, "Modifier_" .. needs.modifier) end
			end
		end
		if surface == "client" and c.scope then c.scope:CleanAfter(spec.vfxLifetime or 6) end
	end

	if spec.requireTarget or spec.CanActivate then
		ability.CanActivate = function(ownerId: number): (boolean, string?)
			if spec.requireTarget and (shape == "nearest" or shape == "aoe") then
				if #resolveVictims(ownerId, nil, shape, range) == 0 then return false, "no-target" end
			end
			if spec.CanActivate then return spec.CanActivate(ownerId) end
			return true
		end
	end

	local function hasSurface(surface: string): boolean
		local function scan(steps)
			for _, step in (steps or {}) do
				if (step.on or (PRIM[step.prim] and PRIM[step.prim].surface)) == surface then return true end
				if surface == "server" and mirrorsBots(step) then return true end
			end
			return false
		end
		if scan(spec.Steps) then return true end
		if spec.Variants then for _, v in spec.Variants do if scan(v.steps or v.Steps) then return true end end end
		if spec.Combos then for _, c in spec.Combos do if scan(c.steps or c.Steps) then return true end end end
		return false
	end

	if hasSurface("server") or spec.OnServerActivated then
		ability.OnServerActivated = function(ownerId: number, ctxIn: any)
			dispatch(ownerId, ctxIn, "server", nil)
			if spec.OnServerActivated then pcall(spec.OnServerActivated, ownerId, ctxIn) end
		end
	end
	if hasSurface("client") or spec.OnActivated then
		ability.OnActivated = function(ownerId: number, abilityId: string, kartModel: Model?, ctxIn: any)
			dispatch(ownerId, ctxIn, "client", kartModel)
			if spec.OnActivated then pcall(spec.OnActivated, ownerId, abilityId, kartModel, ctxIn) end
		end
	end
	if hasSurface("driver") or spec.Apply then
		ability.Apply = function(state: any, act: any)
			local c = { ownerId = Players.LocalPlayer and Players.LocalPlayer.UserId or 0, act = act or {}, state = state }
			for _, step in selectSteps(spec, act or {}) do
				local p = PRIM[step.prim]
				if p and (step.on or p.surface) == "driver" then
					pcall(p.run, setmetatable({ step = step }, { __index = c }))
				end
			end
			if spec.Apply then pcall(spec.Apply, state, act) end
		end
	end

	return ability
end

-- Wire the kart effect layer onto this engine. No require cycle — KartEffects requires
-- Effects, not Runtime; we hand it the Runtime table.
local ok, kartEffects = pcall(function()
	return require(script.Parent:WaitForChild("KartEffects"))
end)
if ok and type(kartEffects) == "table" and type(kartEffects.registerRuntime) == "function" then
	kartEffects.registerRuntime(Runtime)
end

return Runtime
