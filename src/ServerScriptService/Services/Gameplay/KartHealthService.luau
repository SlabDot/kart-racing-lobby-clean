--!strict
--@title: KartHealthService
--[[@description:
	Server-owned kart HP. Collisions are found here from KartRegistry state, never taken from a client (a
	driver resolves its own bumps, so a modded client could refuse every one); abilities hit through
	KartDamage. Switch + tuning in KartHealthConfig, /kh drives it by hand.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local ServerScriptService = game:GetService("ServerScriptService")

local Config = require(ReplicatedStorage.Config.KartHealthConfig)
local TutorialConfig = require(ReplicatedStorage.Config.TutorialConfig)
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local Karts = require(ReplicatedStorage.Scripts.Abilities.Util.Karts)
local Effects = require(ReplicatedStorage.Scripts.Abilities.Util.Effects)
local KartDamage = require(ReplicatedStorage.Scripts.Abilities.Util.KartDamage)
local RoadPath = require(ReplicatedStorage.Scripts.RoadPath)
local WallClassify = require(ReplicatedStorage.Scripts.Kart.Sim.Wall.WallClassify)
local Network = require(ReplicatedStorage.Scripts.Network)
local RateLimit = require(ReplicatedStorage.Scripts.RateLimit)
local ActionFeed = require(ReplicatedStorage.Scripts.ActionFeed)
local KartRegistry = require(ServerScriptService.Services.KartService.Registry)
-- By path: KartService is a folder, and Import indexes by module name.
local KartService = require(ServerScriptService.Services.KartService.Main)
local Import = require(script:FindFirstAncestor("Services").Import)
local MatchManager = Import("MatchManager")
local BotDriver = Import("BotDriver")

local KartHealthService = {}

-- Wide enough for a victim rewound CONTACT_REWIND_MAX behind at top speed.
local BROAD_STUDS = 60
-- The hitbox is KartHitboxScale of the bodywork, so this slop still sits inside what both clients draw touching.
local CONTACT_SLOP = 0.75
-- A human's pose is one network trip old; carry it forward, capped so a lagging client can't ram from nowhere.
local MAX_LEAD_SECONDS = 0.1
local MAX_POSE_AGE = 0.5
-- The most a client's claimed render delay may rewind a victim (RemoteKartNet draws 50-350 ms back).
local CONTACT_REWIND_MAX = 0.35
local VIEW_DELAY_RATE = 4
local viewDelays: { [number]: number } = {}
local LAYER_RECHECK_SECONDS = 5
-- A "not live yet" answer is re-read fast: cached for 5s it left the start of round 1 with no damage at all.
local NOT_LIVE_RECHECK_SECONDS = 0.5
local RESPAWN_FLOOR_SECONDS = 0.6
-- Lane offsets tried, in units of WreckRespawnClearStuds, when a wreck respawn point is taken.
local LANE_STEPS = { 0, 1, -1, 2, -2 }
-- A banked road puts the side offset below the line's height; this much lift keeps it above the surface.
local WRECK_RISE_MAX = 3

local tracked: { [Model]: true } = {}
local hp: { [Model]: number } = {}
local lastHitAt: { [Model]: number } = {}
local wrecked: { [Model]: true } = {}
local rollingUntil: { [Model]: number } = {}
-- One contact EPISODE per pair: an overlap fires once, and the pair re-arms only after it has been apart.
type Episode = { touching: boolean, fired: boolean, approach: number, apartSince: number?, seenAt: number, firedAt: number? }
local episodes: { [Model]: { [Model]: Episode } } = {}
local positions: { [Model]: Vector3 } = {}
local buckets: { [string]: { Model } } = {}
local layerAllowed: { [string]: boolean } = {}
local layerCheckedAt: { [string]: number } = {}
local heartbeat: RBXScriptConnection? = nil
local parkConns: { [Model]: RBXScriptConnection } = {}
local lastFeedbackAt: { [Model]: number } = {}
-- Wall crashes are read off each kart's own state stream: the last sample's flat velocity, and when a crash last hurt.
type CrashSample = { at: number, pos: Vector3, vx: number, vz: number, hurtAt: number }
local crashSamples: { [Model]: CrashSample } = {}
local contactAt: { [Model]: number } = {}
-- The last kart to hit each kart, and when: a wreck inside WreckCreditSeconds is that kart's on the feed.
local lastHitterId: { [Model]: number } = {}
local lastHitterAt: { [Model]: number } = {}
-- The kart sim's own wall set: its casts run on the Probes group and ignore CanCollide (invisible Barriers count).
local crashCast = RaycastParams.new()
crashCast.FilterType = Enum.RaycastFilterType.Exclude
crashCast.CollisionGroup = "Probes"
local CRASH_MAX_SAMPLE_GAP = 0.3
-- Velocity change (share of CrashMinSpeed) before a wall is even looked for: braking never gets there.
local CRASH_DV_SHARE = 0.5
local CRASH_CONTACT_GRACE = 0.5
local CRASH_REACH_PAD = 4
local CRASH_TELEPORT_SLACK = 12
-- Anything that yanks velocity on its own: a stop under one of these is the effect, not a wall.
local CRASH_EFFECT_ATTRS = { "Effect_Stun_Until", "Effect_Fling_Until", "Effect_Spin_Until", "Effect_Freeze_Until",
	"Effect_Knockback_Until", "Effect_Pull_Until", "Effect_Daze_Until", "Effect_Shove_Until", "Effect_Tumble_Until",
	"Effect_Launch_Until" }
local rng = Random.new()

local function raceLayer(layer: string, clock: number): boolean
	if not MatchLayer.isMatch(layer) then
		return (layer == MatchLayer.TRAINING and Config.InTraining) or workspace:GetAttribute(Config.AnywhereAttr) == true
	end
	local checked = layerCheckedAt[layer]
	if checked and clock - checked < (if layerAllowed[layer] then LAYER_RECHECK_SECONDS else NOT_LIVE_RECHECK_SECONDS) then
		return layerAllowed[layer]
	end
	layerCheckedAt[layer] = clock
	local allowed = false
	if MatchManager:IsLive(layer) then
		for _, match in MatchManager:All() do
			if match.id == layer then
				allowed = Config.InTutorial or match.modeId ~= TutorialConfig.ModeId
				break
			end
		end
	end
	layerAllowed[layer] = allowed
	return allowed
end

local function setHP(model: Model, value: number)
	hp[model] = value
	local shown = math.ceil(value)
	if model:GetAttribute(Config.HPAttr) ~= shown then
		model:SetAttribute(Config.HPAttr, shown)
	end
end

local function setActive(model: Model, on: boolean)
	local want = if on then true else nil
	if model:GetAttribute(Config.ActiveAttr) ~= want then
		model:SetAttribute(Config.ActiveAttr, want)
	end
end

local function randomFlat(): Vector3
	local angle = rng:NextNumber(0, 2 * math.pi)
	return Vector3.new(math.cos(angle), 0, math.sin(angle))
end

local function flatVelocity(state: any): (number, number)
	local a = state.velDirAngle or state.yaw or 0
	local v = state.velocity or 0
	return -math.cos(a) * v, math.sin(a) * v
end

local function extent(state: any, stats: any, nx: number, nz: number, yawAt: number?): number
	local yaw = yawAt or state.yaw or 0
	local fx, fz = -math.cos(yaw), math.sin(yaw)
	local scale = if typeof(state.hitboxScale) == "number" then state.hitboxScale else 1
	local along = math.abs(nx * fx + nz * fz)
	local across = math.abs(nx * fz - nz * fx)
	return (along * stats.KartHalfLength + across * stats.KartHalfWidth) * scale * (stats.KartHitboxScale or 1)
end

local function roadAnchor(model: Model): (any, number?)
	local inst = KartRegistry.instByModel(model)
	local uid = inst and inst.ownerUserId
	if typeof(uid) ~= "number" then
		return nil, nil
	end
	if uid < 0 then
		return BotDriver.roadAnchor(uid)
	end
	local player = Players:GetPlayerByUserId(uid)
	if not player then
		return nil, nil
	end
	return KartService:RoadAnchor(player)
end

local function laneTaken(model: Model, layer: string, p: Vector3, clear: number): boolean
	for other, inst in KartRegistry.all() do
		local pos = inst.state and inst.state.position
		if other ~= model and pos and MatchLayer.kartLayer(other) == layer then
			local dx, dz = pos.X - p.X, pos.Z - p.Z
			if dx * dx + dz * dz < clear * clear then
				return true
			end
		end
	end
	return false
end

-- Nil when `origin` is off the road: the caller falls back to a place it already knows is safe.
local function roadSpawn(model: Model, path: any, idx: number?, origin: Vector3?, back: number): CFrame?
	if not (path and idx and origin) then
		return nil
	end
	local centre, heading, lateral, offLine, lineY = RoadPath.restPoint(path, origin, idx, back)
	if not centre or offLine > Config.WreckRespawnRoadStuds or origin.Y < lineY - Config.WreckRespawnDropStuds then
		return nil
	end
	local side = Vector3.new(-heading.Z, 0, heading.X)
	local maxLat, clear = Config.WreckRespawnLateralMax, Config.WreckRespawnClearStuds
	local layer = MatchLayer.kartLayer(model)
	local keep = math.clamp(lateral, -maxLat, maxLat)
	local pick = keep
	for _, step in LANE_STEPS do
		local lat = math.clamp(keep + step * clear, -maxLat, maxLat)
		if not laneTaken(model, layer, centre + side * lat, clear) then
			pick = lat
			break
		end
	end
	local rise = math.clamp(origin.Y - lineY, 0, WRECK_RISE_MAX)
	return CFrame.new(centre + side * pick + Vector3.new(0, rise, 0))
		* CFrame.fromOrientation(0, math.atan2(heading.Z, -heading.X), 0)
end

local function respawn(model: Model, target: CFrame?)
	local inst = KartRegistry.instByModel(model)
	local uid = inst and inst.ownerUserId
	-- The lobby has no racing line to put a kart back on; it just gets its HP back where it stands.
	if typeof(uid) ~= "number" or not MatchLayer.hasOwnWorld(MatchLayer.kartLayer(model)) then
		return
	end
	if uid < 0 then
		BotDriver.respawn(uid, Config.RespawnSpeed, target)
	else
		local player = Players:GetPlayerByUserId(uid)
		if player then
			KartService:RespawnAfterWreck(player, Config.RespawnSpeed, target)
		end
	end
end

local function wreck(model: Model, _away: Vector3)
	-- Before the fling: afterwards the kart and its anchor are wherever it was thrown.
	local origin = KartRegistry.positionByModel(model)
	local path, idx = roadAnchor(model)
	local inst = KartRegistry.instByModel(model)
	local speed = math.max((if inst and inst.state then inst.state.velocity or 0 else 0) * Config.WreckLaunchScale, Config.WreckMinSpeed)
	wrecked[model] = true
	local victimId = if inst then inst.ownerUserId else model:GetAttribute("OwnerUserId")
	local creditedAt = lastHitterAt[model]
	ActionFeed.reportWreck(victimId,
		if creditedAt and os.clock() - creditedAt <= Config.WreckCreditSeconds then lastHitterId[model] else nil)
	local serverNow = workspace:GetServerTimeNow()
	model:SetAttribute(Config.WreckSpeedAttr, speed)
	model:SetAttribute(Config.WreckRespawnAttr, nil)
	model:SetAttribute(Config.WreckedAttr, serverNow)
	model:SetAttribute(Config.NoContactAttr, serverNow + Config.RespawnDelay)
	-- Its own sim carries it on down the road through the tumble, so walls hold it and every viewer agrees.
	Effects.daze(model, Config.WreckBlastSeconds, Config.WreckKeepSpeed, speed)
	Effects.speedFloor(model, speed * Config.WreckKeepSpeed, Config.WreckBlastSeconds)
	local target: CFrame? = nil
	task.delay(Config.WreckBlastSeconds, function()
		if not wrecked[model] then
			return
		end
		-- Stops dead where it blew apart; ends before the respawn, or its velocity halving eats the launch speed.
		Effects.stun(model, Config.RespawnDelay * 0.9 - Config.WreckBlastSeconds)
		if model:GetAttribute("Parked") == true then
			return
		end
		-- Where the tumble carried it, not back where it blew: it already lost RespawnDelay, so this buys nothing.
		local endPos = KartRegistry.positionByModel(model)
		-- The road anchor lags a tumbling kart, so walk the path forward from where it died to where it stopped.
		local endIdx = if path and idx and endPos and origin
			then RoadPath.advance(path, endPos, idx, math.ceil((endPos - origin).Magnitude / RoadPath.meanSpacing(path)) + 3)
			else nil
		local back = Config.WreckRespawnBackStuds
		target = if endPos then roadSpawn(model, path, endIdx, endPos, back) else nil
		if not target and endIdx and endIdx ~= idx then
			-- Stopped off the road: the racing line level with it, still ahead of where it died.
			target = roadSpawn(model, path, endIdx, path.positions[endIdx], back)
		end
		if not target then
			target = roadSpawn(model, path, idx, origin, back)
		end
		-- Stamped now so every client can drive the delivery kart in onto exactly where the respawn lands.
		model:SetAttribute(Config.WreckRespawnAttr, target)
	end)
	task.delay(Config.RespawnDelay, function()
		if not tracked[model] then
			return
		end
		local parked = model:GetAttribute("Parked") == true
		if not parked then
			respawn(model, target)
		end
		model:SetAttribute(Config.RespawnedAttr, workspace:GetServerTimeNow())
		setHP(model, Config.MaxHP)
		lastHitAt[model] = nil
		lastHitterId[model], lastHitterAt[model] = nil, nil
		wrecked[model] = nil
		Effects.grantImmunity(model, Config.ImmunitySeconds)
		-- A kart regridded meanwhile (the round break is as long as RespawnDelay) would be driven off its pad.
		if not parked then
			Effects.speedFloor(model, Config.RespawnSpeed, RESPAWN_FLOOR_SECONDS)
		end
	end)
end

-- The kart stays where the sim has it: every viewer tumbles the drawn kart in place, and it only coasts.
local function roll(model: Model, away: Vector3, index: number?)
	if (rollingUntil[model] or 0) > os.clock() or wrecked[model] then
		return
	end
	-- Every caller rolls after the hit's damage, so this HP is what the kart is left with.
	local pick = if index then math.clamp(index, 1, #Config.RollVariants)
		elseif (hp[model] or Config.MaxHP) < Config.ExplosiveRollBelow then Config.ExplosiveRollVariant
		else Config.randomRollVariant(rng)
	local variant = Config.rollVariant(pick)
	local inst = KartRegistry.instByModel(model)
	local state = inst and inst.state
	local yaw = if state then state.yaw or 0 else 0
	local speed = if state then math.max(state.velocity or 0, 0) else 0
	local hold = variant.seconds
	local token = os.clock() + hold
	rollingUntil[model] = token
	local serverNow = workspace:GetServerTimeNow()
	model:SetAttribute(Config.NoContactAttr, serverNow + hold)
	model:SetAttribute(Config.RollEndsAttr, serverNow + hold)
	model:SetAttribute(Config.RollVariantAttr, pick)
	model:SetAttribute(Config.RollSpeedAttr, speed)
	model:SetAttribute(Config.RollSideAttr, Config.rollSide(yaw, away))
	model:SetAttribute(Config.RollAttr, serverNow)
	Effects.daze(model, hold, Config.RollKeepSpeed, speed)
	task.delay(hold, function()
		if tracked[model] ~= nil and rollingUntil[model] == token and not wrecked[model]
			and model:GetAttribute("Parked") ~= true then
			Effects.grantImmunity(model, Config.RollShieldSeconds)
		end
	end)
end

local function damage(model: Model, amount: number, away: Vector3, attackerVel: Vector3?, noRoll: boolean?)
	if amount <= 0 or wrecked[model] then
		return
	end
	lastHitAt[model] = os.clock()
	model:SetAttribute(Config.HitDirAttr, away)
	model:SetAttribute(Config.HitAmountAttr, amount)
	model:SetAttribute(Config.HitAttr, workspace:GetServerTimeNow())
	local left = (hp[model] or Config.MaxHP) - amount
	if left <= 0 then
		setHP(model, 0)
		wreck(model, away)
	else
		setHP(model, left)
		if amount >= Config.RollDamage and not noRoll then
			roll(model, away)
		end
	end
end

local function regen(model: Model, clock: number, dt: number)
	local cur = hp[model]
	if not cur or cur >= Config.MaxHP or wrecked[model] then
		return
	end
	local hit = lastHitAt[model]
	if hit and clock - hit < Config.RegenDelay then
		return
	end
	setHP(model, math.min(Config.MaxHP, cur + Config.RegenPerSecond * dt))
end

local function contactable(model: Model, now: number): boolean
	if wrecked[model] or (rollingUntil[model] or 0) > os.clock() or model:GetAttribute("Parked") == true
		or Karts.isImmune(model) or model:GetAttribute("Ghosted") == true then
		return false
	end
	local ghost = model:GetAttribute("Effect_NoCollide_Until")
	return not (typeof(ghost) == "number" and now <= ghost)
end

-- 0..1: how hard, how side-on to this kart, and how much of the closing the OTHER kart drove in with.
local function tiltAmount(state: any, nx: number, nz: number, closing: number, drove: number): number
	local yaw = state.yaw or 0
	local lateral = math.abs(nx * math.sin(yaw) + nz * math.cos(yaw))
	local strength = math.clamp((closing - Config.TiltMinClosing) / (Config.TiltFullClosing - Config.TiltMinClosing), 0, 1)
	return (0.35 + 0.65 * strength) * lateral * math.clamp(drove / closing, 0, 1)
end

local function tilt(model: Model, dir: Vector3, amount: number)
	if amount < Config.TiltMinAmount then
		return
	end
	model:SetAttribute(Config.TiltDirAttr, dir)
	model:SetAttribute(Config.TiltAmountAttr, math.min(amount, 1))
	model:SetAttribute(Config.TiltAttr, workspace:GetServerTimeNow())
end

-- Only the flank component of the normal: a rear ram shoving the victim down the road would be free speed.
local function knock(model: Model, state: any, nx: number, nz: number, impact: number, drove: number, scale: number)
	local yaw = state.yaw or 0
	local fx, fz = -math.cos(yaw), math.sin(yaw)
	local along = nx * fx + nz * fz
	local lx, lz = nx - fx * along, nz - fz * along
	local lateral = math.sqrt(lx * lx + lz * lz)
	if lateral < 1e-3 or impact <= 0 then
		return
	end
	local studs = Config.knockStuds(impact, lateral * math.clamp(drove / impact, 0, 1)) * scale
	if studs >= Config.KnockMinStuds then
		Effects.shove(model, Vector3.new(lx / lateral * studs, 0, lz / lateral * studs), Config.KnockSeconds)
	end
end

-- Rolls come from the impact itself: a racing shunt never deals the RollDamage HP a damage roll needs.
local function impactRoll(victim: Model, state: any, nx: number, nz: number, impact: number, drove: number, attackerVel: Vector3)
	local yaw = state.yaw or 0
	local side = math.abs(nx * math.sin(yaw) + nz * math.cos(yaw))
	if Config.rollsOnImpact(attackerVel.Magnitude, math.min(drove, impact), side) then
		roll(victim, Vector3.new(nx, 0, nz))
	end
end

local function notifyAttacker(hitter: Model, kind: string, amount: number, clock: number)
	local uid = hitter:GetAttribute("OwnerUserId")
	local player = if typeof(uid) == "number" and uid >= 0 then Players:GetPlayerByUserId(uid) else nil
	if not player then
		return
	end
	-- Only plain hits are throttled: a roll or knockout always gets its moment.
	if kind == "hit" and clock - (lastFeedbackAt[hitter] or -math.huge) < Config.HitFeedbackGapSeconds then
		return
	end
	lastFeedbackAt[hitter] = clock
	Network:FireClient(Config.HitFeedbackRemote, player, kind, math.round(amount))
end

local function episodeOf(a: Model, b: Model, clock: number): Episode
	local fromA = episodes[a]
	if not fromA then
		fromA = {}
		episodes[a] = fromA
	end
	local ep = fromA[b]
	if not ep then
		ep = { touching = false, fired = false, approach = 0, apartSince = nil, seenAt = clock }
		fromA[b] = ep
		local fromB = episodes[b]
		if not fromB then
			fromB = {}
			episodes[b] = fromB
		end
		fromB[a] = ep
	end
	return ep
end

local function rearm(ep: Episode)
	ep.touching, ep.fired, ep.approach, ep.apartSince = false, false, 0, nil
end

local function release(ep: Episode, clock: number)
	if not ep.touching then
		return
	end
	local since = ep.apartSince
	if not since then
		ep.apartSince = clock
	elseif clock - since >= Config.PairReleaseSeconds then
		rearm(ep)
	end
end

local function rewindOn(): boolean
	return workspace:GetAttribute("Kart_ContactRewind") ~= false
end

-- Hull separation (negative = overlapping) and the a->b normal; yaw nil means the live state's.
local function hullGap(sa: any, statsA: any, pa: Vector3, yawA: number?, sb: any, statsB: any, pb: Vector3, yawB: number?): (number, number, number)
	local dx, dz = pb.X - pa.X, pb.Z - pa.Z
	local dist = math.sqrt(dx * dx + dz * dz)
	if dist < 1e-3 then
		return math.huge, 0, 0
	end
	local nx, nz = dx / dist, dz / dist
	return dist - (extent(sa, statsA, nx, nz, yawA) + extent(sb, statsB, nx, nz, yawB)), nx, nz
end

local function resolvePair(a: Model, b: Model, clock: number, now: number)
	local instA, instB = KartRegistry.instByModel(a), KartRegistry.instByModel(b)
	if not instA or not instB then
		return
	end
	local fromA = episodes[a]
	local ep: Episode? = fromA and fromA[b]
	-- A pair that went unseen (hidden, parked, out of reach) cannot still be touching.
	if ep and clock - ep.seenAt > Config.PairReleaseSeconds then
		rearm(ep)
	end
	local pa, pb = positions[a], positions[b]
	local dx, dz = pb.X - pa.X, pb.Z - pa.Z
	local distSq = dx * dx + dz * dz
	if distSq < 1e-6 or distSq > BROAD_STUDS * BROAD_STUDS then
		return
	end
	local sa, sb = instA.state, instB.state
	local statsA, statsB = instA.stats, instB.stats
	local gap, nx, nz = hullGap(sa, statsA, pa, nil, sb, statsB, pb, nil)
	-- Each driver sees the other kart in the past: a hit also counts where that driver's screen drew it.
	if rewindOn() then
		local delayA = viewDelays[instA.ownerUserId or 0]
		if delayA then
			local rb, ryb = KartRegistry.poseAt(b, now - delayA)
			if rb then
				local g, x, z = hullGap(sa, statsA, pa, nil, sb, statsB, rb, ryb)
				if g < gap then
					gap, nx, nz = g, x, z
				end
			end
		end
		local delayB = viewDelays[instB.ownerUserId or 0]
		if delayB then
			local ra, rya = KartRegistry.poseAt(a, now - delayB)
			if ra then
				local g, x, z = hullGap(sa, statsA, ra, rya, sb, statsB, pb, nil)
				if g < gap then
					gap, nx, nz = g, x, z
				end
			end
		end
	end
	if gap == math.huge then
		return
	end
	local vGap = math.abs((pb.Y + statsB.KartCenter.Y) - (pa.Y + statsA.KartCenter.Y))
	local level = vGap <= (statsA.KartHalfHeight + statsB.KartHalfHeight) * (statsA.KartHitboxScale or 1)

	local avx, avz = flatVelocity(sa)
	local bvx, bvz = flatVelocity(sb)
	local pushA = avx * nx + avz * nz
	local pushB = -(bvx * nx + bvz * nz)
	local closing = pushA + pushB

	if not (level and gap <= CONTACT_SLOP) then
		if level and gap <= Config.PairApproachStuds then
			ep = ep or episodeOf(a, b, clock)
		end
		if ep then
			ep.seenAt = clock
			if not ep.touching then
				ep.approach = closing
			elseif gap > Config.PairReleaseMargin or not level then
				release(ep, clock)
			else
				ep.apartSince = nil
			end
		end
		return
	end

	local live = ep or episodeOf(a, b, clock)
	live.seenAt = clock
	live.apartSince = nil
	live.touching = true
	contactAt[a], contactAt[b] = clock, clock
	if live.fired then
		return
	end
	live.fired = true
	if Karts.areAllies(a, b) then
		return
	end
	if typeof(instA.ownerUserId) == "number" and typeof(instB.ownerUserId) == "number" then
		lastHitterId[a], lastHitterAt[a] = instB.ownerUserId, clock
		lastHitterId[b], lastHitterAt[b] = instA.ownerUserId, clock
	end
	-- Judged on the approach, never on the push of two karts already stuck together: that re-fired every tick.
	local impact = math.max(closing, live.approach)
	live.approach = 0
	if impact >= Config.TiltMinClosing then
		-- n points from a to b: b is shoved along +n by what a drove in with, a along -n by b.
		tilt(b, Vector3.new(nx, 0, nz), tiltAmount(sb, nx, nz, impact, pushA))
		tilt(a, Vector3.new(-nx, 0, -nz), tiltAmount(sa, nx, nz, impact, pushB))
	end
	local velA, velB = Vector3.new(avx, 0, avz), Vector3.new(bvx, 0, bvz)
	local aIsHitter = pushA >= pushB
	local hitterSpeed = if aIsHitter then math.sqrt(avx * avx + avz * avz) else math.sqrt(bvx * bvx + bvz * bvz)
	local total = Config.damageFor(impact, hitterSpeed)
	if live.firedAt and clock - live.firedAt < Config.RehitFloorSeconds then
		total = math.max(0, total - Config.HitFloorDamage)
	end
	live.firedAt = clock
	if impact >= Config.TiltMinClosing then
		knock(b, sb, nx, nz, impact, pushA, if aIsHitter then 1 else Config.HitterKnockShare)
		knock(a, sa, -nx, -nz, impact, pushB, if aIsHitter then Config.HitterKnockShare else 1)
	end
	local hitter, victim = if aIsHitter then a else b, if aIsHitter then b else a
	local victimWasWrecked, victimRoll = wrecked[victim], rollingUntil[victim]
	local dealt = if total > 0 then Config.damageTaken(victim, total) else 0
	-- Damage first: the roll reads the HP a kart is left with to pick the explosive variant.
	if total > 0 then
		local hitterDamage = total * Config.HitterShare
		damage(a, Config.damageTaken(a, if aIsHitter then hitterDamage else total), Vector3.new(-nx, 0, -nz), velB)
		damage(b, Config.damageTaken(b, if aIsHitter then total else hitterDamage), Vector3.new(nx, 0, nz), velA)
	end
	impactRoll(b, sb, nx, nz, impact, pushA, velA)
	impactRoll(a, sa, -nx, -nz, impact, pushB, velB)
	local kind = if wrecked[victim] and not victimWasWrecked then "wreck"
		elseif rollingUntil[victim] ~= victimRoll then "roll"
		elseif dealt >= 1 then "hit"
		else nil
	if kind then
		notifyAttacker(hitter, kind, dealt, clock)
	end
end

local function crashEffectActive(model: Model, now: number): boolean
	for _, attr in CRASH_EFFECT_ATTRS do
		local untilAt = model:GetAttribute(attr)
		if typeof(untilAt) == "number" and now <= untilAt then
			return true
		end
	end
	return false
end

-- A flat wall face within reach along `dir`, never a kart or the ground.
local function wallAhead(origin: Vector3, dirX: number, dirZ: number, reach: number): Vector3?
	local len = math.sqrt(dirX * dirX + dirZ * dirZ)
	if len < 1e-3 then
		return nil
	end
	local hit = WallClassify.rayPastKarts(origin, Vector3.new(dirX / len * reach, 0, dirZ / len * reach), crashCast)
	if not hit or not WallClassify.isWall(hit.Normal, hit.Instance) or Karts.modelFromDescendant(hit.Instance) then
		return nil
	end
	local flat = Vector3.new(hit.Normal.X, 0, hit.Normal.Z)
	return if flat.Magnitude > 1e-3 then flat.Unit else nil
end

-- The server's own read of a wall crash: a velocity change a wall ahead explains, never a client's word.
local function checkCrash(model: Model, inst: any, now: number, clock: number)
	local state = inst.state
	local at = if (inst.ownerUserId or 0) >= 0 then KartRegistry.lastPoseAt(inst) else clock
	if not at then
		return
	end
	local vx, vz = flatVelocity(state)
	local pos = state.position
	local s = crashSamples[model]
	if not s then
		crashSamples[model] = { at = at, pos = pos, vx = vx, vz = vz, hurtAt = -math.huge }
		return
	end
	if at == s.at then
		return
	end
	local gap, pvx, pvz, ppos = at - s.at, s.vx, s.vz, s.pos
	s.at, s.pos, s.vx, s.vz = at, pos, vx, vz
	local prevSpeed = math.sqrt(pvx * pvx + pvz * pvz)
	if gap > CRASH_MAX_SAMPLE_GAP or prevSpeed < Config.CrashMinSpeed then
		return
	end
	local dvx, dvz = vx - pvx, vz - pvz
	if dvx * dvx + dvz * dvz < (Config.CrashMinSpeed * CRASH_DV_SHARE) ^ 2 then
		return
	end
	local mx, mz = pos.X - ppos.X, pos.Z - ppos.Z
	if clock - s.hurtAt < Config.CrashCooldown or clock - (contactAt[model] or -math.huge) < CRASH_CONTACT_GRACE
		or mx * mx + mz * mz > (prevSpeed * gap + CRASH_TELEPORT_SLACK) ^ 2
		or Config.recentlyKnocked(model, now) or crashEffectActive(model, now) then
		return
	end
	local stats = inst.stats
	local origin = Vector3.new(ppos.X, ppos.Y + math.max(stats.KartCenter.Y, WallClassify.stepClimbHeight() + 0.5), ppos.Z)
	local reach = prevSpeed * gap + stats.KartHalfLength + CRASH_REACH_PAD
	local normal = wallAhead(origin, pvx, pvz, reach) or wallAhead(origin, -dvx, -dvz, reach)
	if not normal then
		return
	end
	local approach = -(pvx * normal.X + pvz * normal.Z)
	local into = math.min(approach, approach + (vx * normal.X + vz * normal.Z))
	local amount = Config.crashDamage(into)
	if amount <= 0 then
		return
	end
	s.hurtAt = clock
	if into >= Config.CrashWreckSpeed then
		amount = math.max(amount, hp[model] or Config.MaxHP)
	else
		amount = Config.damageTaken(model, amount)
	end
	damage(model, amount, normal, nil, true)
end

local function step(dt: number)
	local now = workspace:GetServerTimeNow()
	local clock = os.clock()
	for _, bucket in buckets do
		table.clear(bucket)
	end
	for model in tracked do
		local layer = MatchLayer.kartLayer(model)
		local active = raceLayer(layer, clock)
		setActive(model, active)
		if not active then
			continue
		end
		local inst = KartRegistry.instByModel(model)
		if not inst or not inst.state or not inst.stats then
			continue
		end
		regen(model, clock, dt)
		if not contactable(model, now) then
			continue
		end
		checkCrash(model, inst, now, clock)
		local pos = inst.state.position
		if (inst.ownerUserId or 0) >= 0 then
			local at = KartRegistry.lastPoseAt(inst)
			if not at or now - at > MAX_POSE_AGE then
				continue
			end
			local vx, vz = flatVelocity(inst.state)
			local lead = math.clamp(now - at, 0, MAX_LEAD_SECONDS)
			pos += Vector3.new(vx * lead, 0, vz * lead)
		end
		positions[model] = pos
		local bucket = buckets[layer]
		if not bucket then
			bucket = {}
			buckets[layer] = bucket
		end
		table.insert(bucket, model)
	end
	for layer, bucket in buckets do
		if #bucket == 0 then
			buckets[layer] = nil
			continue
		end
		for i = 1, #bucket - 1 do
			for j = i + 1, #bucket do
				resolvePair(bucket[i], bucket[j], clock, now)
			end
		end
	end
end

local function forgetEpisodes(model: Model)
	episodes[model] = nil
	for _, others in episodes do
		others[model] = nil
	end
end

-- A fresh grid: a bot's kart is re-parked between rounds rather than rebuilt, so nothing else resets it.
local function resetKart(model: Model)
	setHP(model, Config.MaxHP)
	lastHitAt[model] = nil
	rollingUntil[model] = nil
	crashSamples[model] = nil
	forgetEpisodes(model)
	model:SetAttribute(Config.NoContactAttr, nil)
	model:SetAttribute(Config.RollEndsAttr, nil)
	Effects.clearImmunity(model)
end

local function track(model: Model)
	tracked[model] = true
	setHP(model, Config.MaxHP)
	parkConns[model] = model:GetAttributeChangedSignal("Parked"):Connect(function()
		if model:GetAttribute("Parked") == true and not wrecked[model] then
			resetKart(model)
		end
	end)
end

local function untrack(model: Model)
	tracked[model] = nil
	local conn = parkConns[model]
	if conn then
		conn:Disconnect()
		parkConns[model] = nil
	end
	hp[model] = nil
	lastHitAt[model] = nil
	wrecked[model] = nil
	rollingUntil[model] = nil
	positions[model] = nil
	lastFeedbackAt[model] = nil
	crashSamples[model] = nil
	contactAt[model] = nil
	lastHitterId[model], lastHitterAt[model] = nil, nil
	forgetEpisodes(model)
end

local function refresh()
	local on = Config.enabled()
	if on and not heartbeat then
		heartbeat = RunService.Heartbeat:Connect(step)
	elseif not on and heartbeat then
		heartbeat:Disconnect()
		heartbeat = nil
		for model in tracked do
			setActive(model, false)
		end
	end
end

-- The calls below skip the race gate on purpose: /kh has to work on whatever kart it names.
function KartHealthService.hit(kart: Model, amount: number, away: Vector3?)
	if tracked[kart] then
		damage(kart, amount, away or randomFlat())
	end
end

function KartHealthService.setHP(kart: Model, value: number)
	if not tracked[kart] or wrecked[kart] then
		return
	end
	if value <= 0 then
		setHP(kart, 0)
		wreck(kart, randomFlat())
		return
	end
	-- Counts as a hit, so regen leaves a hand-set value on screen long enough to look at.
	lastHitAt[kart] = os.clock()
	setHP(kart, math.min(value, Config.MaxHP))
end

function KartHealthService.wreck(kart: Model)
	if tracked[kart] and not wrecked[kart] then
		setHP(kart, 0)
		wreck(kart, randomFlat())
	end
end

function KartHealthService.roll(kart: Model, variant: number?)
	if tracked[kart] and not wrecked[kart] then
		roll(kart, randomFlat(), variant)
	end
end

function KartHealthService.resetKart(kart: Model)
	if tracked[kart] and not wrecked[kart] then
		resetKart(kart)
	end
end

function KartHealthService.hpOf(kart: Model): number?
	return hp[kart]
end

KartHealthService.CONTACT_SLOP = CONTACT_SLOP

function KartHealthService.running(): boolean
	return heartbeat ~= nil
end

function KartHealthService.viewDelayOf(userId: number): number?
	return if rewindOn() then viewDelays[userId] else nil
end

--- Every kart the last step tested for contact, at the pose it was judged on (humans carried forward).
function KartHealthService.eachContactPose(fn: (Model, string, Vector3, any) -> ())
	if not heartbeat then
		return
	end
	for layer, bucket in buckets do
		for _, model in bucket do
			local inst = KartRegistry.instByModel(model)
			local pos = positions[model]
			if inst and inst.state and inst.stats and pos then
				fn(model, layer, pos, inst)
			end
		end
	end
end

function KartHealthService:Init()
	Network.getRemoteEvent(Config.HitFeedbackRemote)
	Network.getRemoteEvent(Config.ViewDelayRemote)
end

function KartHealthService:Start()
	KartDamage.bind(function(kart: Model, amount: number, away: Vector3?)
		if heartbeat and kart:GetAttribute(Config.ActiveAttr) == true and not Karts.isImmune(kart) then
			KartHealthService.hit(kart, Config.damageTaken(kart, amount), away)
		end
	end)
	MatchScene.observeKarts(track, untrack)
	local viewDelayLimit = RateLimit.New(VIEW_DELAY_RATE)
	Network.OnServerEvent(Config.ViewDelayRemote):Connect(function(player: Player, delay: unknown)
		if typeof(delay) ~= "number" or delay ~= delay or not viewDelayLimit:CheckRate(player) then
			return
		end
		viewDelays[player.UserId] = math.clamp(delay, 0, CONTACT_REWIND_MAX)
	end)
	Players.PlayerRemoving:Connect(function(player)
		viewDelays[player.UserId] = nil
		viewDelayLimit:CleanSource(player)
	end)
	workspace:GetAttributeChangedSignal(Config.Attr):Connect(refresh)
	refresh()
end

return KartHealthService
