--@title: TutorialService
--[[@description:
	The first race. Two jobs, and which one it does depends on where it is running.

	IN THE HUB it decides who needs a tutorial and launches it. A first-time profile is handed to
	MatchLaunch as a preset party — one human plus three bots in the hidden `beginners` mode — which
	as shipped runs as an in-lobby arena on this server (MatchmakingConfig.TutorialPlaceId and
	MatchPlaceId are both 0), and reserves a private server and teleports them if either is armed.
	See docs/tutorial.md.

	WHEREVER THE MATCH RUNS it coaches. A polling loop reads the player's own kart — the attributes
	LapTracker and AbilityService already stamp — and says the line that matches what just happened.
	Polling rather than hooking Match means the coach knows nothing about the round loop and cannot
	break it; a trigger this file doesn't implement simply never fires.

	`Done` is written when the tutorial LAUNCHES, not when it is finished: a player whose teleport
	dies or who quits mid-race must never be fed back into it on every join. `Completed` is the
	honest one and is what the funnel reports.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)
local MatchLayer = require(Shared.MatchLayer)
local RoadPath = require(Shared.RoadPath)
local TutorialConfig = require(ReplicatedStorage.Config.TutorialConfig)
local LobbyGuideConfig = require(ReplicatedStorage.Config.LobbyGuideConfig)
local RateLimit = require(Shared.RateLimit)
local Log = require(ReplicatedStorage.Scripts.Log)
local MatchModes = require(ReplicatedStorage.Config.MatchModes)
local AbilityConfigs = require(ReplicatedStorage.Scripts.Abilities)
local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")
local Analytics = Import("Analytics")
local MatchLaunch = Import("MatchLaunch")
local MatchService = Import("MatchService")
local Karts = require(Shared.Abilities.Util.Karts)
local Effects = require(Shared.Abilities.Util.Effects)
local MatchScene = require(Shared.MatchScene)
local Enums = require(Shared.Enums)
local KartRegistry = require(game:GetService("ServerScriptService").Services.KartService.Registry)
-- By path, NOT Import("KartService"): "KartService" is a FOLDER, and Import indexes modules by name,
-- so that call threw on every poll of a stopped player — taking the whole coach tick with it (lessons,
-- reactions and objectives all stopped for as long as the player was stuck, which is exactly when the
-- coaching matters). The module is `Main`; Match requires it the same way.
local KartService = require(game:GetService("ServerScriptService").Services.KartService.Main)

local TutorialService = {}

local IN_TUTORIAL_ATTR = "InTutorial"
-- Read by the boot screen (ReplicatedFirst/LoadingScreen), which holds instead of lifting while it is
-- up. Stamped for a first race hosted on THIS server; a travelling one is covered by MatchLaunch's own
-- TeleportPending. Either way the lobby this player crosses in seconds is never drawn.
local MATCH_EXPECTED_ATTR = "MatchExpected"
-- Client -> server, one bit: "the distance you armed me with has been reached". Everything the report
-- could affect is re-derived server-side in onClientReached; see the note there.
local REACHED_REMOTE = "TutorialReached"
-- BEWARE.CONFIG.SpawnBehind: how far behind the casting CFrame its slab lands. Mirrored rather than
-- required because the ability is a client-side module and this only needs the one number; if it
-- moves there, a placed wall lands that far off and the lesson's distances all shift with it.
local BEWARE_SPAWN_BEHIND = 14
-- Dev: pretend this session is the tutorial place (see onPlayer). ServerInit reads the same attribute
-- to stamp Workspace.RaceServer, so the boot screen takes the arrival path too.
local SIM_ATTR = "Kart_ForceTutorialPlace"
-- The first race's end screen, both buttons (see TutorialService.leaveFirstRace).
local RETURN_REMOTE = "TutorialReturn"
local PROFILE_KEY = "Tutorial"
-- A profile can take a moment; without a ceiling this would sit on a player who never loads one.
local PROFILE_WAIT = 20
-- How long an arrival waits for the teleport plan to be read off its join data. Short: the plan is
-- parsed on the same PlayerAdded tick, and this only covers the two handlers running in either order.
local PLAN_WAIT = 3
-- A lesson the player simply never answers still has to end: everything else is held on cooldown
-- while it is open, so a hung lesson costs them the rest of the race's bar. Never outlive the hold
-- being re-applied to the other two.
local LESSON_TIMEOUT = TutorialConfig.LessonTimeout or TutorialConfig.LessonHold

-- Per-player coaching state. Torn down when they leave or the race releases them.
type Coach = {
	player: Player,
	fired: { [string]: boolean },
	firedAt: { [string]: number }, -- repeatable cues rate-limit off this
	done: { [string]: boolean }, -- objectives ticked
	lastLap: number,
	sawKart: boolean,
	sawKartAt: number?,
	sawParked: boolean,
	raceStarted: boolean,
	abilityWasReady: boolean,
	-- Lesson sequence (TutorialConfig.Lessons): which one is live, when it opened, whether its staged
	-- threat has been fired, and how many were answered by an actual cast rather than timing out.
	raceStartedAt: number?,
	lesson: number,
	taught: number,
	saidObjective: boolean?,
	nextLessonAt: number?,
	lessonOpenedAt: number?,
	staged: boolean, -- has the threat fired AT ALL (latched; the stall timeout reads this)
	stagedAt: number?, -- when it last fired, for stageRepeat
	-- Has the ability been handed over and pointed at yet? Always true on the opening frame EXCEPT for
	-- a STAGED lesson, which waits for its threat first. `cuedAt` is what the completion timeout
	-- measures from, so waiting for the threat is not charged to the player's reaction time.
	cued: boolean,
	cuedAt: number?,
	-- When the staged beat's slow-mo runs out on its own. Nil means none is live, which is also what
	-- stops a cast outside a beat from firing the snap-back.
	slowUntil: number?,
	-- Last logged answer to "can the threat fire from where the caster is", so the 2Hz poll prints the
	-- state CHANGES rather than the same line twice a second.
	stageLog: string?,
	-- Bumped to retire an approach watcher: a repeat threat starts a new one, and the lesson ending
	-- has to stop whichever is still walking.
	watch: number?,
	-- Where the last staged threat was dropped, so the cue can wait until the player is actually near
	-- it. The wall is built CLIENT-side (OnActivated runs on clients only), so the server never has the
	-- part — but it knows where it put it, and a wall does not move.
	stageMark: Vector3?,
	-- Reactive hints (runReactions), which run BETWEEN and AFTER lessons: when the live pointer
	-- retires, and the earliest the next one may go up.
	hintUntil: number?,
	nextHintAt: number?,
	-- The set currently held off this layer's bots, as a joined key. Nil means "never told BotDriver",
	-- so the first poll always sends the real answer.
	withholdKey: string?,
	-- A stopped kart: when it stopped, and whether this stop has already spent its one rescue.
	effectLog: string?,
	-- The ability a reaction last pointed at, cleared when they press it. Drives the Shielded funnel
	-- step, which is the one that says the coaching produced a player who ANSWERS.
	awaitingAnswer: string?,
	shieldedLogged: boolean?, -- last set of live hostile effects printed, so the 2Hz poll only logs CHANGES
	movedLogged: boolean?, -- the FirstMove funnel step has been reported
	stoppedSince: number?,
	stuckRescued: boolean?,
	-- Last match phase reported to the audit log, so the 2Hz poll says each one once.
	phaseSeen: string?,
	pickedLogged: boolean?, -- the loadout lock, said once however many times the client fires it
	stop: boolean,
}
local coaches: { [Player]: Coach } = {}

-- THE FIRST RACE, SAID OUT LOUD IN THE SERVER LOG. The milestones go through Log (Studio only): a line
-- per beat per player buries the one line anyone actually searches a live server for, which is the
-- player who BAILED. Live keeps exactly that -- the ABANDONED/EARLY LEAVE warns, nothing else.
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

-- How far a player got, for the one line that matters: the leave. The SPINE IS THE MATCH PHASE, not
-- the kart: karts are spawned onto the grid DURING Selection (parked, so they can be looked at while
-- picking), so "they have a kart" and "they are on the grid" both happen before the player has chosen
-- anything. Kart/Grid are reported with order 0 — they print, they never move the player forwards.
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
	PostRace = 11,
	Finished = 12,
}
-- What LEAVING at each step actually means, since that is the question anyone reading this log has.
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
	PostRace = "left from the results screen",
}
-- Below this they never actually raced, which reads differently from a quit.
local STEP_RACING = STEP_ORDER.Go
-- At or past this the first race is effectively over, so leaving is not a failure at all.
local STEP_DONE = STEP_ORDER.PostRace

