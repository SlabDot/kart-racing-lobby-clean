--@title: TutorialService
--[[@description:
	The first race: in the hub it offers and launches one, and wherever the match runs it coaches by
	polling the player's own kart attributes. See docs/tutorial.md.
	`Done` is written when the tutorial LAUNCHES; `Completed` is the honest one the funnel reports.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)
local MatchLayer = require(Shared.MatchLayer)
local RoadPath = require(Shared.RoadPath)
local TutorialConfig = require(ReplicatedStorage.Config.TutorialConfig)
local KartHealthConfig = require(ReplicatedStorage.Config.KartHealthConfig)
local LobbyGuideConfig = require(ReplicatedStorage.Config.LobbyGuideConfig)
local RateLimit = require(Shared.RateLimit)
local Log = require(ReplicatedStorage.Scripts.Log)
local MatchModes = require(ReplicatedStorage.Config.MatchModes)
local AnalyticsConfig = require(ReplicatedStorage.Config.AnalyticsConfig)
local AbilityConfigs = require(ReplicatedStorage.Scripts.Abilities)
local AbilitySlotConfig = require(ReplicatedStorage.Scripts.Abilities.Util.AbilitySlotConfig)
local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")
local DataTemplate = require(game:GetService("ServerScriptService").Services.Core.DataService.DataTemplate)
local Analytics = Import("Analytics")
local MatchLaunch = Import("MatchLaunch")
local MatchService = Import("MatchService")
local Karts = require(Shared.Abilities.Util.Karts)
local Effects = require(Shared.Abilities.Util.Effects)
local MatchScene = require(Shared.MatchScene)
local Enums = require(Shared.Enums)
local KartRegistry = require(game:GetService("ServerScriptService").Services.KartService.Registry)
-- By path, NOT Import("KartService"): that is a FOLDER and Import indexes by module name, so the call throws.
local KartService = require(game:GetService("ServerScriptService").Services.KartService.Main)

local TutorialService = {}

local IN_TUTORIAL_ATTR = "InTutorial"
-- Read by the boot screen (ReplicatedFirst/LoadingScreen), which holds instead of lifting while it is up.
local MATCH_EXPECTED_ATTR = "MatchExpected"
local REACHED_REMOTE = "TutorialReached"
-- Mirrors BEWARE.CONFIG.SpawnBehind; if it moves there, every placed-wall distance below shifts with it.
local BEWARE_SPAWN_BEHIND = 14
-- Dev: pretend this session is the tutorial place. ServerInit reads it too, to stamp Workspace.RaceServer.
local SIM_ATTR = "Kart_ForceTutorialPlace"
local RETURN_REMOTE = "TutorialReturn"
local PROFILE_KEY = "Tutorial"
local PROFILE_WAIT = 20
-- The series round a quitter comes back to (the one after the round they left in); 0 = no resume.
local RESUME_FIELD = "ResumeRound"
-- Covers only the two PlayerAdded handlers running in either order, so it can stay short.
local PLAN_WAIT = 3
-- Must never outlive the hold being re-applied to the other two slots: a hung lesson keeps them locked.
local LESSON_TIMEOUT = TutorialConfig.LessonTimeout or TutorialConfig.LessonHold

type Coach = {
	player: Player,
	fired: { [string]: boolean },
	firedAt: { [string]: number },
	done: { [string]: boolean },
	lastLap: number,
	sawKart: boolean,
	sawKartAt: number?,
	sawParked: boolean,
	raceStarted: boolean,
	abilityWasReady: boolean,
	raceStartedAt: number?,
	-- The series round this coach last saw, and that round's green light. Every per-round gate measures
	-- from the second one: raceStartedAt is round ONE's, and stays it for the whole tutorial.
	round: number?,
	roundStartedAt: number?,
	sawParkedRound: boolean?,
	lesson: number,
	taught: number,
	startRound: number,
	resulted: boolean?,
	saidObjective: boolean?,
	driftLocked: boolean?,
	-- Road-node distance driven in the drift round (lapShareDriven), and the latch once it frees drift.
	driftRound: number?,
	driftDriven: number?,
	driftPathIdx: number?,
	driftPathProg: number?,
	driftFreed: boolean?,
	driftUnlockSaid: boolean?,
	-- The round whose unlock line has been said, so a re-entered Selection cannot repeat it.
	unlockSaid: number?,
	nextLessonAt: number?,
	lessonOpenedAt: number?,
	staged: boolean,
	stagedAt: number?,
	-- False on a STAGED lesson until its threat is in the world; cuedAt is what the completion timeout
	-- measures from, so the wait for the threat is not charged to the player's reaction time.
	cued: boolean,
	cuedAt: number?,
	slowUntil: number?,
	stageLog: string?,
	-- Bumped to retire an approach watcher: a repeat threat starts a new one.
	watch: number?,
	-- Where the last threat was dropped. The wall is built CLIENT-side, so the server never has the part.
	stageMark: Vector3?,
	hintUntil: number?,
	nextHintAt: number?,
	-- Nil means "never told BotDriver", so the first poll always sends the real answer.
	withholdKey: string?,
	effectLog: string?,
	awaitingAnswer: string?,
	hintedOnce: boolean?,
	shieldedLogged: boolean?,
	movedLogged: boolean?,
	stoppedSince: number?,
	stuckRescued: boolean?,
	phaseSeen: string?,
	pickedLogged: boolean?,
	stop: boolean,
}
local coaches: { [Player]: Coach } = {}

-- Milestones go through Log (Studio only); live keeps only the ABANDONED/EARLY LEAVE warns.
type Audit = {
	player: Player,
	joinedAt: number,
	step: string,
	stepIndex: number,
	stepAt: number,
	completed: boolean,
	stalled: boolean,
}
local audits: { [Player]: Audit } = {}

-- Match phase, not the kart: karts spawn parked during Selection, so Kart/Grid are order 0 — they
-- print, they never move the player forwards.
local STEP_ORDER: { [string]: number } = {
	Joined = 1,
	Voting = 2,
	Selection = 3,
	Picked = 4,
	Loading = 5,
	Countdown = 6,
	Go = 7,
	Moved = 8,
	Lesson = 9,
	Lap = 10,
	Round2 = 11,
	Round3 = 12,
	-- Above Round3: the bomb beat is round three's and gates on afterLap = 1.
	LessonsDone = 13,
	PostRace = 14,
	Finished = 15,
}
local STEP_MEANING: { [string]: string } = {
	Joined = "never reached the ability picker",
	Voting = "left during the map vote",
	Selection = "left WITHOUT choosing abilities",
	Picked = "chose abilities, then left before the map loaded",
	Loading = "left while the map was loading",
	Countdown = "left on the start grid, before the lights",
	Go = "left at the lights, never drove",
	Moved = "drove, then quit before the first lesson",
	Lesson = "quit part-way through the lessons",
	Lap = "quit after a lap, before the finish",
	Round2 = "quit during round two (the shield round)",
	Round3 = "quit during round three (the bomb round)",
	LessonsDone = "was taught everything, then quit before the finish",
	PostRace = "left from the results screen",
}
-- Below this they never actually raced, which reads differently from a quit.
local STEP_RACING = STEP_ORDER.Go
-- At or past this the first race is effectively over, so leaving is not a failure at all.
local STEP_DONE = STEP_ORDER.PostRace

-- Only up to Countdown: past that the player's own actions (Go / Moved / Lap / Finished) report it.
local PHASE_STEP: { [string]: string } = {
	[Enums.Phase.Voting] = "Voting",
	[Enums.Phase.Selection] = "Selection",
	[Enums.Phase.Loading] = "Loading",
	[Enums.Phase.Countdown] = "Countdown",
	[Enums.Phase.PostRace] = "PostRace",
}

local PHASE_FUNNEL: { [string]: string } = {
	[Enums.Phase.Loading] = "MapLoaded",
	[Enums.Phase.Countdown] = "Lights",
	[Enums.Phase.PostRace] = "RaceEnded",
}

-- A name built from a number with no step behind it (SeriesRound ticks past the last round) is skipped, never thrown.
local function numberedStep(player: Player, step: string)
	if table.find(AnalyticsConfig.Funnels.Tutorial.steps, step) then
		Analytics.funnel(player, "Tutorial", step)
	end
end

local function auditOf(player: Player): Audit
	local a = audits[player]
	if not a then
		local now = os.clock()
		a = { player = player, joinedAt = now, step = "Joined", stepIndex = 1, stepAt = now,
			completed = false, stalled = false }
		audits[player] = a
	end
	return a
end

local function who(player: Player): string
	return string.format("%s (%d)", player.Name, player.UserId)
end

-- A BARE print, deliberately outside the Log mute: Log is silent on a live server (Scripts/Log).
local function auditJoin(player: Player)
	local a = auditOf(player)
	a.joinedAt = os.clock()
	print(string.format("[Tutorial] %s went to the tutorial — %s", who(player),
		if MatchService:IsHubServer() then "in-lobby, watchable from this server" else "reserved tutorial server"))
	Log.printf("[Tutorial] JOIN %s | job=%s", who(player), game.JobId)
end

-- Longer than any phase takes on a healthy server; reported once per step, any milestone re-arms it.
local STALL_SECONDS = 120

local function mark(player: Player, step: string, detail: string?)
	local a = auditOf(player)
	local now = os.clock()
	a.stepAt = now
	a.stalled = false
	local order = STEP_ORDER[step] or 0
	if order > a.stepIndex then
		a.step, a.stepIndex = step, order
	end
	Log.printf("[Tutorial] %s %s%s | %.1fs in",
		who(player), step, if detail then " " .. detail else "", now - a.joinedAt)
end

local function auditLeave(player: Player)
	local a = audits[player]
	if not a then
		return
	end
	audits[player] = nil
	local secs = os.clock() - a.joinedAt
	local where = string.format("%s: %s", a.step, STEP_MEANING[a.step] or a.step)
	if a.completed then
		Log.printf("[Tutorial] LEAVE %s after finishing | %.0fs on this server", who(player), secs)
	elseif a.stepIndex >= STEP_DONE then
		Log.printf("[Tutorial] LEAVE %s | %s | %.0fs on this server", who(player), where, secs)
	else
		-- NO NAME AND NO TIMINGS in the warn: the log view only tallies identical messages, and a
		-- per-player line makes every row unique. Who and how long is the Log line beside it.
		local raced = a.stepIndex >= STEP_RACING
		Log.printf("[Tutorial] %s %s | %s | %.0fs at that step, %.0fs on this server",
			if raced then "EARLY LEAVE" else "ABANDONED",
			who(player), where, os.clock() - a.stepAt, secs)
		-- warn for BOTH: the tally is the point, and raising the abandon as an `error` only ranked a
		-- funnel report above every real fault in the log view.
		warn(string.format("[Tutorial] %s | %s", if raced then "EARLY LEAVE" else "ABANDONED", where))
	end
end

local function profile(player: Player, field: string): any
	return DataService:Get(player, { PROFILE_KEY, field })
end

local function setProfile(player: Player, field: string, value: any)
	DataService:Set(player, { PROFILE_KEY, field }, value)
end

-- Carries the keybind ACTION, never a key name: only the client knows what device this player is on.
local function say(player: Player, cue: TutorialConfig.Cue)
	Log.printf("[Tutorial] cue -> %s | id=%s action=%s slot=%s dur=%s",
		player.Name, tostring(cue.id), tostring(cue.action), tostring(cue.slot), tostring(cue.duration))
	Network:FireClient("TutorialCue", player, {
		kind = "cue",
		id = cue.id,
		action = cue.action,
		text = cue.text,
		actions = cue.actions, -- the client prefers this over `action`
		release = cue.release,
		next = cue.next,
		phases = cue.phases, -- the client holds the cue until one of these phases starts
		slot = cue.slot,
		duration = cue.duration,
	})
end

-- Only `lap` is a funnel step: the others are optional, and an optional step backfills to 100%.
local FUNNEL_STEP: { [string]: string } = { lap = "FirstLap" }
local CUSTOM_EVENT: { [string]: string } = { abilities = "TutorialAbilityUsed", drift = "TutorialDrift" }

local function complete(coach: Coach, id: string)
	if coach.done[id] then
		return
	end
	coach.done[id] = true
	local step = FUNNEL_STEP[id]
	if step then
		Analytics.funnel(coach.player, "Tutorial", step)
	end
	local event = CUSTOM_EVENT[id]
	if event then
		Analytics.custom(coach.player, event)
	end
end

local function fire(coach: Coach, trigger: string)
	local now = os.clock()
	for _, cue in TutorialConfig.cuesFor(trigger) do
		if cue.once then
			if coach.fired[cue.id] then
				continue
			end
		elseif now - (coach.firedAt[cue.id] or -math.huge) < TutorialConfig.CueRepeatGap then
			continue
		end
		coach.fired[cue.id] = true
		coach.firedAt[cue.id] = now
		local delay = cue.delay or 0
		if delay > 0 then
			task.delay(delay, function()
				if not coach.stop and coach.player.Parent == Players then
					say(coach.player, cue)
				end
			end)
		else
			say(coach.player, cue)
		end
	end
end

-- findByOwner answers from EVERY scene: a free-roam kart is never Parked, which reads as GO here.
local function matchKartOf(player: Player): Instance?
	local kart = Karts.findByOwner(player.UserId)
	if kart and MatchLayer.isMatch(kart:GetAttribute("MatchId")) then
		return kart
	end
	return nil
end

local function slotOf(kart: Instance, id: string): number?
	for i = 1, 3 do
		if kart:GetAttribute("Ability" .. i) == id then
			return i
		end
	end
	return nil
end

local function coolingIn(kart: Instance, slot: number): boolean
	local until_ = tonumber(kart:GetAttribute("Cd" .. slot .. "Until")) or 0
	return until_ > workspace:GetServerTimeNow()
end

-- A hold IS a cooldown on the slot; AbilityService stamps CdNHeld so the two can be told apart.
local function heldIn(kart: Instance, slot: number): boolean
	return kart:GetAttribute("Cd" .. slot .. "Held") == true
end

-- Direction of TRAVEL, not of the nose: mid-drift they differ, and everything placed "ahead" wants
-- travel. Falls back to yaw, as BotContact does, for a state the pose stream has never filled.
local function travelYaw(st: any): number
	local a = st.velDirAngle
	return if type(a) == "number" and a == a then a else st.yaw
end

-- Station opponents in front. Asked of the governor, not taken: a bot merely boosted is pulled back
-- to its station within a poll or two (docs/tutorial.md).
local function stationAhead(coach: Coach, lesson: any, on: boolean)
	local want = lesson.gatherAhead
	if not want then
		return
	end
	local BotGovernor = require(script.Parent.Parent.Bots.BotGovernor)
	local own = matchKartOf(coach.player)
	local kf = own and MatchScene.kartsFolder(own:GetAttribute("MatchId"))
	if not kf then
		return
	end
	-- THIS MATCH'S BOTS ONLY, both ways: the override table is module-wide and this server runs several
	-- matches at once, so a wholesale clear would un-stage another first-timer's beat.
	local staged = 0
	for _, k in kf:GetChildren() do
		if k:GetAttribute("SimBot") ~= true or k:GetAttribute("TeamId") ~= want.team then
			continue
		end
		local oid = k:GetAttribute("OwnerUserId")
		if typeof(oid) == "number" then
			BotGovernor.setGapOverride(oid, if on then want.gapLaps else nil)
			-- The boost performs the overtake; the station only stops the governor undoing it. The
			-- governor alone slews too slowly to cover ~135 studs inside a 12s lesson.
			if on then
				Effects.boost(k, want.boost or 0, want.boostSeconds or 0)
			else
				Effects.clear(k, "Boost")
			end
			staged += 1
		end
	end
	if not on then
		return
	end
	Log.printf("[Tutorial] stationed %d %s bot(s) at %.3f laps ahead for the %s lesson",
		staged, tostring(want.team), want.gapLaps, tostring(lesson.ability))
end

-- Returns the nearest bot passing the direction filter at ANY distance, so the caller can tell
-- "nobody there" from "there, but at the wrong range".
local function findStageBot(coach: Coach, lesson: any, anySide: boolean?, cone: number?): (Instance?, number)
	local own = matchKartOf(coach.player)
	local st = own and KartRegistry.stateByModel(own)
	if not (own and st) then
		return nil, math.huge
	end
	-- Sim forward is (-cos, 0, sin) of the motion angle; the kart's RightVector convention does not
	-- apply to server state, and Body is frozen here anyway.
	local heading = travelYaw(st)
	local fx, fz = -math.cos(heading), math.sin(heading)
	local kf = MatchScene.kartsFolder(own:GetAttribute("MatchId"))
	if not kf then
		return nil, math.huge
	end
	local best, bestDist = nil, math.huge
	for _, k in kf:GetChildren() do
		if k:GetAttribute("SimBot") ~= true then
			continue
		end
		if lesson.stageFrom and k:GetAttribute("TeamId") ~= lesson.stageFrom then
			continue
		end
		local bs = KartRegistry.stateByModel(k)
		if not bs then
			continue
		end
		local dx, dz = bs.position.X - st.position.X, bs.position.Z - st.position.Z
		local dist = math.sqrt(dx * dx + dz * dz)
		-- A cone, not a half-plane: 89 degrees off the nose is still "ahead" by a dot product, and a
		-- threat there is invisible until the corner opens and they are already on it.
		local wantCone = cone or lesson.stageCone
		if wantCone and not anySide and dist > 1e-3 then
			if (dx * fx + dz * fz) / dist <= wantCone then
				continue
			end
		end
		if dist < bestDist then
			best, bestDist = k, dist
		end
	end
	return best, bestDist
end

local function fireStage(coach: Coach, lesson: any, bot: Instance, dist: number): boolean
	local oid = bot:GetAttribute("OwnerUserId")
	if typeof(oid) ~= "number" then
		return false
	end
	-- A forced victim makes forceActivate skip the caster's ram window and driver-side Apply, which a
	-- DROPPED threat wants kept.
	local ctx = if lesson.stageAtPlayer == false then nil else { forcedVictimId = coach.player.UserId }
	-- forceActivate REFUSES by RETURNING false, so a successful pcall is not a fired shot.
	local ok, fired = pcall(function()
		return (Import("AbilityService").forceActivate(oid, lesson.stageAbility, ctx))
	end)
	if ok and fired == true then
		local bs = KartRegistry.stateByModel(bot)
		coach.stageMark = if bs then bs.position else nil
	end
	Log.printf("[Tutorial] stage %s from %s (%.0f studs) -> %s",
		tostring(lesson.stageAbility), tostring(bot:GetAttribute("BotLabel")), dist,
		if ok and fired == true then "FIRED" else ("refused: " .. tostring(fired)))
	return ok and fired == true
end

-- Reads the Effect_<name>_Until attribute Effects stamps: an effect no ability applies never reads true.
local function effectOn(kart: Instance, name: string?): boolean
	if type(name) ~= "string" then
		return false
	end
	local until_ = tonumber(kart:GetAttribute("Effect_" .. name .. "_Until")) or 0
	return until_ > workspace:GetServerTimeNow()
end

-- The KART slows, never the render clock: that slews inside a +-5% warp band against the server, so
-- scaling dt to fake bullet time would desync the pose stream.
local function beginSlowMo(coach: Coach, kart: Instance, lesson: any)
	local spec = lesson.slowMo
	if not spec then
		return
	end
	-- ONE WINDOW PER THREAT: the cue arrives inside it, and re-opening would double the crawl.
	if coach.slowUntil and coach.slowUntil > os.clock() then
		return
	end
	Effects.speedCap(kart :: Model, spec.factor, spec.seconds)
	coach.slowUntil = os.clock() + spec.seconds
	Network:FireClient("TutorialCue", coach.player, { kind = "slowmo", seconds = spec.seconds,
		focus = if lesson.cueAtDistance then coach.stageMark else nil })
	Log.printf("[Tutorial] slow-mo %.2fx for %.1fs", spec.factor, spec.seconds)
end

-- Must snap back on the cast: the cap applies airborne too, so a hop inside the slow lands short.
local function endSlowMo(coach: Coach)
	if not coach.slowUntil then
		return
	end
	coach.slowUntil = nil
	local kart = matchKartOf(coach.player)
	if kart then
		Effects.clear(kart :: Model, "SpeedCap")
	end
	Network:FireClient("TutorialCue", coach.player, { kind = "slowmo", seconds = 0 })
end

-- READY, not merely unlocked: primeRaceStart puts every slot on its real 8-24s cooldown at GO.
local function openLesson(coach: Coach, kart: Instance, lesson: any)
	Import("AbilityService").readyAbility(coach.player, lesson.ability)
	say(coach.player, { id = "lesson" .. coach.lesson, trigger = "lesson", action = nil,
		slot = slotOf(kart, lesson.ability), text = lesson.text, duration = 5 })
	coach.cued = true
	coach.cuedAt = os.clock()
	numberedStep(coach.player, `Lesson{coach.lesson}Cued`)
	-- A staged lesson that never found a spot is cued anyway, but must not slow time around empty road.
	if coach.staged or not lesson.stageAbility then
		beginSlowMo(coach, kart, lesson)
	end
	Log.printf("[Tutorial] lesson %d OPEN | ability=%s slot=%s",
		coach.lesson, tostring(lesson.ability), tostring(slotOf(kart, lesson.ability)))
end

-- Karts are not cover, and the props folder may still hold the last attempt's slab; both excluded.
local function canSee(coach: Coach, target: Vector3): boolean
	local own = matchKartOf(coach.player)
	local st = own and KartRegistry.stateByModel(own)
	if not (own and st) then
		return false
	end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	local ignore: { Instance } = { own }
	local layer = own:GetAttribute("MatchId")
	local kf = MatchScene.kartsFolder(layer)
	if kf then
		table.insert(ignore, kf)
	end
	local props = MatchScene.subFolder(layer, "Props")
	if props then
		table.insert(ignore, props)
	end
	params.FilterDescendantsInstances = ignore
	local from = st.position + Vector3.yAxis * 4
	local to = target + Vector3.yAxis * 4
	return workspace:Raycast(from, to - from, params) == nil
end

-- The mark is the CASTER's spot; BEWARE's slab sits ~14 studs nearer than that.
local function distanceToMark(coach: Coach): number?
	local mark = coach.stageMark
	if not mark then
		return nil
	end
	local own = matchKartOf(coach.player)
	local st = own and KartRegistry.stateByModel(own)
	if not st then
		return nil
	end
	local dx, dz = mark.X - st.position.X, mark.Z - st.position.Z
	return math.sqrt(dx * dx + dz * dz)
end

local function reachedStageMark(coach: Coach, lesson: any): boolean
	local want = tonumber(lesson.cueAtDistance)
	if not want then
		return true
	end
	local d = distanceToMark(coach)
	return d ~= nil and d <= want
end

-- PLACE THE THREAT at `dropAhead` studs, still cast BY a bot so the feed, art and sound are real. A
-- wall drops off the CASTER's rear, and BotGovernor will not leave a bot at a chosen distance.
local DROP_PROBE_UP, DROP_PROBE_DOWN = 25, 70
-- Roughly a kart's ride height, so a placed slab sits as high off the road as a kart-dropped one.
local DROP_RIDE_HEIGHT = 3
-- Fast enough for the taught jump to clear the slab, and within ~50 degrees of the road's direction.
local DROP_MIN_SPEED = 25
local DROP_ALONG_ROAD_DOT = 0.64

-- false = tried and missing, so a node-less map is asked exactly once.
local dropPaths: { [Player]: any } = setmetatable({}, { __mode = "k" }) :: any

local function dropRoadPath(player: Player, kart: Model): any
	local cached = dropPaths[player]
	if cached ~= nil then
		return if cached == false then nil else cached
	end
	local layer = kart:GetAttribute("MatchId")
	local arena = if typeof(layer) == "string" and #layer > 0 then MatchLayer.arenaFor(layer) else nil
	local logic = arena and arena:FindFirstChild("GameLogic")
	local path = if logic then RoadPath.read(logic) else nil
	dropPaths[player] = path or false
	return path
end

-- Share of a lap driven this round, summed along RoadNodes: reversing gives ground back, and a step over a
-- quarter lap in one poll is a respawn, not driving. A map with no road chain reads as a full lap.
local function lapShareDriven(coach: Coach, kart: Model, round: number): number
	if coach.driftRound ~= round then
		coach.driftRound, coach.driftDriven, coach.driftPathIdx, coach.driftPathProg = round, 0, nil, nil
	end
	local path = dropRoadPath(coach.player, kart)
	if not path then
		return 1
	end
	local st = KartRegistry.stateByModel(kart)
	local pos = st and st.position
	local n = #path.positions
	if typeof(pos) ~= "Vector3" or n < 2 then
		return (coach.driftDriven or 0) / math.max(n, 1)
	end
	local idx = RoadPath.track(path, pos, coach.driftPathIdx or 0, 6)
	local prog = RoadPath.progress(path, pos, idx)
	if coach.driftPathProg and coach.roundStartedAt then
		local step = RoadPath.loopDelta(prog, coach.driftPathProg, n)
		if math.abs(step) < n * 0.25 then
			coach.driftDriven = (coach.driftDriven or 0) + step
		end
	end
	coach.driftPathIdx, coach.driftPathProg = idx, prog
	return (coach.driftDriven or 0) / n
end

local function dropPlaced(coach: Coach, lesson: any): boolean
	local own = matchKartOf(coach.player)
	local st = own and KartRegistry.stateByModel(own)
	if not (own and st) then
		return false
	end
	local heading = travelYaw(st)
	local forward = Vector3.new(-math.cos(heading), 0, math.sin(heading))
	local ahead = tonumber(lesson.dropAhead) or 100
	-- The walk below advances in RACE direction, so for a reversing or spun player the slab would rise
	-- behind or beside them.
	if math.abs(st.velocity) < DROP_MIN_SPEED then
		return false
	end
	local path = dropRoadPath(coach.player, own)
	if path then
		local along = RoadPath.headingAt(path, st.position)
		if along and along:Dot(forward) < DROP_ALONG_ROAD_DOT then
			return false
		end
	end
	-- Walk the road PATH, not the heading: 100 studs of straight line leaves the track on any bend.
	local slabPos = st.position + forward * ahead
	local slabForward = forward
	if path then
		local idx = RoadPath.nearestIndex(path, st.position)
		slabPos = RoadPath.lookahead(path, idx, ahead)
		local tangent = RoadPath.headingAt(path, slabPos)
		if tangent then
			slabForward = tangent
		end
	end
	-- The origin sits PAST the slab by the ability's own spawn offset, since it drops behind itself.
	local originPos = slabPos + slabForward * BEWARE_SPAWN_BEHIND

	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	local ignore: { Instance } = { own }
	local layer = own:GetAttribute("MatchId")
	local kf = MatchScene.kartsFolder(layer)
	if kf then
		table.insert(ignore, kf)
	end
	local props = MatchScene.subFolder(layer, "Props")
	if props then
		table.insert(ignore, props)
	end
	params.FilterDescendantsInstances = ignore
	-- GROUND UNDER IT, or the slab rises out of a ditch, off a jump lip, or out of thin air over a gap.
	local ground = workspace:Raycast(originPos + Vector3.yAxis * DROP_PROBE_UP,
		Vector3.yAxis * -(DROP_PROBE_UP + DROP_PROBE_DOWN), params)
	if not ground then
		return false
	end
	if lesson.stageNeedsSight and not canSee(coach, slabPos) then
		return false
	end

	-- The position no longer matters, but the cast still needs an author: the feed names them and the
	-- art is their skin.
	local caster = (findStageBot(coach, { stageFrom = lesson.stageFrom }, true))
		or (findStageBot(coach, {}, true))
	local oid = caster and caster:GetAttribute("OwnerUserId")
	if typeof(oid) ~= "number" then
		return false
	end

	local at = Vector3.new(originPos.X, ground.Position.Y + DROP_RIDE_HEIGHT, originPos.Z)
	-- RightVector is "behind" to every ability reading a caster CFrame; the road tangent, not the
	-- player's heading, so on a bend the wall stands across the track.
	local dropCF = CFrame.fromMatrix(at, -slabForward, Vector3.yAxis)
	local ok, fired = pcall(function()
		return (Import("AbilityService").forceActivate(oid, lesson.stageAbility, { act = { dropCF = dropCF } }))
	end)
	if ok and fired == true then
		coach.stageMark = slabPos -- the SLAB, not the caster: distances below are to the thing they jump
	end
	Log.printf("[Tutorial] placed %s %.0f studs ahead (caster %s) -> %s", tostring(lesson.stageAbility),
		ahead, tostring(caster and caster:GetAttribute("BotLabel")),
		if ok and fired == true then "DROPPED" else ("refused: " .. tostring(fired)))
	return ok and fired == true
end

-- The client's own watcher for the same moment, which answers first at any real ping. The server loop
-- below stays as the deadline and the fallback for a client that never reports.
local function armClientWatch(coach: Coach, lesson: any)
	local want = lesson.gatherAhead
	Network:FireClient("TutorialCue", coach.player, {
		kind = "watch",
		token = coach.watch,
		mark = if lesson.cueAtDistance then coach.stageMark else nil,
		cueAt = tonumber(lesson.cueAtDistance),
		rescueAt = tonumber(lesson.autoAnswerAtDistance),
		team = if want then want.team else nil,
		count = if want then want.count or 2 else nil,
		withinStuds = if want then want.withinStuds or 140 else nil,
	})
end

local function disarmClientWatch(coach: Coach)
	Network:FireClient("TutorialCue", coach.player, { kind = "watch", stop = true })
end

-- Walked far faster than the 2Hz poll: at 138 studs/s a tick covers ~69 studs, so a distance gate
-- sampled at poll rate fires anywhere inside it. Order in: stageSettle, cueAtDistance, autoAnswerAtDistance.
local function watchApproach(coach: Coach, lesson: any)
	coach.watch = (coach.watch or 0) + 1
	local mine = coach.watch
	armClientWatch(coach, lesson)
	local castAt = os.clock()
	task.spawn(function()
		local deadline = castAt + TutorialConfig.StageTimeout + (tonumber(lesson.autoAnswerAfter) or 0)
		while not coach.stop and coach.watch == mine and os.clock() < deadline do
			local kart = matchKartOf(coach.player)
			local d = if kart then distanceToMark(coach) else nil
			if kart and d then
				local settled = os.clock() - castAt >= (tonumber(lesson.stageSettle) or 0)
				if not coach.cued and settled and d <= (tonumber(lesson.cueAtDistance) or 0) then
					openLesson(coach, kart :: Instance, lesson)
				end
				-- The CLOCK covers what distance cannot: a player who stopped, spun or left the line
				-- closes on nothing and would sit with the key up until the lesson timed out.
				local rescueAt = tonumber(lesson.autoAnswerAtDistance)
				local rescueAfter = tonumber(lesson.autoAnswerAfter)
				local waited = os.clock() - (coach.cuedAt or os.clock())
				if coach.cued and ((rescueAt and d <= rescueAt) or (rescueAfter and waited >= rescueAfter)) then
					endSlowMo(coach)
					Log.printf("[Tutorial] lesson %d AUTO-ANSWERED at %.0f studs (never pressed)",
						coach.lesson, d)
					Analytics.custom(coach.player, "TutorialLessonRescued", coach.lesson)
					task.wait(TutorialConfig.StageWatchInterval)
					Import("AbilityService").forceActivate(coach.player.UserId, lesson.ability)
					return
				end
			end
			task.wait(TutorialConfig.StageWatchInterval)
		end
	end)
end

-- The client hands over ONE bit; everything it could influence is re-derived here, and the token
-- rejects a stale beat. No rate limit: the token is single-use per moment and both branches are idempotent.
local function onClientReached(player: Player, payload: any)
	if type(payload) ~= "table" then
		return
	end
	local coach = coaches[player]
	if not coach or coach.stop or tonumber(payload.token) ~= coach.watch then
		return
	end
	local lesson = TutorialConfig.Lessons[coach.lesson]
	local kart = matchKartOf(player)
	if not lesson or not kart then
		return
	end
	local what = payload.what
	if what == "cue" then
		if coach.cued then
			return
		end
		-- The settle gate stays server-side: whether the THREAT has finished arriving is this side's fact.
		if lesson.stageAbility and os.clock() - (coach.stagedAt or 0) < (tonumber(lesson.stageSettle) or 0) then
			return
		end
		openLesson(coach, kart, lesson)
	elseif what == "rescue" then
		if not coach.cued or not lesson.autoAnswerAtDistance then
			return
		end
		endSlowMo(coach)
		Log.printf("[Tutorial] lesson %d AUTO-ANSWERED (client watcher)", coach.lesson)
		Analytics.custom(player, "TutorialLessonRescued", coach.lesson)
		coach.watch = (coach.watch or 0) + 1 -- retire the server loop; the beat is answered
		Import("AbilityService").forceActivate(player.UserId, lesson.ability)
	end
end

-- Staging for a threat that TRAVELS to the player, where only "somewhere they can see" matters; a
-- wall has to be placed instead (dropPlaced). This half carries the band, the cone and the boost.
local function fireFromBot(coach: Coach, lesson: any, openFor: number, due: boolean): boolean
	local relaxed = openFor >= TutorialConfig.StageSetupSeconds
	local anySide = lesson.stageAheadOptional == true and relaxed
	-- WIDENS rather than switching off: on a twisty map a 20-degree window can stay empty for the whole
	-- beat, and "they saw it coming" is carried by stageNeedsSight, which never relaxes.
	local cone = if relaxed and lesson.stageCone
		then lesson.stageCone * TutorialConfig.StageConeRelax
		else nil
	local bot, dist = findStageBot(coach, lesson, anySide, cone)
	local floor = tonumber(lesson.stageMinRange) or 0
	local ceiling = tonumber(lesson.stageRange) or TutorialConfig.StageRange

	local where = if not bot then "none" elseif dist < floor then "close"
		elseif dist > ceiling then "far" else "band"
	if where == "band" and lesson.stageNeedsSight and not anySide then
		local bs = bot and KartRegistry.stateByModel(bot)
		if not (bs and canSee(coach, bs.position)) then
			where = "blind"
		end
	end

	-- A player who is winning has the partner BEHIND them, where nothing can be staged; boost them up.
	local nudge = bot
	if not nudge and lesson.stageLeadBoost then
		nudge = (findStageBot(coach, lesson, true, nil))
		if nudge then
			where = "behind"
		end
	end

	if where ~= coach.stageLog then
		coach.stageLog = where
		Log.printf("[Tutorial] lesson %d stage: %s (%.0f studs, band %.0f-%.0f)",
			coach.lesson, where, if bot then dist else -1, floor, ceiling)
	end

	if bot and due and where == "band" and fireStage(coach, lesson, bot, dist) then
		return true
	end
	-- Never past the ceiling: bringing them back is the governor's job, and a boost pushes the wrong way.
	if nudge and lesson.stageLeadBoost and not coach.staged and where ~= "far" then
		Effects.boost(nudge :: Model, lesson.stageLeadBoost, TutorialConfig.PollInterval * 1.5)
	end
	return false
end

local function runStage(coach: Coach, kart: Instance, lesson: any, openFor: number)
	local since = os.clock() - (coach.stagedAt or 0)
	local due = not coach.staged or (lesson.stageRepeat ~= nil and since >= lesson.stageRepeat)

	local fired = if lesson.dropAhead
		then (due and dropPlaced(coach, lesson))
		else fireFromBot(coach, lesson, openFor, due)
	if not fired then
		return
	end

	coach.staged = true
	coach.stagedAt = os.clock()
	-- Time drops as the threat LANDS, not as the cue does: cueing first is an instruction about empty road.
	beginSlowMo(coach, kart, lesson)
	if lesson.cueAtDistance then
		watchApproach(coach, lesson)
	end
end

-- Held rather than left to its own recharge: a HOLD draws veiled with no countdown (AbilitySlots reads
-- CdNHeld), where a real cooldown would count down and then snap to ready as the lesson opens.
-- Topped up off holdLeft, never the slot's cooling time, and only as the hold runs down: each call
-- re-stamps a replicated attribute, and a cast ability's own long recharge would mask a lapsed hold.
local function holdUntaught(coach: Coach)
	local Ability = Import("AbilityService")
	-- EVERY LESSON ALREADY PAST, not just the open one. The beats are spread over the rounds of a
	-- series, so holding all but the current ability re-veiled what the player was taught last round
	-- and left them with an empty bar until the next beat cued. A stalled lesson moves the cursor too,
	-- which is deliberate: it must not lock its ability away for the rest of the tutorial.
	local free: { [string]: boolean } = {}
	for index, past in TutorialConfig.Lessons do
		if index < coach.lesson then
			free[past.ability] = true
		end
	end
	local lesson = TutorialConfig.Lessons[coach.lesson]
	if coach.cued and lesson then
		free[lesson.ability] = true
	end
	for _, id in TutorialConfig.AllowedAbilities do
		if free[id] then
			-- RELEASED, not just left alone: the hold from the round that taught it is still running, and
			-- dropping out of the re-stamp above only means it expires 30s into the next round.
			if Ability.holdLeft(coach.player, id) > 0 then
				Ability.holdAbility(coach.player, id, 0)
			end
		elseif Ability.holdLeft(coach.player, id) < TutorialConfig.LessonHold * 0.5 then
			Ability.holdAbility(coach.player, id, TutorialConfig.LessonHold)
		end
	end
end

local function sayObjective(coach: Coach, justClosed: number)
	if coach.saidObjective or justClosed ~= TutorialConfig.ObjectiveAfterLesson then
		return
	end
	if type(TutorialConfig.ObjectiveText) ~= "string" or #TutorialConfig.ObjectiveText == 0 then
		return
	end
	coach.saidObjective = true
	Network:FireClient("TutorialCue", coach.player, { kind = "text",
		text = TutorialConfig.ObjectiveText, duration = TutorialConfig.ObjectiveSeconds })
end

local function runLessons(coach: Coach, kart: Instance)
	local lesson = TutorialConfig.Lessons[coach.lesson]
	if not lesson or not coach.raceStarted then
		return
	end
	local Ability = Import("AbilityService")
	holdUntaught(coach)

	if not coach.lessonOpenedAt then
		-- ONE BEAT PER ROUND: a lesson waits for its own round, and the round boundary is its gap.
		if (lesson.round or 1) > (coach.round or 1) then
			return
		end
		-- THIS round's green light, and for a later round there is no substitute for it. SeriesRound
		-- ticks over at the START of the break, while the player is still rolling to a stop from the
		-- round they just finished -- so falling back to the race's own start (long past) opened the
		-- beat there: a rocket staged at someone who was not racing, before the next grid existed.
		-- Round one has no earlier light to wait for and is the only one allowed the fallback.
		local from = if (coach.round or 1) > 1
			then coach.roundStartedAt
			else (coach.roundStartedAt or coach.raceStartedAt)
		if not from or os.clock() - from < TutorialConfig.FirstLessonDelay then
			return
		end
		if coach.nextLessonAt and os.clock() < coach.nextLessonAt then
			return
		end
		-- afterLap only ever DELAYS: the sequence still runs in order, and LapWaitCeiling gives up on a
		-- player who never completes one.
		if lesson.afterLap and coach.lastLap < lesson.afterLap
			and os.clock() - from < TutorialConfig.LapWaitCeiling
		then
			return
		end
		coach.lessonOpenedAt = os.clock()
		coach.staged = not lesson.stageAbility
		coach.stagedAt, coach.stageMark, coach.stageLog = nil, nil, nil
		coach.cued = false
		-- A staged lesson opens SILENTLY with its ability still locked; runStage cues once the threat
		-- is in the world.
		stationAhead(coach, lesson, true)
		if lesson.gatherAhead then
			-- Open on the SHOT, not the clock: the bots are still overtaking here. The client says when
			-- they are actually in front, and StageTimeout below opens it if that never happens.
			coach.watch = (coach.watch or 0) + 1
			coach.stagedAt = os.clock()
			armClientWatch(coach, lesson)
		elseif not lesson.stageAbility then
			openLesson(coach, kart, lesson)
		end
		return -- never test completion on the opening frame: the release above reads as ready
	end

	local openFor = os.clock() - coach.lessonOpenedAt
	if lesson.stageAbility then
		runStage(coach, kart, lesson, openFor)
	end

	local slot = slotOf(kart, lesson.ability)

	-- Nothing below may run before the cue: a held slot IS on cooldown, so the completion test would
	-- read the hold as a cast. Backstop for watchApproach, which normally gets here first.
	if not coach.cued then
		if (coach.staged and reachedStageMark(coach, lesson)) or openFor > TutorialConfig.StageTimeout then
			openLesson(coach, kart, lesson)
		end
		return
	end

	local used = slot ~= nil and coolingIn(kart, slot)
	-- Since being TOLD, not since the lesson opened: a staged lesson spends its opening seconds
	-- arranging the threat, which must not be charged to the player's reaction time.
	local answerFor = os.clock() - (coach.cuedAt or coach.lessonOpenedAt)
	-- Everything that can never complete must time out: a hung lesson holds the other two abilities
	-- for the rest of the race.
	local stalled = ((not coach.staged or slot == nil) and answerFor > TutorialConfig.StageTimeout)
		or answerFor > LESSON_TIMEOUT
	if not (used or stalled) then
		return
	end

	Log.printf("[Tutorial] lesson %d END | %s (ability=%s, %.1fs since cue)",
		coach.lesson, if used then "used" else "STALLED", tostring(lesson.ability), answerFor)
	if used then
		coach.taught += 1
	end
	-- Custom, not a funnel step: a player can finish having answered none, so a step reads 100%.
	Analytics.custom(coach.player, if used then "TutorialLessonTaught" else "TutorialLessonStalled",
		coach.lesson)
	mark(coach.player, "Lesson", string.format("%d/%d %s (%s)", coach.lesson, #TutorialConfig.Lessons,
		if used then "answered" else "STALLED", tostring(lesson.ability)))
	endSlowMo(coach)
	-- Before the cursor moves: the next lesson stages off the profile's real gaps, and an opponent
	-- left parked in front fires the next beat from the wrong side of the player.
	stationAhead(coach, lesson, false)
	disarmClientWatch(coach)
	coach.watch = (coach.watch or 0) + 1
	coach.lesson += 1
	coach.lessonOpenedAt = nil
	-- The INCOMING lesson's gap: coach.lesson has already moved on, and the wait belongs to the beat
	-- it is buying room for.
	local incoming = TutorialConfig.Lessons[coach.lesson]
	coach.nextLessonAt = os.clock() + ((incoming and incoming.gap) or TutorialConfig.LessonGap)
	sayObjective(coach, coach.lesson - 1)
	coach.staged, coach.stagedAt, coach.stageMark, coach.stageLog = false, nil, nil, nil
	coach.cued, coach.cuedAt = false, nil
	if TutorialConfig.Lessons[coach.lesson] then
		return
	end

	-- A sequence that only ever timed out must not tick it (docs/tutorial-design).
	if coach.taught >= #TutorialConfig.Lessons then
		complete(coach, "abilities")
	end
	-- The mid-race gate, and it does NOT care whether they answered any: the question it settles is
	-- who was still driving when the lessons ran out. How many landed is TutorialLessonTaught.
	Analytics.funnel(coach.player, "Tutorial", "LessonsDone",
		{ taught = coach.taught, of = #TutorialConfig.Lessons })
	mark(coach.player, "LessonsDone", string.format("%d/%d answered",
		coach.taught, #TutorialConfig.Lessons))
	Network:FireClient("TutorialCue", coach.player, { kind = "cue", clearHud = true, text = "" })
	-- Safe on the ability just cast: a release drops only the lesson LOCK, leaving its own recharge.
	for _, id in TutorialConfig.AllowedAbilities do
		Ability.holdAbility(coach.player, id, 0)
	end
end

-- A STOPPED PLAYER. Two stages off one condition: show the throttle key, and if that does not get
-- them going, put the kart back on the road.
--
-- In that order deliberately. A first-timer who simply has not worked out the accelerator learns
-- something from the key; one wedged in scenery cannot act on it at all. Rescuing immediately would
-- teach the first player nothing and would fire constantly on the second's every scrape.
--
-- "Not moving" is the whole test — no off-road check. A player parked in the middle of the track and
-- one buried in a rock both need the same two things, and speed is a fact the server already has off
-- the pose stream, where "off the road" would be a new query that can disagree with the sim.

-- Immune to the admin toybox, as ranked is (RankGuard.protects): a first race is a scripted lesson.
-- The ATTRIBUTE, not the match's mode -- it goes up before the match exists, so a mode lookup is blind.
function TutorialService.protects(player: Player): boolean
	return player:GetAttribute(IN_TUTORIAL_ATTR) == true
end

-- The same answer off the PLAYER, for the window where there is no kart yet: Selection runs before the
-- grid is built, and the ability picker is decided there.
function TutorialService.roundFor(player: Player): number
	local layer = player:GetAttribute(MatchLayer.KART_ATTR)
	if not MatchLayer.isMatch(layer) then
		return 1
	end
	-- FIND-only, like watchPhase: MatchScene.scene() is create-or-get on the server, and a reader has no
	-- business building a scene folder for a match that has not made one yet.
	local root = workspace:FindFirstChild(MatchScene.MATCHES_ROOT)
	local scene = root and root:FindFirstChild(MatchScene.sceneId(layer))
	local n = scene and tonumber(scene:GetAttribute("SeriesRound"))
	return if type(n) == "number" and n >= 1 then math.floor(n) else 1
end

-- ONE NEW ABILITY PER ROUND. The picker draws only the slots this round has reached; this is the half
-- that makes it true, because the client only ever sends intent. Round 1 hands them slot 1 and withholds
-- the rest, round 2 opens slot 2, and so on.
function TutorialService.lockedSlots(player: Player): { number }?
	if player:GetAttribute("InTutorial") ~= true then
		return nil
	end
	local open = math.clamp(TutorialService.roundFor(player), 1, AbilitySlotConfig.DEFAULT_SLOTS)
	local locked: { number } = {}
	for slot = open + 1, AbilitySlotConfig.DEFAULT_SLOTS do
		table.insert(locked, slot)
	end
	return if #locked > 0 then locked else nil
end

-- Which round of the series the kart's match is on. Match publishes it onto the scene folder for the
-- plate; a mode with no series never writes one, which reads as round 1.
local function roundOf(kart: Instance): number
	local layer = kart:GetAttribute("MatchId")
	local scene = if typeof(layer) == "string" and #layer > 0 then MatchScene.scene(layer) else nil
	local n = scene and tonumber(scene:GetAttribute("SeriesRound"))
	return if type(n) == "number" and n >= 1 then math.floor(n) else 1
end

local function applyWithheld(coach: Coach, kart: Instance)
	local layer = kart:GetAttribute("MatchId")
	if type(layer) ~= "string" then
		return
	end
	-- GATE 1, and it outranks everything below: a round that must have no incoming at all silences the
	-- field outright rather than naming abilities. Re-asserted every poll because the round moves.
	local silent = (coach.round or 1) < (TutorialConfig.BotsSilentUntilRound or 0)
	Import("BotDriver").muteAbilities(layer, silent)

	-- GATE 2: is the answer actually in their hand right now? Read off the same slot cooldown the bar
	-- draws, so "the card is lit" and "a bot may attack me" are the same fact rather than two clocks
	-- that can disagree. A missing slot counts as NOT ready — better a quiet race than one that hits a
	-- player who never had the ability at all.
	local answer = TutorialConfig.AnswerAbility
	local slot = if type(answer) == "string" then slotOf(kart, answer) else nil
	local answerReady = slot ~= nil and not coolingIn(kart, slot)
	local hold = coach.lesson < (TutorialConfig.WithholdUntilLesson or 0) or not answerReady

	-- THE BANNED SET IS NEVER RELEASED. A wall BLOCKS rather than hits, so a partner dropping its own
	-- BEWARE off its rear bumper, 40 studs up the road, is a hazard with no answer and no cue -- and it
	-- arrives through none of the staging: no range band, no approach watcher, no slow-mo.
	-- A lesson's own cast goes through forceActivate, which this gate does not touch.
	local set: { string } = {}
	for _, id in TutorialConfig.BotBannedAbilities or {} do
		table.insert(set, id)
	end
	if hold then
		for _, id in TutorialConfig.WithheldBotAbilities or {} do
			table.insert(set, id)
		end
	end
	-- Edge-triggered on the SET, not on the gate: with a permanent half, `hold` alone stopped
	-- describing what the bots are actually holding.
	local key = table.concat(set, ",")
	if coach.withholdKey == key then
		return
	end
	coach.withholdKey = key
	Import("BotDriver").withholdAbilities(layer, if #set > 0 then set else nil)
	Log.printf("[Tutorial] bots may not cast {%s} | %s ready=%s lesson=%d",
		key, tostring(answer), tostring(answerReady), coach.lesson)
end

local function runStuck(coach: Coach, kart: Instance, st: any)
	if not coach.raceStarted or kart:GetAttribute("Parked") == true
		or KartHealthConfig.recentlyKnocked(kart, workspace:GetServerTimeNow()) then
		coach.stoppedSince = nil
		return
	end
	-- KartState.velocity is a SCALAR: SIGNED along-track speed, not a Vector3 — so this reads the sign,
	-- not the magnitude. Missing state reads as moving, so a gap in the pose stream can never trigger
	-- a rescue on its own.
	--
	-- TWO TESTS, because "not getting anywhere" and "not moving at all" are different problems:
	--   forward  — signed, so REVERSING counts as stuck. A player backing up for four seconds has not
	--              found the accelerator, and abs() called that "moving" and said nothing.
	--   still    — magnitude, for the rescue. Repositioning someone who is actively reversing out of
	--              trouble under their own steam would be taking the car off them mid-recovery.
	local vel = st and st.velocity
	local signed = if type(vel) == "number" then vel else math.huge
	local goingForward = signed > TutorialConfig.StuckSpeed
	local still = math.abs(signed) <= TutorialConfig.StuckSpeed
	if goingForward then
		if coach.stoppedSince then
			Log.printf("[Tutorial] moving again after %.1fs", os.clock() - coach.stoppedSince)
		end
		coach.stoppedSince = nil
		coach.stuckRescued = false
		return
	end
	local now = os.clock()
	if not coach.stoppedSince then
		coach.stoppedSince = now
		return
	end
	local stalledFor = now - coach.stoppedSince
	if stalledFor >= TutorialConfig.StuckHintSeconds then
		fire(coach, "stopped") -- CueRepeatGap keeps this from firing every poll
	end
	if still and stalledFor >= TutorialConfig.StuckRescueSeconds and not coach.stuckRescued then
		-- Respect the shared recovery cooldown: this is the same budget a manual unstuck spends, and
		-- ignoring it would let the tutorial reposition a kart faster than the anticheat expects.
		if KartService:RecoveryCooldownRemaining(coach.player) <= 0 then
			coach.stuckRescued = true -- once per stop, not every poll until they move
			local ok = KartService:RecoverToTrack(coach.player, "stalled in the first race")
			KartService:StampRecovery(coach.player)
			Log.printf("[Tutorial] stuck %.1fs -> RecoverToTrack: %s", stalledFor, tostring(ok))
			-- custom, not a funnel step: being rescued is a thing that happened TO a run, not a stage
			-- of it, and threading it into the ordered list would make every rescued player read as
			-- having reached a later step than they did.
			Analytics.custom(coach.player, "TutorialStuckRescue", stalledFor)
		end
	end
end

-- Drop a reactive pointer. Kept separate because two things retire one — its own hold expiring, and
-- the lesson runner taking the pointer back — and both have to leave the client in the same state.
-- Take down whatever is on screen, whoever raised it. There is ONE pointer, so this is also how a
-- lesson cue comes down -- unlike clearHint, which deliberately refuses to touch a live lesson.
local function clearCue(coach: Coach)
	coach.hintUntil = nil
	Network:FireClient("TutorialCue", coach.player, { kind = "cue", clearHud = true, text = "" })
end

local function clearHint(coach: Coach)
	if not coach.hintUntil then
		return
	end
	coach.hintUntil = nil
	-- `clearHud` takes down WHATEVER pointer is up, not just ours — there is one pointer. So if a
	-- lesson has since put its own card up, our hint expiring must not take it with it; the lesson
	-- clears its own when it ends.
	if coach.lessonOpenedAt and coach.cued then
		return
	end
	Network:FireClient("TutorialCue", coach.player, { kind = "cue", clearHud = true, text = "" })
end

-- COACHING AFTER THE SCRIPT. The three lessons teach three abilities in a fixed order; this keeps
-- teaching for the rest of the race. Anything hostile that lands on the player lights up the ability
-- that answers it — the same card pulse and arrow a lesson uses, still no text.
--
-- Three rules keep it from becoming noise, and each is a mistake this tutorial has already made once:
--   * A LIVE LESSON OWNS THE POINTER. Lesson 3 is itself a reaction to the magnet; a second pointer
--     arguing with it is the "systems infighting" shape all over again.
--   * NEVER POINT AT A CARD THEY CANNOT PRESS. A held or recharging Shield is skipped outright —
--     during lessons 1 and 2 it is held, which is exactly when this must stay quiet.
--   * ONE AT A TIME, WITH A GAP. A busy race lands several effects a second.
-- Every hostile window live on this kart right now, by KIND ("Slip", "SpeedCap", ...). Enumerated
-- from the attributes rather than from a list we maintain, so it reports what the server actually
-- stamped — which is the one thing a Reactions row can be wrong about. Naming the wrong kind is how
-- the slime hint silently never fired: the row said Slow, the ability stamps Slip.
local function liveEffects(kart: Instance): { string }
	local now = workspace:GetServerTimeNow()
	local out: { string } = {}
	for name, value in kart:GetAttributes() do
		local kind = string.match(name, "^Effect_(.+)_Until")
		if kind and typeof(value) == "number" and value > now then
			table.insert(out, kind)
		end
	end
	table.sort(out)
	return out
end

local function runReactions(coach: Coach, kart: Instance)
	local now = os.clock()
	if coach.hintUntil and now >= coach.hintUntil then
		clearHint(coach)
	end
	local answer = TutorialConfig.AnswerAbility
	local answerSlot = if type(answer) == "string" then slotOf(kart, answer) else nil

	-- A LESSON TEACHING THE SAME ABILITY already owns that card, so a second pointer at it would be
	-- the sequence arguing with itself. Any OTHER lesson does not block this: being hit while learning
	-- the boost is exactly when "press the shield" needs saying, and staying silent there was why the
	-- hint felt like it only existed after the script finished.
	--
	-- Note this drops our own bookkeeping instead of calling clearHint: clearHint sends `clearHud`,
	-- which would wipe the LESSON'S pointer as well as ours.
	local lesson = TutorialConfig.Lessons[coach.lesson]
	if coach.lessonOpenedAt and lesson and lesson.ability == answer then
		coach.hintUntil = nil
		return
	end
	-- Only "a hint is already up" stops another. With ReactionGap at 0 in the tutorial this means the
	-- pointer returns the moment the last one expires while an effect is still riding them, and lands
	-- again on the very next hit.
	if coach.hintUntil or now < (coach.nextHintAt or 0) then
		return
	end
	-- ANSWERED? The ability we pointed at has gone on cooldown since we asked, which on a slot the
	-- player owns can only mean they pressed it. One funnel step per race: this is "the loop landed",
	-- not "how often".
	local pending = coach.awaitingAnswer
	if pending then
		local pendingSlot = slotOf(kart, pending)
		-- A HOLD is not an answer. The lesson runner can drop a hold onto this very slot moments after
		-- a reaction pointed at it, and a hold reads as a cooldown — so without the CdNHeld check the
		-- funnel would record a player as having shielded when the tutorial had merely taken the
		-- ability away from them.
		if pendingSlot and coolingIn(kart, pendingSlot) and not heldIn(kart, pendingSlot) then
			coach.awaitingAnswer = nil
			if not coach.shieldedLogged then
				coach.shieldedLogged = true
				-- A custom event, not a funnel step: plenty of players finish without ever answering one,
				-- and as a step every one of them would have been counted as having done it.
				Analytics.custom(coach.player, "TutorialShielded")
				Log.printf("[Tutorial] %s ANSWERED with %s", coach.player.Name, pending)
			end
		end
	end

	-- What is ON them, printed only when it CHANGES (this polls at 2Hz). This is the line that says
	-- "you were hit by X" in the server's own words, so a hint that never fires can be read straight
	-- off it: if X appears here and no reaction line follows, no row covers X.
	local live = liveEffects(kart)
	local liveKey = table.concat(live, ",")
	if liveKey ~= coach.effectLog then
		coach.effectLog = liveKey
		if #live > 0 then
			local covered = {}
			for _, r in TutorialConfig.Reactions do
				covered[r.effect] = true
			end
			local unknown: { string } = {}
			for _, kind in live do
				if not covered[kind] then
					table.insert(unknown, kind)
				end
			end
			Log.printf("[Tutorial] effects on you: {%s}%s", liveKey,
				if #unknown > 0 then (" | NO REACTION ROW for {" .. table.concat(unknown, ", ") .. "}") else "")
		end
	end

	for _, reaction in TutorialConfig.Reactions do
		if not effectOn(kart, reaction.effect) then
			continue
		end
		local slot = if reaction.ability == answer then answerSlot else slotOf(kart, reaction.ability)
		-- Never point at a card they cannot press. coolingIn covers a lesson HOLD too — a hold IS a
		-- cooldown on that slot — so this cannot light up an ability the sequence is keeping from them.
		if not slot then
			Log.printf("[Tutorial] reaction %s: %s is not on the bar", reaction.effect, reaction.ability)
			continue
		end
		if coolingIn(kart, slot) then
			Log.printf("[Tutorial] reaction %s: %s not ready", reaction.effect, reaction.ability)
			continue
		end
		-- ONCE A RACE. "You were hit, press this" is a lesson, and a lesson repeats as nagging: after the
		-- first pointer every later hit is just a hit, answered or not.
		if coach.hintedOnce then
			return
		end
		Log.printf("[Tutorial] reaction %s -> point at %s (slot %d)", reaction.effect, reaction.ability, slot)
		coach.hintedOnce = true
		coach.awaitingAnswer = reaction.ability
		say(coach.player, { id = "react_" .. reaction.effect, trigger = "reaction", action = nil,
			slot = slot, text = nil, duration = TutorialConfig.ReactionHold })
		coach.hintUntil = now + TutorialConfig.ReactionHold
		coach.nextHintAt = now + TutorialConfig.ReactionGap
		return
	end
end

-- The phase the player's match is in, off the scene folder Match stamps. Read rather than hooked: the
-- coach knows nothing about the round loop by design, and this must keep working before there is a
-- kart to look at — a player who quits during the ability picker has never had one.
local function watchPhase(coach: Coach)
	local layer = coach.player:GetAttribute(MatchLayer.KART_ATTR)
	if not MatchLayer.isMatch(layer) then
		return
	end
	-- FIND-only. MatchScene.scene() is create-or-get on the server, and a reader has no business
	-- building a scene folder for a match that has not made one yet.
	local root = workspace:FindFirstChild(MatchScene.MATCHES_ROOT)
	local scene = root and root:FindFirstChild(MatchScene.sceneId(layer))
	local name = scene and scene:GetAttribute("Phase")
	if type(name) ~= "string" or name == coach.phaseSeen then
		return
	end
	coach.phaseSeen = name
	-- WHAT THIS ROUND HANDS OVER, once the round is actually RUNNING. Not the picker: that sits at the
	-- tail of the round before, so a line drawn there reads as something the last round ended with.
	-- Delayed off the lights so it does not land under the GO beat.
	if name == Enums.Phase.Racing then
		local round = TutorialService.roundFor(coach.player)
		local line = TutorialConfig.Text.RoundUnlock[round]
		if line and coach.unlockSaid ~= round then
			coach.unlockSaid = round
			local player = coach.player
			task.delay(TutorialConfig.Text.RoundUnlockDelay or 0, function()
				-- They may have wiped out, left, or had the round end under them in the meantime.
				if coach.stop or player.Parent ~= Players or coach.phaseSeen ~= Enums.Phase.Racing then
					return
				end
				Network:FireClient("TutorialCue", player, { kind = "text", text = line,
					duration = TutorialConfig.Text.RoundUnlockSeconds })
			end)
		end
	end
	local step = PHASE_STEP[name]
	if step then
		mark(coach.player, step)
	end
	-- Later rounds' Countdown re-sends `Lights`; Analytics dedupes it per session.
	local funnelStep = PHASE_FUNNEL[name]
	if funnelStep then
		Analytics.funnel(coach.player, "Tutorial", funnelStep)
	end
end

-- The stall the leave warns cannot see: a player who is STILL HERE and has not moved a step in two
-- minutes is stuck on something, and nothing else in this file says so until they finally quit.
local function watchStall(coach: Coach)
	local a = audits[coach.player]
	if not a or a.stalled or a.completed or a.stepIndex >= STEP_DONE then
		return
	end
	if os.clock() - a.stepAt < STALL_SECONDS then
		return
	end
	a.stalled = true
	Log.printf("[Tutorial] STALLED %s at %s | %.0fs on this server", who(coach.player), a.step,
		os.clock() - a.joinedAt)
	task.spawn(error, string.format("[Tutorial] STALLED | %s: stuck here, still in the server", a.step), 0)
end

local function tutorialRounds(): number
	return MatchModes.rounds(MatchModes.byId(TutorialConfig.ModeId))
end

--- The round this player's tutorial starts on: 1, or the round after the one they quit in.
function TutorialService.resumeRound(player: Player): number
	local n = tonumber(profile(player, RESUME_FIELD)) or 0
	return if n >= 2 and n <= tutorialRounds() then math.floor(n) else 1
end

-- Quit before the result: they come back to the next round, and quitting in the last round finishes it on the next join.
local function saveLeftRound(coach: Coach)
	local player = coach.player
	if coach.resulted or workspace:GetAttribute(SIM_ATTR) == true or not DataService:GetProfile(player)
		or profile(player, "Completed") == true then
		return
	end
	local resume = (coach.round or (coach.startRound - 1)) + 1
	setProfile(player, RESUME_FIELD, resume)
	Log.printf("[Tutorial] %s left in round %d -> resumes at round %d", who(player), resume - 1, resume)
end

local function poll(coach: Coach)
	local player = coach.player
	watchPhase(coach)
	watchStall(coach)
	local kart = matchKartOf(player)
	if not kart then
		-- A missing kart is NOT the end of the race: a beginner who wipes out has theirs destroyed and
		-- rebuilt, and they serve the recovery cooldown with no kart at all. What actually releases
		-- them is Match clearing their layer at teardown, so ask that instead.
		if coach.sawKart and not MatchLayer.isMatch(player:GetAttribute(MatchLayer.KART_ATTR)) then
			if coach.resulted or (coach.round or 0) >= tutorialRounds() then
				TutorialService.complete(player)
			else
				saveLeftRound(coach)
			end
			coach.stop = true
		end
		return
	end

	if not coach.sawKart then
		coach.sawKart = true
		coach.sawKartAt = os.clock()
		Analytics.funnel(player, "Tutorial", "Started")
		mark(player, "Kart", string.format("(%s)", tostring(kart:GetAttribute("KartId"))))
	end

	-- EVERY ROUND IS A FRESH RACE to everything below, minus the cues and the funnel: those are the
	-- tutorial's, fired once. A round rolls the lap counter back and re-parks the grid, so anything
	-- keyed to either has to be rolled back with it.
	local round = roundOf(kart)
	-- Written on the KART and re-asserted EVERY poll, not just on a round change: every round is a new
	-- model and so is every wipeout, and an unstamped kart reads as "drift is yours" to the sim
	-- (Kart/Sim/Tick), the legend and the touch pad until this lands.
	local driftRound = TutorialConfig.DriftFromRound or 1
	local driftLocked = round < driftRound
		or (round == driftRound and not coach.driftFreed
			and lapShareDriven(coach, kart :: Model, round) < (TutorialConfig.DriftFromLapShare or 0))
	if round >= driftRound and not driftLocked then
		coach.driftFreed = true
	end
	if coach.driftLocked and not driftLocked and not coach.driftUnlockSaid then
		coach.driftUnlockSaid = true
		Network:FireClient("TutorialCue", player, { kind = "text", text = TutorialConfig.Text.DriftUnlock,
			duration = TutorialConfig.Text.RoundUnlockSeconds })
	end
	if (kart:GetAttribute(TutorialConfig.DRIFT_LOCK_ATTR) == true) ~= driftLocked then
		kart:SetAttribute(TutorialConfig.DRIFT_LOCK_ATTR, if driftLocked then true else nil)
	end
	local toughness = TutorialConfig.HitToughness
	if type(toughness) == "number" and toughness > 0 and kart:GetAttribute("Toughness") ~= toughness then
		kart:SetAttribute("Toughness", toughness)
	end
	coach.driftLocked = driftLocked
	if coach.round ~= round then
		if round > 1 then
			numberedStep(player, `Round{round - 1}Over`)
		end
		coach.round = round
		coach.lastLap = 0
		coach.roundStartedAt = nil
		coach.sawParkedRound = false
		-- A beat still open when the round ended cannot be answered on the next grid: drop its staging
		-- and let it re-open on its own round's clock.
		if coach.lessonOpenedAt then
			endSlowMo(coach)
			disarmClientWatch(coach)
			coach.watch = (coach.watch or 0) + 1
			coach.lessonOpenedAt, coach.nextLessonAt = nil, nil
			coach.staged, coach.stagedAt, coach.stageMark, coach.stageLog = false, nil, nil, nil
			coach.cued, coach.cuedAt = false, nil
		end
	end
	-- The round's own green light, on the same parked -> moving edge the first one uses. No cue: round two
	-- is not the player's first lights-out.
	if coach.raceStarted and not coach.roundStartedAt then
		local parkedNow = kart:GetAttribute("Parked") == true
		coach.sawParkedRound = coach.sawParkedRound or parkedNow
		if not parkedNow and coach.sawParkedRound then
			coach.roundStartedAt = os.clock()
			if round > 1 then
				numberedStep(player, `Round{round}`)
				mark(player, `Round{round}`, "lights out")
			end
		end
	end

	if not coach.raceStarted then
		local parked = kart:GetAttribute("Parked") == true
		-- `grid` on the PARKED edge, not on merely seeing a kart. The kart exists from Loading, a phase
		-- or two before the player is looking at the road, so firing there sent a driving cue out over
		-- the ability picker and left the client to sit on it. Parked is the true "you are on the start
		-- grid" moment. The client still gates on phase; this just stops lying to it.
		if parked and not coach.sawParked then
			-- LOCK THE BAR ON THE GRID, not at GO. primeRaceStart stamps every slot with its real
			-- recharge the instant the lights change and this coach polls at 2Hz, so locking on the GO
			-- edge still left the card counting 23s down for up to half a second first. With the hold
			-- already in place, primeRaceStart publishes the slot as HELD and no number is ever drawn.
			-- Nothing is castable while parked anyway.
			holdUntaught(coach)
			fire(coach, "grid")
			Analytics.funnel(player, "Tutorial", "Countdown")
			mark(player, "Grid", "kart parked on the grid")
		end
		coach.sawParked = coach.sawParked or parked
		-- Parked is stamped just AFTER the kart is parented (the driver mount yields in between), so
		-- "not parked" alone would call GO on the grid. Wait until we have seen it held -- or until we
		-- have watched it long enough that we cannot have missed the hold, which is the coach that
		-- attached to a race already running.
		local missedTheGrid = os.clock() - (coach.sawKartAt or os.clock()) > TutorialConfig.StageTimeout
		if not parked and (coach.sawParked or missedTheGrid) then
			coach.raceStarted = true
			coach.raceStartedAt = os.clock()
			-- Backstop for a coach that attached after the grid (missedTheGrid); the lock is normally
			-- already in place from the countdown.
			holdUntaught(coach)
			fire(coach, "go")
			Analytics.funnel(player, "Tutorial", "Round1")
			mark(player, "Go", "lights out")
		end
		return -- nothing below means anything while the grid is still held
	end

	local lap = tonumber(kart:GetAttribute("Lap")) or 0
	if lap > coach.lastLap then
		coach.lastLap = lap
		if lap >= 1 then
			fire(coach, "lap")
			complete(coach, "lap")
			mark(player, "Lap", string.format("%d", lap))
		end
	end

	-- The cap expires on its own clock in the sim; this is what takes the DRESSING down with it, so a
	-- window nobody answered ends the same way as one they did.
	if coach.slowUntil and os.clock() >= coach.slowUntil then
		endSlowMo(coach)
	end

	applyWithheld(coach, kart)
	runLessons(coach, kart)
	runReactions(coach, kart)

	-- Drifting, off the server's own copy of their sim state (Inbound fills it from the pose stream),
	-- so the tick is earned by actually doing it rather than by being told about it.
	local st = KartRegistry.stateByModel(kart)
	-- THE STEP THAT CATCHES A PLAYER WHO NEVER FOUND THE ACCELERATOR. Signed, off the same along-track
	-- scalar runStuck reads, so rolling backwards off the grid does not count as having driven.
	if not coach.movedLogged then
		local vel = st and st.velocity
		if type(vel) == "number" and vel > TutorialConfig.StuckSpeed then
			coach.movedLogged = true
			Analytics.funnel(player, "Tutorial", "FirstMove")
			mark(player, "Moved", "first time they drove")
		end
	end
	runStuck(coach, kart, st)
	-- The objective still ticks when they drift — that is an honest observation and the checklist entry
	-- costs nothing. There is no drift LESSON any more: nothing cues it, nothing waits on it.
	if st and st.drift == true then
		complete(coach, "drift")
	end

	-- Ability: `Cd1Until` is the server time it comes back, so "ready" is simply not being on
	-- cooldown while holding one. The rising edge is the teachable moment, not the state. Only until
	-- the first lesson opens: after that every edge on this slot is the lesson runner holding and
	-- releasing it, and a second card pulsing would be the sequence competing with itself.
	local hasAbility = typeof(kart:GetAttribute("Ability1")) == "string"
	local cdUntil = tonumber(kart:GetAttribute("Cd1Until")) or 0
	local ready = hasAbility and cdUntil <= workspace:GetServerTimeNow()
	if ready and not coach.abilityWasReady and coach.lesson == 1 and not coach.lessonOpenedAt then
		fire(coach, "abilityReady")
	end
	coach.abilityWasReady = ready

	local place = tonumber(kart:GetAttribute("Place"))
	if place and place >= TutorialConfig.TrailingPlace then
		fire(coach, "trailing")
	end
end

-- WHERE THE COACH HAS THEM, for the admin plates (Controllers/Match/SpectatePlates, reached through
-- LobbyGuideService's roster remote). Nil for anyone not being coached right now, which is what makes
-- it the plate's "is this a first race" test as well as its detail line.
--
-- Read-only and derived: it holds nothing of its own, so a plate that is never opened costs nothing
-- and a coach field that is renamed breaks here rather than quietly reporting a stale number.
function TutorialService.debugOf(player: Player): { lesson: number, of: number, taught: number,
	ability: string?, waiting: string, done: boolean }?
	local coach = coaches[player]
	if not coach or coach.stop then
		return nil
	end
	-- `coach.lesson` is the CURSOR, and runLessons walks it one past the end when the sequence finishes
	-- (that is how the loop knows it is over). So it is only an index while a lesson exists -- reading
	-- it as one either way is what printed "lesson 4/3" for the rest of the race.
	local lesson = TutorialConfig.Lessons[coach.lesson]
	local waiting = if not coach.raceStarted then "before GO"
		elseif not lesson then "lessons done"
		elseif not coach.cued then "staging the threat"
		else "waiting for the press"
	return {
		lesson = coach.lesson,
		of = #TutorialConfig.Lessons,
		taught = coach.taught,
		ability = if lesson then lesson.ability else nil,
		waiting = waiting,
		done = lesson == nil,
	}
end

-- Start coaching `player` through the race they are about to run.
function TutorialService.coach(player: Player)
	if coaches[player] then
		return
	end
	local startRound = TutorialService.resumeRound(player)
	-- Lessons belong to rounds, so a resumed run starts on the first lesson of the round it resumes at.
	local firstLesson = #TutorialConfig.Lessons + 1
	for index, lesson in TutorialConfig.Lessons do
		if (lesson.round or 1) >= startRound then
			firstLesson = index
			break
		end
	end
	local coach: Coach = {
		player = player,
		fired = {},
		firedAt = {},
		done = {},
		lesson = firstLesson,
		taught = 0,
		startRound = startRound,
		staged = false,
		cued = false,
		lastLap = 0,
		sawKart = false,
		sawParked = false,
		raceStarted = false,
		abilityWasReady = false,
		stop = false,
	}
	coaches[player] = coach
	player:SetAttribute(IN_TUTORIAL_ATTR, true)
	-- Now, not at GO: Selection and the grid read the rack, and a saved one would put Jump in slot 1 until then.
	Import("AbilityService").normalizeLoadout(player)
	Analytics.funnel(player, "Tutorial", "Arrived")
	auditJoin(player)

	task.spawn(function()
		while not coach.stop and player.Parent == Players do
			local ok, err = pcall(poll, coach)
			if not ok then
				warn("[TutorialService] coach poll failed for " .. player.Name .. ": " .. tostring(err))
			end
			task.wait(TutorialConfig.PollInterval)
		end
		-- A relaunch replaces the coach; a stale loop ending late must not strip the new run's flag (its rack reverts).
		if coaches[player] ~= coach then
			return
		end
		coaches[player] = nil
		if player.Parent == Players then
			player:SetAttribute(IN_TUTORIAL_ATTR, nil)
		end
	end)
end

-- HOW THE FIRST RACE WENT. Called by Match.payout for every tutorial racer, win or lose, and it is
-- the only place that knows: `Completed` is true for a player who came last as well, and the funnel
-- deliberately has no step for this -- a result is not a gate, and an optional step reports 100%
-- through it (see docs/analytics.md).
function TutorialService.recordResult(player: Player, won: boolean, position: number?)
	local coach = coaches[player]
	if coach then
		coach.resulted = true
	end
	if not DataService:GetProfile(player) then
		return
	end
	setProfile(player, "Result", if won then "won" else "lost")
	if won then
		setProfile(player, "Wins", (tonumber(profile(player, "Wins")) or 0) + 1)
	end
	Log.printf("[Tutorial] RESULT %s | %s%s | attempt %d", who(player), if won then "WON" else "LOST",
		if position then string.format(" (P%d)", position) else "",
		tonumber(profile(player, "Attempts")) or 0)
	Analytics.custom(player, "TutorialResult", if won then 1 else 0,
		{ if won then "won" else "lost", tostring(position or 0) })
end

-- They finished (or the race let them go). Only the FIRST completion is worth reporting.
function TutorialService.complete(player: Player)
	if profile(player, "Completed") == true then
		return
	end
	setProfile(player, "Completed", true)
	setProfile(player, RESUME_FIELD, 0)
	-- Only for a race that ran HERE: complete() also fires for a player the hub is merely marking off,
	-- and there is no audit to time that against.
	local a = audits[player]
	if a then
		local coach = coaches[player]
		a.completed = true
		mark(player, "Finished", string.format("lessons answered %d/%d",
			if coach then coach.taught else 0, #TutorialConfig.Lessons))
		Log.printf("[Tutorial] COMPLETE %s | first race done in %.0fs", who(player), os.clock() - a.joinedAt)
	end
	-- A FIELD, never a step of its own: a result is not a gate. payout writes it before teardown
	-- releases them, so it is on the profile by now.
	Analytics.funnel(player, "Tutorial", "Finished",
		{ result = tostring(profile(player, "Result") or "unknown") })
	Analytics.onboarding(player, "FirstRaceFinish")
	Import("BadgeService").evaluate(player)
	-- Hand straight over to the lobby beats. Started here rather than left to the next join because an
	-- in-lobby tutorial never teleports: the player is already standing in the lobby it guides them
	-- around, and PlayerAdded fired long before they were Completed.
	Import("LobbyGuideService").start(player)
end

-- THE WAY OFF THE FIRST RACE'S END SCREEN, both buttons. PLAY AGAIN is `queue = true`, Leave is
-- `queue = false`, and the only difference between them is whether a match is waiting on the other
-- side; both mean "take me to the real game".
--
-- Server-side because only the server knows WHICH of two servers the race ran on, and the answer is
-- completely different on each. The press used to be handled on the client — exit the match, then
-- queue — which is right for an in-lobby tutorial and can never work on the reserved one: that place
-- refuses every queue (MatchmakingConfig.IsTutorialPlace), so PLAY AGAIN did nothing at all and the
-- player sat there until MatchHost's idle sweep sent them home by itself.
--
-- Home is a PUBLIC server of the launching place, never another reserved one (MatchHost.sendHome
-- carries no access code), which is the other half of what the button promises.
function TutorialService.leaveFirstRace(player: Player, queue: boolean)
	if queue then
		-- PLAY AGAIN gives up the lobby beats: they have just asked for a real race, and an arrow
		-- pointing at a shelf afterwards sends them back out of the thing they asked for. Leave keeps
		-- them — that press is "show me the lobby", which is exactly what the beats are about.
		--
		-- BEFORE complete(), which hands straight over to the guide: skipping afterwards would start one
		-- and stop it a moment later, spending the funnel's first step on a beat nobody saw.
		Import("LobbyGuideService").skip(player)
	end
	-- The first race is finished either way, and this is the last moment anyone can say so: on a
	-- teleport the coach's 0.5s poll loses the race against the return, and a player who raced but is
	-- never marked Completed is offered the tutorial again on their next join.
	TutorialService.complete(player)
	local match = Import("MatchManager"):MatchOf(player)
	if match and match.releasePlayer then
		match.releasePlayer(player)
	end

	local mode = LobbyGuideConfig.PlayAgainMode
	if MatchService:IsHubServer() then
		-- The in-lobby tutorial (MatchPlaceId 0, and always Studio). They are already standing in the
		-- lobby this would teleport them to, so there is nothing to travel to and the queue forms here.
		if queue then
			Import("MatchmakingService").EnqueueGroup({ player }, mode)
		end
		return
	end
	Log.printf("[Tutorial] %s is leaving the first race (queue=%s) — going home", player.Name, tostring(queue))
	Import("MatchHost").sendHome({ player }, if queue then { autoQueue = mode } else nil)
end

-- Put `player` in their first race. Returns false if there was nothing to launch.
--
-- `simulate` is the dev walk-through (Kart_ForceTutorialPlace): same race, same coaching, but the
-- profile is left alone so it can be run again on the next join without /tutorial reset — and so
-- looking at the tutorial doesn't mark a real account as having done it.
function TutorialService.launch(player: Player, simulate: boolean?): boolean
	local mode = TutorialConfig.ModeId
	if not simulate then
		setProfile(player, "Done", true) -- before the launch: a failure must not re-offer forever
		setProfile(player, "Attempts", (tonumber(profile(player, "Attempts")) or 0) + 1)
	end
	-- `/tutorial` and the Studio walk-through skip the offer and enter here at step 2, where no session
	-- exists and every step from Launched on is dropped -- including in Studio, the only place the step
	-- order can be read at all. A real first-timer already has one from `Offered`, so this is a no-op.
	-- A resumed run opens no session, so its steps drop instead of backfilling rounds played on another join.
	local resumed = TutorialService.resumeRound(player) > 1
	if resumed then
		Analytics.custom(player, "TutorialResumed", TutorialService.resumeRound(player))
	elseif not Analytics.sessionId(player, "Tutorial") then
		Analytics.beginSession(player, "Tutorial")
	end
	Analytics.funnel(player, "Tutorial", "Launched")
	-- Here rather than in coach(): the grid resolves the forced kart and the plain look off this
	-- attribute (TutorialConfig.forcedKartFor), and MatchManager:Begin has the match thread running
	-- before it returns, so setting it in the done callback is a race with the spawn.
	-- A coach left over from an earlier run makes coach() a no-op, so this race would run uncoached.
	local stale = coaches[player]
	if stale then
		stale.stop = true
		coaches[player] = nil
	end
	player:SetAttribute(IN_TUTORIAL_ATTR, true)

	-- An in-lobby match answers inside start(); a teleport's outcome only lands after the reserve
	-- round-trip, so there is nothing to report but "issued" and /tutorial must not call it refused.
	local launched = MatchLaunch.destination(nil, TutorialConfig.ModeId) ~= MatchLaunch.Lobby
	local request = {
		players = { player },
		teams = { { player.UserId } },
		modeId = mode,
		teamSize = 2,
		bots = #TutorialConfig.BotTeamIds,
		botTeamIds = TutorialConfig.BotTeamIds,
		tutorial = true,
		mapName = TutorialConfig.MapName,
		mapBallot = TutorialConfig.MapBallot,
	}
	-- WHAT THIS SERVER IS ASKING FOR, before anything can lose it. Printed on the launching side against
	-- MatchLaunch's "plan ->" and MatchService's "plan from place" on the far side: three lines, and
	-- whichever pair first disagrees is where the fill went. A tutorial that arrived with bots=nil while
	-- its map and mode came through is what this exists to pin down — and it reads the CONFIG live, so a
	-- place whose TutorialConfig ships an empty BotTeamIds says so here rather than three servers later.
	Log.printf("[Tutorial] launch request: mode=%s teams=%d bots=%d (%s) map=%s ballot=%d dest=%s",
		tostring(mode), #request.teams, request.bots,
		table.concat(TutorialConfig.BotTeamIds, ","), tostring(request.mapName),
		#(request.mapBallot or {}), MatchLaunch.destination(nil, mode))

	MatchLaunch.start(request, function(ok, reason)
		launched = ok
		if not ok then
			-- Nothing is going to race: leaving the flag on would lock their garage to the starter kart
			-- and refuse every ability equip (AbilityService's tutorial-locked gate) for the session.
			player:SetAttribute(IN_TUTORIAL_ATTR, nil)
			warn(string.format("[TutorialService] could not start %s's first race: %s", player.Name, tostring(reason)))
			-- An EVENT, not a funnel step, and it is the refusal that carries one: the step it replaces
			-- (`TeleportIssued`) fired for every accepted launch and so reported 100% of them. What the
			-- Launched -> Arrived drop cannot say on its own is WHICH end lost them, and only the ones
			-- that failed have anything to report.
			Analytics.custom(player, "TutorialLaunchRefused", 1, { tostring(reason) })
			return
		end
		-- In-lobby: the match is running on THIS server, so coach from here. On a teleport the far side
		-- picks them up from the plan instead (see Start). "ran-here" is the teleport having failed and
		-- MatchLaunch having fallen back to an arena on this server — asking destination() again would
		-- still say Teleport and leave a first-timer racing with no coach at all.
		if reason == "ran-here" or MatchLaunch.destination(nil, TutorialConfig.ModeId) == MatchLaunch.Lobby then
			TutorialService.coach(player)
		end
	end)
	return launched
end

-- A first race nobody ever closed the book on. `Completed` is stamped in exactly one place, and both
-- of that place's callers live on the race server: quit mid-race, or come home fast enough that the
-- coach's poll loses to the teardown, and the profile keeps Done=true with Completed=false. `Done`
-- then stops them ever being offered another first race to be marked by, so the flag is wrong for the
-- life of the account -- the lobby roster reads FIRST RACE (unfinished) for a player a hundred races
-- deep, and the lobby beats, which gate on Completed, never run for them either.
--
-- A finished race in the profile is the proof. The Tutorial funnel is deliberately NOT re-fired: the
-- moment it measures was some other session, and a Finished landing days late would be a worse lie
-- than the missing one.
local function repairUnfinishedFirstRace(player: Player)
	if profile(player, "Done") ~= true or profile(player, "Completed") == true then
		return
	end
	local resume = tonumber(profile(player, RESUME_FIELD)) or 0
	if resume > tutorialRounds() then
		Log.printf("[Tutorial] %s left in the last round: finished, on to the lobby beats", who(player))
		TutorialService.complete(player)
		return
	end
	if resume >= 2 then
		return -- offered again from that round
	end
	local races = tonumber(DataService:Get(player, "Races")) or 0
	if races < 1 then
		return
	end
	setProfile(player, "Completed", true)
	Log.printf("[Tutorial] repaired %s: first race left unfinished, %d races on the profile",
		who(player), races)
	-- The tutorial race counts as a race, so exactly one means the end screen is the last thing they
	-- saw: the beats are still the next thing that should happen to them. Anyone past that is already
	-- playing, and an arrow pointing at the shelf is a walkthrough for a game they know.
	local guide = Import("LobbyGuideService")
	if races <= 1 then
		guide.start(player)
	else
		guide.dismiss(player)
	end
end

-- Does this player need a first race? Never on a match server: its players are mid-race, and the one
-- being coached is already being coached.
local function shouldOffer(player: Player): boolean
	if not (TutorialConfig.Enabled and TutorialConfig.AutoStart) then
		return false
	end
	if not MatchService:IsHubServer() then
		return false
	end
	if MatchLayer.isMatch(player:GetAttribute("MatchId")) then
		return false
	end
	return profile(player, "Done") ~= true
		or (profile(player, "Completed") ~= true and TutorialService.resumeRound(player) > 1)
end

-- THE GARAGE AND THE SHELF COME FIRST, so the race waits on them (LobbyGuideConfig.beforeRace). The
-- deadlines are what stop that being a lock: someone who ignores the arrows still gets their race, and
-- an unknowable answer (no guide open yet) is only worth a few seconds.
local PRE_RACE_WAIT = 300
local PRE_RACE_UNKNOWN_WAIT = 15

local function awaitPreRaceBeats(player: Player): boolean
	local guide = Import("LobbyGuideService")
	local deadline = os.clock() + PRE_RACE_WAIT
	local unknownUntil = os.clock() + PRE_RACE_UNKNOWN_WAIT
	while player.Parent == Players and os.clock() < deadline do
		local done = guide.preRaceDone(player)
		if done == true or (done == nil and os.clock() >= unknownUntil) then
			return true
		end
		task.wait(1)
	end
	return player.Parent == Players
end

-- Did a tutorial party land on THIS server? Polled, not read once: the plan is filled by
-- MatchService's own PlayerAdded handler and the two have no ordering between them. Only asked on a
-- server that could have received one — on the hub there is no plan and no reason to wait for it.
local function arrivedForTutorial(): boolean
	if MatchService:IsHubServer() then
		return false
	end
	local deadline = os.clock() + PLAN_WAIT
	while os.clock() < deadline do
		if MatchService:GetTeleportPlan().tutorial then
			return true
		end
		task.wait(0.1)
	end
	return false
end

local function onPlayer(player: Player)
	task.spawn(function()
		-- A tutorial that TELEPORTED here — and the FIRST thing done about it, ahead of the profile.
		--
		-- The flag has to be up before the GRID SPAWNS, which is a different and much earlier deadline
		-- than "before the coach attaches". Both the forced starter kart and the plain look — no model
		-- skin, no paint, no ability skins — are resolved from it at spawn time (forcedKartFor, read by
		-- Match.kartIdFor and by the kart spawn's own resolver). Waiting for the profile first was
		-- easily long enough for Selection to build the grid, and a first race then went out in
		-- whatever the account happens to own: exactly the Legendary wrap a beginner has never seen.
		local tutorialArrival = arrivedForTutorial()
		if tutorialArrival then
			player:SetAttribute(IN_TUTORIAL_ATTR, true)
		end

		-- Wait for the profile before reading it: a default-shaped read on an unloaded profile says
		-- "no tutorial yet" for everyone, which would send veterans back through it.
		local deadline = os.clock() + PROFILE_WAIT
		while os.clock() < deadline and not DataService:GetProfile(player) do
			task.wait(0.5)
		end
		if player.Parent ~= Players or not DataService:GetProfile(player) then
			if tutorialArrival then
				warn(string.format("[Tutorial] NO COACH for %s: %s", who(player),
					if player.Parent ~= Players then "left during the profile wait" else "profile never loaded"))
			end
			return
		end

		if tutorialArrival then
			TutorialService.coach(player) -- objectives + lessons; the flag above is already up
			return
		end

		if MatchService:IsHubServer() then
			repairUnfinishedFirstRace(player)
		end

		-- THE DEV WALK-THROUGH. Studio can never be reserved, so the tutorial place cannot be joined
		-- from here at all; this stands in for it. On join, straight into the first race — no profile
		-- check — which is what arriving on the real one is: the race is already waiting.
		-- It runs as an in-lobby match because that is the only kind Studio has, and the coach, the
		-- pinned map, the lessons and the boot-screen track warm are all the same code either way.
		if workspace:GetAttribute(SIM_ATTR) == true then
			Log.print(`[Tutorial] {SIM_ATTR}: starting {player.Name}'s first race on join (profile untouched)`)
			player:SetAttribute(MATCH_EXPECTED_ATTR, true)
			if not TutorialService.launch(player, true) then
				player:SetAttribute(MATCH_EXPECTED_ATTR, nil)
			end
			return
		end

		if not shouldOffer(player) then
			return
		end
		if TutorialService.resumeRound(player) <= 1 then
			Analytics.funnel(player, "Tutorial", "Offered")
			-- A resumed run has already had its beats; only a genuine first join waits here.
			if not awaitPreRaceBeats(player) or not shouldOffer(player) then
				return
			end
		end
		-- THE BOOT SCREEN IS RAISED HERE, not on join: the beats above are walked in the lobby, so a hold
		-- taken earlier would sit over the garage they are being sent to. TeleportPending for a reserve
		-- round-trip, MatchExpected for a race hosted here. Both are read by ReplicatedFirst, which has no
		-- remotes to hear it on. Raised BEFORE the launch, or the screen lifts onto the lobby in the gap.
		local travelling = MatchLaunch.destination(nil, TutorialConfig.ModeId) ~= MatchLaunch.Lobby
		if travelling then
			MatchLaunch.markPending({ player }, true)
		else
			player:SetAttribute(MATCH_EXPECTED_ATTR, true)
		end
		if player.Parent == Players and shouldOffer(player) then
			if not TutorialService.launch(player) and not travelling then
				player:SetAttribute(MATCH_EXPECTED_ATTR, nil)
			end
		elseif travelling then
			MatchLaunch.markPending({ player }, false) -- not going anywhere after all; let the screen lift
		else
			player:SetAttribute(MATCH_EXPECTED_ATTR, nil)
		end
	end)
end

function TutorialService:Init()
	Network.getRemoteEvent("TutorialCue")
	Network.getRemoteEvent(REACHED_REMOTE)
	Network.getRemoteEvent(RETURN_REMOTE)
end

-- CONFIG THAT CANNOT WORK, said out loud at boot. Every one of these fails SILENTLY at runtime — a
-- lesson whose ability is not selectable never opens, a reaction naming a kind no ability stamps never
-- fires, an answer ability nobody can pick means the bots are withheld for the whole race. Each cost a
-- round of "it just doesn't happen" to find; a warn at start costs nothing.
local function validateConfig()
	local allowed: { [string]: boolean } = {}
	for _, id in TutorialConfig.AllowedAbilities do
		allowed[id] = true
	end

	-- A first-timer's rack is repaired from what they OWN and nothing else -- StockShopConfig.lendsIn
	-- refuses loans in a tutorial on purpose -- so an allowed ability outside the starter profile can
	-- never reach their bar, and the lesson teaching it can only ever stall.
	local starter: { [string]: boolean } = {}
	for _, id in DataTemplate.OwnedAbilities or {} do
		starter[id] = true
	end
	for _, id in TutorialConfig.AllowedAbilities do
		if not starter[id] then
			warn(string.format("[TutorialService] AllowedAbilities lists %q, which a new account does not"
				.. " own (DataTemplate.OwnedAbilities) — a tutorial rack is never filled from loans, so it"
				.. " can never be equipped and any lesson teaching it will stall", tostring(id)))
		end
	end

	-- A staged ability the bots are NOT banned from is one they can also drop on the player by
	-- themselves, arriving through none of the range/approach work the lesson does.
	local banned: { [string]: boolean } = {}
	for _, id in TutorialConfig.BotBannedAbilities or {} do
		banned[id] = true
		if not AbilityConfigs.get(id) then
			warn(string.format("[TutorialService] BotBannedAbilities lists %q, which is not an ability"
				.. " — nothing is being held back under that name", tostring(id)))
		end
	end

	for i, lesson in TutorialConfig.Lessons do
		if not allowed[lesson.ability] then
			warn(string.format("[TutorialService] lesson %d teaches %q, which is not in AllowedAbilities"
				.. " — the player can never have it, so the lesson will always time out", i, tostring(lesson.ability)))
		end
		if lesson.stageAbility and not AbilityConfigs.get(lesson.stageAbility) then
			warn(string.format("[TutorialService] lesson %d stages %q, which is not an ability — nothing"
				.. " will ever be fired at the player", i, tostring(lesson.stageAbility)))
		end
		-- A deferred cue with nothing to defer TO spends its whole StageTimeout silent with the ability
		-- locked, then opens anyway: a lesson that looks broken for 12s and then works.
		if (lesson.cueAtDistance or lesson.autoAnswerAtDistance) and not lesson.stageAbility then
			warn(string.format("[TutorialService] lesson %d measures a distance to a threat it never"
				.. " stages — it is silent until StageTimeout and then cues anyway", i))
		end
		if lesson.stageMinRange and lesson.stageRange and lesson.stageMinRange >= lesson.stageRange then
			warn(string.format("[TutorialService] lesson %d has stageMinRange %.0f at or past stageRange"
				.. " %.0f — the band is empty, so nothing can ever be staged",
				i, lesson.stageMinRange, lesson.stageRange))
		end
		if lesson.cueAtDistance and lesson.stageAbility and not banned[lesson.stageAbility] then
			warn(string.format("[TutorialService] lesson %d measures the approach to a staged %s, but the"
				.. " bots may still cast it themselves — those copies arrive at any range, with no cue",
				i, tostring(lesson.stageAbility)))
		end
		-- THE BEAT MUST PLAY IN ORDER: dropped, then cued, then rescued, each with road left over.
		if lesson.cueAtDistance and lesson.stageMinRange and lesson.stageMinRange <= lesson.cueAtDistance then
			warn(string.format("[TutorialService] lesson %d may drop its threat at %.0f studs, at or"
				.. " inside the %.0f where it cues — the key can land before the threat has arrived",
				i, lesson.stageMinRange, lesson.cueAtDistance))
		end
		if lesson.autoAnswerAtDistance and lesson.cueAtDistance
			and lesson.autoAnswerAtDistance >= lesson.cueAtDistance then
			warn(string.format("[TutorialService] lesson %d rescues at %.0f studs but only cues at %.0f —"
				.. " the ability is cast for them before they are ever asked to press it",
				i, lesson.autoAnswerAtDistance, lesson.cueAtDistance))
		end
	end

	-- THE GRID MUST NOT BE A MIRROR, and must not spend the rare karts. Every failure here is silent
	-- at runtime -- three bots in the player's own car reads as deliberate -- so it is caught at boot.
	local BotConfig = require(ReplicatedStorage.Config.BotConfig)
	local beginners = BotConfig.Profiles[TutorialConfig.ModeId]
	local hidden: { [string]: boolean } = {}
	for _, id in TutorialConfig.HiddenKarts or {} do
		hidden[id] = true
	end
	local seenKart: { [string]: number } = {}
	for i, spec in (beginners and beginners.roster) or {} do
		local kartId = spec.kartId
		if not kartId then
			warn(string.format("[TutorialService] beginners bot %d pins no kartId — it falls through to"
				.. " BotConfig.KartId (%q), which puts the whole grid in one car", i, tostring(BotConfig.KartId)))
		else
			if seenKart[kartId] then
				warn(string.format("[TutorialService] beginners bots %d and %d both drive %s — the field"
					.. " has to look like a field", seenKart[kartId], i, kartId))
			end
			seenKart[kartId] = i
			if kartId == TutorialConfig.KartId then
				warn(string.format("[TutorialService] beginners bot %d drives %s, the player's own kart",
					i, kartId))
			end
			if hidden[kartId] then
				warn(string.format("[TutorialService] beginners bot %d drives %s, which"
					.. " TutorialConfig.HiddenKarts holds back from a first race", i, kartId))
			end
		end
	end

	local answer = TutorialConfig.AnswerAbility
	if type(answer) == "string" and not allowed[answer] then
		warn(string.format("[TutorialService] AnswerAbility %q is not in AllowedAbilities — it can never"
			.. " be ready, so WithheldBotAbilities stay withheld for the whole race", answer))
	end

	-- A reaction row is the pairing that has actually been wrong: the row must name the EFFECT KIND the
	-- ability stamps ("Slip"), not the one its description implies ("Slow").
	for _, r in TutorialConfig.Reactions do
		if not allowed[r.ability] then
			warn(string.format("[TutorialService] reaction for %q answers with %q, which is not in"
				.. " AllowedAbilities — the hint can never point at a card they own", r.effect, r.ability))
		end
	end

	for _, id in TutorialConfig.WithheldBotAbilities or {} do
		if not AbilityConfigs.get(id) then
			warn(string.format("[TutorialService] WithheldBotAbilities lists %q, which is not an ability"
				.. " — nothing is being withheld under that name", tostring(id)))
		end
	end

	if TutorialConfig.WithholdUntilLesson and TutorialConfig.WithholdUntilLesson > #TutorialConfig.Lessons + 1 then
		warn("[TutorialService] WithholdUntilLesson is past the end of the lesson list — the bots'"
			.. " abilities are never released")
	end

	-- The race has to be long enough for the sequence it is running (see docs/tutorial.md).
	-- The STAGING WAIT counts too, and used to be left out: a staged lesson can spend its whole
	-- StageTimeout looking for a shot before the answer clock even starts, so the honest worst case is
	-- that wait plus the answer window plus the gap, per lesson. Left out, this read 81s for a
	-- sequence that can genuinely take 117 -- and the lesson that never opens leaves its two held
	-- abilities locked for the rest of the race.
	-- PER ROUND, because `duration` is the ROUND's clock: the beats are spread over the series, so the
	-- sum that has to fit is the worst single round's, not the sequence's.
	local perRound: { [number]: number } = {}
	for _, lesson in TutorialConfig.Lessons do
		local r = lesson.round or 1
		local cost = (TutorialConfig.LessonTimeout or TutorialConfig.LessonHold)
			+ (lesson.gap or TutorialConfig.LessonGap)
		if lesson.stageAbility then
			cost += TutorialConfig.StageTimeout
		end
		perRound[r] = (perRound[r] or TutorialConfig.FirstLessonDelay) + cost
	end
	local mode = MatchModes.byId(TutorialConfig.ModeId)
	local duration = mode and mode.duration
	local rounds = MatchModes.rounds(mode)
	for r, budget in perRound do
		if r > rounds then
			warn(string.format("[TutorialService] a lesson is scheduled for round %d but %s is a best-of-%d"
				.. " — it can never open", r, tostring(TutorialConfig.ModeId), rounds))
		elseif type(duration) == "number" and budget > duration then
			warn(string.format("[TutorialService] round %d's lessons need up to %.0fs but a %s round runs"
				.. " %ds — the last one can never open", r, budget, tostring(TutorialConfig.ModeId), duration))
		end
	end
end

function TutorialService:Start()
	if not TutorialConfig.Enabled then
		return
	end
	validateConfig()
	Import("AbilityService").setSlotLockHook("tutorial", TutorialService.lockedSlots)
	-- THE ABILITY PICK, as the player's own act. A second listener on Match's own remote (the picker
	-- locking in), so the log can tell "left without ever choosing" from "chose, then left": Selection
	-- times out on its own, and plenty of players race having never pressed it.
	Network.OnServerEvent(REACHED_REMOTE):Connect(function(player: Player, payload: any)
		local ok, err = pcall(onClientReached, player, payload)
		if not ok then
			warn(`[TutorialService] {REACHED_REMOTE} failed for {player.Name}: {err}`)
		end
	end)

	Network.OnServerEvent("SelectionReady"):Connect(function(player: Player)
		local coach = coaches[player]
		if coach and not coach.pickedLogged then
			coach.pickedLogged = true
			mark(player, "Picked", "locked in their loadout")
		end
	end)
	-- THE SNAP BACK. onCast fires for a real player cast only — bots and the staged force-casts never
	-- reach it — so this is the player answering the beat, and time comes back on the keystroke rather
	-- than half a poll later. Gated on the LIVE lesson's ability so nothing else can end the window;
	-- during a lesson the other two are held anyway, which makes that gate free.
	-- THE KEYSTROKE IS THE ANSWER, and everything that was asking for it comes down on it. onCast fires
	-- for a real player cast only -- bots and the staged force-casts never reach it.
	--
	-- Off the press rather than off the poll that notices the cooldown: at 2Hz the card went on
	-- pulsing and the key cap went on miming for up to half a second after they had already done it,
	-- and a prompt that outlives the thing it asked for reads as a prompt that is not listening.
	Import("AbilityService").onCast(function(player: Player, abilityId: string)
		local coach = coaches[player]
		if not coach then
			return
		end
		local lesson = TutorialConfig.Lessons[coach.lesson]
		if coach.cued and lesson and lesson.ability == abilityId then
			endSlowMo(coach)
			clearCue(coach)
		elseif coach.awaitingAnswer == abilityId then
			-- A reactive hint pointing at the same card: they answered that too.
			clearCue(coach)
		end
	end)
	-- Gated on the player actually being in a first race, so nothing else can teleport itself out of a
	-- match with it. On a reserved tutorial server the PLAN answers even after the coach has let go,
	-- which is where the press lands: the win screen outlives the coaching by a whole PostRace.
	local returnLimit = RateLimit.New(2)
	Network.OnServerEvent(RETURN_REMOTE):Connect(function(player: Player, payload: any)
		if not returnLimit:CheckRate(player) then
			return
		end
		local inTutorial = player:GetAttribute(IN_TUTORIAL_ATTR) == true
			or MatchService:GetTeleportPlan().tutorial == true
		if not inTutorial then
			return
		end
		TutorialService.leaveFirstRace(player, type(payload) == "table" and payload.queue == true)
	end)

	for _, p in Players:GetPlayers() do
		onPlayer(p)
	end
	Players.PlayerAdded:Connect(onPlayer)
	Players.PlayerRemoving:Connect(function(player)
		local coach = coaches[player]
		if coach then
			saveLeftRound(coach)
			coach.stop = true
			coaches[player] = nil
		end
		auditLeave(player)
	end)
end

return TutorialService
