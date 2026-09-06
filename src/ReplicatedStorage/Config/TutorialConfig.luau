--!strict
--@title: TutorialConfig
--[[@description:
	The first-race tutorial: where it runs, who gets it, and everything it shows.
	With MatchmakingConfig.TutorialPlaceId and MatchPlaceId both 0 it runs as an in-lobby arena.
	See docs/tutorial.md and docs/tutorial-design.md. ]]

export type Cue = {
	id: string,
	-- Only the triggers TutorialService.poll implements fire; an unknown one is silently dead.
	-- grid | go | stopped | abilityReady | lap | trailing
	trigger: string,
	-- A KeybindConfig action id, resolved per device by the client.
	action: string?,
	-- The words BESIDE the key cap; never name the key. A lower-case opening gets "TAP " on touch.
	text: string?,
	-- Held TOGETHER; wins over `action`. A nested entry means "any one of these" (KeyHint.toGroups).
	actions: { any }?,
	-- A second step swapped in once every key in `actions` is genuinely held. Client-side.
	next: { actions: { any }?, release: { string }? }?,
	-- Which actions to LET GO of: both mechanics here fire on the release.
	release: { string }?,
	-- Overrides TutorialConfig.CuePhases. Outside them a cue is HELD until one starts (or dropped at
	-- CueHoldTimeout), and taken down again if the race leaves them.
	phases: { string }?,
	slot: number?,
	duration: number?,
	delay: number?,
	once: boolean?,
}

local TutorialConfig = {}

TutorialConfig.Enabled = true
TutorialConfig.AutoStart = true
TutorialConfig.ModeId = "beginners"
TutorialConfig.BotTeamIds = { "T1", "T2", "T2" }

TutorialConfig.AllowedAbilities = { "TNTDrop", "NitroBoost", "Shield" }

-- Which card GridSelector.highlight points at per slot. Same order as Lessons, so the lessons walk
-- the bar left to right.
TutorialConfig.RecommendedAbilities = { "NitroBoost", "TNTDrop", "Shield" }

-- Must be a MapConfig id that loads; an unknown one falls back to the normal ballot.
TutorialConfig.MapName = "Desert"

-- ONE entry is what skips the vote: Match runs no Voting phase for a single-candidate ballot. Unknown
-- ids are dropped, and an empty ballot falls back to the random one (which WOULD show a vote).
TutorialConfig.MapBallot = { "Desert" }

-- DataTemplate's free starter. Bots are pinned separately by BotConfig.KartId, which pins every bot in
-- the game to one kart — keep it off this one or the whole grid drives the player's car.
TutorialConfig.KartId = "Kart5"

-- Karts a first race must not reveal, enforced at boot by TutorialService.validateConfig.
TutorialConfig.HiddenKarts = { "Kart4", "Kart6" } -- Formula Car, Super Car

-- Phases a cue may be drawn in. Every cue here is a DRIVING cue, so none belong over the vote, the
-- picker or the results.
TutorialConfig.CuePhases = { "Countdown", "Racing" }
-- A held cue is DROPPED past this, never shown late.
TutorialConfig.CueHoldTimeout = 25

TutorialConfig.PollInterval = 0.5
TutorialConfig.TrailingPlace = 3

-- How long the untaught abilities stay held (AbilityService.holdAbility); re-applied while a lesson is
-- live so it never expires out from under the sequence.
TutorialConfig.LessonHold = 30

-- Whether an ability lesson also draws the KEY next to the card it pulses. On touch there is no cap,
-- so what this draws there is the lesson's words alone.
TutorialConfig.ShowSlotKeyCue = true