-- Match phase -> step. Countdown is the last one worth a line of its own: Racing, PostRace and the
-- rest are reported by what the player DOES (Go / Moved / Lap / Finished), and a phase line beside
-- each would be the same beat said twice.
local PHASE_STEP: { [string]: string } = {
	[Enums.Phase.Voting] = "Voting",
	[Enums.Phase.Selection] = "Selection",
	[Enums.Phase.Loading] = "Loading",
	[Enums.Phase.Countdown] = "Countdown",
	[Enums.Phase.PostRace] = "PostRace",
}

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

-- A BARE print, deliberately outside the Log mute: "who just went into a first race" is the one line
-- from this audit worth a LIVE server's console, and Log is silent there (Scripts/Log). Not a warn
-- either -- nothing has gone wrong, and an orange row for the happy path devalues the ones beside it
-- that mean something.
--
-- NAMED, unlike the leave rows below. Those drop the name so the log view can collapse them into a
-- tally ("6 quit at the lessons"); this one is asked per PERSON and there is exactly one per new
-- player, so there is no tally to protect.
local function auditJoin(player: Player)
	local a = auditOf(player)
	a.joinedAt = os.clock()
	print(string.format("[Tutorial] %s went to the tutorial — %s", who(player),
		if MatchService:IsHubServer() then "in-lobby, watchable from this server" else "reserved tutorial server"))
	Log.printf("[Tutorial] JOIN %s | job=%s", who(player), game.JobId)
end

-- A first race that stops moving. Longer than any phase takes on a healthy server: Selection and the
-- map load are the slow ones and neither is close. Reported ONCE per step, and any milestone re-arms it.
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
		-- NO NAME AND NO TIMINGS in the warn: the log view collapses identical messages into one row
		-- with a count, which is the only way to read "how many quit at the lap" off a live server.
		-- Anything per-player makes every line unique and the tally is gone. Who and how long is the
		-- Log line beside it.
		local raced = a.stepIndex >= STEP_RACING
		Log.printf("[Tutorial] %s %s | %s | %.0fs at that step, %.0fs on this server",
			if raced then "EARLY LEAVE" else "ABANDONED",
			who(player), where, os.clock() - a.stepAt, secs)
		if raced then
			warn(string.format("[Tutorial] EARLY LEAVE | %s", where))
		else
			-- Quitting before the lights is the failure worth an ERROR row: they never raced at all.
			-- Thrown on its own thread with level 0 -- this is a report, not a fault in the caller, and
			-- PlayerRemoving must still finish.
			task.spawn(error, string.format("[Tutorial] ABANDONED | %s", where), 0)
		end
	end
