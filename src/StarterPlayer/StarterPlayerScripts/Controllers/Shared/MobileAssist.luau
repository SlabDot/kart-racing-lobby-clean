--!strict
--@title: MobileAssist
--[[@description:
	The staff-only experimental touch scheme (Settings > Karts, the one staff-gated tab). Three
	independent knobs, all read off Setting_* player attributes and all client-local: which STICK the
	pad uses, whether steering is ASSISTED toward the map's racing line, and what DRIFT means on a
	phone. Everything here only ever changes the local player's own kart -- the sim that owns it runs
	on this client (OwnKartView), so a tuned stat table and a rewritten Input struct are the whole
	mechanism; nothing is sent to the server.

	Gated on staff (KartTuning.visible) rather than the attribute alone, so a stale attribute on a
	non-staff account cannot quietly hand them an assist.
]]

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")

local Import = require(script.Parent:WaitForChild("Import"))
local RoadPath = Import("Scripts/RoadPath")
local MatchLayer = Import("Scripts/MatchLayer")
local MathUtil = Import("Scripts/Kart/Util/MathUtil")
local Steering = Import("Scripts/Kart/Sim/Steering")
local KartTuning = require(script.Parent:WaitForChild("KartTuning"))
local InputMode = require(script.Parent:WaitForChild("InputMode"))

local MobileAssist = {}

local player = Players.LocalPlayer

local SCHEME_ATTR = "Setting_MobileScheme"
local ASSIST_ATTR = "Setting_MobileAssist"
local DRIFT_ATTR = "Setting_MobileDrift"

-- MOBILE AND CONSOLE ONLY. A thumb and a stick both steer in coarse, laggy steps that a keyboard's
-- instant full-lock does not, which is the whole reason any of this exists -- so on a PC none of it
-- applies and the kart drives exactly as it always did. Staff are the exception: the panel rows are on
-- their tab, and a knob that cannot be tried at the desk it is tuned from is untunable.
-- isTouchDevice (hardware) not isTouch (the mode right now): one keypress on a phone flips the mode,
-- and an assist that switches off mid-corner because you brushed a key is worse than no assist.
local function appliesHere(): boolean
	return InputMode.isTouchDevice() or InputMode.isConsole() or KartTuning.visible()
end

-- The setting if the player has one, else what this DEVICE ships with (KartTuning.MobileDefaults, which
-- is already off across the board on a PC). A player who cannot reach the rows never has the attribute,
-- so on a phone the default is what they drive with.
local DEFAULTS = KartTuning.MobileDefaults

-- `everywhere` opts a knob out of the device gate. Only the steering assist takes it: a thumb is why
-- the rest of this module exists, but staying on a narrow road is not a touch problem.
local function pref(attr: string, default: string, everywhere: boolean?): string
	if not (everywhere or appliesHere()) then
		return default
	end
	local v = player:GetAttribute(attr)
	return if type(v) == "string" then v else default
end

