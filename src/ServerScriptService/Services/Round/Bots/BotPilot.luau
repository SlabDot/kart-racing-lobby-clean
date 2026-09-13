--!native
--@title: BotPilot
--[[@description:
	The race AI's driving brain: one fixed step of kart state + the map's racing line in, one
	Types.Input out. BotDriver owns the karts, the pose stream and the lifetime; everything about HOW
	a bot drives is here.

	The model is the kart's own physics rather than a speed constant. A corner's radius comes from the
	road nodes (RoadPath.bendAhead), and a kart holds a radius at v = radius * yawRate -- so the pilot
	solves for the speed the corner allows and asks for it. Everything then runs through the bot's
	tier: steering lags by its reaction time, its line sits a few studs off centre and wanders, and it
	makes the occasional mistake. Without that last layer a bot is a rail, which is the tell no amount
	of speed fixes.

	BOTS DO NOT DRIFT. Deliberate, not missing: a bot mid-slide is the worst thing on the grid to read
	-- it is sideways, it is scrubbing speed unless the drift was near-perfect, and as a teammate it is
	a racing line nobody should copy. The pace it gave up is paid back in the corner solve (a bot
	simply carries more speed through the bend) rather than in a mini-turbo. The kart sim's drift is
	untouched; only the AI never asks for it.

	EVERY BOT SOLVES THE SAME LINE, so the field is spread by giving each one a LANE it holds for the
	race (BotConfig.Lanes, assigned by BotDriver in spawn order) and a local avoidance term that slides
	its aim point around whoever is in the box ahead. Without both, a grid converges onto one ribbon and
	occupies the same studs -- which is what it looks like, since bots are not pushed by players.

	Maps with no RoadNodes fall back to road-sensing (feel for drivable ground ahead) -- slower and
	blinder, but it keeps a kart on an unauthored track.

	Pure helper: no Init/Start, no state of its own (the caller owns each bot's `mind`). ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local TopSpeed = require(ReplicatedStorage.Scripts.Kart.TopSpeed)

local MathUtil = require(ReplicatedStorage.Scripts.Kart.Util.MathUtil)
local BotConfig = require(ReplicatedStorage.Config.BotConfig)
local KartHealthConfig = require(ReplicatedStorage.Config.KartHealthConfig)
local Karts = require(ReplicatedStorage.Scripts.Abilities.Util.Karts)
local LANES = BotConfig.Lanes
local RACE = BotConfig.Racecraft
local Import = require(script:FindFirstAncestor("Services").Import)
local RoadPath = Import("Scripts/RoadPath")
local BotHazards = require(script.Parent.BotHazards)
local HAZ = BotConfig.Hazards

local BotPilot = {}

-- Strikes each human has taken this race, keyed by userId; one table per layer, shared by its bots.
export type StrikeLedger = { [number]: { count: number, at: number } }

-- Corner solving. The bend is measured over this much road ahead — roughly 1.4s of travel at racing
-- pace, which is where a driver is actually looking.
--
-- MUST span several road-node segments. Measured on Desert (80 nodes, 49-stud spacing) this was 55,
-- i.e. 1.1 segments: the "bend" was the angle between two adjacent chords, which is node placement
-- noise rather than the shape of a corner — it never read above 0.48 rad, so no threshold measured
-- against it meant anything. Raise this, not the thresholds, if a map ever reads flat.
local BEND_STUDS = 170
-- Fixed steps between corner solves (~15Hz at a 60Hz sim). Cheap where it counts: the solve walks the
-- node chain, the steering that uses its answer still runs every tick.
local BEND_EVERY_TICKS = 4
-- ...and a SECOND window, because 170 studs is too coarse to see a switchback (LongHallway's
-- 155-degree turnaround solves to a 66-stud sweeper over it). Scaled off node spacing so it still
-- spans several segments, and it only ever tightens the answer.
local NEAR_BEND_SPANS = 3
local NEAR_BEND_MIN = 55
-- How many short windows ahead the corner scan walks, and the braking authority it assumes while
-- picking which of them binds first (cornerSpeed re-solves the winner against the real numbers).
local CORNER_SCAN_SAMPLES = 5
local SCAN_DECEL = 70
-- Under this radius the corner is a turnaround, and MIN_CORNER_SPEED would park the kart in scenery.
local HAIRPIN_RADIUS = 30
local HAIRPIN_SPEED = 26
-- Yaw rate (rad/s) a kart is assumed to hold mid-corner. Sits between the kart's own
-- HighSpeedYawRate (1.2) and LowSpeedYawRate (1.65): under 1.2 the pilot solved for a speed slower
-- than the kart can hold anywhere, which is most of "the bots are slow". This is where a non-drifting
-- bot's pace comes from, so it is the knob to move if the field reads slow through the twisty part.
local CORNER_YAW_RATE = 1.40
-- Floor on the solved corner speed: a hairpin is still taken at a speed, not a crawl.
local MIN_CORNER_SPEED = 44
-- Aim point: a fixed base plus this much of the current speed, so the faster it goes the further
-- ahead it looks (a fixed lookahead weaves at speed and cuts corners when slow).
local AIM_BASE_STUDS = 12
local AIM_SPEED_SECONDS = 0.22
-- Seconds of ERROR RATE added to the heading error: a P-only steer plus a tier's reaction lag is an
-- oscillator. On the error, never on the yaw rate -- a steady corner IS a sustained yaw rate, and
-- damping that cancels the steering that holds the road.
local STEER_DAMP_SECONDS = 0.10
-- Over target by this fraction = lift and brake into the corner.
local BRAKE_MARGIN = 1.08
-- BRAKING DISTANCE. The bend is measured over the road AHEAD, so applying its speed limit *now* had
-- bots crawling the whole approach at hairpin speed — the single biggest reason they were slow. A
-- driver instead arrives at the corner at its speed, which means they may still be going
--     sqrt(vCorner^2 + 2*a*d)
-- right now, `d` being how far away the corner is. The bend straddles the lookahead, so its entry
-- sits about halfway along it.
local CORNER_DISTANCE = BEND_STUDS * 0.5
-- Fraction of the kart's real brake authority the AI trusts itself to use. Under 1 so it brakes a
-- little early rather than sailing through the apex — the margin a human leaves.
local BRAKE_USE = 0.72
-- GRADIENT. Downhill, gravity is pulling the kart INTO the corner (GroundedStep adds
-- Gravity*sin(theta) past RampRollbackMinAngle), so the braking distance the solve above assumes is
-- not there. Underwater is where this bites: 25-degree descents that end in a 35-degree turn, and a
-- flat-road answer put the field in the sea every lap. Uphill the same term lets a bot carry more,
-- because gravity is doing the braking for it.
local SLOPE_GRAVITY = 175 -- studs/s^2; Kart/Config/Tuning.Gravity, for stats that carry none
local SLOPE_MIN_GRADE = 0.21 -- ~12 degrees: Tuning.RampRollbackMinAngle, under which the sim adds nothing
-- Floor under the effective braking authority: a cliff must not solve to "no braking at all" and hand
-- back an infinite approach speed.
local BRAKE_FLOOR = 18
-- Studs/s per second the held corner target may CLIMB back. Falling is instant.
local TARGET_RECOVER = 90

-- How often the wander resamples, and the studs/s it moves there: snapping it is a lateral jump the
-- pursuit answers with a steering correction -- a twitch every few seconds down an empty straight.
local LINE_RESAMPLE = NumberRange.new(2.5, 6)
local LINE_SLEW = 2.5
local MISTAKE_SECONDS = 0.6
local MISTAKE_STEER_BIAS = 0.45
-- How hard a bot cranks the wheel while backing off something it is wedged on (see unwedge).
local UNWEDGE_STEER = 0.85

-- Road-sensing fallback (no RoadNodes): feelers probing for drivable ground ahead.
local SENSE_LOOKAHEAD = 30
local SENSE_FAN_DEGS = { 0, -16, 16, -34, 34, -54, 54, -78, 78 }
local SENSE_DROP_TOL = 20
local SENSE_CAST_UP = 12
local SENSE_CAST_DOWN = 55

-- FORM RESPONSE. How a governed bot's driving bends as BotGovernor moves its form (1 = its honest
-- tier, lower = easing off). Deliberately spread across several behaviours: a bot that only lost top
-- speed would still corner perfectly, and a car that brakes on the straight then nails the apex reads
-- as scripted to anyone watching.
-- Cornering is scaled far more gently than pace — a bot that loses its corner speed as fast as its
-- straight-line speed just crawls, which looks broken rather than beaten.
local FORM_CORNER_FLOOR = 0.82
-- ...and the CEILING, which matters now that form goes well above 1 to chase a runaway player. Corner
-- speed is solved from a yaw rate the kart has to actually hold; letting a chasing bot scale that by
-- its full form just sent it into the wall, and a bot recovering from a crash is slower than one that
-- never over-drove the corner in the first place. A chase is won on the straights.
local FORM_CORNER_CEIL = 1.1
-- ...and an absolute ceiling on the PRODUCT. The top tiers now over-drive the corner on their own
-- (elite asks for 1.08), so tier * form is what has to stay under the yaw rate a kart can hold --
-- scaling both together is how a chasing elite found the wall.
local FORM_CORNER_MAX = 1.14
-- Mistakes and reaction lag scale INVERSELY: an easing bot is sloppy, not just slow.
local FORM_SLOP_MAX = 2.2
-- Throttle hysteresis for a bot that is NOT flat out: once it has lifted it stays off until it has
-- lost this fraction of its target, so a handicapped tier settles on its pace instead of switching
-- the throttle every frame -- which is also what the sustain boost punishes hardest.
local THROTTLE_RESUME = 0.97

export type Mind = {
	tier: BotConfig.Tier,
	-- Governed driving strength (BotGovernor). 1 = the rolled tier, driven honestly.
	form: number,
	-- Fixed steps between corner solves. A mode that wants the sharpest possible driving (the
	-- tutorial) spends the CPU and sets this to 1; everything else re-solves a few times a second.
	bendEvery: number,
	nodeIdx: number,
	bend: number, -- last solved corner ahead (radians over BEND_STUDS)
	radius: number, -- ...as a radius, tightened by the short window (see NEAR_BEND_SPANS)
	cornerDist: number, -- how far ahead that radius sits, i.e. the braking distance to solve with
	grade: number, -- ...and its average gradient, rise/run, negative downhill
	bendTick: number,
	-- The corner target actually being driven to. Held, because the bend window is measured from the
	-- node AHEAD: the instant a bot noses into a corner the window has stepped past it and reads
	-- straight, which on a coarse-node map (Underwater is 75 studs a node) is full throttle at the
	-- apex. It may drop instantly and may only climb back at TARGET_RECOVER.
	speedTarget: number?,
	-- This bot's own lane, studs off the road centre, held for the race. See BotConfig.Lanes.
	lane: number,
	-- Lateral aim shift away from whoever is in the way, slewed toward avoidTarget.
	avoid: number,
	avoidTarget: number,
	-- Racecraft (BotConfig.Racecraft): 0..1 aggression, this bot's own kart, and the slewed lateral line
	-- it is defending, attacking or shoving on, with the window it is committed to that line for.
	aggression: number,
	model: Model?,
	race: number,
	raceTarget: number,
	raceSlew: number,
	raceCommitUntil: number,
	defendSince: number?,
	shoveUntil: number,
	-- Strikes (see strike()): aggression, per-human budget and ram permission from the mode, the layer's
	-- shared ledger, the kart being struck, and until when a ram wants its boost fired (BotDriver reads it).
	strikeAggression: number,
	strikeBudget: number,
	strikeRam: boolean,
	ledger: StrikeLedger?,
	strikePeer: any?,
	strikeUntil: number,
	strikeReadyAt: number,
	ramUntil: number,
	-- Lateral shift around the solid hazards of a hard map (BotHazards), on the same slewed channel as
	-- the avoidance above, plus the bias held after backing off one (see shy()).
	hazard: number,
	hazardTarget: number,
	shy: number,
	shyUntil: number,
	steer: number, -- lagged steering output, the thing reaction time acts on
	prevErr: number, -- last step's heading error, for the steering damping term
	err: number, -- ...and the live one, kept for the steer trace (BotDriver's Kart_BotSteerLog)
	throttling: boolean, -- held: the throttle has hysteresis (see THROTTLE_RESUME)
	lineOffset: number,
	lineTarget: number, -- where the wander is heading; lineOffset drifts to it at LINE_SLEW
	lineNextAt: number,
	mistakeUntil: number,
	mistakeBias: number,
	mistakeNextAt: number,
	launchAt: number?, -- release() stamps this: hold the brake (and rev) until then
	lastDir: Vector3,
	sense: RaycastParams?,
	-- Scratch, reused every step. Both used to be freshly allocated per tick per bot: at 60Hz times a
	-- grid that is thousands of short-lived tables a second handed to the GC for nothing. `out` is the
	-- input table the caller feeds straight to Tick.run (which only reads it), and `formTier` is the
	-- governed copy of the tier, rebuilt only when form actually moves.
	out: any,
	formTier: BotConfig.Tier?,
	formAt: number,
}

local function forwardFromYaw(yaw: number): Vector3
	return Vector3.new(-math.cos(yaw), 0, math.sin(yaw))
end

local function rotateY(v: Vector3, a: number): Vector3
	local c, s = math.cos(a), math.sin(a)
	return Vector3.new(v.X * c - v.Z * s, 0, v.X * s + v.Z * c)
end

local function randIn(range: NumberRange): number
	return range.Min + math.random() * (range.Max - range.Min)
end

-- The speed this kart can ACTUALLY do right now, mirroring GroundedStep's own cap:
--     (BaseTopSpeed + boost + sustain + catchup) * coinFactor * surfaceMult
--
-- The pilot used to size its target off BaseTopSpeed alone, which meant a bot sitting on a live nitro
-- or a tier-3 drift turbo throttled OFF at its base pace and threw the boost away — the one thing that
-- takes a kart from ~138 to the 230-250 a player actually runs. Reading the live cap is also what
-- makes the target drop correctly off-road, where surfaceMult is 0.55.
-- Was a third copy of the sim's top-speed formula. It now shares Scripts/Kart/TopSpeed with the
-- speedometer, so a change to what raises a kart's ceiling reaches the bots and the HUD together
-- instead of leaving one of them pacing against a number the kart no longer obeys.
local function liveTopSpeed(state: any, stats: any): number
	return TopSpeed.live(state, stats)
end

-- THE CEILING A TIER'S PACE IS A FRACTION OF, and it is not the live cap on its own. The sustain
-- boost (+28 studs/s on the default kart, and every player is holding it) only builds once the kart
-- is already at SustainBoostSpeedThreshold of BASE top speed -- so a tier whose pace put its target
-- under that gate could never earn it, and never would: at 0.94 a casual bot lifted at 130, which is
-- under the 137 the gate wants, and spent the race 36 studs/s down on a field it is meant to be a few
-- percent behind. The ladder is read off what the kart could HOLD instead, so every tier races on the
-- ceiling a player cruises at and the differences between them are the ones the table asks for.
-- max() with live, because a bot sitting on a nitro must not throttle off in the middle of it.
local function paceCeiling(state: any, stats: any): number
	local base = (type(stats) == "table" and tonumber(stats.BaseTopSpeed)) or 0
	local sustain = if type(stats) == "table" and stats.SustainBoostEnabled
		then (tonumber(stats.SustainBoostMagnitude) or 0)
		else 0
	local surface = state and state.surfaceSpeedMult
	surface = if type(surface) == "number" then surface else 1
	return math.max(liveTopSpeed(state, stats), (base + sustain) * surface)
end

-- The bot's tier as its CURRENT form makes it drive. Every number BotPilot reads about skill comes
-- through here, so there is exactly one place where "easing off" is defined.
--
-- Cached on the mind and rebuilt only when form MOVES. Form is slewed a fraction of a unit per second
-- and read 60 times a second, so recomputing it per tick was allocating a table per bot per tick to
-- arrive at the same numbers as the tick before.
local function applyForm(mind: Mind, form: number): BotConfig.Tier
	local tier = mind.tier
	if math.abs(form - 1) < 1e-3 then
		return tier -- ungoverned, or dead on its own pace
	end
	local cached = mind.formTier
	if cached and math.abs(form - mind.formAt) < 1e-3 then
		return cached
	end
	local slop = math.clamp(2 - form, 1, FORM_SLOP_MAX)
	local out = cached or {} :: any
	out.id = tier.id
	out.weight = tier.weight
	out.pace = tier.pace * form
	out.corner = math.min(tier.corner * math.clamp(form, FORM_CORNER_FLOOR, FORM_CORNER_CEIL), FORM_CORNER_MAX)
	out.steerGain = tier.steerGain
	out.reaction = tier.reaction * slop
	out.lineOffset = tier.lineOffset * slop
	out.mistakeRate = math.min(tier.mistakeRate * slop * slop, 0.5)
	out.launchDelay = tier.launchDelay
	out.castScale = tier.castScale
	mind.formTier = out
	mind.formAt = form
	return out
end

-- How hard this bot races the karts around it, 0..1: its tier (a rookie races clean) times the mode.
function BotPilot.aggressionFor(tier: BotConfig.Tier, profile: BotConfig.Profile?): number
	if not RACE.Enabled then
		return 0
	end
	local scale = if profile and profile.racecraft ~= nil then profile.racecraft else 1
	return math.clamp((tier.level - RACE.LevelFloor) / (1 - RACE.LevelFloor), 0, 1) * scale
end

-- How keen this bot is to land a real hit, 0..1. Every tier strikes a little: a clean-racing rookie still hits.
function BotPilot.strikeAggressionFor(tier: BotConfig.Tier, profile: BotConfig.Profile?): number
	if not RACE.Enabled then
		return 0
	end
	local scale = if profile and profile.strikeScale ~= nil then profile.strikeScale else 1
	local keen = math.clamp((tier.level - RACE.LevelFloor) / (1 - RACE.LevelFloor), RACE.StrikeMinAggression, 1)
	return keen * scale
end

function BotPilot.newMind(tier: BotConfig.Tier, yaw: number, sense: RaycastParams?, nodeIdx: number, bendEvery: number?, lane: number?,
	aggression: number?, model: Model?): Mind
	local now = os.clock()
	return {
		aggression = aggression or 0,
		model = model,
		race = 0,
		raceTarget = 0,
		raceSlew = RACE.Slew,
		raceCommitUntil = 0,
		defendSince = nil,
		shoveUntil = 0,
		strikeAggression = 0,
		strikeBudget = 0,
		strikeRam = false,
		ledger = nil,
		strikePeer = nil,
		strikeUntil = 0,
		strikeReadyAt = 0,
		ramUntil = 0,
		tier = tier,
		form = 1,
		bendEvery = bendEvery or BEND_EVERY_TICKS,
		nodeIdx = nodeIdx,
		bend = 0,
		radius = math.huge,
		cornerDist = CORNER_DISTANCE,
		grade = 0,
		speedTarget = nil,
		bendTick = -math.huge,
		lane = math.clamp(lane or 0, -LANES.Max, LANES.Max),
		avoid = 0,
		avoidTarget = 0,
		hazard = 0,
		hazardTarget = 0,
		shy = 0,
		shyUntil = 0,
		steer = 0,
		prevErr = 0,
		err = 0,
		throttling = true,
		lineOffset = 0,
		lineTarget = (math.random() * 2 - 1) * tier.lineOffset * LANES.Wander,
		lineNextAt = now + randIn(LINE_RESAMPLE),
		mistakeUntil = 0,
		mistakeBias = 0,
		mistakeNextAt = now + 1,
		launchAt = nil,
		lastDir = forwardFromYaw(yaw),
		sense = sense,
		out = { tick = 0, steer = 0, throttle = false, brake = false, drift = false, slow = false },
		formTier = nil,
		formAt = 1,
	}
end

-- Fill the reused input table. Every return path in this module goes through here, so the caller can
-- rely on all six fields being written every step (a stale `slow` from the previous tick is a bot
-- that brakes on a straight).
local function emit(mind: Mind, tick: number, steer: number, throttle: boolean, brake: boolean, slow: boolean): any
	local out = mind.out
	out.tick = tick
	out.steer = steer
	out.throttle = throttle
	out.brake = brake
	out.drift = false -- bots never drift; see the module header
	out.slow = slow
	return out
end

-- True if there's drivable ground ~SENSE_LOOKAHEAD studs along `dir`.
local function roadAhead(pos: Vector3, dir: Vector3, params: RaycastParams?): boolean
	local probe = pos + dir * SENSE_LOOKAHEAD
	local hit = workspace:Raycast(probe + Vector3.new(0, SENSE_CAST_UP, 0), Vector3.new(0, -SENSE_CAST_DOWN, 0), params)
	return hit ~= nil and math.abs(hit.Position.Y - pos.Y) <= SENSE_DROP_TOL
end

-- Steer that keeps drivable ground under the nose: probe a fan off the current heading, turn toward
-- the first (closest-to-straight) direction that still has road.
local function senseSteer(mind: Mind, state: any): (number, number)
	local pos = state.position
	local fwd = forwardFromYaw(state.yaw)
	for _, deg in SENSE_FAN_DEGS do
		local dir = rotateY(fwd, math.rad(deg))
		if roadAhead(pos, dir, mind.sense) then
			mind.lastDir = dir
			local err = MathUtil.shortestArcDelta(state.yaw, math.atan2(dir.Z, -dir.X))
			return math.clamp(err * mind.tier.steerGain, -1, 1), math.huge
		end
	end
	-- Boxed in every way we look: keep turning the way we last turned to swing out.
	return (if mind.steer >= 0 then 1 else -1), math.huge
end

-- Studs sideways this bot wants to move to clear whoever is in its box. Karts ahead push hardest;
-- one alongside pushes at half weight, because the move that unsticks two karts running level is a
-- lift, not a swerve into them. Solved on the same cadence as the corner (a few times a second) and
-- slewed in, so what comes out is a line change rather than a flinch.
local function avoidTarget(mind: Mind, pos: Vector3, fwd: Vector3, side: Vector3, peers: { any }?): number
	if not peers then
		return 0
	end
	local push = 0
	for _, peer in peers do
		local st = peer.inst and peer.inst.state
		if not st then
			continue
		end
		local d = st.position - pos
		local along = d.X * fwd.X + d.Z * fwd.Z
		if along > LANES.AvoidLead or along < -LANES.AvoidBack then
			continue
		end
		local lat = d.X * side.X + d.Z * side.Z
		if math.abs(lat) > LANES.AvoidWidth then
			continue
		end
		-- Dead level and dead centre gives no direction to go; break the tie toward this bot's own lane
		-- so two bots in that state peel apart instead of both picking the same side.
		if math.abs(lat) < 0.5 then
			lat = if mind.lane >= 0 then -0.5 else 0.5
		end
		local weight = 1 - math.abs(along) / LANES.AvoidLead
		if along < 0 then
			weight *= 0.5
		end
		push -= (if lat >= 0 then 1 else -1) * LANES.AvoidPush * weight
	end
	return math.clamp(push, -LANES.AvoidMax, LANES.AvoidMax)
end

local function speedAlong(st: any, dir: Vector3): number
	local a = st.velDirAngle or st.yaw or 0
	return (-math.cos(a) * dir.X + math.sin(a) * dir.Z) * (st.velocity or 0)
end

-- Picks the racecraft line on the corner cadence: shove a rival alongside, else attack the one ahead
-- (sit in its wake, then pull out), else shadow the one closing from behind. `base` is lane + wander.
local function racecraft(mind: Mind, state: any, pos: Vector3, dir: Vector3, side: Vector3, base: number,
	peers: { any }?, now: number, solveDt: number)
	local aggression = mind.aggression
	local model = mind.model
	if aggression <= 0 or not peers or (model and model:GetAttribute("Ghosted") == true) then
		mind.raceTarget = 0
		return
	end
	if now < mind.shoveUntil then
		return
	end
	local mySpeed = speedAlong(state, dir)
	local attackAlong, attackLat, attackWeight = math.huge, 0, 0
	local defendAlong, defendLat, defendWeight = -math.huge, 0, 0
	local shoveLat, shoveWeight = 0, 0
	for _, peer in peers do
		local inst = peer.inst
		local st = inst and inst.state
		local peerModel = peer.model
		if not st or peerModel:GetAttribute("Ghosted") == true or Karts.areAllies(model, peerModel) then
			continue
		end
		local weight = aggression * (if (inst.ownerUserId or 0) < 0 then RACE.BotRivalScale else 1)
		local d = st.position - pos
		local along = d.X * dir.X + d.Z * dir.Z
		local lat = d.X * side.X + d.Z * side.Z
		if math.abs(along) <= RACE.ShoveOverlap then
			local gap = math.abs(lat)
			if gap >= RACE.ShoveMinGap and gap <= RACE.ShoveMaxGap and weight > shoveWeight then
				shoveLat, shoveWeight = lat, weight
			end
		elseif along > 0 then
			if along <= RACE.AttackRange and math.abs(lat) <= RACE.AttackWidth and along < attackAlong then
				attackAlong, attackLat, attackWeight = along, lat, weight
			end
		elseif along >= -RACE.DefendRange and along > defendAlong
			and speedAlong(st, dir) - mySpeed >= RACE.DefendMinClosing then
			defendAlong, defendLat, defendWeight = along, lat, weight
		end
	end

	-- A hairpin is where a block or a shove costs the corner and parks the bot in the wall.
	local calm = mind.radius < RACE.CalmRadius
	if shoveWeight > 0 and not calm and mySpeed >= RACE.ShoveMinSpeed
		and math.random() < RACE.ShoveChance * shoveWeight * solveDt then
		local toward = if shoveLat >= 0 then 1 else -1
		mind.raceTarget = math.clamp(mind.race + shoveLat + toward * RACE.ShoveOvershoot, -RACE.AttackMaxShift, RACE.AttackMaxShift)
		mind.raceSlew = RACE.ShoveSlew
		mind.shoveUntil = now + RACE.ShoveSeconds
		mind.raceCommitUntil = now + RACE.ShoveSeconds
		return
	end
	if now < mind.raceCommitUntil then
		return
	end
	mind.raceSlew = RACE.Slew

	if attackWeight > 0 then
		local pull = 0
		if attackAlong <= RACE.AttackPullOut then
			-- Out the side it isn't on (the same way avoidance already leans); room only breaks a dead-centre tie.
			local here = base + mind.avoid + mind.race
			local peerOffset = here + attackLat
			local sideSign = if math.abs(attackLat) > 1.5 then (if attackLat > 0 then -1 else 1)
				elseif LANES.Max - peerOffset >= LANES.Max + peerOffset then 1
				else -1
			pull = sideSign * RACE.AttackClearance
		end
		mind.raceTarget = math.clamp(mind.race + (attackLat + pull) * attackWeight, -RACE.AttackMaxShift, RACE.AttackMaxShift)
		mind.raceCommitUntil = now + RACE.AttackCommitSeconds
		mind.defendSince = nil
		return
	end

	if defendWeight > 0 and not calm then
		local since = mind.defendSince
		if not since then
			mind.defendSince = now
			return
		end
		if now - since >= RACE.DefendReaction then
			-- An easing bot (form < 1) must not also sit on the player's line: that is the band made visible.
			local strength = defendWeight * math.min(mind.form, 1)
			mind.raceTarget = math.clamp(mind.race + defendLat * strength, -RACE.DefendMaxShift, RACE.DefendMaxShift)
			mind.raceCommitUntil = now + RACE.DefendCommitSeconds
		end
		return
	end
	mind.defendSince = nil
	mind.raceTarget = 0
end

-- A kart a strike may land on: damage counts for it and nothing (shield, immunity, ghost, roll) protects it.
local function strikeable(victim: Model, serverNow: number): boolean
	if victim:GetAttribute(KartHealthConfig.ActiveAttr) ~= true or victim:GetAttribute("Ghosted") == true
		or victim:GetAttribute("Parked") == true or Karts.isImmune(victim) then
		return false
	end
	local hidden = victim:GetAttribute(KartHealthConfig.NoContactAttr)
	local rolling = victim:GetAttribute(KartHealthConfig.RollEndsAttr)
	return not (typeof(hidden) == "number" and hidden > serverNow)
		and not (typeof(rolling) == "number" and rolling > serverNow)
end

-- A real hit on an enemy HUMAN, rationed through the layer's ledger: a swipe throws the line through a kart
-- alongside, a ram lines up on one ahead and flags `ramUntil` so BotDriver fires the held boost into it.
-- The victim's lateral is re-read every solve while committed. True while a strike owns the line.
local function strike(mind: Mind, state: any, pos: Vector3, dir: Vector3, side: Vector3, peers: { any }?, now: number,
	solveDt: number): boolean
	local held = mind.strikePeer
	if held then
		local st = held.inst and held.inst.state
		if now < mind.strikeUntil and st then
			local d = st.position - pos
			local lat = d.X * side.X + d.Z * side.Z
			local overshoot = if now < mind.ramUntil then 0 else (if lat >= 0 then 1 else -1) * RACE.StrikeOvershoot
			mind.raceTarget = math.clamp(mind.race + lat + overshoot, -RACE.AttackMaxShift, RACE.AttackMaxShift)
			return true
		end
		mind.strikePeer = nil
		mind.raceSlew = RACE.Slew
		mind.raceTarget = 0
	end
	local ledger = mind.ledger
	local launchAt = mind.launchAt
	local model = mind.model
	if mind.strikeAggression <= 0 or not peers or not ledger or not model or not launchAt
		or now < launchAt + RACE.StrikeGrace or now < mind.strikeReadyAt or mind.radius < RACE.CalmRadius
		or model:GetAttribute("Ghosted") == true or speedAlong(state, dir) < RACE.StrikeMinSpeed
		or math.random() >= RACE.StrikeChance * mind.strikeAggression * solveDt then
		return false
	end
	local serverNow = workspace:GetServerTimeNow()
	for _, candidate in peers do
		local inst = candidate.inst
		local uid = (inst and inst.ownerUserId) or 0
		local st = inst and inst.state
		local victim = candidate.model
		if uid <= 0 or not st or Karts.areAllies(model, victim) or not strikeable(victim, serverNow) then
			continue
		end
		local spent = ledger[uid]
		if spent and (spent.count >= mind.strikeBudget or now - spent.at < RACE.StrikeHumanGap) then
			continue
		end
		local d = st.position - pos
		local along = d.X * dir.X + d.Z * dir.Z
		local lat = d.X * side.X + d.Z * side.Z
		local gap = math.abs(lat)
		local swipe = math.abs(along) <= RACE.StrikeOverlap and gap >= RACE.ShoveMinGap and gap <= RACE.StrikeSideGap
		local ram = mind.strikeRam and along > RACE.StrikeOverlap and along <= RACE.StrikeRange and gap <= RACE.StrikeWidth
		if not (swipe or ram) then
			continue
		end
		local hold = if swipe then RACE.StrikeSeconds else RACE.StrikeRamSeconds
		mind.strikePeer = candidate
		mind.strikeUntil = now + hold
		mind.shoveUntil = now + hold
		mind.raceCommitUntil = now + hold
		mind.raceSlew = RACE.StrikeSlew
		mind.ramUntil = if swipe then 0 else now + hold
		mind.strikeReadyAt = now + RACE.StrikeCooldown
		if spent then
			spent.count += 1
			spent.at = now
		else
			ledger[uid] = { count = 1, at = now }
		end
		local overshoot = if swipe then (if lat >= 0 then 1 else -1) * RACE.StrikeOvershoot else 0
		mind.raceTarget = math.clamp(mind.race + lat + overshoot, -RACE.AttackMaxShift, RACE.AttackMaxShift)
		return true
	end
	return false
end

-- meanSpacing walks the whole chain for a per-map constant: solve it once per path, not per bot.
type Scan = { near: number, spacing: number, step: number }
local scanByPath: { [any]: Scan } = setmetatable({}, { __mode = "k" }) :: any

local function scanOf(path: RoadPath.Path): Scan
	local scan = scanByPath[path]
	if not scan then
		local spacing = RoadPath.meanSpacing(path)
		local near = math.max(NEAR_BEND_MIN, spacing * NEAR_BEND_SPANS)
		scan = { near = near, spacing = spacing, step = math.max(1, math.round(near / spacing)) }
		scanByPath[path] = scan
	end
	return scan
end

local function radiusOf(bend: number, studs: number): number
	local turn = math.abs(bend)
	return if turn < 1e-3 then math.huge else studs / turn
end

-- Roughly how fast a kart may be going NOW and still make a corner of `radius` that is `dist` away.
-- Approximate on purpose: a fixed decel is enough to pick WHICH corner ahead binds, and cornerSpeed
-- then solves that one properly against the kart's real brakes and the gradient.
local function approachSpeed(radius: number, dist: number): number
	local floor = if radius <= HAIRPIN_RADIUS then HAIRPIN_SPEED else MIN_CORNER_SPEED
	local v = math.max(radius * CORNER_YAW_RATE, floor)
	return math.sqrt(v * v + 2 * SCAN_DECEL * dist)
end

-- Pure pursuit along the racing line, offset by this bot's personal line. Returns the raw steer and
-- the radius (studs) of the corner it is entering.
local function lineSteer(mind: Mind, state: any, path: RoadPath.Path, tick: number, dt: number, peers: { any }?, hazards: BotHazards.Index?): (number, number)
	local pos = state.position
	mind.nodeIdx = RoadPath.track(path, pos, mind.nodeIdx, 10)
	local aim = RoadPath.aimAhead(path, mind.nodeIdx, pos, AIM_BASE_STUDS + math.abs(state.velocity) * AIM_SPEED_SECONDS)
	local dir = Vector3.new(aim.X - pos.X, 0, aim.Z - pos.Z)
	if dir.Magnitude < 1e-3 then
		return mind.steer, mind.radius
	end
	dir = dir.Unit
	local side = Vector3.new(-dir.Z, 0, dir.X)
	-- The corner solve walks the node chain twice and a corner does not change shape between frames;
	-- neither does a neighbour move far in the same window. Both are held between solves, and the
	-- STEERING that uses them still runs every tick.
	local solving = tick - mind.bendTick >= mind.bendEvery
	if solving then
		mind.bendTick = tick
		mind.bend, mind.grade = RoadPath.shapeAhead(path, mind.nodeIdx, BEND_STUDS)
		-- SCAN, don't sample: a short window only sees a hairpin once it is inside it, which on
		-- LongHallway's 116-degree turnaround meant arriving at 141 studs/s with 30 studs to brake in.
		-- Walk the short window along the road and keep whichever corner binds SOONEST at this speed.
		local scan = scanOf(path)
		local n = #path.positions
		mind.radius, mind.cornerDist = radiusOf(mind.bend, BEND_STUDS), CORNER_DISTANCE
		local worst = approachSpeed(mind.radius, mind.cornerDist)
		for k = 0, CORNER_SCAN_SAMPLES - 1 do
			local at = mind.nodeIdx + k * scan.step
			if at > n then
				if not path.loop then
					break
				end
				at = (at - 1) % n + 1
			end
			local r = radiusOf(RoadPath.bendAhead(path, at, scan.near), scan.near)
			local d = k * scan.step * scan.spacing + scan.near * 0.5
			local v = approachSpeed(r, d)
			if v < worst then
				worst, mind.radius, mind.cornerDist = v, r, d
			end
		end
		mind.avoidTarget = avoidTarget(mind, pos, dir, side, peers)
		local solveNow = os.clock()
		if not strike(mind, state, pos, dir, side, peers, solveNow, dt * mind.bendEvery) then
			racecraft(mind, state, pos, dir, side, mind.lane + mind.lineOffset, peers, solveNow, dt * mind.bendEvery)
		end
	end
	local slew = LANES.AvoidSlew * dt
	mind.avoid += math.clamp(mind.avoidTarget - mind.avoid, -slew, slew)
	local raceSlew = mind.raceSlew * dt
	mind.race += math.clamp(mind.raceTarget - mind.race, -raceSlew, raceSlew)
	local lineSlew = LINE_SLEW * dt
	mind.lineOffset += math.clamp(mind.lineTarget - mind.lineOffset, -lineSlew, lineSlew)
	-- WHERE THIS BOT DRIVES: its own lane, plus a few studs of wander, plus whatever it takes to miss
	-- the kart in front, plus the line it is racing someone on. Clamped so the sum never leaves the road.
	local offset = math.clamp(mind.lane + mind.lineOffset + mind.avoid + mind.race, -LANES.Max, LANES.Max)
	-- ...and then around the rocks, which unlike a kart will not move and cost the race rather than a
	-- place. Solved on the corner's cadence and slewed in, so it is a line change, not a swerve.
	if hazards then
		if solving then
			mind.hazardTarget = BotHazards.avoid(hazards, mind.nodeIdx, offset)
		end
		local hazSlew = HAZ.Slew * dt
		mind.hazard += math.clamp(mind.hazardTarget - mind.hazard, -hazSlew, hazSlew)
		local shy = if os.clock() < mind.shyUntil then mind.shy else 0
		offset = math.clamp(offset + mind.hazard + shy, -HAZ.Max, HAZ.Max)
	end
	local target = aim + side * offset
	local toTarget = Vector3.new(target.X - pos.X, 0, target.Z - pos.Z)
	if toTarget.Magnitude > 1e-3 then
		dir = toTarget.Unit
	end
	mind.lastDir = dir
	local err = MathUtil.shortestArcDelta(state.yaw, math.atan2(dir.Z, -dir.X))
	-- Clamped: prevErr goes stale whenever the pilot is bypassed (unwedge, sense-drive, a fling).
	local errRate = math.clamp(MathUtil.shortestArcDelta(err, mind.prevErr) / math.max(dt, 1e-3), -8, 8)
	mind.prevErr = err
	mind.err = err
	return math.clamp((err + errRate * STEER_DAMP_SECONDS) * mind.tier.steerGain, -1, 1), mind.radius
end

-- The speed this corner allows: a kart holds a radius at v = radius * yawRate. Straight road solves
-- to the tier's flat-out pace.
local STRAIGHT_RADIUS = BEND_STUDS / 0.06
local function cornerSpeed(radius: number, cornerDist: number, grade: number, ceiling: number, tier: BotConfig.Tier,
	brakeAccel: number, gravity: number): (number, number)
	local flat = ceiling * tier.pace
	local floor = if radius <= HAIRPIN_RADIUS then HAIRPIN_SPEED else MIN_CORNER_SPEED
	if radius >= STRAIGHT_RADIUS or flat <= floor then
		return flat, flat
	end
	local yawRate = CORNER_YAW_RATE * tier.corner
	local vCorner = math.max(radius * yawRate, floor)
	-- Gravity along the road, the same term GroundedStep adds to the kart. Downhill it eats the
	-- braking; uphill it adds to it.
	local decel = brakeAccel * BRAKE_USE
	if math.abs(grade) > SLOPE_MIN_GRADE then
		decel += gravity * math.sin(math.atan(grade))
	end
	-- What it may be doing NOW and still make that speed by the time it gets there.
	local allowed = math.sqrt(vCorner * vCorner + 2 * math.max(decel, BRAKE_FLOOR) * cornerDist)
	return math.clamp(allowed, floor, flat), flat
end

-- One step of driving. `state` is the bot's live sim state, `stats` its kart stats, `path` the map's
-- racing line (nil = sense-drive). `locked` holds it on the grid; `launching` is the window between
-- GO and this bot's own reaction, where it still holds the brake with the throttle on (a burnout,
-- which the sim pays out as a launch kick the moment the brake comes off).
function BotPilot.step(mind: Mind, state: any, stats: any, path: RoadPath.Path?, tick: number, locked: boolean, peers: { any }?, hazards: BotHazards.Index?): any
	local now = os.clock()

	if locked then
		-- Held on the line. Brake with priority + throttle = the sim's rev/burnout, so a bot that has
		-- been sitting there charges a launch exactly like a player holding both.
		return emit(mind, tick, 0, true, false, true)
	end

	local launching = mind.launchAt ~= nil and now < (mind.launchAt :: number)
	if launching then
		return emit(mind, tick, 0, true, false, true)
	end
	mind.launchAt = nil

	-- The tier AS GOVERNED. Everything below reads skill off this, never off mind.tier, so easing off
	-- reaches the line, the corner speed and the mistakes and not just the throttle.
	local tier = applyForm(mind, mind.form)

	if now >= mind.lineNextAt then
		mind.lineNextAt = now + randIn(LINE_RESAMPLE)
		mind.lineTarget = (math.random() * 2 - 1) * tier.lineOffset * LANES.Wander
	end

	-- Mistakes: a held steering bias, which reads as a wide entry or a late correction rather than a
	-- twitch. Rolled on an interval so mistakeRate stays a per-second probability.
	if now >= mind.mistakeNextAt then
		mind.mistakeNextAt = now + 1
		if math.random() < tier.mistakeRate then
			mind.mistakeUntil = now + MISTAKE_SECONDS
			mind.mistakeBias = (if math.random() < 0.5 then -1 else 1) * MISTAKE_STEER_BIAS
		end
	end

	local rawSteer, radius
	if path then
		rawSteer, radius = lineSteer(mind, state, path, tick, stats.FixedDt or 1 / 60, peers, hazards)
	else
		rawSteer, radius = senseSteer(mind, state)
	end

	local speed = math.abs(state.velocity)
	local target, flat = cornerSpeed(radius, mind.cornerDist, mind.grade, paceCeiling(state, stats), tier,
		stats.BrakeAccel or 100, stats.Gravity or SLOPE_GRAVITY)
	-- Held: see Mind.speedTarget. Dropping is immediate (the corner is real now); climbing back out of
	-- one is rate-limited, so a window that has already stepped past the apex cannot be answered with
	-- full throttle mid-turn.
	local held = mind.speedTarget
	if held and target > held then
		target = math.min(target, held + TARGET_RECOVER * (stats.FixedDt or 1 / 60))
	end
	mind.speedTarget = target

	-- Reaction: the raw steer is a target the hand moves toward, never the output.
	local tau = math.max(tier.reaction, 1e-3)
	local alpha = 1 - math.exp(-(stats.FixedDt or 1 / 60) / tau)
	mind.steer += (rawSteer - mind.steer) * alpha
	local steer = math.clamp(mind.steer + (if now < mind.mistakeUntil then mind.mistakeBias else 0), -1, 1)

	-- THE THROTTLE IS HELD DOWN unless a corner is what is limiting the bot. Nobody feathers the pedal
	-- on a straight, and here doing it is expensive: the sustain boost ramps DOWN the instant the
	-- throttle comes up (GroundedStep), so a bot pumping its own ceiling gave away the 28 studs/s the
	-- player beside it was holding, all race. A tier that is genuinely meant to be slower still
	-- modulates -- with hysteresis, so it settles at its pace instead of chattering frame to frame.
	local limited = target < flat - 1e-3
	-- Slowing is `slow` (eases to 0, never reverses) rather than `brake`, which would put the kart in
	-- reverse the moment it settled.
	local slow = speed > target * BRAKE_MARGIN
	local throttle
	if slow then
		throttle = false -- the sim gives `slow` priority anyway, and both held is a burnout
	elseif not limited and tier.pace >= 1 then
		throttle = true
	elseif mind.throttling then
		throttle = speed < target
	else
		throttle = speed < target * THROTTLE_RESUME
	end
	mind.throttling = throttle

	return emit(mind, tick, steer, throttle, false, slow)
end

-- Reverse out of a wedge (nose in a wall, no speed for a while). `escape` is the side to peel off
-- toward, -1 or 1: BotDriver flips it every retry, because reversing on the pilot's OWN steer backs a
-- kart straight off a pillar and then drives it straight back on -- the loop that parks a bot against
-- a post for a whole race. A couple of studs across is all a post needs.
function BotPilot.unwedge(mind: Mind, tick: number, escape: number?): any
	-- The pilot's steer resumes from the escape, not from the aim that wedged it: mind.steer is the
	-- lagged hand, and leaving it pointed at the obstacle re-wedges within a second of driving off.
	if escape then
		mind.steer = escape * UNWEDGE_STEER
	end
	return emit(mind, tick, mind.steer, false, true, false)
end

-- Hold the line a few studs to `escape` for a beat once the reverse is done. Without it the aim that
-- wedged the bot is the aim it drives away on, and it re-wedges on the same rock within a second.
function BotPilot.shy(mind: Mind, escape: number, studs: number?, seconds: number?)
	mind.shy = escape * (studs or HAZ.Shy)
	mind.shyUntil = os.clock() + (seconds or HAZ.ShySeconds)
end

return BotPilot