end

local function profile(player: Player, field: string): any
	return DataService:Get(player, { PROFILE_KEY, field })
end

local function setProfile(player: Player, field: string, value: any)
	DataService:Set(player, { PROFILE_KEY, field }, value)
end

-- One remote for everything the tutorial draws; `kind` says which. The cue carries the keybind
-- ACTION rather than a key name — only the client knows whether this player is on a keyboard, a pad
-- or a phone, and a cue that named "SHIFT" to a controller would be teaching the wrong button.
local function say(player: Player, cue: TutorialConfig.Cue)
	Log.printf("[Tutorial] cue -> %s | id=%s action=%s slot=%s dur=%s",
		player.Name, tostring(cue.id), tostring(cue.action), tostring(cue.slot), tostring(cue.duration))
	Network:FireClient("TutorialCue", player, {
		kind = "cue",
		id = cue.id,
		action = cue.action,
		text = cue.text, -- up to three words beside the key; the client drops them on a combo
		actions = cue.actions, -- a combo held together; the client prefers this over `action`
		release = cue.release, -- which of those the player should now LET GO of
		next = cue.next, -- a second step, swapped in once the first is genuinely held
		phases = cue.phases, -- race phases the client may draw it in; it holds the cue until one starts
		slot = cue.slot,
		duration = cue.duration,
	})
end

-- Objective id -> AnalyticsConfig.Funnels.Tutorial step. Only `lap` maps: finishing the race PROVES a
-- lap, so it is a real gate. `abilities` and `drift` are things a player can finish without ever
-- doing, and a funnel step backfills for everyone past it -- they report as custom events instead.
--
-- These are OBSERVED, never shown. The checklist they used to draw is gone; the ids stay because what
-- a first-timer actually managed is the one thing this race has to report.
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
			continue -- a repeatable cue, too soon: the partner corners more often than this teaches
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

-- The kart this coach may read. findByOwner answers from EVERY scene, not just this match, so a
-- free-roam kart (training, football) would do just as well -- and a free-roam kart is never Parked,
-- which reads as GO and would run the whole lesson sequence outside the race.
local function matchKartOf(player: Player): Instance?
	local kart = Karts.findByOwner(player.UserId)
	if kart and MatchLayer.isMatch(kart:GetAttribute("MatchId")) then
		return kart
	end
	return nil
end

-- Which of the three slots holds `id` on this kart, if any. The taught ability can sit in any slot:
-- the player chose the order in the picker.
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

-- Is this slot unavailable because the TUTORIAL is holding it, rather than because it was cast?
-- AbilityService stamps CdNHeld alongside the cooldown for exactly this distinction (a hold IS a
-- cooldown on that slot, which is what makes the two indistinguishable without it).
local function heldIn(kart: Instance, slot: number): boolean
	return kart:GetAttribute("Cd" .. slot .. "Held") == true
end

-- WHICH WAY THE PLAYER IS ACTUALLY GOING, which is not where the nose is pointing. `velDirAngle` is
-- the world-space motion direction: identical to yaw on a straight, and several degrees off it
-- through a drift, where the kart is sideways and travelling somewhere its bonnet is not aimed.
--
-- Everything this file places or measures "ahead" wants the direction of TRAVEL. A wall put down the
-- yaw axis mid-drift lands off to the side of the road the player is actually taking, and the cone
-- test rejects the bot they are actually driving toward.
--
-- Falls back to yaw: the pose stream carries velDirAngle (Inbound), but a state that has never been
-- posed into has neither, and BotContact reads it the same way.
local function travelYaw(st: any): number
	local a = st.velDirAngle
	return if type(a) == "number" and a == a then a else st.yaw
end

-- STATION THE OPPONENTS IN FRONT, for a lesson that needs a target rather than a threat. `on = false`
-- hands them straight back to the profile's own gap.
--
-- Asked of the governor, not taken: every attempt to move a beginners bot by boosting it lost to the
-- pacing loop, which pulls it back to its station within a poll or two (docs/tutorial.md has the four
-- rounds of it). Re-stationing is the same system agreeing to put it somewhere else.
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
	-- THIS MATCH'S BOTS ONLY, both ways. The override table is module-wide and this server runs several
	-- matches at once, so clearing it wholesale would hand another first-timer's staged opponents back
	-- mid-beat. Walking the same folder to undo is the only version that stays correct at concurrency.
	local staged = 0
	for _, k in kf:GetChildren() do
		if k:GetAttribute("SimBot") ~= true or k:GetAttribute("TeamId") ~= want.team then
			continue
		end
		local oid = k:GetAttribute("OwnerUserId")
		if typeof(oid) == "number" then
			BotGovernor.setGapOverride(oid, if on then want.gapLaps else nil)
			-- THE STATION ALONE NEVER GOT THEM THERE, and this is the part that was missing. The
			-- governor is a pacing loop, not a repositioning: from enemyGap (-0.012) to a station in
			-- front (+0.023) is ~135 studs to make up, and it may only ask for maxForm (1.6x) and may
			-- only change that by `slew` per poll. Over a 12s lesson the bots were still on their way
			-- past when the beat ended -- so the player looked up, saw nobody, and threw at empty road.
			--
			-- The boost is what actually performs the overtake; the station is what stops the governor
			-- undoing it the moment they are past. It reads as two cars racing by, which is also the
			-- nicest way to be handed a target.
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

