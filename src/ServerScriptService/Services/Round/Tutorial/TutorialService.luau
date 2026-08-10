--@title: TutorialService
--[[@description:
	The first race. Two jobs, and which one it does depends on where it is running.

	IN THE HUB it decides who needs a tutorial and launches it. A first-time profile is handed to
	MatchLaunch as a preset party — one human plus three bots in the hidden `beginners` mode — and
	MatchLaunch does what it always does: reserves a private server and teleports them when
	MatchmakingConfig.MatchPlaceId is armed, or runs it as an in-lobby arena when it isn't. That is
	the whole "tutorial hub": Roblox has no way to filter who joins a PUBLIC server, so a reserved one
	is the only server whose roster you control. See docs/tutorial.md.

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
local TutorialConfig = require(ReplicatedStorage.Config.TutorialConfig)
local Log = require(ReplicatedStorage.Scripts.Log)
local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")
local Analytics = Import("Analytics")
local MatchLaunch = Import("MatchLaunch")
local MatchService = Import("MatchService")
local Karts = require(Shared.Abilities.Util.Karts)
local MatchScene = require(Shared.MatchScene)
local KartRegistry = require(game:GetService("ServerScriptService").Services.KartService.Registry)

local TutorialService = {}

local IN_TUTORIAL_ATTR = "InTutorial"
local PROFILE_KEY = "Tutorial"
-- A profile can take a moment; without a ceiling this would sit on a player who never loads one.
local PROFILE_WAIT = 20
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
	nextLessonAt: number?,
	lessonOpenedAt: number?,
	staged: boolean, -- has the threat fired AT ALL (latched; the stall timeout reads this)
	stagedAt: number?, -- when it last fired, for stageRepeat
	-- Has the ability been handed over and pointed at yet? Always true on the opening frame EXCEPT for
	-- a cueOnEffect lesson, which waits for its threat to land first. `cuedAt` is what the completion
	-- timeout measures from, so waiting for the threat is not charged to the player's reaction time.
	cued: boolean,
	cuedAt: number?,
	-- Reactive hints (runReactions), which run BETWEEN and AFTER lessons: when the live pointer
	-- retires, and the earliest the next one may go up.
	hintUntil: number?,
	nextHintAt: number?,
	-- Whether the disruptive abilities are currently held off this layer's bots. Tri-state on purpose:
	-- nil means "never told BotDriver", so the first poll always sends the real answer.
	withholding: boolean?,
	-- A stopped kart: when it stopped, and whether this stop has already spent its one rescue.
	stoppedSince: number?,
	stuckRescued: boolean?,
	stop: boolean,
}
local coaches: { [Player]: Coach } = {}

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
		actions = cue.actions, -- a combo held together; the client prefers this over `action`
		release = cue.release, -- which of those the player should now LET GO of
		next = cue.next, -- a second step, swapped in once the first is genuinely held
		awaitHud = cue.awaitHud, -- the client holds it until its own HUD has arrived
		slot = cue.slot,
		text = cue.text,
		duration = cue.duration,
	})
end

local function sendObjectives(coach: Coach)
	local list = {}
	for _, o in TutorialConfig.Objectives do
		table.insert(list, { id = o.id, text = o.text, done = coach.done[o.id] == true })
	end
	Network:FireClient("TutorialCue", coach.player, { kind = "objectives", objectives = list })
end

-- Objective id -> AnalyticsConfig.Funnels.Tutorial step. `drift` reports nothing: the funnel has no
-- step for it, and folding it onto the nearest one would log an ability use that never happened.
local FUNNEL_STEP: { [string]: string } = { lap = "FirstLap", abilities = "AbilityUsed" }

local function complete(coach: Coach, id: string)
	if coach.done[id] then
		return
	end
	coach.done[id] = true
	local step = FUNNEL_STEP[id]
	if step then
		Analytics.funnel(coach.player, "Tutorial", step)
	end
	sendObjectives(coach)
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