-- THE ORDER IS THE SCHEDULE: runLessons sequences on FirstLessonDelay / LessonGap / the player
-- answering. There is no per-lesson trigger.
-- `slowMo` caps the player (Effects.speedCap, both ends) — the cap applies airborne too, so a hop
-- taken inside it lands short.
TutorialConfig.Lessons = {
	{ ability = "NitroBoost", text = "Use your NITRO ability!" },

	{ ability = "TNTDrop", text = "Throw your BOMB!", afterLap = 1,
		-- Station both T2 bots just past the crate's ~87-stud arc (allyGap 0.015 is ~58 studs, so
		-- 0.023 is ~90). boost/boostSeconds perform the overtake; the station alone takes far longer
		-- than one lesson to satisfy.
		gatherAhead = { team = "T2", gapLaps = 0.023, boost = 55, boostSeconds = 5 },
		slowMo = { factor = 0.45, seconds = 4 } },

	-- Gap 9: the beat before this ends in slow motion, and two staged threats back to back read as one
	-- scripted stretch. Costs the worst-case budget 5s; see LessonTimeout.
	{ ability = "Shield", text = "Use your SHIELD ability!", gap = 9,
		stageFrom = "T2", stageAbility = "Rocket",
		stageRange = 170, stageMinRange = 60, stageCone = 0.85, stageNeedsSight = true,
		stageAheadOptional = true, stageLeadBoost = 45, stageRepeat = 7,
		slowMo = { factor = 0.3, seconds = 5 } },
} :: { {
	ability: string, text: string?,
	-- Overrides LessonGap. Counted against the race-clock budget by TutorialService.validateConfig.
	gap: number?,
	-- Hold the lesson until this many laps, bounded by LapWaitCeiling.
	afterLap: number?,
	-- stageAtPlayer = false for a threat that is DROPPED rather than aimed: naming a victim tells
	-- forceActivate the owner is not the target, skipping the caster's own ram window and Apply.
	stageFrom: string?, stageAbility: string?, stageAtPlayer: boolean?,
	-- stageCone is the COSINE of the half-angle off the player's nose (a positive dot alone accepts a
	-- caster 89 degrees to the side); stageAheadOptional drops both tests after StageSetupSeconds.
	-- dropAhead PLACES it that many studs down the player's heading instead, which makes the band, the
	-- cone and the boost unused.
	dropAhead: number?,
	stageRange: number?, stageMinRange: number?, stageCone: number?, stageNeedsSight: boolean?,
	stageAheadOptional: boolean?,
	-- Studs/s of boost fed to the CASTER each poll until it reaches the band; the player is never
	-- capped to open a gap.
	stageLeadBoost: number?, stageRepeat: number?,
	-- Station every bot on `team` at `gapLaps` ahead for the lesson, then hand them back
	-- (BotGovernor.setGapOverride). The bots are re-stationed, never the player, and never shoved.
	gatherAhead: { team: string, gapLaps: number, boost: number?, boostSeconds: number? }?,
	-- Measured from where the threat LANDED, not timed from the cast; unset means the launch is the
	-- moment. stageSettle holds the cue until the threat has finished arriving.
	stageSettle: number?, cueAtDistance: number?,
	-- Two rescues, whichever comes first: closing on the threat, or the clock.
	autoAnswerAtDistance: number?, autoAnswerAfter: number?,
	slowMo: { factor: number, seconds: number }?,
} }

-- How long a beat may nudge its caster into the band before settling for a worse shot.
TutorialConfig.StageSetupSeconds = 4

-- Much faster than PollInterval: at 0.5s a sample is 69 studs of error, on the side that puts the wall
-- in the player's face.
TutorialConfig.StageWatchInterval = 0.08

-- What stageCone is multiplied by after StageSetupSeconds without a shot. It widens rather than
-- switches off; stageNeedsSight never relaxes.
TutorialConfig.StageConeRelax = 0.65

-- Held off the BOTS' own cast loop only (BotDriver.withholdAbilities); the lesson's own staged cast
-- goes through forceActivate. Released once the sequence reaches WithholdUntilLesson AND while
-- AnswerAbility is READY, so nobody is hit by something they have no answer to.
TutorialConfig.WithheldBotAbilities = { "Magnetizer", "SlimeThrow" }

-- Never released. BEWARE's slab rises 14 studs off the CASTER's own rear, so a partner ~58 studs up the
-- road puts a wall in the player's face at 130 studs/s with no cue. The lesson's forceActivate path
-- still lands.
TutorialConfig.BotBannedAbilities = { "BEWARE" }
TutorialConfig.WithholdUntilLesson = 3
-- One name, so the withhold gate and the Reactions below can never disagree.
TutorialConfig.AnswerAbility = "Shield"

-- Tutorial-only cooldowns, applied in AbilityService.cooldownFor and nowhere else.
TutorialConfig.AbilityCooldowns = { Shield = 6 }