-- WHERE THE CASTER IS, before anything is fired. Split from the cast because the DISTANCE is the
-- decision: a wall dropped too close cannot be jumped, one dropped too far is jumped short of, and
-- the beat has a way to fix either (see runLessons). Returns the nearest bot that passes the
-- direction filter at ANY distance, so the caller can tell "nobody there" from "there, but wrong".
local function findStageBot(coach: Coach, lesson: any, anySide: boolean?, cone: number?): (Instance?, number)
	local own = matchKartOf(coach.player)
	local st = own and KartRegistry.stateByModel(own)
	if not (own and st) then
		return nil, math.huge
	end
	-- Sim forward is (-cos, 0, sin) of the motion angle; the kart's own RightVector convention doesn't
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
		-- A CONE the player is actually looking down, not a half-plane: 89 degrees off the nose is
		-- still "ahead" by a dot product, and a threat there is invisible until the corner opens and
		-- they are already on it. No cone means any direction at all.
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

-- Tell `bot` to cast at the player. Goes through the same forced-victim path bots already use to aim,
-- so no new bot API is needed.
local function fireStage(coach: Coach, lesson: any, bot: Instance, dist: number): boolean
	local oid = bot:GetAttribute("OwnerUserId")
	if typeof(oid) ~= "number" then
		return false
	end
	-- A DROPPED threat has no victim to name. Passing one anyway would be a lie the ability acts on:
	-- forceActivate treats a forced victim as "the owner is not the target", which skips both the
	-- caster's ram window and its driver-side Apply — neither of which a wall wants skipped.
	local ctx = if lesson.stageAtPlayer == false then nil else { forcedVictimId = coach.player.UserId }
	-- forceActivate REFUSES by RETURNING false (unknown ability, no target), so a successful pcall is
	-- not a fired shot: taking it for one would disarm both the retry and the stall timeout.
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

-- Is `name`'s effect currently riding this kart? Reads the same server-time attribute Effects stamps
-- (Effect_<name>_Until), so the coach still hooks nothing and can still break nothing — an effect the
-- config names but no ability applies simply never reads true.
local function effectOn(kart: Instance, name: string?): boolean
	if type(name) ~= "string" then
		return false
	end
	local until_ = tonumber(kart:GetAttribute("Effect_" .. name .. "_Until")) or 0
	return until_ > workspace:GetServerTimeNow()
end

-- TIME SLOWS, and it is the KART that slows: Effect_SpeedCap, which the sim applies on both ends,
-- plus a client-side dressing (SlowMo) that makes a slower kart read as slower TIME. The render clock
-- is the one thing this may not touch - it slews inside a +-5% warp band against the server, so
-- scaling dt to fake bullet time would desync the pose stream.
--
-- `focus` is only sent for a threat that STANDS somewhere: the client outlines the nearest prop to it,
-- which for a missile would grab whatever happened to be parked near the launch.
local function beginSlowMo(coach: Coach, kart: Instance, lesson: any)
	local spec = lesson.slowMo
	if not spec then
		return
	end
	-- ONE WINDOW PER THREAT. It opens on the cast and the cue arrives inside it, so a cue that
	-- re-opened it would leave the player crawling for a second helping of the same beat.
	if coach.slowUntil and coach.slowUntil > os.clock() then
		return
	end
	Effects.speedCap(kart :: Model, spec.factor, spec.seconds)
	coach.slowUntil = os.clock() + spec.seconds
	Network:FireClient("TutorialCue", coach.player, { kind = "slowmo", seconds = spec.seconds,
		focus = if lesson.cueAtDistance then coach.stageMark else nil })
	Log.printf("[Tutorial] slow-mo %.2fx for %.1fs", spec.factor, spec.seconds)
end

-- Snaps back the moment they answer (AbilityService.onCast), which is the payoff and also a
-- requirement: the cap is applied every tick, airborne included, so a hop taken inside the slow is
-- pinned to the slow speed and lands short of the wall it was meant to clear.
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

-- Hand the ability over and point at it. Not merely unlocked: made READY. At GO primeRaceStart puts
-- every slot on its real cooldown (8-24s), and a lesson that says "press this" while the slot still
-- has 20s to run teaches the player that the cue lies.
local function openLesson(coach: Coach, kart: Instance, lesson: any)
	Import("AbilityService").readyAbility(coach.player, lesson.ability)
	say(coach.player, { id = "lesson" .. coach.lesson, trigger = "lesson", action = nil,
		slot = slotOf(kart, lesson.ability), text = lesson.text, duration = 5 })
	coach.cued = true
	coach.cuedAt = os.clock()
	-- ONLY IF THERE IS SOMETHING THERE. A staged lesson that never found a spot to fire from is cued
	-- anyway rather than hanging the sequence, and slowing time around an empty road is the loudest
	-- possible way to say the tutorial is broken.
	if coach.staged or not lesson.stageAbility then
		beginSlowMo(coach, kart, lesson)
	end
	Log.printf("[Tutorial] lesson %d OPEN | ability=%s slot=%s",
		coach.lesson, tostring(lesson.ability), tostring(slotOf(kart, lesson.ability)))
end

-- Range is not visibility. This is the other half: nothing solid between the player and where the
-- threat would land. Karts are excluded (a teammate in the way is not cover) and so is the props
-- folder, where the last attempt's slab may still be standing.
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

-- How far the player still is from where the last threat was dropped. The server never sees the wall
-- - an ability's OnActivated runs on clients only - but it knows where it put it, and a wall does not
-- move. The mark is the CASTER's spot; BEWARE's slab sits ~14 studs nearer than that.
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
		return true -- nothing to close on: a missile comes to you
	end
	local d = distanceToMark(coach)
	return d ~= nil and d <= want
end

