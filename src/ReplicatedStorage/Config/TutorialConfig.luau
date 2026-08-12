--!strict
--@title: TutorialConfig
--[[@description:
	The first-race tutorial: where it runs, who gets it, and everything it shows.

	THE HUB. Roblox gives you no way to filter who joins a PUBLIC server — the matchmaker decides, and
	no API routes players by account age or a profile flag. A reserved server is the only server whose
	roster you control, so "a hub for tutorial people" means: reserve one and teleport them into it.
	That is the same machinery matches already use (MatchLaunch -> MatchHost), so the tutorial simply
	launches a match like anything else and gets its private hub for free when
	MatchmakingConfig.MatchPlaceId is armed. With it at 0 (the default, and always in Studio) the same
	race runs as an in-lobby arena instead. See docs/tutorial.md.

	HOW IT TEACHES. Not with words — a driver at 130 studs/s cannot read one. Two channels:

	  OBJECTIVES  a short standing list that ticks off ("Drift a corner" ✓). Glanceable, gives the
	              player something to DO, and is the ONLY text the tutorial is allowed.
	  CUES        a bare key glyph, or a pulse on the real ability card, at the moment the thing
	              becomes true. `action` names a KEYBIND, never a key: the client resolves it per
	              device, and per device it draws a DIFFERENT KIND of prompt — a key cap on a
	              keyboard, the pad's own button artwork on a controller, and on touch a click icon
	              sat on the on-screen button itself, since a phone has no key to draw. One row here,
	              three devices, no branching. See docs/tutorial-design.md.
	              A cue with a `slot` pulses the card AND presses its key (ShowSlotKeyCue): the pulse
	              says which ability, the cap says which button, and a first-timer reads the card art
	              long before the badge on the corner of it.

	There are no cue strings. A beat that cannot be taught by pointing at the thing the player presses
	is not a cue; it is an announcement, and this game does not have those. ]]

export type Objective = {
	id: string,
	text: string, -- imperative and short: it sits on screen for the whole race
}

export type Cue = {
	id: string,
	-- What has to happen. These are the ones TutorialService.poll actually fires; a trigger it does not
	-- implement never fires and is silently dead, so add the poll side before adding a name here.
	--   grid          on the start grid, before GO
	--   go            the lights went green
	--   stopped       they have not moved forward for a few seconds
	--   abilityReady  their ability came off cooldown
	--   lap           they completed a lap
	--   trailing      they have fallen to the back
	trigger: string,
	-- A KeybindConfig action id. The client turns it into whatever that player's device shows.
	action: string?,
	-- ...or several, held TOGETHER (the rocket start is the handbrake + the gas). Wins over `action`.
	-- An ENTRY may itself be a list, meaning "any one of these": drift is Shift + (A **or** D), and
	-- the client renders a nested group joined by "/" rather than "+". See KeyHint.toGroups.
	actions: { any }?,
	-- A SECOND step, swapped in once every key in `actions` is genuinely held. Used to teach a combo
	-- one key at a time: the gas, then the gas plus the handbrake. Client-side, off the real input.
	next: { actions: { any }?, release: { string }? }?,
	-- Which of those actions the player should now LET GO of. Both mechanics here fire on the release
	-- (the rocket start on dropping the handbrake, the drift turbo on dropping the drift key), and a
	-- cap that only presses down teaches half of each. Same row, different instruction.
	release: { string }?,
	-- Race phases this cue may be drawn in, overriding TutorialConfig.CuePhases. A cue that arrives
	-- outside them is HELD until one starts (or dropped at CueHoldTimeout), and taken down again if the
	-- race leaves them.
	phases: { string }?,
	-- Ability slot instead of an action, for the "press this ability" cue.
	slot: number?,
	duration: number?,
	delay: number?,
	once: boolean?,
}

local TutorialConfig = {}

TutorialConfig.Enabled = true
TutorialConfig.AutoStart = true
TutorialConfig.StartDelay = 4

TutorialConfig.ModeId = "beginners"
TutorialConfig.BotTeamIds = { "T1", "T2", "T2" }

TutorialConfig.AllowedAbilities = { "Jump", "NitroBoost", "Shield" }

