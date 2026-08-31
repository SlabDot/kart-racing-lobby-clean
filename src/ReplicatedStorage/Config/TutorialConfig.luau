--!strict
--@title: TutorialConfig
--[[@description:
	The first-race tutorial: where it runs, who gets it, and everything it shows.

	WHERE IT RUNS. Here. The tutorial launches a match like anything else (MatchLaunch), and with
	MatchmakingConfig.TutorialPlaceId and MatchPlaceId both 0 that match is an in-lobby arena: the
	player never leaves the server they joined, so their first race can be spectated from the lobby
	and they are still in the player list when they quit. The reserved-hub flow is intact behind
	those two ids if isolation is ever worth more than being able to watch. See docs/tutorial.md.

	HOW IT TEACHES. One channel, and barely with words — a driver at 130 studs/s cannot read a
	sentence. A CUE is a key glyph reading into up to three words ("[Q] to move forward"), or a pulse
	on the real ability card, at the moment the thing becomes true. `action` names a KEYBIND, never a
	key: the client resolves it per device, and per device it draws a DIFFERENT KIND of prompt — the
	authored key cap on a keyboard, the pad's own button artwork on a controller, and on touch a click
	icon sat on the on-screen button itself (a phone has no key to draw, though it keeps the words).
	One row here, three devices, no branching. See docs/tutorial-design.md.

	A cue with a `slot` pulses the card AND presses its key (ShowSlotKeyCue): the pulse says which
	ability, the cap says which button, and a first-timer reads the card art long before the badge on
	the corner of it. Their words name the ability, since a phone has only those and the pulse.

	A beat that cannot be taught by pointing at the thing the player presses is not a cue; it is an
	announcement, and this game does not have those. ]]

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
	-- The words BESIDE the key, reading on from it: "[Q] to move forward". Keep it to a few words — it
	-- is read at speed, in peripheral vision. Never names the key (the cap does that, per device).
	-- On touch there is no cap and these stand alone, so a lower-case opening gets "TAP " in front of
	-- it; write anything that should NOT read that way as its own sentence.
	text: string?,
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
-- The beat between joining and the first race taking over. It is NOT part of the lesson sequence and
-- trimming it does not shorten the tutorial -- it is the only moment a brand-new player has to see
-- the lobby, land, and read the screen before the game starts driving them. Only spent by a player
-- who can actually see it: a travelling tutorial skips it entirely (they are behind a loading
-- screen), which is no longer the case here.
TutorialConfig.StartDelay = 6

TutorialConfig.ModeId = "beginners"
TutorialConfig.BotTeamIds = { "T1", "T2", "T2" }

TutorialConfig.AllowedAbilities = { "TNTDrop", "NitroBoost", "Shield" }

-- Which card the selector points at for each slot during a tutorial (GridSelector.highlight). A first
-- timer facing a grid and a countdown needs to be shown one card, not asked to evaluate three. Same
-- order as TutorialConfig.Lessons below: the slot they fill first (Q) is the one taught first, so the
-- lessons walk the bar left to right instead of hopping across it.
TutorialConfig.RecommendedAbilities = { "NitroBoost", "TNTDrop", "Shield" }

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

-- THE LESSON SEQUENCE. A first-timer with three abilities on the bar presses one or none, so they are
-- taught one at a time: the other two are HELD on cooldown (AbilityService.holdAbility) until their
-- turn, which needs no new UI — the bar already draws a cooling slot, and a press already refuses.
--
-- Ordered so each lesson has a moment where it is obviously the right answer, and each of the last two
-- has a staged threat that MAKES that moment rather than waiting for one:
--   1. NitroBoost  a straight, right after the start. Safe, instant payoff, "abilities make me fast".
--   2. Bomb Throw  held until a lap is on the board, then they throw a bomb at the pack ahead.
--   3. Shield      an opponent fires a rocket at them.
-- The last two STAGE their moment rather than waiting for one, through
-- AbilityService.forceActivate; each is a card that would otherwise light up with no reason behind it.
--
-- `hold` is how long the untaught ones stay unavailable; it is re-applied while a lesson is live, so
-- it never expires out from under the sequence.
TutorialConfig.LessonHold = 30