-- Only the effects the tutorial's own bots actually throw: a hint that fires for everything teaches
-- nothing. NAME THE KIND THE ABILITY APPLIES (SlimeThrow stamps "slip", not "slow") and only pair an
-- effect with an ability that genuinely answers it.
TutorialConfig.Reactions = {
	{ effect = "SpeedCap", ability = "Shield" }, -- Magnetizer
	{ effect = "Slip", ability = "Shield" }, -- SlimeThrow, and its Tomato skin
	{ effect = "Slow", ability = "Shield" }, -- any Slow a bot lands
} :: { { effect: string, ability: string } }

-- Gap 0 on purpose: bots only fire while the shield is up (applyWithheld), so every hit is one the
-- player could have answered. The `hintUntil` hold stops it restarting itself every poll.
TutorialConfig.ReactionHold = 4
TutorialConfig.ReactionGap = 0

-- A staged lesson whose shot never lines up must not strand the sequence: past this the ability is
-- released and cued anyway.
TutorialConfig.StageTimeout = 9
-- Breathing room between lessons; a lesson may name its own `gap`.
TutorialConfig.LessonGap = 4

-- Budgeted against the race clock, not chosen for feel: three lessons at (LessonTimeout + LessonGap)
-- after FirstLessonDelay must fit inside MatchModes `beginners`.duration, and the STAGING WAIT counts
-- too — worst case 4 + 3 x 10 + (4 + 4 + 9) + 9 = 60s, plus LapWaitCeiling for the bomb's lap gate.
TutorialConfig.LessonTimeout = 10
-- Fallback ceiling for a lesson that names no stageRange. Studs.
TutorialConfig.StageRange = 220
-- Ceiling on an `afterLap` gate, from the green light: a lap the player never completes would take the
-- two lessons behind it down. Not in validateConfig's sum, so raising it eats the same headroom.
TutorialConfig.LapWaitCeiling = 28

TutorialConfig.FirstLessonDelay = 4

TutorialConfig.Cues = {
	-- The duration is a SAFETY CAP; the GO cue below is what actually retires this one.
	{ id = "launch", trigger = "grid", once = true, duration = 30,
		actions = { "throttle" }, text = "to drive forward" },
	{ id = "launchGo", trigger = "go", once = true, duration = 2, actions = { "throttle" },
		text = "to drive forward" },
	-- Shown whatever else is happening: nothing else matters until they are moving again.
	{ id = "stopped", trigger = "stopped", once = false, duration = 6, action = "throttle",
		text = "to drive forward" },
} :: { Cue }

-- Two stages off one condition: hint first, rescue only if that fails. The rescue is
-- KartService:RecoverToTrack, so it inherits the anchor-to-last-grounded rule and can never hand out
-- track position.
-- SIGNED, so reversing counts as not getting anywhere.
TutorialConfig.StuckSpeed = 8
TutorialConfig.StuckHintSeconds = 4
-- The rescue additionally requires being near-STILL, so nobody is moved while reversing out of trouble.
TutorialConfig.StuckRescueSeconds = 9

-- Empty string disables it. Shown in the gap after ObjectiveAfterLesson, which is the bomb's `afterLap`
-- wait — the longest silence in the race.
TutorialConfig.ObjectiveText = "The team with the most laps wins!"
TutorialConfig.ObjectiveSeconds = 6
TutorialConfig.ObjectiveAfterLesson = 1

-- Only starts once the ability lessons are done, and stops the moment the player drifts after seeing
-- it, so a short gap costs nothing.
TutorialConfig.CueRepeatGap = 10

function TutorialConfig.cuesFor(trigger: string): { Cue }
	local out: { Cue } = {}
	for _, c in TutorialConfig.Cues do
		if c.trigger == trigger then
			table.insert(out, c)
		end
	end
	return out
end

-- Lives here because the id is chosen in two places — the lobby spawn resolver and the race grid — and
-- if they disagree, Selection's "did their pick change?" test is true forever and respawns every poll.
function TutorialConfig.forcedKartFor(player: Instance?): string?
	if not player or player:GetAttribute("InTutorial") ~= true then
		return nil
	end
	local id = TutorialConfig.KartId
	return if type(id) == "string" and #id > 0 then id else nil
end

return TutorialConfig
