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

local function pref(attr: string, default: string): string
	if not appliesHere() then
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
	return pref(ASSIST_ATTR, DEFAULTS.assist)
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
	light = { gain = 0.35, floor = 0 },
	strong = { gain = 0.7, floor = 0.15 },
	full = { gain = 1, floor = 0.4 },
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
local MAX_ERR = math.rad(35)
-- The chord the road's direction is measured over. SHORT, and it is the whole reason a corner works:
-- aiming at a point far ahead means aiming ACROSS the bend, so the assist steered through the outside
-- of every curve and put the player in the grass. This is long enough to see the corner coming and
-- short enough that the chord still lies on the road.
local TANGENT_BASE = 14
local TANGENT_PER_SPEED = 0.22
-- Cross-track pull, in offset-studs per stud/s of speed, before the atan squashes it. The atan is what
-- keeps a big offset (fell off the track, got rammed) a firm nudge rather than a full-lock yank.
local CROSS_GAIN = 2.4
-- Small: a far-index node can be spatially closer than the one actually ahead on a hairpin, and a
-- window wide enough to reach it lets the tracked position jump to the other leg of the corner.
local TRACK_WINDOW = 8
-- Below this the road direction is mostly noise (and a kart being nudged around on the grid would get
-- steered), so the assist stands down entirely.
local ASSIST_MIN_SPEED = 8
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
		end
		path = fresh
	end
	return path
end

-- Follow the road's own direction, and separately close whatever gap has opened to the centreline.
-- Aiming straight at a point down the track instead (pure pursuit) is what cut corners: the further
-- ahead it looked the more the line it aimed along left the road.
local function steerAssist(input: any, state: any)
	local level = ASSIST[MobileAssist.assistLevel()]
	if recovering then
		local inTutorial = player:GetAttribute("InTutorial") == true
		level = if inTutorial then RECOVERY.tutorial else RECOVERY.race
	end
	if not level or state.velocity < ASSIST_MIN_SPEED then
		return
	end
	local p = currentPath()
	if not p then
		return
	end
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
	local rightOff = tx * offZ - tz * offX
	-- Point slightly back across the line, by more the further off it we are and by less the faster we
	-- are going -- at speed a small angle already covers a lot of ground, and a big one is a spin.
	local tangentYaw = math.atan2(tz, -tx)
	local desired = tangentYaw + math.atan(CROSS_GAIN * rightOff / state.velocity)
	-- COURSE, not nose: state.velDirAngle is where the kart is actually travelling, and outside a drift
	-- the sim keeps it locked to yaw anyway, so this only differs where it has to.
	local err = MathUtil.shortestArcDelta(desired, state.velDirAngle)
	-- Yaw DECREASES as the kart turns right and steer is +1 to the right, so the correction carries the
	-- opposite sign to the error.
	local want = math.clamp(-err / MAX_ERR, -1, 1) * level.gain
	if state.drift then
		want = want * DRIFT_SCALE
	end
	-- Fills the lock the player left unused, plus whatever authority this level keeps regardless. At
	-- floor 0 the assist can never argue with a deliberate line; above it, it can and will.
	local room = math.max(1 - math.min(math.abs(input.steer), 1), level.floor)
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
	steerAssist(input, state)
	autoDrift(input, state, stats)
end

return MobileAssist