-- Point an opponent bot at the player so the shield lesson answers something real. Goes through the
-- same forced-victim path bots already use to aim, so no new bot API is needed — and returns false
-- when there is nobody to fire, which is what arms the timeout.
local function stageThreat(coach: Coach, lesson: any): boolean
	local own = matchKartOf(coach.player)
	local st = own and KartRegistry.stateByModel(own)
	if not (own and st) then
		return false
	end
	-- Sim forward is (-cos, 0, sin) of yaw; the kart's own RightVector convention doesn't apply to
	-- server state, and Body is frozen here anyway.
	local fx, fz = -math.cos(st.yaw), math.sin(st.yaw)
	local kf = MatchScene.kartsFolder(own:GetAttribute("MatchId"))
	if not kf then
		return false
	end
	-- Close enough that the caster is part of the moment rather than a slow arriving from nowhere. The
	-- magnet wants a much tighter figure than a rocket: its own reach is 50 studs, and a field strung
	-- between two karts a stadium apart is a debuff with no author.
	local range = tonumber(lesson.stageRange) or TutorialConfig.StageRange
	local best, bestDist = nil, math.huge
	for _, k in kf:GetChildren() do
		if k:GetAttribute("SimBot") ~= true or k:GetAttribute("TeamId") ~= lesson.stageFrom then
			continue
		end
		local bs = KartRegistry.stateByModel(k)
		if not bs then
			continue
		end
		local dx, dz = bs.position.X - st.position.X, bs.position.Z - st.position.Z
		-- In FRONT of the player by default: a ROCKET from behind arrives with no warning. A lesson
		-- whose threat needs no warning opts out (stageAhead = false) — and has to, because the
		-- beginners profile parks opponents just BEHIND the player (BotConfig enemyGap), so a
		-- front-only search is waiting for the one place they are told not to be.
		if lesson.stageAhead ~= false and dx * fx + dz * fz <= 0 then
			continue
		end
		local dist = math.sqrt(dx * dx + dz * dz)
		if dist <= range and dist < bestDist then
			best, bestDist = k, dist
		end
	end
	if not best then
		return false -- nobody ahead yet; runLessons retries until StageTimeout
	end
	local oid = best:GetAttribute("OwnerUserId")
	if typeof(oid) ~= "number" then
		return false
	end
	-- forceActivate REFUSES by RETURNING false (unknown ability, no target), so a successful pcall is
	-- not a fired rocket: taking it for one would disarm both the retry and the stall timeout below.
	local ok, fired = pcall(function()
		return (Import("AbilityService").forceActivate(oid, lesson.stageAbility,
			{ forcedVictimId = coach.player.UserId }))
	end)
	Log.printf("[Tutorial] stage %s from %s (%.0f studs) -> %s",
		tostring(lesson.stageAbility), tostring(best:GetAttribute("BotLabel")), bestDist,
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

-- Hand the ability over and point at it. Split out because a cueOnEffect lesson does this LATER than
-- the frame it opens on, and both routes must do exactly the same thing.
--
-- Not merely unlocked: made READY. At GO primeRaceStart puts every slot on its real cooldown (8-24s),
-- and a lesson that says "press this" while the slot still has 20s to run teaches the player that the
-- cue lies. Dropping the lock alone would leave exactly that.
local function openLesson(coach: Coach, kart: Instance, lesson: any)
	local Ability = Import("AbilityService")
	Ability.readyAbility(coach.player, lesson.ability)
	say(coach.player, { id = "lesson" .. coach.lesson, trigger = "lesson", action = nil,
		slot = slotOf(kart, lesson.ability), text = lesson.cue, duration = 5 })
	coach.cued = true
	coach.cuedAt = os.clock()
	Log.printf("[Tutorial] lesson %d OPEN | ability=%s slot=%s",
		coach.lesson, tostring(lesson.ability), tostring(slotOf(kart, lesson.ability)))
end

-- Keep the disruptive half of the roster off the field until the player has been taught the answer to
-- it. Driven off the lesson INDEX rather than a timer, so it tracks where the player actually is: a
-- slow first-timer is not magnetised early just because the clock ran on.
--
-- Edge-triggered — BotDriver holds the set, and re-sending it every 0.5s poll would be churn for a
-- value that changes twice a race.
-- Teach the abilities one at a time by HOLDING the other two on cooldown. The bar already draws a
-- cooling slot and a press already refuses with "cooldown", so this needs no new UI and no new remote
-- (AbilityService.holdAbility). Only the OTHER two are ever held, which is what keeps the completion
-- test honest: the taught slot's cooldown can then only come from the player pressing it.
local function runLessons(coach: Coach, kart: Instance)
	local lesson = TutorialConfig.Lessons[coach.lesson]
	if not lesson or not coach.raceStarted then
		return
	end
	local Ability = Import("AbilityService")
	-- A cueOnEffect lesson holds its OWN ability too, right up until the threat lands — the point of
	-- that mode is that the answer becomes available at the moment there is something to answer.
	local awaitingEffect = lesson.cueOnEffect ~= nil and coach.lessonOpenedAt ~= nil and not coach.cued
	for _, other in TutorialConfig.AllowedAbilities do
		-- Topped up as the HOLD runs down rather than every poll: each call re-stamps a replicated
		-- attribute, and 4 writes a second is churn every client's ability bar has to answer.
		--
		-- holdLeft, not the slot's cooling time: an ability the player just cast carries its own long
		-- recharge, which used to satisfy this test and leave the lock un-refreshed until it lapsed —
		-- and a lapsed lock turns a locked card back into a counting one mid-lesson.
		if (other ~= lesson.ability or awaitingEffect)
			and Ability.holdLeft(coach.player, other) < TutorialConfig.LessonHold * 0.5 then
			Ability.holdAbility(coach.player, other, TutorialConfig.LessonHold)
		end
	end

	if not coach.lessonOpenedAt then
		-- The first lesson waits until they are actually driving; the rest follow the one before.
		if coach.lesson == 1 and os.clock() - (coach.raceStartedAt or os.clock()) < TutorialConfig.FirstLessonDelay then
			return
		end
		if coach.nextLessonAt and os.clock() < coach.nextLessonAt then
			return -- a beat between lessons, so each reads as its own moment
		end
		coach.lessonOpenedAt = os.clock()
		coach.staged = not lesson.stageAbility
		coach.stagedAt = nil
		coach.cued = false
		-- A cueOnEffect lesson opens SILENTLY: no cue, and the ability stays locked. It stages its
		-- threat first and waits for it to actually land, because "press this" means nothing until
		-- there is something to press it about — and a bubble raised before anything happened blocks
		-- an effect the player never saw. Cued below, the moment the effect is on them.
		if not lesson.cueOnEffect then
			openLesson(coach, kart, lesson)
		end
		return -- never test for completion on the frame it opened: the release above reads as ready
	end

	-- Keep trying to stage until an opponent is actually in range.
	--
	-- And with stageRepeat, keep DOING it: the threat re-fires on that cadence for as long as the
	-- lesson goes unanswered. One cast was a single chance at a debuff that expires in a few seconds
	-- (MagnetRig EnemyDurSec), and a player who reached for the bubble a moment late pressed it
	-- against nothing — the lesson ticked as taught, having taught nothing. The alternative was
	-- lengthening the magnet itself, which would retune a live ability for every race in the game to
	-- fix one lesson. Repetition costs the tutorial nothing and is what a tutorial is for.
	--
	-- `staged` stays latched once it has fired even once, because the stall timeout below asks "did
	-- this threat ever happen" — resetting it per repeat would read as never having fired at all.
	if lesson.stageAbility then
		local since = os.clock() - (coach.stagedAt or 0)
		local due = not coach.staged or (lesson.stageRepeat ~= nil and since >= lesson.stageRepeat)
		if due and stageThreat(coach, lesson) then
			coach.staged = true
			coach.stagedAt = os.clock()
		end
	end

	local slot = slotOf(kart, lesson.ability)
	local openFor = os.clock() - coach.lessonOpenedAt

	-- THE DEFERRED CUE. Nothing below runs until the lesson has actually been given: while the
	-- ability is still held, its slot IS on a cooldown (that is what a hold is), so the completion
	-- test below would read the hold as a cast and tick the lesson before it was ever taught.
	if not coach.cued then
		if effectOn(kart, lesson.cueOnEffect) then
			openLesson(coach, kart, lesson)
		elseif openFor > TutorialConfig.StageTimeout then
			-- The threat never landed — nobody in range the whole time, or an ability that refused.
			-- Teach it anyway rather than hold the sequence (and the other two abilities) hostage to a
			-- moment that is not coming.
			openLesson(coach, kart, lesson)
		end
		return
	end

	local used = slot ~= nil and coolingIn(kart, slot)
	-- Time the player has had SINCE being told, not since the lesson opened: a cueOnEffect lesson
	-- spends its opening seconds waiting for the threat, and charging that to their reaction time is
	-- how a lesson times out on a player who did nothing wrong.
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
	-- means it ran out of patience. A run of stalls is why the drift cue never gets its turn.
	Log.printf("[Tutorial] lesson %d END | %s (ability=%s, %.1fs since cue)",
		coach.lesson, if used then "used" else "STALLED", tostring(lesson.ability), answerFor)
	if used then
		coach.taught += 1
	end
	coach.lesson += 1
	coach.lessonOpenedAt = nil
	coach.nextLessonAt = os.clock() + TutorialConfig.LessonGap
	coach.staged, coach.stagedAt = false, nil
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
	local ids = TutorialConfig.WithheldBotAbilities
	if not ids or #ids == 0 then
		return
	end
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
	if coach.withholding == hold then
		return
	end
	coach.withholding = hold
	Import("BotDriver").withholdAbilities(layer, if hold then ids else nil)
	Log.printf("[Tutorial] bot abilities %s | %s ready=%s lesson=%d",
		if hold then "WITHHELD" else "released", tostring(answer), tostring(answerReady), coach.lesson)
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
		local KartService = Import("KartService")
		-- Respect the shared recovery cooldown: this is the same budget a manual unstuck spends, and
		-- ignoring it would let the tutorial reposition a kart faster than the anticheat expects.
		if KartService:RecoveryCooldownRemaining(coach.player) <= 0 then
			coach.stuckRescued = true -- once per stop, not every poll until they move
			local ok = KartService:RecoverToTrack(coach.player)
			KartService:StampRecovery(coach.player)
			Log.printf("[Tutorial] stuck %.1fs -> RecoverToTrack: %s", stalledFor, tostring(ok))
		end
	end
end

-- Drop a reactive pointer. Kept separate because two things retire one — its own hold expiring, and
-- the lesson runner taking the pointer back — and both have to leave the client in the same state.
local function clearHint(coach: Coach)
	if not coach.hintUntil then
		return
	end
	coach.hintUntil = nil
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
local function runReactions(coach: Coach, kart: Instance)
	local now = os.clock()
	if coach.hintUntil and now >= coach.hintUntil then
		clearHint(coach)
	end
	-- A lesson is open: it owns the card pulse until it is answered or times out.
	if coach.lessonOpenedAt then
		clearHint(coach)
		return
	end
	if coach.hintUntil or now < (coach.nextHintAt or 0) then
		return
	end
	for _, reaction in TutorialConfig.Reactions do
		if not effectOn(kart, reaction.effect) then
			continue
		end
		local slot = slotOf(kart, reaction.ability)
		-- coolingIn covers a lesson hold too — a hold IS a cooldown on this slot — so this cannot
		-- light up an ability the sequence is deliberately keeping from them.
		if not slot or coolingIn(kart, slot) then
			continue
		end
		say(coach.player, { id = "react_" .. reaction.effect, trigger = "reaction", action = nil,
			slot = slot, text = nil, duration = TutorialConfig.ReactionHold })
		coach.hintUntil = now + TutorialConfig.ReactionHold
		coach.nextHintAt = now + TutorialConfig.ReactionGap
		return
	end
end

-- One poll of what the player's kart says about them. Everything read here is stamped by something
-- else that was going to stamp it anyway (LapTracker: Place/Lap, AbilityService: Ability1/Cd1Until,
-- the round: Parked), which is why the coach needs no hooks into the match.
local function poll(coach: Coach)
	local player = coach.player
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
		sendObjectives(coach)
		fire(coach, "grid")
		Analytics.funnel(player, "Tutorial", "Started")
	end

	if not coach.raceStarted then
		local parked = kart:GetAttribute("Parked") == true
		coach.sawParked = coach.sawParked or parked
		-- Parked is stamped just AFTER the kart is parented (the driver mount yields in between), so
		-- "not parked" alone would call GO on the grid. Wait until we have seen it held -- or until we
		-- have watched it long enough that we cannot have missed the hold, which is the coach that
		-- attached to a race already running.
		local missedTheGrid = os.clock() - (coach.sawKartAt or os.clock()) > TutorialConfig.StageTimeout
		if not parked and (coach.sawParked or missedTheGrid) then
			coach.raceStarted = true
			coach.raceStartedAt = os.clock()
			fire(coach, "go")
		end
		return -- nothing below means anything while the grid is still held
	end

	local lap = tonumber(kart:GetAttribute("Lap")) or 0
	if lap > coach.lastLap then
		coach.lastLap = lap
		if lap >= 1 then
			fire(coach, "lap")
			complete(coach, "lap")
		end
	end

	applyWithheld(coach, kart)
	runLessons(coach, kart)
	runReactions(coach, kart)

	-- Drifting, off the server's own copy of their sim state (Inbound fills it from the pose stream),
	-- so the tick is earned by actually doing it rather than by being told about it.
	local st = KartRegistry.stateByModel(kart)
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

-- They finished (or the race let them go). Only the FIRST completion is worth reporting.
function TutorialService.complete(player: Player)
	if profile(player, "Completed") == true then
		return
	end
	setProfile(player, "Completed", true)
	Analytics.funnel(player, "Tutorial", "Finished")
	Analytics.onboarding(player, "FirstRaceFinish")
end

-- Put `player` in their first race. Returns false if there was nothing to launch.
function TutorialService.launch(player: Player): boolean
	local mode = TutorialConfig.ModeId
	setProfile(player, "Done", true) -- before the launch: a failure must not re-offer forever
	setProfile(player, "Attempts", (tonumber(profile(player, "Attempts")) or 0) + 1)
	Analytics.funnel(player, "Tutorial", "Launched")
	-- Here rather than in coach(): the grid resolves the forced kart and the plain look off this
	-- attribute (TutorialConfig.forcedKartFor), and MatchManager:Begin has the match thread running
	-- before it returns, so setting it in the done callback is a race with the spawn.
	player:SetAttribute(IN_TUTORIAL_ATTR, true)

	-- An in-lobby match answers inside start(); a teleport's outcome only lands after the reserve
	-- round-trip, so there is nothing to report but "issued" and /tutorial must not call it refused.
	local launched = MatchLaunch.destination(nil) ~= MatchLaunch.Lobby
	MatchLaunch.start({
		players = { player },
		teams = { { player.UserId } },
		modeId = mode,
		teamSize = 2,
		bots = #TutorialConfig.BotTeamIds,
		botTeamIds = TutorialConfig.BotTeamIds,
		tutorial = true,
		mapName = TutorialConfig.MapName,
		mapBallot = TutorialConfig.MapBallot,
	}, function(ok, reason)
		launched = ok
		if not ok then
			-- Nothing is going to race: leaving the flag on would lock their garage to the starter kart
			-- and refuse every ability equip (AbilityService's tutorial-locked gate) for the session.
			player:SetAttribute(IN_TUTORIAL_ATTR, nil)
			warn(string.format("[TutorialService] could not start %s's first race: %s", player.Name, tostring(reason)))
			return
		end
		-- In-lobby: the match is running on THIS server, so coach from here. On a teleport the far
		-- side picks them up from the plan instead (see Start).
		if MatchLaunch.destination(nil) == MatchLaunch.Lobby then
			TutorialService.coach(player)
		end
	end)
	return launched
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

local function onPlayer(player: Player)
	task.spawn(function()
		-- Wait for the profile before reading it: a default-shaped read on an unloaded profile says
		-- "no tutorial yet" for everyone, which would send veterans back through it.
		local deadline = os.clock() + PROFILE_WAIT
		while os.clock() < deadline and not DataService:GetProfile(player) do
			task.wait(0.5)
		end
		if player.Parent ~= Players or not DataService:GetProfile(player) then
			return
		end

		-- A tutorial that TELEPORTED here: the plan says so, and this is the far side of it.
		if MatchService:GetTeleportPlan().tutorial then
			TutorialService.coach(player)
			return
		end

		if not shouldOffer(player) then
			return
		end
		Analytics.funnel(player, "Tutorial", "Offered")
		task.wait(TutorialConfig.StartDelay)
		if player.Parent == Players and shouldOffer(player) then
			TutorialService.launch(player)
		end
	end)
end

function TutorialService:Init()
	Network.getRemoteEvent("TutorialCue")
end

function TutorialService:Start()
	if not TutorialConfig.Enabled then
		return
	end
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
	end)
end

return TutorialService
