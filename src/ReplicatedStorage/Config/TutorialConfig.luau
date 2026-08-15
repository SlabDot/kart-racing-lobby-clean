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

	HOW IT TEACHES. One channel, and barely with words — a driver at 130 studs/s cannot read a
	sentence. A CUE is a key glyph reading into up to three words ("[Q] to move forward"), or a pulse
	on the real ability card, at the moment the thing becomes true. `action` names a KEYBIND, never a
	key: the client resolves it per device, and per device it draws a DIFFERENT KIND of prompt — the
	authored key cap on a keyboard, the pad's own button artwork on a controller, and on touch a click
	icon sat on the on-screen button itself, since a phone has no key to draw. One row here, three
	devices, no branching. See docs/tutorial-design.md.

	A cue with a `slot` pulses the card AND presses its key (ShowSlotKeyCue): the pulse says which
	ability, the cap says which button, and a first-timer reads the card art long before the badge on
	the corner of it. Those carry no words — the card IS the noun.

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
	-- Drawn only where a key is; a combo has no room.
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

-- THE LESSON SEQUENCE. A first-timer with three abilities on the bar presses one or none, so they are
-- taught one at a time: the other two are HELD on cooldown (AbilityService.holdAbility) until their
-- turn, which needs no new UI — the bar already draws a cooling slot, and a press already refuses.
--
-- Ordered so each lesson has a moment where it is obviously the right answer, and each of the last two
-- has a staged threat that MAKES that moment rather than waiting for one:
--   1. NitroBoost  a straight, right after the start. Safe, instant payoff, "abilities make me fast".
--   2. Jump        the partner drops its BEWARE wall across the road ahead. The wall is the reason to
--                  press it, so the ability lands as an ANSWER instead of a button.
--   3. Shield      an opponent fires a rocket at the player (BotDriver casts through
--                  AbilityService.forceActivate with a forcedVictimId), and the bubble's immunity
--                  gate is what makes it bounce.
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
-- A lesson's `text` is the words BESIDE the key cap, reading on from it: "[E] Use your JUMP ability!".
-- The pulse still says which card and the cap still says which button; the words are there because a
-- first-timer who has never met an ability bar does not know that the card and the key are the same
-- instruction. Keep them short — the panel is a strip at the bottom of a screen being driven at.
--
-- THE ORDER IS THE SCHEDULE. runLessons sequences purely on FirstLessonDelay / LessonGap / the player
-- answering; there is no per-lesson trigger to write. (There used to be `trigger` and `objective`
-- fields here reading like they did something -- nothing had ever read either.)
--
-- TIME SLOWS FOR THE TWO STAGED BEATS. A wall arrives 40-odd studs ahead at 130 studs/s and a rocket
-- closes in about a second: neither is enough time to find a key nobody has ever pressed. `slowMo`
-- caps the player's kart for a moment (Effects.speedCap, applied by the sim both ends) while the
-- client drops the pitch of the SFX bus, cools the grade and pulls the lens in — a slower kart READS
-- as slower time once the sound goes with it.
--
-- The sim's own timebase is the one thing that may not be touched: the pose stream slews inside a
-- +-5% warp band, so scaling dt to fake bullet time would desync the kart from the server.
--
-- It SNAPS BACK the instant they press the taught ability (AbilityService.onCast), which is both the
-- payoff of the beat and a requirement — Jump launches at 85 studs/s and a 0.35 cap holds the kart
-- near 48, so a jump taken inside the slow lands short of the wall it was meant to clear.
TutorialConfig.SlowMoDefault = { factor = 0.35, seconds = 2.5 }

