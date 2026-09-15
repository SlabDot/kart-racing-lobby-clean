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

-- Every player-facing string lives there, so the copy can be rewritten without reading this file.
local TutorialCopy = require(script.Parent.TutorialCopy)

local TutorialConfig = {}

TutorialConfig.Text = TutorialCopy

TutorialConfig.Enabled = true
TutorialConfig.AutoStart = true
TutorialConfig.ModeId = "beginners"
TutorialConfig.BotTeamIds = { "T1", "T2", "T2" }

TutorialConfig.AllowedAbilities = { "NitroBoost", "Shield", "TNTDrop" }

-- Which card GridSelector.highlight points at per slot. Same order as Lessons, so the lessons walk
-- the bar left to right.
TutorialConfig.RecommendedAbilities = { "NitroBoost", "Shield", "TNTDrop" }

-- Must be a MapConfig id that loads; an unknown one falls back to the normal ballot.
TutorialConfig.MapName = "Forest"

-- ONE entry is what skips the vote: Match runs no Voting phase for a single-candidate ballot. Unknown
-- ids are dropped, and an empty ballot falls back to the random one (which WOULD show a vote).
TutorialConfig.MapBallot = { "Forest" }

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
-- ONE BEAT PER ROUND (`round`), because the tutorial is a best-of-three: round one is the player
-- learning to drive with nothing shooting at them, and each round after that adds one thing.
-- `slowMo` caps the player (Effects.speedCap, both ends) — the cap applies airborne too, so a hop
-- taken inside it lands short.
TutorialConfig.Lessons = {
	-- The one ability that hits nobody, so it belongs in the round that is only about driving.
	{ ability = "NitroBoost", text = TutorialCopy.Lessons.NitroBoost, round = 1 },

	-- A lap before the first rocket: round two opened by firing at a player still finding the line.
	{ ability = "Shield", text = TutorialCopy.Lessons.Shield, round = 2, afterLap = 1,
		stageFrom = "T2", stageAbility = "Rocket",
		stageRange = 170, stageMinRange = 60, stageCone = 0.85, stageNeedsSight = true,
		stageAheadOptional = true, stageLeadBoost = 45, stageRepeat = 7,
		slowMo = { factor = 0.3, seconds = 5 } },

	-- T2 stationed just past the bomb's ~87-stud arc (0.023 laps ~ 90 studs); the boost does the overtake.
	{ ability = "TNTDrop", text = TutorialCopy.Lessons.TNTDrop, round = 3, afterLap = 1,
		gatherAhead = { team = "T2", gapLaps = 0.023, boost = 55, boostSeconds = 5 },
		slowMo = { factor = 0.45, seconds = 4 } },
} :: { {
	ability: string, text: string?,
	-- Which round of the series this beat belongs to; nil = the first. A lesson never opens before
	-- its round, and the round boundary is what separates it from the one before.
	round: number?,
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

-- Never released. BEWARE's slab rises 14 studs off the CASTER's own rear, so a partner ~20 studs up the
-- road puts a wall in the player's face at 130 studs/s with no cue and nothing to answer it with.
TutorialConfig.BotBannedAbilities = { "BEWARE" }
TutorialConfig.WithholdUntilLesson = 2 -- the Shield lesson, i.e. once AnswerAbility has been taught

-- THE SERIES IS SCRIPTED: win, lose, win. The LOSS is the point of it -- it is the round the shield
-- beat lands in, and losing one is how a first-timer learns a race can be taken back rather than that
-- they are simply good at this. They still take the match 2-1, so nothing here contradicts "a first
-- race cannot be lost" (docs/tutorial-design) -- it moves that promise from the round to the match.
-- true = the player's side takes that round; a round with no entry is raced honestly.
TutorialConfig.RoundResults = { true, false, true }

-- Sudden death from this round on. Rounds below it run their clock out and the standings stand.
TutorialConfig.OvertimeFromRound = 1
-- Sudden death at every buzzer, tied or not; only the side RoundResults hands the round to can take its lap.
TutorialConfig.OvertimeEveryRound = true

-- DRIFT IS WITHHELD until this round, and inside it until the player has driven this share of the lap
-- (measured along RoadNodes). Server-set on the kart and mirrored into the sim (Kart/Sim/Tick); the
-- client never decides it. DriftFromRound 1 with share 0 = never withheld.
TutorialConfig.DriftFromRound = 2
TutorialConfig.DriftFromLapShare = 0.5
TutorialConfig.DRIFT_LOCK_ATTR = "DriftLocked"

-- ...ON EVERY DEVICE. Drift arrives in the same round whatever you are holding, so the tutorial teaches
-- one thing at one moment and a player who swaps device mid-race sees no change. Set true to withhold
-- it on TOUCH only, on the reasoning that a key is a key while the drift button is a thumb target
-- competing with the pedals; the rule below is the one place that decides either way.
TutorialConfig.DriftWithheldOnTouchOnly = false

-- ONE OWNER OF THE RULE: the sim, the keybind legend and the touch pad all ask it. `stamped` is the
-- kart's DRIFT_LOCK_ATTR, `isTouch` the reader's own device.
function TutorialConfig.driftWithheld(stamped: boolean, isTouch: boolean): boolean
	return stamped and (isTouch or not TutorialConfig.DriftWithheldOnTouchOnly)
end

-- ROUND ONE IS SILENT. The withhold above is per-ability and still lets a bot fire something; this
-- stops the whole field casting (BotDriver.muteAbilities) until the round named here. A first-timer
-- who has not found the accelerator learns nothing from being hit, and reads it as the game cheating.
TutorialConfig.BotsSilentUntilRound = 2
-- One name, so the withhold gate and the Reactions below can never disagree.
TutorialConfig.AnswerAbility = "Shield"

-- Tutorial-only cooldowns, applied in AbilityService.cooldownFor and nowhere else.
TutorialConfig.AbilityCooldowns = { Shield = 6 }

-- Stamped as the player's kart `Toughness` (Runtime.applyEffect): hostile hits last and bite this much less. 0 = full strength.
TutorialConfig.HitToughness = 0.5

-- Only the effects the tutorial's own bots actually throw: a hint that fires for everything teaches
-- nothing. NAME THE KIND THE ABILITY APPLIES (SlimeThrow stamps "slip", not "slow") and only pair an
-- effect with an ability that genuinely answers it.
TutorialConfig.Reactions = {
	{ effect = "Drain", ability = "Shield" }, -- Magnetizer
	{ effect = "SpeedCap", ability = "Shield" }, -- Bomb / Rocket blast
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
		actions = { "throttle" }, text = TutorialCopy.Cues.launch },
	{ id = "launchGo", trigger = "go", once = true, duration = 2, actions = { "throttle" },
		text = TutorialCopy.Cues.launchGo },
	-- Shown whatever else is happening: nothing else matters until they are moving again.
	{ id = "stopped", trigger = "stopped", once = false, duration = 6, action = "throttle",
		text = TutorialCopy.Cues.stopped },
} :: { Cue }

-- Two stages off one condition: hint first, rescue only if that fails. The rescue is
-- KartService:RecoverToTrack, so it inherits the anchor-to-last-grounded rule and can never hand out
-- track position.
-- SIGNED, so reversing counts as not getting anywhere.
TutorialConfig.StuckSpeed = 8
TutorialConfig.StuckHintSeconds = 4
-- The rescue additionally requires being near-STILL, so nobody is moved while reversing out of trouble.
TutorialConfig.StuckRescueSeconds = 9

-- Empty string disables it. Shown in the gap after ObjectiveAfterLesson — round one, once the nitro
-- beat is answered and the rest of that round is just driving.
TutorialConfig.ObjectiveText = TutorialCopy.Objective
TutorialConfig.ObjectiveSeconds = TutorialCopy.ObjectiveSeconds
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