-- PLACE THE THREAT, rather than wait for a caster to be standing where it would land.
--
-- This is what the bot-relative version could never do. BEWARE drops its slab off the CASTER's rear,
-- so the wall's distance is whatever the partner's happens to be -- and the partner's distance is not
-- ours to choose: BotGovernor holds it at allyGap (~58 studs) and pulls it straight back whenever
-- anything pushes it out. Boosting it into a far band was a fight with the pacing system, and the
-- pacing system wins.
--
-- So the tutorial names the spot: `dropAhead` studs down the player's own heading, with the ability
-- still cast BY a bot so the feed, the art and the sound are all the real thing. Two checks stand in
-- for the band, the cone and the sight test the old path needed, and neither can be gamed by where a
-- bot happens to be: there has to be GROUND under the spot, and the player has to be able to SEE it.
local DROP_PROBE_UP, DROP_PROBE_DOWN = 25, 70
-- Roughly a kart's ride height, so a placed slab sits at the same height off the road that one
-- dropped by a kart does.
local DROP_RIDE_HEIGHT = 3
-- The progress gate: fast enough that the jump the beat teaches can actually clear the slab, and
-- travelling within ~50 degrees of the road's own direction (a drift angle passes; a spin or a
-- wrong-way run does not).
local DROP_MIN_SPEED = 25
local DROP_ALONG_ROAD_DOT = 0.64

-- The tutorial arena's road path, read once per session from the arena's GameLogic.RoadNodes.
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

local function dropPlaced(coach: Coach, lesson: any): boolean
	local own = matchKartOf(coach.player)
	local st = own and KartRegistry.stateByModel(own)
	if not (own and st) then
		return false
	end
	-- DOWN THE ROAD THEY ARE TAKING, not the one they are pointing at. Through a drift those are
	-- different by enough to put the slab off the side of the track.
	local heading = travelYaw(st)
	local forward = Vector3.new(-math.cos(heading), 0, math.sin(heading))
	local ahead = tonumber(lesson.dropAhead) or 100
	-- ONLY WHILE MAKING PROGRESS. The walk below advances in RACE direction, so for a player who is
	-- reversing, spun sideways or crawling the slab would rise behind or beside them -- a beat about
	-- a threat they cannot meet. Speed says they are driving; the dot says the drive follows the road.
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
	-- ON THE ROAD, not down a straight line: 100 studs of heading leaves the track on any bend,
	-- which stood the wall in the grass. Walk the road PATH forward and drop the slab on the node
	-- line -- the middle of the road -- keeping the straight line only for a map with no nodes.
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
	-- GROUND UNDER IT. Without this the slab rises out of a ditch, off the lip of a jump, or out of
	-- thin air over a gap -- and on a corner the spot is simply off the track.
	local ground = workspace:Raycast(originPos + Vector3.yAxis * DROP_PROBE_UP,
		Vector3.yAxis * -(DROP_PROBE_UP + DROP_PROBE_DOWN), params)
	if not ground then
		return false
	end
	if lesson.stageNeedsSight and not canSee(coach, slabPos) then
		return false
	end

	-- WHO IT READS AS. The caster's position no longer matters, but the cast still has to come from
	-- somebody: the feed names them, the art is their skin, and a wall out of nowhere has no author.
	local caster = (findStageBot(coach, { stageFrom = lesson.stageFrom }, true))
		or (findStageBot(coach, {}, true))
	local oid = caster and caster:GetAttribute("OwnerUserId")
	if typeof(oid) ~= "number" then
		return false
	end

	local at = Vector3.new(originPos.X, ground.Position.Y + DROP_RIDE_HEIGHT, originPos.Z)
	-- RightVector is "behind" to every ability that reads a caster CFrame, and behind this origin is
	-- back DOWN THE ROAD toward the player -- the road tangent at the slab, not the player's own
	-- heading, so on a bend the wall stands across the track instead of angled off it.
	local dropCF = CFrame.fromMatrix(at, -slabForward, Vector3.yAxis)
	local ok, fired = pcall(function()
		return (Import("AbilityService").forceActivate(oid, lesson.stageAbility, { act = { dropCF = dropCF } }))
	end)
	if ok and fired == true then
		coach.stageMark = slabPos -- the SLAB itself, so every distance below is to the thing they jump
	end
	Log.printf("[Tutorial] placed %s %.0f studs ahead (caster %s) -> %s", tostring(lesson.stageAbility),
		ahead, tostring(caster and caster:GetAttribute("BotLabel")),
		if ok and fired == true then "DROPPED" else ("refused: " .. tostring(fired)))
	return ok and fired == true
end

-- THE APPROACH, walked far faster than the coach polls. This is the one gate where 2Hz is not good
-- enough: at 138 studs/s the player covers ~69 studs between ticks, so "within 100" would fire
-- anywhere from 100 down to 30 - the wall-in-your-face bug arriving through sampling.
--
-- Three things happen on the way in, in this order:
--   stageSettle           the cue may not land before the threat has finished ARRIVING. A BEWARE slab
--                         spends PopupTime rising out of the ground and the cast has to reach the
--                         client first, so "press jump" can otherwise be on screen while the road
--                         ahead is still empty - which teaches the cue to be ignored.
--   cueAtDistance         the key appears
--   autoAnswerAtDistance  they never pressed and are about to hit it, so the ability is cast FOR
--                         them. A first-timer bouncing off the thing they were told to jump learns
--                         nothing from it; the lesson is not ticked (a forced cast leaves no
--                         cooldown behind) so it comes round again.
--
-- Re-armed by a repeat threat; the token retires the older watcher rather than letting two of them
-- cue the same lesson.
-- ARM THE CLIENT'S OWN WATCHER for the same moment this loop is looking for. It answers first at any
-- real ping -- it reads a distance that has no latency in it, on the render frame -- and the loop below
-- stays exactly as it was, as the deadline and the fallback. Nothing is removed: a client that never
-- reports (old build, dropped packet, someone with the remote blocked) gets today's behaviour.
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
				-- TWO WAYS TO BE RESCUED, whichever lands first. Distance is the normal one and fires
				-- about a second and a half after the cue. The CLOCK covers the case distance never
				-- can: a player who stopped, spun, or drove off the line closes on nothing, and would
				-- otherwise sit there with a key on screen until the lesson timed out.
				local rescueAt = tonumber(lesson.autoAnswerAtDistance)
				local rescueAfter = tonumber(lesson.autoAnswerAfter)
				local waited = os.clock() - (coach.cuedAt or os.clock())
				if coach.cued and ((rescueAt and d <= rescueAt) or (rescueAfter and waited >= rescueAfter)) then
					-- The cap applies airborne too, so it has to come off BEFORE the hop or the jump is
					-- pinned to the slow speed and drops straight into the wall.
					endSlowMo(coach)
					Log.printf("[Tutorial] lesson %d AUTO-ANSWERED at %.0f studs (never pressed)",
						coach.lesson, d)
					-- Separately from taught/stalled: this one is "we did it for them", which is the
					-- number that says whether the beat is teaching or just carrying people.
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