-- Which card the selector points at for each slot during a tutorial (GridSelector.highlight). A first
-- timer facing a grid and a countdown needs to be shown one card, not asked to evaluate three. Same
-- order as TutorialConfig.Lessons below: the slot they fill first (Q) is the one taught first, so the
-- lessons walk the bar left to right instead of hopping across it.
TutorialConfig.RecommendedAbilities = { "NitroBoost", "Jump", "Shield" }

-- The map, every time. A tutorial you are TUNING has to be the same track twice, and a map vote with
-- one voter is a menu nobody asked for standing between them and their first race. Must be a
-- MapConfig id that loads; an unknown one falls back to the normal ballot rather than failing.
TutorialConfig.MapName = "Desert"

-- The tutorial's ballot. ONE entry, which is what skips the vote: Match runs no Voting phase for a
-- single-candidate ballot, so a first race goes straight to the ability pick. Adding a second entry
-- here brings the vote screen back — a one-option vote teaches nothing while still costing the screen,
-- and picking a track is not what a first race is for.
-- Every id must be a MapConfig entry that loads; unknown ones are dropped, and if that leaves none
-- the normal random ballot is used instead (which WOULD show a vote).
TutorialConfig.MapBallot = { "Desert" }

-- The kart a tutorial racer drives, whatever the garage says. DataTemplate's free starter, so a first
-- race is the kart a first player actually has.
--
-- BOTS ARE PINNED SEPARATELY, in BotConfig.Profiles.beginners.roster, and must not land on this one.
-- This used to claim they "roll their own karts (BotPersona)" — they do not: BotConfig.KartId pins
-- every bot in the game to one kart, and it is this same Kart5, so the whole grid turned up driving
-- the player's car.
TutorialConfig.KartId = "Kart5"

-- KARTS A FIRST RACE MUST NOT PUT ON THE GRID. Not a balance rule — a reveal one. Formula and Super
-- Car are the two most expensive things in the kart roster, and a player who is shown them in the
-- race they are handed for free has been given the ending first: there is nothing left to want. The
-- beginners roster sits at the 200-700 Volt end on purpose.
--
-- Enforced at boot by TutorialService.validateConfig, which also checks the bots differ from each
-- other and from the player -- the failure this exists to catch is silent, and looks like a design
-- choice rather than a bug.
TutorialConfig.HiddenKarts = { "Kart4", "Kart6" } -- Formula Car, Super Car

-- WHEN A CUE MAY BE ON SCREEN. Every cue this tutorial has is a DRIVING cue — a key to hold, a card
-- to press — so none of them belong over the vote, the ability picker or the results. The client
-- holds anything that arrives outside these and shows it the moment one starts; leaving them takes
-- the live cue down.
--
-- This replaced an `awaitHud` flag that polled for the ability bar with a wall-clock timeout, and
-- when that timed out it showed the cue ANYWAY — which is how the throttle cap ended up over the
-- ability picker. A phase is an event the round already broadcasts and is never a guess.
TutorialConfig.CuePhases = { "Countdown", "Racing" }
-- How long a held cue waits for its phase before being dropped. It is dropped, not shown late: a
-- driving instruction that arrives after the moment it described is worse than silence.
TutorialConfig.CueHoldTimeout = 25

TutorialConfig.PollInterval = 0.5
TutorialConfig.TrailingPlace = 3

-- THE CHECKLIST. Three, because a list you can't take in at a glance is a list nobody reads. Each is
-- something the server can actually SEE happen (TutorialService.poll), so none of them can be ticked
-- by accident or stick unticked when the player did it.
-- THE LESSON SEQUENCE. A first-timer with three abilities on the bar presses one or none, so they are
-- taught one at a time: the other two are HELD on cooldown (AbilityService.holdAbility) until their
-- turn, which needs no new UI — the bar already draws a cooling slot, and a press already refuses.
--
-- Ordered so each lesson has a moment where it is obviously the right answer, ending on the one with
-- a staged threat behind it:
--   1. NitroBoost  a straight, right after the start. Safe, instant payoff, "abilities make me fast".
--   2. Jump        quick and situational.
--   3. Shield      an opponent bot is told to fire at the player (BotDriver casts through
--                  AbilityService.forceActivate with a forcedVictimId), so the shield answers
--                  something real rather than being pressed at nothing.
--
-- `hold` is how long the untaught ones stay unavailable; it is re-applied while a lesson is live, so
-- it never expires out from under the sequence.
TutorialConfig.LessonHold = 30