TutorialConfig.Lessons = {
	{ ability = "NitroBoost", text = "Use your NITRO ability!" },
	-- THE WALL. The PARTNER drops it: BEWARE spawns its slab 14 studs BEHIND the caster and the
	-- governor parks the ally just ahead of the player (BotConfig allyGap), so "behind the bot in
	-- front" is "across the road in front of you". Bot [1] of the beginners roster already carries the
	-- ability, so nothing here is a bot doing something it does not own.
	--
	-- stageMinRange is the one number that matters: a wall that rises 20 studs ahead cannot be jumped,
	-- only crashed into. Below the floor the stage is skipped and retried on stageRepeat rather than
	-- dropped, so a partner sitting too close just means the beat waits a beat.
	--
	-- stageAtPlayer = false because a wall has no victim — it is dropped, not aimed. Naming one would
	-- also skip the caster's ram window, which is an owner-centric thing this cast still is.
	{ ability = "Jump", text = "Use your JUMP ability!",
		stageFrom = "T1", stageAbility = "BEWARE", stageAhead = true,
		stageRange = 170, stageMinRange = 55, stageAtPlayer = false, stageRepeat = 7,
		cueOnStage = true, slowMo = { factor = 0.35, seconds = 2.5 } },
	{ ability = "Shield", text = "Use your SHIELD ability!",
		-- The opponent that gets told to fire, and what at. nil = no staging.
		--
		-- THE ROCKET. It is the one threat in the game that ANNOUNCES itself: RocketLauncher floats a
		-- "!!" marker over an inbound missile on the targeted player's own client, so the beat has a
		-- thing to point at before it lands rather than only after. What makes the bubble's job
		-- visible is the immunity gate — every Effects.* the missile ends in refuses on an immune
		-- kart, so a shielded player watches it detonate and keeps driving.
		--
		-- This used to be the magnet, chosen because a hit is over before the shield can matter while
		-- a speed cap is a STATE you can escape late. With the slow-mo below there is time to answer
		-- the hit itself, and "something was fired at me and I stopped it" is the lesson a first race
		-- should leave behind. The magnet is still what the reactive hints below coach, so it is not
		-- lost — it just isn't the scripted beat.
		--
		-- stageAhead = false because the beginners profile parks opponents just BEHIND the player
		-- (BotConfig enemyGap), so demanding one in front is waiting for the place they are told not
		-- to be. A rocket from behind normally arrives with no warning, which is exactly what the
		-- marker and the slow-mo answer. stageRange is inside the launcher's own 190-stud fire range.
		--
		-- stageRepeat: another one comes every 6s until they answer, so a player who pressed a moment
		-- late gets a second chance instead of a lesson that ticked as taught having taught nothing.
		stageFrom = "T2", stageAbility = "Rocket", stageAhead = false, stageRange = 180,
		stageRepeat = 6,
		-- CUE ON THE LAUNCH, not on the lesson opening and not on the hit. Until the rocket is in the
		-- air this lesson stays silent and Shield stays LOCKED; the cue and the missile arrive
		-- together, which is the only moment "press this" means anything. Cueing on the HIT would be
		-- too late by definition, and cueing on open taught them to raise a bubble against nothing.
		-- If nobody is ever in range, StageTimeout cues it anyway rather than hold the sequence.
		cueOnStage = true, slowMo = { factor = 0.45, seconds = 2.5 } },
} :: { { ability: string, text: string?, stageFrom: string?, stageAbility: string?,
	stageAhead: boolean?, stageRange: number?, stageMinRange: number?, stageAtPlayer: boolean?,
	stageRepeat: number?, cueOnEffect: string?, cueOnStage: boolean?,
	slowMo: { factor: number, seconds: number }? } }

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

-- THERE IS NO CHECKLIST. `lap` / `drift` / `abilities` are still WATCHED — TutorialService.complete
-- reports each one to analytics — but nothing draws them: a standing list is a second thing to read on
-- a screen whose whole rule is one instruction at a time, and the race is short enough to be its own
-- goal.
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
		actions = { "throttle" }, text = "to move forward" },
	-- Same single key at GO, with a short timer — the row does not change, it just stops. This is what
	-- takes the grid cue down; without it the safety cap above would leave the cap up for half a lap.
	{ id = "launchGo", trigger = "go", once = true, duration = 2, actions = { "throttle" },
		text = "to move forward" },
	-- A player who has STOPPED has one problem and it is not the one the lesson plan is on. Shown
	-- whatever else is happening, because nothing else matters until they are moving again.
	{ id = "stopped", trigger = "stopped", once = false, duration = 6, action = "throttle",
		text = "to get going" },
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