-- THE CLIENT SAYS THE MOMENT ARRIVED. Everything it can influence is re-derived here rather than
-- taken from the packet: which lesson is live, whether it has already been cued, whether the ability is
-- even held. The client hands over ONE bit -- "the distance you asked about has been reached" -- and
-- the token makes sure it is about the beat still running rather than a stale one.
--
-- No rate limit of its own: the token is single-use per moment (`sent` on the client, `cued` here), and
-- a flood answers the same two branches idempotently. It is also strictly ahead of a server loop that
-- would have fired anyway.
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
		-- The settle gate is the server's and stays the server's: it is about whether the THREAT has
		-- finished arriving, which is this side's fact, not the viewer's.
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

-- ONE POLL OF A BEAT LOOKING FOR ITS MOMENT. Two ways a threat gets staged:
--
--   PLACED (dropAhead)   the tutorial names the spot, a bot casts it. For anything that lands where
--                        the caster is standing -- a wall -- this is the only way the distance can be
--                        chosen at all, and the distance IS the lesson.
--   FROM A CASTER        the old way, still right for anything that travels to the player: a missile
--                        homes, so where it is fired from only has to be somewhere they can see.
--
-- The second one carries the band, the cone and the boost, because for it "where the caster is" is
-- the whole question. See dropPlaced for why a wall could never be staged that way.
local function fireFromBot(coach: Coach, lesson: any, openFor: number, due: boolean): boolean
	local relaxed = openFor >= TutorialConfig.StageSetupSeconds
	local anySide = lesson.stageAheadOptional == true and relaxed
	-- The cone WIDENS with the setup window rather than switching off. On a twisty map a 20-degree
	-- window ahead can stay empty for the whole beat, and the reason the cone exists -- they have to
	-- have seen it coming -- is carried by stageNeedsSight anyway, which never relaxes.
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
			where = "blind" -- in range, behind a hill; the nudge keeps trying
		end
	end

	-- Nobody on the right side at all - a player who is winning has the partner BEHIND them. Nothing
	-- can be staged from there, but a boost fixes it, so find someone to push.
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
	-- A boost helps on every side but one: past the ceiling it is the governor's job to bring them
	-- back, and pushing harder only drives the beat further out of reach.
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
	-- TIME DROPS AS THE THREAT LANDS, not as the cue does. The player then watches the slab rise (or
	-- the missile leave the tube) at a fraction speed, and the key follows once it is actually there.
	-- Cueing first taught them to read an instruction about an empty road.
	beginSlowMo(coach, kart, lesson)
	if lesson.cueAtDistance then
		watchApproach(coach, lesson)
	end
end

-- EVERY ABILITY THE SEQUENCE HAS NOT HANDED OVER YET IS HELD, from the moment the lights go green.
--
-- Held rather than left to its own recharge, which is the difference between a locked card and a
-- lying one: at GO primeRaceStart puts each slot on its real cooldown, so nitro counted down from 18s
-- and then snapped to ready the instant its lesson opened. A number that is cut short teaches the
-- player not to read the numbers. A HOLD draws veiled with no countdown at all (AbilitySlots reads
-- CdNHeld), which is the honest picture of what is happening: locked, then yours.
--
-- A staged lesson keeps its own ability held until the threat is actually there, so the release and
-- the reason to press arrive together.
--
-- Topped up as the hold runs down rather than every poll: each call re-stamps a replicated attribute,
-- and 4 writes a second is churn every client's ability bar has to answer. holdLeft, not the slot's
-- cooling time -- an ability the player just cast carries its own long recharge, which used to satisfy
-- this test and leave the lock un-refreshed until it lapsed, turning a locked card back into a
-- counting one mid-lesson.
local function holdUntaught(coach: Coach)
	local Ability = Import("AbilityService")
	local lesson = TutorialConfig.Lessons[coach.lesson]
	local released = if coach.cued and lesson then lesson.ability else nil
	for _, id in TutorialConfig.AllowedAbilities do
		if id ~= released and Ability.holdLeft(coach.player, id) < TutorialConfig.LessonHold * 0.5 then
			Ability.holdAbility(coach.player, id, TutorialConfig.LessonHold)
		end
	end
end