-- Whether an ability lesson also draws the KEY, next to the card it pulses. The card carries a badge
-- already, but a first-timer meeting the bar for the first time at 130 studs/s reads the picture, not
-- the small print on it — so the cue presses the key itself (KeyHint) while the pulse says which card.
-- Costs nothing on touch: KeyHint refuses there, and the card is the button you tap anyway.
-- False goes back to the pulse alone.
TutorialConfig.ShowSlotKeyCue = true
--
-- No lesson names its ability. The cue it sends carries the SLOT, and the client pulses that actual
-- card — the one already wearing the key badge the player has to press. A word like "SHIELD" over the
-- top adds a thing to read and nothing to know.
--
-- THE ORDER IS THE SCHEDULE. runLessons sequences purely on FirstLessonDelay / LessonGap / the player
-- answering; there is no per-lesson trigger to write. (There used to be `trigger` and `objective`
-- fields here reading like they did something -- nothing had ever read either.)
TutorialConfig.Lessons = {
	{ ability = "NitroBoost" },
	{ ability = "Jump" },
	{ ability = "Shield",
		-- The opponent that gets told to fire, and what at. nil = no staging.
		--
		-- THE MAGNET, not a rocket. A rocket is a hit: it lands, you are shoved, it is over, and the
		-- shield's job is invisible unless the timing was perfect. The magnet is a STATE — a speed cap
		-- with the field visibly strung between the two karts — so the player feels the problem,
		-- presses the bubble, and watches it end. Shield calls Effects.cleanseHostile on raise and
		-- SpeedCap is not in CLEANSE_KEEP, so raising it genuinely escapes a magnet already riding
		-- you; there is no reaction window to hit and no way to be "too late".
		-- stageRepeat is why the short live debuff (MagnetRig EnemyDurSec, 4s) is not a problem. The
		-- opponent magnets them AGAIN on this cadence until they answer, so a player who reached for
		-- the bubble a moment late gets another one coming rather than pressing it against nothing —
		-- which would tick the lesson as taught having taught nothing. The alternative was lengthening
		-- the magnet itself, retuning a live ability for every race in the game to fix one lesson.
		-- 6s: pressure with a beat between, and ~3 attempts inside LessonTimeout.
		-- It also does the second job the first race has: showing that the game HAS other abilities.
		--
		-- stageAhead = false because the beginners profile parks opponents just BEHIND the player
		-- (BotConfig enemyGap), so demanding one in front is waiting for the place they are told not
		-- to be — and a magnet needs no warning to be fair, unlike a rocket. stageRange is the
		-- magnet's own reach (MagnetRig PullMaxStuds = 50), so the field reads as coming from a kart
		-- the player can actually see.
		stageFrom = "T2", stageAbility = "Magnetizer", stageAhead = false, stageRange = 45,
		stageRepeat = 6,
		-- CUE ON THE EFFECT, not on the lesson opening. This lesson stays silent and keeps Shield
		-- LOCKED until the magnet is actually on the player — the Effects attribute the magnet stamps
		-- (Effect_SpeedCap_Until) is what the coach watches. Only then does the card unlock and the
		-- arrow appear.
		--
		-- Cueing first taught the wrong thing twice over: the player raised the bubble while nothing
		-- was happening, so they never saw it BLOCK anything, and by the time the magnet arrived the
		-- shield had expired and its 15s recharge was running. Answering something you can feel is
		-- the entire lesson. If the threat never lands (nobody in range), StageTimeout cues it anyway
		-- rather than hold the sequence hostage.
		cueOnEffect = "SpeedCap" },
} :: { { ability: string, stageFrom: string?, stageAbility: string?, stageAhead: boolean?,
	stageRange: number?, stageRepeat: number?, cueOnEffect: string? } }