-- Whether an ability lesson also draws the KEY, next to the card it pulses. The card carries a badge
-- already, but a first-timer meeting the bar for the first time at 130 studs/s reads the picture, not
-- the small print on it — so the cue presses the key itself (KeyHint) while the pulse says which card.
-- On touch there is no cap (the card is the button you tap anyway); what the flag draws there is the
-- lesson's words on their own, beside the pulse.
-- False goes back to the pulse alone.
TutorialConfig.ShowSlotKeyCue = true
--
-- A lesson's `text` is the words BESIDE the key cap, reading on from it: "[E] Use your JUMP ability!".
-- The pulse still says which card and the cap still says which button; the words are there because a
-- first-timer who has never met an ability bar does not know that the card and the key are the same
-- instruction. Keep them short — the panel is a strip at the bottom of a screen being driven at.
--
-- THE ORDER IS THE SCHEDULE. runLessons sequences purely on FirstLessonDelay / LessonGap / the player
-- answering; there is no per-lesson trigger to write. (There used to be `trigger` and `objective`
-- fields here reading like they did something -- nothing had ever read either.)
--
-- TIME SLOWS FOR A STAGED BEAT. A threat that arrives at 130 studs/s is not time enough to find a key
-- nobody has ever pressed, so `slowMo` caps the player for a moment (Effects.speedCap, applied by the
-- sim both ends) while the client drops the pitch of the SFX bus, cools the grade and pulls the lens
-- in. It snaps back the instant they press the taught ability, which is both the payoff and a
-- requirement -- the cap applies airborne too, so a hop taken inside it lands short.
--
-- See docs/tutorial.md for why each number is where it is; every one of them was a way to fail.
TutorialConfig.Lessons = {
	{ ability = "NitroBoost", text = "Use your NITRO ability!" },

	-- THE WALL. BEWARE drops its slab 14 studs BEHIND the caster, so a bot in front puts one across
	-- the player's road, and bot [1] of the beginners roster already carries it. No bot may cast it on
	-- its own (BotBannedAbilities): those copies arrive at any range, through none of this.
	--
	-- THE WALL IS PLACED, not waited for. BEWARE drops its slab off the CASTER's rear, so a partner
	-- casting it puts the wall wherever the partner happens to be -- and that is not ours to choose:
	-- BotGovernor holds the ally at allyGap (~58 studs) and pulls it straight back when anything
	-- pushes it out. Every version that tried to move the bot into a useful spot lost that fight, and
	-- the beat simply never happened. dropAhead names the distance instead; a bot still casts it, so
	-- the feed, the art and the sound are all real.
	--
	-- THE THREE DISTANCES ARE THE JUMP ARC, and this is the part that was wrong for a long time. The
	-- hop covers ~103 studs, but it is only ABOVE a 14-stud slab between 30 and 73 studs from where
	-- they press -- it is a window, not a range. Cued at 96 studs (an earlier tuning) the kart reaches
	-- the wall 4 studs off the ground, on the way back down, and drives straight into it.
	--   100  where the slab is put, measured from the player
	--   70   the key appears: the top of the window, so pressing on the cue clears with room
	--   35   the bottom of it: the last moment a hop still gets over, so the rescue goes here
	-- Which makes the press window 1.3s at the slowed pace. Time drops on the cast, so all of it is
	-- spent watching the wall rather than arriving at it.
	-- THE BOMB, and the one lesson that is not a reaction. The other two hand the player a threat and
	-- ask them to answer it; this one hands them a target. It is the only offensive beat in the first
	-- race, so it is the one worth waiting for -- see afterLap.
	--
	-- NOT STAGED AT THE PLAYER. There is no stageAbility here: nothing is cast at them, so the lesson
	-- opens with its cue immediately like the nitro beat does. What has to be arranged is the SHOT --
	-- two opponents close together, in front, inside the throw arc -- which is gatherAhead below.
	{ ability = "TNTDrop", text = "Throw your BOMB!", afterLap = 1,
		-- PARK THE OPPONENTS IN FRONT for the length of this beat. Both T2 bots, held just past where
		-- the crate lands, so the player throws at two cars they can SEE rather than at empty road --
		-- the beginners profile otherwise keeps opponents behind (enemyGap) and the bomb goes off with
		-- nobody near it.
		--
		-- IN LAPS, because that is the governor's own unit and this is a station request rather than a
		-- shove: allyGap 0.015 is the ~58 studs the partner runs at, so 0.023 sits them around 90 --
		-- just past the crate's ~87-stud arc, which is where a throw released on the cue arrives.
		-- Their own jitter still scatters them, so they read as two cars and not one wide object.
		-- boost/boostSeconds are what actually performs the overtake -- the station alone is a pacing
		-- request the governor takes far longer than one lesson to satisfy. Sized to cover ~135 studs of
		-- catch-up and then some: they should be visibly past the player within the first few seconds of
		-- the beat, not still arriving when it ends.
		gatherAhead = { team = "T2", gapLaps = 0.023, boost = 55, boostSeconds = 5 },
		-- Shallower and shorter than the reactive beats: they are lining up a throw, not dodging
		-- something, so the slow is there to make the shot readable rather than to buy reaction time.
		slowMo = { factor = 0.45, seconds = 4 } },

	-- GAP 9, more than the default. Two staged threats back to back read as one long scripted stretch --
	-- the wall is barely behind them when the rocket is already coming -- and the beat before this one
	-- ends in slow motion, so the 5s landed while the screen was still coming back up to speed. The
	-- extra seconds are spent just racing, which is also what makes the threat land as an interruption
	-- rather than as the next thing on a list. Costs the worst-case budget 5s; see LessonTimeout.
	{ ability = "Shield", text = "Use your SHIELD ability!", gap = 9,
		stageFrom = "T2", stageAbility = "Rocket",
		stageRange = 170, stageMinRange = 60, stageCone = 0.85, stageNeedsSight = true,
		stageAheadOptional = true, stageLeadBoost = 45, stageRepeat = 7,
		slowMo = { factor = 0.3, seconds = 5 } },
} :: { {
	ability: string, text: string?,
	-- Seconds of ordinary racing before THIS lesson opens, overriding LessonGap. Counts against the
	-- race-clock budget in TutorialService.validateConfig, which warns if the sequence stops fitting.
	gap: number?,
	-- ...and a gate that is not a clock: hold the lesson until the player has completed this many laps.
	-- Bounded by LapWaitCeiling so a first-timer who never gets round still sees it.
	afterLap: number?,
	-- WHO casts, WHAT, and at whom. stageAtPlayer = false for a threat that is DROPPED rather than
	-- aimed: naming a victim tells forceActivate the owner is not the target, which skips the caster's
	-- own ram window and its driver-side Apply.
	stageFrom: string?, stageAbility: string?, stageAtPlayer: boolean?,
	-- WHERE it may be cast from, as a band of studs from the player, plus the two tests that make
	-- "ahead" mean "they can see it": stageCone is the cosine of the half-angle off the player's nose
	-- (a positive dot alone accepts a caster 89 degrees to the side, which drops threats around bends)
	-- and stageNeedsSight rays the spot for scenery in the way. stageAheadOptional drops both after
	-- StageSetupSeconds for a threat that still works from behind.
	-- dropAhead PLACES it that many studs down the player's own heading instead, which is the only way
	-- to choose the distance for a threat that lands where its caster is standing. The band, the cone
	-- and the boost below are then unused: there is nowhere for the caster to need to be.
	dropAhead: number?,
	stageRange: number?, stageMinRange: number?, stageCone: number?, stageNeedsSight: boolean?,
	stageAheadOptional: boolean?,
	-- HOW it is got into position: studs/s of boost fed to the caster each poll until it reaches the
	-- band. The caster is moved, never the player -- capping them to open a gap leaves a first-timer
	-- crawling at nothing, and it overshoots.
	stageLeadBoost: number?, stageRepeat: number?,
	-- ARRANGE A TARGET instead of a threat: ask the governor to station every bot on `team` at
	-- `gapLaps` ahead of the player for the length of the lesson, then hand them back. The bots are
	-- re-stationed, never the player, and never shoved -- see BotGovernor.setGapOverride.
	gatherAhead: { team: string, gapLaps: number, boost: number?, boostSeconds: number? }?,
	-- WHEN the player is told, measured from where the threat landed rather than timed from the cast;
	-- unset means the launch itself is the moment. stageSettle holds the cue back until the threat has
	-- finished arriving, and autoAnswerAtDistance casts the ability for a player who never pressed.
	stageSettle: number?, cueAtDistance: number?,
	-- Two rescues, whichever comes first: closing on the threat, or the clock running out on a player
	-- who is not closing on anything at all.
	autoAnswerAtDistance: number?, autoAnswerAfter: number?,
	slowMo: { factor: number, seconds: number }?,
} }