-- "off" | "custom" (our floating stick) | "roblox" (the PlayerModule's own thumbstick)
function MobileAssist.scheme(): string
	return pref(SCHEME_ATTR, DEFAULTS.scheme)
end

-- "off" | "light" | "strong" | "full"
function MobileAssist.assistLevel(): string
	return pref(ASSIST_ATTR, DEFAULTS.assist, true)
end

-- "off" (no drift at all) | "normal" | "tame" (the live drift, softened) | "auto" (the corner arms it)
function MobileAssist.driftMode(): string
	return pref(DRIFT_ATTR, DEFAULTS.drift)
end

-- Is the drift control gone from this device entirely? TouchControls asks so it can put a gas pedal in
-- the slot rather than leave a button that does nothing.
function MobileAssist.driftDisabled(): boolean
	return MobileAssist.driftMode() == "off"
end

function MobileAssist.changed(fn: () -> ()): RBXScriptConnection
	return player.AttributeChanged:Connect(function(name)
		if name == SCHEME_ATTR or name == ASSIST_ATTR or name == DRIFT_ATTR then
			fn()
		end
	end)
end

-- STAT OVERRIDES for the tame/auto drift. The 74-degree slip angle that gives the drift its character
-- on a keyboard is what makes it unreadable through a thumb: by the time a phone player sees where the
-- kart is pointing they are already off the road. This halves the slide and slows the re-grip, and
-- stops punishing the counter-steer a thumb makes by accident (DriftChargeOutwardScale) -- so the tier
-- still builds while you are saving the corner.
local TAME: { [string]: number } = {
	DriftMaxSlipAngle = math.rad(42),
	DriftYawMultiplier = 1.35,
	DriftReleaseTau = 0.11,
	DriftExitTau = 0.18,
	DriftSteerNeutralMul = 0.8,
	DriftSteerOutwardMul = 0.55,
	DriftChargeOutwardScale = 0.85,
	DriftFlipSteerThreshold = 0.8,
	DriftFlipHoldTime = 0.22,
}

-- The live table handed back by tuneStats. Held so a settings change repaints it in place: the caller
-- captured this table once at kart attach and passes it to a dozen consumers, so swapping the
-- reference later is not an option -- but it is OURS (a copy), so writing into it is safe where
-- writing into the resolved config would not be.
local tuned: { base: any, out: any }? = nil

local function repaintStats()
	local t = tuned
	if not t then
		return
	end
	for k, v in t.base do
		t.out[k] = v
	end
	local mode = MobileAssist.driftMode()
	if mode == "tame" or mode == "auto" then
		for k, v in TAME do
			t.out[k] = v
		end
	end
end

-- Wrap a resolved kart stat table. Returns a COPY: the resolved config is shared with every other
-- consumer of that kart id on this client (remote kart views included), and a personal assist must not
-- reach them.
function MobileAssist.tuneStats(base: any): any
	local out = table.clone(base)
	tuned = { base = base, out = out }
	repaintStats()
	return out
end

MobileAssist.changed(repaintStats)

-- `gain` is how much steer the correction may ask for; `floor` is how much authority it keeps even
-- while the player holds full lock. Light never argues with a thumb at all. FULL does, deliberately --
-- that is what "hard" means here: it will hold you on the road through a steer you did not mean.
local ASSIST: { [string]: { gain: number, floor: number } } = {
	light = { gain = 0.5, floor = 0 },
	strong = { gain = 0.85, floor = 0.2 },
	full = { gain = 1, floor = 0.45 },
}
-- WRONG-WAY RECOVERY. Held down by NavArrowController while its wrongWay latch is up, on EVERY
-- device -- a lost keyboard player is just as lost, so the mobile gate deliberately does not apply.
-- The tangent it steers toward is the road's forward direction, so a kart pointing backwards carries
-- a ~180-degree course error and the correction sits at full lock until they are round. The floor is
-- what makes it a rescue rather than a suggestion: it keeps that much authority against a held
-- steer, near-total in the tutorial (a first-timer is lost, not tactical) and still firm in a race.
local RECOVERY: { [string]: { gain: number, floor: number } } = {
	race = { gain = 1, floor = 0.5 },
	tutorial = { gain = 1, floor = 0.9 },
}
local recovering = false

function MobileAssist.setRecovery(on: boolean)
	recovering = on
end
-- Heading error that saturates the correction. Past this the assist is already at full lock and the
-- player is being carried, not helped -- which is the point at which it should stop growing.
local MAX_ERR = math.rad(24)
-- The chord the road's direction is measured over. SHORT, and it is the whole reason a corner works:
-- aiming at a point far ahead means aiming ACROSS the bend, so the assist steered through the outside
-- of every curve and put the player in the grass. This is long enough to see the corner coming and
-- short enough that the chord still lies on the road.
local TANGENT_BASE = 14
local TANGENT_PER_SPEED = 0.22
-- Cross-track pull, in offset-studs per stud/s of speed, before the atan squashes it. The atan is what
-- keeps a big offset (fell off the track, got rammed) a firm nudge rather than a full-lock yank.
local CROSS_GAIN = 3.6
-- Small: a far-index node can be spatially closer than the one actually ahead on a hairpin, and a
-- window wide enough to reach it lets the tracked position jump to the other leg of the corner.
local TRACK_WINDOW = 8
-- Below this the road direction is mostly noise (and a kart being nudged around on the grid would get
-- steered), so the assist stands down entirely.
local ASSIST_MIN_SPEED = 8
-- LANE. The assist holds the line the player is ON rather than the centreline. Always pulling to the
-- middle fights anyone deliberately running wide into a corner or hugging an apex, and being argued
-- with is what makes an assist feel worse than none. While the player is steering the lane learns
-- where they have put the kart; hands off it eases back toward the middle, slowly enough that it
-- reads as the road straightening you out rather than a shove. Clamped so a kart that has been
-- rammed off the road cannot teach the assist that the grass is the line.
local LANE_MAX = 12
local LANE_LEARN_STEER = 0.25
local LANE_LEARN_TAU = 0.5
local LANE_RETURN_TAU = 4
-- YIELD. The player's own steer owns the kart for a beat AFTER it stops, not just while it is held.
-- Keyboard steer is only ever -1/0/+1, so without this every correction ends with the assist taking
-- the wheel back on the exact frame the key comes up -- which is the bit that reads as the car being
-- driven for you. Held out for YIELD_HOLD, then faded back over YIELD_EASE so the return is never a
-- step either. A level's floor still survives it: Full is meant to hold you on the road through a
-- steer, and that promise is not the yield's to break.
local YIELD_STEER = 0.15
local YIELD_HOLD = 0.6
local YIELD_EASE = 0.5
local yieldFor = 0
-- RACING LINE, precomputed per path (see buildLine). Studs the line may sit off centre at full lean.
-- Scales the shaped profile into studs. The profile's own peaks land around 0.2-0.4 after smoothing,
-- so this sits well above the studs actually reached and LANE_MAX is the real ceiling: measured over
-- the four maps it puts the line 4 to 8 studs off centre through a corner. RAISE IT once road widths
-- are known -- a real racing line uses most of the road, and this is sized off corner shape alone.
local LINE_STUDS = 20
-- Corner radius that counts as a "full" corner. Anything tighter is already at full lean.
local LINE_REF_RADIUS = 100
-- Arc either side of a point whose curvature decides how far OUTSIDE the line sits there. This is
-- what makes it out-in-out rather than just cutting: a corner ahead of you pushes the line wide, a
-- corner behind you keeps it wide on the exit, and only the corner you are IN pulls it to the apex.
local LINE_LOOK = 80
local LINE_IN = 1.0
local LINE_OUT = 0.8
-- The line is built on a path RESAMPLED to a fixed spacing, not on the authored nodes. Node spacing
-- runs 19 studs on Forest to 75 on Underwater, and every arc-length term here (the curvature window,
-- the look either side, the smoothing) has to mean the same distance on all of them. Built on raw
-- nodes the coarse maps cancelled the in and out terms against each other into a flat 1.5-stud line,
-- while Forest's hairpin rang between the two.
local LINE_RESAMPLE = 8
local LINE_CURV_STUDS = 50
local LINE_SMOOTH_STUDS = 40
-- The built line, indexed like path.positions, and a low-pass on reading it: nodes are 19-75 studs
-- apart depending on the map, so stepping node to node would move the target in visible jumps.
local lineOffsets: { number }? = nil
local lineSmoothed = 0
local LINE_TAU = 0.25
local laneOffset = 0
-- FEED-FORWARD window: the stretch of road whose own bend the assist matches before any error has
-- appeared. Scaled with speed so it is always about the same number of SECONDS of road -- a fixed
-- chord reads a corner too late at pace and invents one out of node jitter when crawling.
local FF_BASE = 18
local FF_PER_SPEED = 0.30
-- ...but never shorter than this many node spans. bendAhead splits its window in half and measures
-- the chord into the midpoint against the chord out of it, so a window that does not span two nodes
-- puts both chords on the same pair and reports a dead straight. Underwater (75 studs between nodes)
-- and Studs (72) are authored far coarser than Forest (19) and read as ZERO bend at every speed
-- until the window is floored to their spacing. Kept tight rather than safe: a longer floor smears
-- the corner across the straights either side of it, and on the coarse maps that halved the steer
-- the assist would ask for. The few nodes whose local spacing still degenerates are covered by the
-- smoothing below rather than by padding the window for all of them.
local FF_MIN_SPANS = 1.5
-- Low-pass on the feed-forward. Two jobs: it ramps the assist INTO a corner instead of stepping the
-- lock on at the node where the bend first reads, and it rides over the odd node whose spacing makes
-- bendAhead momentarily report nothing.
local FF_TAU = 0.15
local ffSmoothed = 0
-- 1 = ask for exactly the steer the corner needs. The level's gain and `room` still scale it down,
-- so this is only the ceiling of what feed-forward may contribute.
local FF_GAIN = 1
-- Mid-drift the NOSE is up to DriftMaxSlipAngle away from where the kart is actually going, and the
-- steer axis is feeding the sim's arc blend rather than a wheel angle. The assist reads the course
-- rather than the nose (below) so it is not chasing that gap, and eases off besides: the player has
-- committed to an arc the sim owns, and an assist arguing with it is what threw them off the road.
-- Mid-drift the NOSE is up to DriftMaxSlipAngle away from where the kart is actually going, and the
-- steer axis is feeding the sim's arc blend rather than a wheel angle. The assist reads the course
-- rather than the nose (below) so it is not chasing that gap, and eases off besides: the player has
-- committed to an arc the sim owns, and an assist arguing with it is what threw them off the road.
local DRIFT_SCALE = 0.3
local PATH_REFRESH = 1

local path: RoadPath.Path? = nil
local pathAt = 0
local pathFrom: Instance? = nil
local pathNodes = 0
local nodeIdx = 0
local pathSpacing = 0

-- The GameLogic of the map the local player is actually in. Same lookup as NavArrowController: the
-- arena for their layer, and only the legacy single-map path falls back to CurrentMap.
local function myGameLogic(): Instance?
	local arena = MatchLayer.arenaFor(MatchLayer.viewLayer(player))
	local gl = arena and arena:FindFirstChild("GameLogic")
	if gl then
		return gl
	end
	local current = Workspace:FindFirstChild("CurrentMap")
	return current and current:FindFirstChild("GameLogic", true)
end

-- Re-read once a second. The tracked index is dropped only when the chain actually CHANGES: indices
-- are positions in the ordered array, not the authored Index, so a node streaming in shifts every
-- entry after it and a carried index then names a different node. Dropping it every refresh instead
-- costs a full nearest-node rescan once a second -- and on a hairpin that rescan can land on the other
-- leg of the corner, which is a once-a-second chance of steering into the wall opposite.
-- Out-in-out from the curvature profile alone -- no corner segmentation, no apex search. The line at
-- a node is pulled INSIDE by the bend at that node and pushed OUTSIDE by the bend a corner-approach
-- either side of it. Before a corner only the ahead term is live, so the line runs wide; at the apex
-- the here term dominates, so it cuts; past the apex the behind term takes over and it runs wide
-- again on the exit. Robust where an apex search is not: a coarse node chain has no single sharpest
-- node to find, and guessing one wrong parks the player on the outside kerb mid-corner.
-- Even samples along the authored chain, plus where each original node landed among them.
local function resample(p: RoadPath.Path): ({ Vector3 }, { number })
	local pos = p.positions
	local n = #pos
	local segs = if p.loop then n else n - 1
	local pts: { Vector3 } = {}
	local nodeAt = table.create(n)
	local carry = 0
	for i = 1, segs do
		local a: Vector3 = pos[i]
		local b: Vector3 = pos[(i % n) + 1]
		nodeAt[i] = #pts + 1
		local d = (b - a).Magnitude
		if d > 1e-4 then
			local t = 0
			while t + (LINE_RESAMPLE - carry) <= d do
				t += LINE_RESAMPLE - carry
				carry = 0
				pts[#pts + 1] = a:Lerp(b, t / d)
			end
			carry += d - t
		end
	end
	if not p.loop then
		nodeAt[n] = math.max(#pts, 1)
	end
	return pts, nodeAt
end

local function boxBlur(src: { number }, radius: number, loop: boolean): { number }
	local n = #src
	local out = table.create(n)
	for i = 1, n do
		local sum, count = 0, 0
		for d = -radius, radius do
			local j = i + d
			if loop then
				j = ((j - 1) % n) + 1
			else
				j = math.clamp(j, 1, n)
			end
			sum += src[j]
			count += 1
		end
		out[i] = sum / count
	end
	return out
end

local function buildLine(p: RoadPath.Path): { number }?
	local pts, nodeAt = resample(p)
	local m = #pts
	if m < 8 then
		return nil
	end
	local even = { positions = pts, loop = p.loop } :: any
	local function wrap(i: number): number
		if p.loop then
			return ((i - 1) % m) + 1
		end
		return math.clamp(i, 1, m)
	end
	-- Signed curvature, normalised so a LINE_REF_RADIUS corner reads 1. bendAhead is reused rather
	-- than reimplemented so this carries the exact sign convention already verified against the maps.
	local k = table.create(m)
	for i = 1, m do
		k[i] = math.clamp(RoadPath.bendAhead(even, i, LINE_CURV_STUDS) * LINE_REF_RADIUS / LINE_CURV_STUDS, -1, 1)
	end
	k = boxBlur(k, math.max(1, math.round(LINE_SMOOTH_STUDS / LINE_RESAMPLE)), p.loop)
	local look = math.max(1, math.round(LINE_LOOK / LINE_RESAMPLE))
	local line = table.create(m)
	for i = 1, m do
		line[i] = LINE_IN * k[i] - LINE_OUT * 0.5 * (k[wrap(i - look)] + k[wrap(i + look)])
	end
	line = boxBlur(line, math.max(1, math.round(LINE_SMOOTH_STUDS / LINE_RESAMPLE)), p.loop)
	-- Back onto the authored node indices, which is what the tick loop tracks against.
	local byNode = table.create(#p.positions)
	for i = 1, #p.positions do
		byNode[i] = math.clamp(line[wrap(nodeAt[i] or 1)] * LINE_STUDS, -LANE_MAX, LANE_MAX)
	end
	return byNode
end

local function currentPath(): RoadPath.Path?
	local now = os.clock()
	if now - pathAt >= PATH_REFRESH then
		pathAt = now
		local gl = myGameLogic()
		local fresh = RoadPath.read(gl)
		local count = if fresh then #fresh.positions else 0
		if gl ~= pathFrom or count ~= pathNodes then
			nodeIdx = 0
			pathFrom, pathNodes = gl, count
			-- Only on a real change: this is O(nodes) and the refresh ticks every second.
			lineOffsets = if fresh then buildLine(fresh) else nil
		end
		path = fresh
		pathSpacing = if fresh then RoadPath.meanSpacing(fresh) else 0
		if fresh and not lineOffsets then
			lineOffsets = buildLine(fresh)
		end
	end
	return path
end

-- Follow the road's own direction, and separately close whatever gap has opened to the centreline.
-- Aiming straight at a point down the track instead (pure pursuit) is what cut corners: the further
-- ahead it looked the more the line it aimed along left the road.
local function steerAssist(input: any, state: any, stats: any)
	local level = ASSIST[MobileAssist.assistLevel()]
	if recovering then
		local inTutorial = player:GetAttribute("InTutorial") == true
		level = if inTutorial then RECOVERY.tutorial else RECOVERY.race
	end
	if not level or state.velocity < ASSIST_MIN_SPEED then
		ffSmoothed, laneOffset, lineSmoothed, yieldFor = 0, 0, 0, 0
		return
	end
	local p = currentPath()
	if not p then
		ffSmoothed, laneOffset, lineSmoothed, yieldFor = 0, 0, 0, 0
		return
	end
	local step = stats and stats.FixedDt or (1 / 60)
	local pos = state.position
	nodeIdx = RoadPath.track(p, pos, nodeIdx, TRACK_WINDOW)
	local here = p.positions[nodeIdx]
	if not here then
		return
	end
	local ahead = RoadPath.lookahead(p, nodeIdx, TANGENT_BASE + state.velocity * TANGENT_PER_SPEED)
	local dx, dz = ahead.X - here.X, ahead.Z - here.Z
	local len = math.sqrt(dx * dx + dz * dz)
	if len < 1 then
		return
	end
	local tx, tz = dx / len, dz / len
	-- How far RIGHT of the line the kart sits. Forward (fx, fz) has right (-fz, fx), per the same
	-- convention MathUtil.forwardFromYaw sets.
	local offX, offZ = pos.X - here.X, pos.Z - here.Z
	-- The corner's OWN steer, before any error exists. Everything above is a correction, and a
	-- correction can only ask for steer in proportion to how wrong the kart already is -- so through
	-- a constant curve it had to sit at a standing heading error to hold any lock at all, ran wide,
	-- and only pulled back once the player was off the line. That is the "it does not follow the
	-- road" part. bendAhead is the road's own heading change over the window; divided by the time to
	-- drive that window it IS the yaw rate to hold, and yawRateMagAt says what steer buys it.
	local ffStuds = math.max(FF_BASE + state.velocity * FF_PER_SPEED, pathSpacing * FF_MIN_SPANS)
	local avail = Steering.yawRateMagAt(state.velocity, stats)
	local ffRaw = 0
	if avail > 1e-3 then
		-- NOT negated, unlike the error term below. bendAhead documents itself as "+ = left", but its
		-- sign is the opposite of this file's tangentYaw space (atan2(tz, -tx)) -- checked against all
		-- four maps' RoadNodes, 273 corners, unanimous. Negated to match the err term it steers OUT of
		-- every corner, at full lock on the Forest hairpin.
		local bend = RoadPath.bendAhead(p, nodeIdx, ffStuds)
		ffRaw = math.clamp((bend * state.velocity / ffStuds) / avail, -1, 1) * FF_GAIN
	end
	ffSmoothed += (ffRaw - ffSmoothed) * (1 - math.exp(-step / FF_TAU))
	local ff = ffSmoothed

	-- The corner leans the LANE too, not just the steer: ff is already a signed "how much of the
	-- available lock this bend wants", + = right, so scaling it into studs puts the target line on the
	-- INSIDE of the bend by more the tighter it is, and back on centre down a straight. That is what
	-- makes the assist take a line through a corner instead of tracing the centreline round it.
	-- Deliberately NOT a full out-in-out racing line: that needs the apex located, and guessing it
	-- wrong parks the player on the outside kerb mid-corner. This only ever cuts toward the inside.
	local lineRaw = if lineOffsets then (lineOffsets[nodeIdx] or 0) else 0
	lineSmoothed += (lineRaw - lineSmoothed) * (1 - math.exp(-step / LINE_TAU))
	local apexBias = lineSmoothed
	local rightOff = tx * offZ - tz * offX
	-- A rescue steers to the middle; everything else steers to the player's own line.
	if recovering then
		laneOffset = 0
	elseif state.drift then
		-- FROZEN mid-slide, neither learned nor decayed. A drift holds steer by definition, so the
		-- lane would learn the outward slide as the line the player wanted and then stop correcting
		-- the very thing that puts them in the wall. The line they picked BEFORE committing stands.
	elseif math.abs(input.steer) >= LANE_LEARN_STEER then
		-- Learned RELATIVE to the corner's own lean, so a player holding a line through a bend teaches
		-- the assist their offset from the apex line rather than re-teaching it the corner.
		local learned = math.clamp(rightOff - apexBias, -LANE_MAX, LANE_MAX)
		laneOffset += (learned - laneOffset) * (1 - math.exp(-step / LANE_LEARN_TAU))
	else
		laneOffset += -laneOffset * (1 - math.exp(-step / LANE_RETURN_TAU))
	end
	local laneTarget = if recovering then 0 else apexBias + laneOffset
	-- Point slightly back across the line, by more the further off it we are and by less the faster we
	-- are going -- at speed a small angle already covers a lot of ground, and a big one is a spin.
	local tangentYaw = math.atan2(tz, -tx)
	local desired = tangentYaw + math.atan(CROSS_GAIN * (rightOff - laneTarget) / state.velocity)
	-- COURSE, not nose: state.velDirAngle is where the kart is actually travelling, and outside a drift
	-- the sim keeps it locked to yaw anyway, so this only differs where it has to.
	local err = MathUtil.shortestArcDelta(desired, state.velDirAngle)
	-- Yaw DECREASES as the kart turns right and steer is +1 to the right, so both terms carry the
	-- opposite sign to the angle they are closing.
	local want = math.clamp(ff + math.clamp(-err / MAX_ERR, -1, 1), -1, 1) * level.gain
	if state.drift then
		want = want * DRIFT_SCALE
	end
	-- A rescue never yields -- being lost is exactly when the player's own steer is the problem.
	if recovering or math.abs(input.steer) < YIELD_STEER then
		yieldFor = math.max(0, yieldFor - step)
	else
		yieldFor = YIELD_HOLD + YIELD_EASE
	end
	local yield = if yieldFor <= 0
		then 1
		elseif yieldFor >= YIELD_EASE then 0
		else 1 - yieldFor / YIELD_EASE
	-- Fills the lock the player left unused -- and only once they have actually been off the stick
	-- for a beat -- plus whatever authority this level keeps regardless. At floor 0 the assist can
	-- never argue with a deliberate line; above it, it can and will.
	local room = math.max((1 - math.min(math.abs(input.steer), 1)) * yield, level.floor)
	input.steer = math.clamp(input.steer + want * room, -1, 1)
end

-- The corner itself is the button. Enter on a committed, held turn at speed; hold through the thumb
-- easing off mid-corner; release when it straightens, which is what pays out the tier boost. The
-- hold/exit gap is the hysteresis -- without it a phone's steer jitter would flutter the drift on and
-- off and never bank a tier.
local AUTO_ENTER_STEER = 0.55
local AUTO_HOLD_STEER = 0.25
local AUTO_ENTER_TIME = 0.18
local AUTO_EXIT_TIME = 0.12

local autoHeld = false
local enterFor = 0
local exitFor = 0

local function autoDrift(input: any, state: any, stats: any)
	local mode = MobileAssist.driftMode()
	if mode ~= "auto" then
		autoHeld = false
		enterFor, exitFor = 0, 0
		-- Not just "no auto-drift": OFF takes the drift away from the sim outright, so a stray touch
		-- struct or a paired keyboard cannot start one on a device that has no control to end it with.
		if mode == "off" then
			input.drift = false
		end
		return
	end
	local dt = stats.FixedDt
	local mag = math.abs(input.steer)
	-- state.velocity is signed, so reversing never reads as fast enough.
	local fast = state.velocity > stats.DriftMinSpeed * 2
	if autoHeld then
		if mag >= AUTO_HOLD_STEER and fast then
			exitFor = 0
		else
			exitFor += dt
			if exitFor >= AUTO_EXIT_TIME then
				autoHeld = false
			end
		end
	elseif mag >= AUTO_ENTER_STEER and fast and input.throttle then
		enterFor += dt
		if enterFor >= AUTO_ENTER_TIME then
			autoHeld = true
			enterFor, exitFor = 0, 0
		end
	else
		enterFor = 0
	end
	input.drift = autoHeld
end

-- Called from OwnKartView's fixed step, between the input snapshot and Tick.run, so the sim sees one
-- ordinary Input struct and knows nothing about any of this.
function MobileAssist.applyInput(input: any, state: any, stats: any)
	steerAssist(input, state, stats)
	autoDrift(input, state, stats)
end

return MobileAssist