-- ABILITIES THE FIELD MAY NOT USE YET, and the rule that decides when.
--
-- Held off the BOTS' own cast loop only (BotDriver.withholdAbilities). The shield lesson's staged
-- magnet goes through forceActivate, a different path entirely, so the lesson still fires its own on
-- cue — this is about nobody being hit by surprise when there is nothing they can do about it.
--
-- TWO GATES, and the second is the important one:
--   1. Until the sequence reaches WithholdUntilLesson (the shield lesson), so a player being taught
--      the boost is not also being dragged backwards. Two lessons at once teaches neither.
--   2. Whenever AnswerAbility is not READY. Being hit by something you have no answer to is not a
--      lesson, it is just losing — the player learns nothing and resents the bot. Gated on the
--      shield's real cooldown, so the loop becomes: shield comes up -> a bot attacks -> they answer
--      it -> shield goes down -> the field leaves them alone until it returns.
TutorialConfig.WithheldBotAbilities = { "Magnetizer", "SlimeThrow" }
TutorialConfig.WithholdUntilLesson = 3
-- The ability the tutorial treats as THE answer: what gate 2 waits for, and what every Reaction below
-- points at. One name, so the two can never disagree about what the player is being taught.
TutorialConfig.AnswerAbility = "Shield"

-- TUTORIAL-ONLY COOLDOWNS, by ability id. A first race is paced around having the answer in hand more
-- often than a real one would allow: Shield's live 15s means a beginner spends most of the race unable
-- to respond, and with the withhold rule above that also means most of the race with nothing happening
-- to them. Applied in AbilityService.cooldownFor and nowhere else, so live balance is untouched.
TutorialConfig.AbilityCooldowns = { Shield = 6 }

-- REACTIVE HINTS. The three lessons above are a script; this is what keeps coaching after it, and it
-- is the same channel — pulse the real card, no text. When one of these effects lands on the player,
-- point at the ability that answers it.
--
-- DELIBERATELY SHORT. Only the things the tutorial's own bots actually throw: the magnet (SpeedCap)
-- and slime/tomato (Slow). It used to list every hostile kind in the game — Disco, Levitate, Vortex,
-- Tumble, Stun, BrakesCut — which meant the shield card lit up for effects a first race never sees,
-- and turned a specific answer into a general alarm. A hint that fires for everything teaches nothing
-- about anything.
--
-- Shield genuinely answers both: raising it calls Effects.cleanseHostile and neither kind is in
-- CLEANSE_KEEP, so the bubble ends what is already riding you. That is the test before adding a row —
-- an entry whose ability cannot answer its effect is a hint that teaches a lie.
--
-- No Knockback or Fling even if a bot gains one: those are one-shot impulses, over before a hint can
-- be read, with nothing left to answer by the time the card lights.
-- NAME THE KIND THE ABILITY ACTUALLY APPLIES. SlimeThrow's server step is `kind = "slip"` (steer
-- scramble + wander + speed cap), NOT "slow" — so a row reading Slow watched an attribute slime never
-- writes and the hint simply never fired when you were slimed. Check the ability's Steps, not its
-- description: "it slows you down" is what it feels like, not what it stamps.
TutorialConfig.Reactions = {
	{ effect = "SpeedCap", ability = "Shield" }, -- Magnetizer
	{ effect = "Slip", ability = "Shield" }, -- SlimeThrow, and its Tomato skin
	{ effect = "Slow", ability = "Shield" }, -- FrostBlast (bots can roll it)
} :: { { effect: string, ability: string } }

-- How long a reactive pointer stays up, and the quiet between two of them.
--
-- NO GAP. In a normal race a throttle would be right — a card that lights on every effect stops being
-- a hint and becomes part of the HUD. The tutorial is the opposite case: bots only fire when the
-- shield is genuinely up (applyWithheld), so EVERY hit is one the player could have answered and
-- every one is worth pointing at. A gap here just means the hit they were most ready for went
-- uncoached. The `hintUntil` hold still stops it restarting itself every poll while it is up.
TutorialConfig.ReactionHold = 4
TutorialConfig.ReactionGap = 0

TutorialConfig.Objectives = {
	{ id = "lap", text = "Complete a lap" },
	{ id = "drift", text = "Drift a corner" },
	-- One row for the whole sequence: three separate ability rows would push the list past what a
	-- driver can take in at a glance, which is the only thing this list has to be.
	{ id = "abilities", text = "Use all 3 abilities" },
} :: { Objective }