-- How long a beat may spend nudging its caster into the band before it settles for a worse shot (see
-- stageAheadOptional). Short, because nothing is on screen while it does.
TutorialConfig.StageSetupSeconds = 4

-- How often the approach to a dropped threat is measured once it is in the world. Much faster than
-- PollInterval on purpose: this is the one gate where a 0.5s sample is 69 studs of error, and the
-- error lands on the side that puts the wall in the player's face.
TutorialConfig.StageWatchInterval = 0.08

-- What a lesson's stageCone is multiplied by once StageSetupSeconds have passed without a shot. It
-- widens rather than switches off: the point of the cone is that the player saw the threat coming, and
-- on a twisty map a 20-degree window dead ahead can stay empty for the whole beat. stageNeedsSight
-- carries the same promise and never relaxes, so the worst this can do is put the threat off to one
-- side of a road they can still see down.
TutorialConfig.StageConeRelax = 0.65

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

-- ...AND THE SET NO BOT MAY EVER CAST IN A FIRST RACE, released by nothing.
--
-- BEWARE is here because a wall is the only thing on this grid that BLOCKS rather than hits, and the
-- jump lesson is a MEASURED DISTANCE to one: dropped by the lesson it lands 140-200 studs out, time
-- slows at 130 and the key appears at 100. A bot casting it on its own cadence arrives through none
-- of that — its slab rises 14 studs off its own rear bumper, which for a partner sitting ~58 studs up
-- the road is a wall in the player's face at 130 studs/s, with no cue and nothing to do about it.
--
-- Held off the bots' own cast loop only. The lesson's cast goes through AbilityService.forceActivate,
-- which is a different path and still lands.
TutorialConfig.BotBannedAbilities = { "BEWARE" }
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
	{ effect = "Slow", ability = "Shield" }, -- any Slow a bot lands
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