-- Said once, in the gap after ObjectiveAfterLesson closes. A player who never reaches that lesson
-- never hears it, which is the right trade: the line is context for the race, not a step in it.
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
		-- The first lesson waits until they are actually driving; the rest follow the one before.
		if coach.lesson == 1 and os.clock() - (coach.raceStartedAt or os.clock()) < TutorialConfig.FirstLessonDelay then
			return
		end
		if coach.nextLessonAt and os.clock() < coach.nextLessonAt then
			return -- a beat between lessons, so each reads as its own moment
		end
		-- HELD UNTIL A LAP IS ON THE BOARD. A gap in seconds says "some racing happened"; this says
		-- "they got round once", which is the thing worth waiting for -- the funnel loses a quarter of
		-- first-timers between FirstLap and the finish, so the lesson with the biggest payoff in it is
		-- deliberately parked on the far side of that drop rather than spent before it.
		--
		-- It only ever DELAYS: the sequence still runs in order and the race clock still bounds it, so a
		-- player who never completes a lap gets this lesson when LessonTimeout gives up on waiting.
		if lesson.afterLap and coach.lastLap < lesson.afterLap
			and os.clock() - (coach.raceStartedAt or os.clock()) < TutorialConfig.LapWaitCeiling
		then
			return
		end
		coach.lessonOpenedAt = os.clock()
		coach.staged = not lesson.stageAbility
		coach.stagedAt, coach.stageMark, coach.stageLog = nil, nil, nil
		coach.cued = false
		-- A staged lesson opens SILENTLY and keeps its ability locked; runStage does the cueing once
		-- the threat is in the world. "Press this" means nothing until there is something to press it
		-- about, and an answer raised before that answers nothing the player ever saw.
		stationAhead(coach, lesson, true)
		if lesson.gatherAhead then
			-- OPEN ON THE SHOT, not on the clock. The bots are still overtaking when this lesson starts,
			-- so cueing here would put "throw your bomb" on screen over an empty road -- the same mistake
			-- the staged beats make when they cue before their threat has arrived. The client says when
			-- they are actually in front; StageTimeout below still opens it if that never happens.
			coach.watch = (coach.watch or 0) + 1
			coach.stagedAt = os.clock()
			armClientWatch(coach, lesson)
		elseif not lesson.stageAbility then
			openLesson(coach, kart, lesson)
		end
		return -- never test for completion on the frame it opened: the release above reads as ready
	end

	local openFor = os.clock() - coach.lessonOpenedAt
	if lesson.stageAbility then
		-- Keeps firing on stageRepeat for as long as the lesson goes unanswered. One cast is one
		-- chance at something that is over in seconds, and a player who reached for the key a moment
		-- late pressed it against nothing: the lesson ticked as taught, having taught nothing.
		runStage(coach, kart, lesson, openFor)
	end

	local slot = slotOf(kart, lesson.ability)

	-- THE DEFERRED CUE. Nothing below runs until the lesson has actually been given: while the
	-- ability is still held, its slot IS on a cooldown (that is what a hold is), so the completion
	-- test below would read the hold as a cast and tick the lesson before it was ever taught.
	--
	-- watchApproach normally gets here first, at a much finer interval. This is its backstop, and the
	-- way out when the threat never comes at all.
	if not coach.cued then
		if (coach.staged and reachedStageMark(coach, lesson)) or openFor > TutorialConfig.StageTimeout then
			openLesson(coach, kart, lesson)
		end
		return
	end

	local used = slot ~= nil and coolingIn(kart, slot)
	-- Time the player has had SINCE being told, not since the lesson opened: a staged lesson spends
	-- its opening seconds arranging the threat, and charging that to their reaction time is how a
	-- lesson times out on a player who did nothing wrong.
	local answerFor = os.clock() - (coach.cuedAt or coach.lessonOpenedAt)
	-- Three ways a lesson can never complete on its own, and every one has to time out rather than
	-- hang the sequence -- a hung lesson holds the other two abilities for the rest of the race: a
	-- staged threat that never fired (nobody in range), an ability the player does not actually have
	-- in a slot (so there is no cooldown to watch), and a player who simply never presses it.
	local stalled = ((not coach.staged or slot == nil) and answerFor > TutorialConfig.StageTimeout)
		or answerFor > LESSON_TIMEOUT
	if not (used or stalled) then
		return
	end

	-- The one line that says whether a lesson TAUGHT anything: `used` means they pressed it, `stalled`
	-- means it ran out of patience.
	Log.printf("[Tutorial] lesson %d END | %s (ability=%s, %.1fs since cue)",
		coach.lesson, if used then "used" else "STALLED", tostring(lesson.ability), answerFor)
	if used then
		coach.taught += 1
	end
	-- WHICH LESSON LOSES THEM. A custom event and not a funnel step, because a player can reach the
	-- flag having answered none of them -- as steps these would read as 100% for everyone who
	-- finished. The value is the lesson index, so the three are one event to read rather than three
	-- to line up.
	Analytics.custom(coach.player, if used then "TutorialLessonTaught" else "TutorialLessonStalled",
		coach.lesson)
	mark(coach.player, "Lesson", string.format("%d/%d %s (%s)", coach.lesson, #TutorialConfig.Lessons,
		if used then "answered" else "STALLED", tostring(lesson.ability)))
	-- A stall leaves the slow running with nothing left to answer; a cast has usually ended it already
	-- (the onCast snap-back) and this is idempotent. The watcher token retires any approach still
	-- walking toward a threat this lesson no longer owns.
	endSlowMo(coach)
	-- Hand the field back before the cursor moves: the next lesson stages its own threat off the
	-- profile's real gaps, and an opponent left parked in front is the rocket beat firing from the
	-- wrong side of the player.
	stationAhead(coach, lesson, false)
	disarmClientWatch(coach)
	coach.watch = (coach.watch or 0) + 1
	coach.lesson += 1
	coach.lessonOpenedAt = nil
	-- The INCOMING lesson's gap, not the one just finished: `coach.lesson` has already moved on, and
	-- the wait belongs to the beat it is buying room for.
	local incoming = TutorialConfig.Lessons[coach.lesson]
	coach.nextLessonAt = os.clock() + ((incoming and incoming.gap) or TutorialConfig.LessonGap)
	-- The objective, spoken INTO the gap that follows this lesson rather than after the last one. The
	-- bomb waits on a completed lap, so this is the longest stretch of the race with nothing on screen.
	sayObjective(coach, coach.lesson - 1)
	coach.staged, coach.stagedAt, coach.stageMark, coach.stageLog = false, nil, nil, nil
	coach.cued, coach.cuedAt = false, nil
	if TutorialConfig.Lessons[coach.lesson] then
		return
	end

	-- The objective is a claim about the player, so a sequence that only ever timed out must not tick
	-- it (docs/tutorial-design: a tick they didn't earn is worse than no checklist).
	if coach.taught >= #TutorialConfig.Lessons then
		complete(coach, "abilities")
	end
	-- Nothing left to point at; the client drops the pulse on a slotless payload.
	Network:FireClient("TutorialCue", coach.player, { kind = "cue", clearHud = true, text = "" })
	-- Hand the whole bar back. Safe on every ability including the one just cast: a release drops the
	-- lesson LOCK and leaves the ability's own recharge running underneath (AbilityService.holdAbility).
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

local function applyWithheld(coach: Coach, kart: Instance)
	local layer = kart:GetAttribute("MatchId")
	if type(layer) ~= "string" then
		return
	end
	-- GATE 2: is the answer actually in their hand right now? Read off the same slot cooldown the bar
	-- draws, so "the card is lit" and "a bot may attack me" are the same fact rather than two clocks
	-- that can disagree. A missing slot counts as NOT ready — better a quiet race than one that hits a
	-- player who never had the ability at all.
	local answer = TutorialConfig.AnswerAbility
	local slot = if type(answer) == "string" then slotOf(kart, answer) else nil
	local answerReady = slot ~= nil and not coolingIn(kart, slot)
	local hold = coach.lesson < (TutorialConfig.WithholdUntilLesson or 0) or not answerReady

	-- THE BANNED SET IS NEVER RELEASED. A wall is the one thing on this grid that BLOCKS rather than
	-- hits, and the whole jump lesson is a measured distance to one — so a partner dropping its own
	-- BEWARE off its rear bumper, 40 studs up the road, is not a hazard the tutorial can coach around.
	-- It also arrives through none of the staging: no range band, no approach watcher, no slow-mo.
	-- The lesson's own cast goes through forceActivate, which this gate does not touch.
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
	if not coach.raceStarted or kart:GetAttribute("Parked") == true then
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
		Log.printf("[Tutorial] reaction %s -> point at %s (slot %d)", reaction.effect, reaction.ability, slot)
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
	local step = PHASE_STEP[name]
	if step then
		mark(coach.player, step)
	end
	-- The FUNNEL half, and only this phase has one: `Finished` reports when the match releases them,
	-- which is the far side of the results screen -- so without a step here a player who raced the whole
	-- way and quit on the podium read as a drop back at FirstLap. The phase edge is the honest "they
	-- reached the end of the race" gate, and the client reports the screen itself (Tutorial/ResultsShown).
	if name == Enums.Phase.PostRace then
		Analytics.funnel(coach.player, "Tutorial", "RaceEnded")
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
			TutorialService.complete(player)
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
			Analytics.funnel(player, "Tutorial", "Go")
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
	local coach: Coach = {
		player = player,
		fired = {},
		firedAt = {},
		done = {},
		lesson = 1,
		taught = 0,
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
	Analytics.funnel(player, "Tutorial", "Finished")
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
		-- and stop it a moment later, spending the funnel's Returned step on a beat nobody saw.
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
	if not Analytics.sessionId(player, "Tutorial") then
		Analytics.beginSession(player, "Tutorial")
	end
	Analytics.funnel(player, "Tutorial", "Launched")
	-- Here rather than in coach(): the grid resolves the forced kart and the plain look off this
	-- attribute (TutorialConfig.forcedKartFor), and MatchManager:Begin has the match thread running
	-- before it returns, so setting it in the done callback is a race with the spawn.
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
		Analytics.funnel(player, "Tutorial", "Offered")
		-- NEVER SHOW THEM THE LOBBY FIRST. The race takes this player over within seconds, so the boot
		-- screen holds instead of lifting: TeleportPending for a reserve round-trip, MatchExpected for a
		-- race hosted here. Both are read by ReplicatedFirst, which has no remotes to hear it on. Raised
		-- BEFORE the launch, or the screen lifts onto the lobby in the gap.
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
	local budget = TutorialConfig.FirstLessonDelay
	for _, lesson in TutorialConfig.Lessons do
		budget += (TutorialConfig.LessonTimeout or TutorialConfig.LessonHold) + (lesson.gap or TutorialConfig.LessonGap)
		if lesson.stageAbility then
			budget += TutorialConfig.StageTimeout
		end
	end
	local mode = MatchModes.byId(TutorialConfig.ModeId)
	local duration = mode and mode.duration
	if type(duration) == "number" and budget > duration then
		warn(string.format("[TutorialService] the lesson sequence needs up to %.0fs but %s runs %ds —"
			.. " the last lesson can never open", budget, tostring(TutorialConfig.ModeId), duration))
	end
end

function TutorialService:Start()
	if not TutorialConfig.Enabled then
		return
	end
	validateConfig()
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
			coach.stop = true
			coaches[player] = nil
		end
		auditLeave(player)
	end)
end

return TutorialService