-- A staged lesson that never fires (the opponent is too far away to shoot) must not strand the
-- sequence: past this the ability is released and cued anyway.
TutorialConfig.StageTimeout = 12
-- Breathing room between lessons. Back-to-back they blur into one instruction; a beat apart, each
-- one is its own moment.
TutorialConfig.LessonGap = 5

-- How long a lesson waits for the press before giving up and moving on. It has to be budgeted against
-- the race clock, not chosen for feel alone: three lessons at (LessonTimeout + LessonGap), after
-- FirstLessonDelay, must finish inside MatchModes `beginners`.duration or the last one never opens —
-- and an unopened lesson leaves its two held abilities locked for the rest of the race.
--   6 + 3 x (20 + 5) = 81s, inside a 90s race with a tail left to just drive.
-- Was unset, which fell back to LessonHold (30) and needed a 111s race to be safe.
TutorialConfig.LessonTimeout = 20
-- The staged rocket only fires from a bot that is IN FRONT of the player and no further than this,
-- because a rocket launched from behind is a hit with no warning — the player never sees the thing
-- they are being taught to block. Studs.
TutorialConfig.StageRange = 220
-- How long after GO the first lesson opens — enough that they are moving and off the grid.
TutorialConfig.FirstLessonDelay = 6

-- The few keys the field cannot demonstrate for them. Everything else is taught by the pulsing
-- ability card or the checklist.
TutorialConfig.Cues = {
	-- HOLD THE GAS. That is the whole grid lesson.
	--
	-- The rocket start (handbrake + gas, release at GO) was taught here and is gone: a first race is
	-- where someone learns the accelerator, and a two-key charge-and-release before they have pressed
	-- one key is a trick, not a control. The mechanic still exists in the sim for anyone who finds it.
	--
	-- The duration is a SAFETY CAP: it holds through the countdown and the GO cue below retires it.
	{ id = "launch", trigger = "grid", once = true, duration = 30,
		actions = { "throttle" } },
	-- Same single key at GO, with a short timer — the row does not change, it just stops. This is what
	-- takes the grid cue down; without it the safety cap above would leave the cap up for half a lap.
	{ id = "launchGo", trigger = "go", once = true, duration = 2, actions = { "throttle" } },
	-- A player who has STOPPED has one problem and it is not the one the lesson plan is on. Shown
	-- whatever else is happening, because nothing else matters until they are moving again.
	{ id = "stopped", trigger = "stopped", once = false, duration = 6, action = "throttle" },
} :: { Cue }

-- STOPPED, AND THEN RESCUED. Two stages off one condition: show them the throttle key first, and only
-- if that does not get them going put the kart back on the road. In that order because a player who
-- is simply not pressing anything learns something from the first, and one who is wedged in scenery
-- cannot act on it at all — teleporting immediately would teach the first player nothing.
--
-- The rescue is KartService:RecoverToTrack, the same recovery the fall watchdog uses, so it inherits
-- the anchor-to-last-grounded rule: it can never hand out track position.
-- Forward studs/s under which the kart is "not getting anywhere". SIGNED for the hint, so reversing
-- counts too — a player backing up for four seconds has not found the accelerator either.
TutorialConfig.StuckSpeed = 8
TutorialConfig.StuckHintSeconds = 4
-- The rescue additionally requires being near-STILL, so nobody is repositioned while reversing out of
-- trouble under their own steam.
TutorialConfig.StuckRescueSeconds = 9

-- How often the drift key may be shown again. It only starts once the ability lessons are done, and
-- stops the moment the player drifts after seeing it, so a short gap costs nothing — where 25s meant
-- a player who missed the first one waited most of the remaining race for a second.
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

-- The kart this player MUST race, or nil to use their own. Lives here because the id is chosen in two
-- places — the lobby spawn resolver and the race grid — and if they ever disagree, Selection's
-- "did their pick change?" test is true forever and respawns the kart on every poll.
function TutorialConfig.forcedKartFor(player: Instance?): string?
	if not player or player:GetAttribute("InTutorial") ~= true then
		return nil
	end
	local id = TutorialConfig.KartId
	return if type(id) == "string" and #id > 0 then id else nil
end

return TutorialConfig