-- THERE IS NO CHECKLIST. `lap` / `drift` / `abilities` are still WATCHED — TutorialService.complete
-- reports each one to analytics — but nothing draws them: a standing list is a second thing to read on
-- a screen whose whole rule is one instruction at a time, and the race is short enough to be its own
-- goal.
-- A staged lesson that never fires (the opponent is too far away to shoot) must not strand the
-- sequence: past this the ability is released and cued anyway.
TutorialConfig.StageTimeout = 9
-- Breathing room between lessons. Back-to-back they blur into one instruction; a beat apart, each
-- one is its own moment. A lesson may name its own `gap` to buy more (the shield does).
TutorialConfig.LessonGap = 4

-- How long a lesson waits for the press before giving up and moving on. It has to be budgeted against
-- the race clock, not chosen for feel alone: three lessons at (LessonTimeout + LessonGap), after
-- FirstLessonDelay, must finish inside MatchModes `beginners`.duration or the last one never opens —
-- and an unopened lesson leaves its two held abilities locked for the rest of the race.
-- The STAGING WAIT counts as well, which this used to ignore: a staged lesson can spend a whole
-- StageTimeout looking for a shot before the answer clock starts. Honest worst case is
--   4 + 3 x 10 + (4 + 4 + 9) + 9 = 60s, and the bomb's lap gate can add LapWaitCeiling on top.
-- 10 rather than 20 because the beat does not need a long window: the threat repeats every few
-- seconds and answers itself for them (autoAnswerAfter) if they never press.
TutorialConfig.LessonTimeout = 10
-- Fallback ceiling for a lesson that names no stageRange of its own. Studs.
TutorialConfig.StageRange = 220
-- How long after GO the first lesson opens — enough that they are moving and off the grid.
-- THE CEILING ON AN `afterLap` GATE, measured from the green light. A lap gate waits for a thing the
-- player might never do -- spin out, drive backwards, sit still -- and a lesson that waits forever
-- takes the two behind it down with it. Past this the gate gives up and the lesson opens on the clock.
--
-- Budgeted against the race, not picked: this is the only wait in the sequence that is not already in
-- validateConfig's sum, so raising it eats the same headroom LessonTimeout does.
TutorialConfig.LapWaitCeiling = 28

TutorialConfig.FirstLessonDelay = 4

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
		actions = { "throttle" }, text = "to drive forward" },
	-- Same single key at GO, with a short timer — the row does not change, it just stops. This is what
	-- takes the grid cue down; without it the safety cap above would leave the cap up for half a lap.
	{ id = "launchGo", trigger = "go", once = true, duration = 2, actions = { "throttle" },
		text = "to drive forward" },
	-- A player who has STOPPED has one problem and it is not the one the lesson plan is on. Shown
	-- whatever else is happening, because nothing else matters until they are moving again.
	{ id = "stopped", trigger = "stopped", once = false, duration = 6, action = "throttle",
		text = "to drive forward" },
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

-- What the race is about, on the TutorialText line. Empty string disables it.
--
-- SHOWN IN THE GAP AFTER THIS LESSON INDEX, not once the sequence ends. It used to land after the
-- last one, where it was both late and crowded; the wait it fills instead is the bomb's `afterLap`
-- gate, which is the longest silence in the race -- and "most laps wins" is exactly the thing a
-- player is owed while the lesson plan is waiting on their first lap.
TutorialConfig.ObjectiveText = "The team with the most laps wins!"
TutorialConfig.ObjectiveSeconds = 6
TutorialConfig.ObjectiveAfterLesson = 1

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
