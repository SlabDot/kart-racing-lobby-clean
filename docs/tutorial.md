# The first race (tutorial)

A brand-new player is put straight into one 2v2 against bots the moment their profile loads, coached
through it, and dropped back in the lobby, where the beats take over (buy the ability the race unlocked,
race again, buy and wear the spray that race unlocked). `Config/TutorialConfig` owns the whole thing: whether it runs, who gets it, and every line it
says. Test it on any account with **`/tutorial`** (or `/tutorial reset`, which clears the whole of
onboarding — the race *and* the lobby beats — and lets the next join offer it naturally).

## Where it runs: HERE

**The first race runs in the lobby server the player joined, and does not teleport.**
`MatchmakingConfig.TutorialPlaceId` and `MatchPlaceId` are both `0`, so `MatchLaunch` puts the
`beginners` match on an in-lobby arena slot like every other match. It is still a private match on its
own layer — the player only perceives their own grid (`MatchLayer`) — they just share a server with
the lobby, and the arena itself is shared with any other match racing the same map
(`MatchShareArenas`), which costs the tutorial nothing: karts, ability VFX, knock props and Volt drops
are all layer-scoped already.

**Why this and not a hub.** Roblox gives you no way to filter who joins a PUBLIC server, so a reserved
server is the only roster you control — and that is exactly the cost. A first-timer sent to a private
hub is invisible from the lobby for the whole of their first race: you cannot spectate it, you cannot
see the moment they quit, and you are not in the room when the thing you are tuning goes wrong. For a
race that is one human and three bots, isolation buys almost nothing and observability buys a lot.

| Approach | Verdict |
| --- | --- |
| **In-lobby arena, no teleport** | **This is what ships.** Same round loop, same coach, watchable from the lobby, and the only setup Studio can run — so what you test is what players get. |
| Reserved server of this place | `MatchmakingConfig.MatchPlaceId`. The only server whose roster you control, same build. Off. |
| A dedicated tutorial **place** in the same universe | `MatchmakingConfig.TutorialPlaceId` (the place exists: `86810949236587`). Same build; `IsMatchPlace()` answers true for it so the round loop runs, and `IsTutorialPlace()` makes ordinary queues refuse, so nothing but first races can ever run there. `MatchLaunch` picks the destination per MODE, so arming it does not move ordinary matches off in-lobby arenas. Off. |
| Separate tutorial **place** on a separate build | A second build to keep in sync — geometry, UI, services. Same reason `docs/match-servers.md` recommends against a separate match place. |
| Group several new players into one hub | Needs a cross-server queue (MemoryStore) and makes a new player *wait*. Pointless here: one human, three bots, starts instantly. |

Arming either id puts the teleport back with no other change: `MatchLaunch` reserves the server and
carries the whole plan in TeleportData, `MatchHost` runs the match on the far side and sends them home
when it ends, and the coach picks them up from the plan on arrival (`arrivedForTutorial`). Both halves
of the flow are still built and still tested by `Kart_ForceTutorialPlace` (`/tutorialplace`), which
makes a Studio session behave like the far side of the teleport.

## Watching one (admin)

The whole reason the first race stays in this server. Three surfaces, all admin-gated:

**`/spectate`** — drop into a live match from wherever you are standing, no walk to the board.

| | |
| --- | --- |
| `/spectate` | watch the first match your filter allows |
| `/spectate tutorial` | filter to first races, and watch one now |
| `/spectate <modeId>` | same for any `MatchModes` id |
| `/spectate all` | clear the filter |
| `/spectate list` | every live match: layer, mode, phase, racers |

**The filter is the useful half.** Without it, watching first races on a busy server means pressing
Switch through every 2v2 in between, and the one you wanted has ended by the time you come back
round. With one set, `watchAny` (the V key) and `watchNext` (the bar's Switch) only ever land on
matches of that mode. A match picked EXPLICITLY — a row on the world board — ignores it, because that
click already said which one. `tutorial` is an alias for `TutorialConfig.ModeId`, so it survives the
mode being renamed.

It lives in `SpectateService` and is set server-side only: the client never sends a filter, so this
adds no remote surface. What makes the mode knowable at all is one attribute — `Match` stamps `Mode`
on the scene folder (`Workspace.Matches.<id>`) beside `Phase`, so any watcher can tell a first race
from a 2v2 without a remote.

**The admin panel (P) → Round** is the same thing without typing. Three cards — **Watch Tutorials**,
**Watch Any Race**, **Stop Watching** — do exactly what the command does (the first also sets the
filter), and under them the page draws **one row per person still in onboarding**: their name, and
either the lesson the coach has them on (`lesson 2/3 Shield`) or where the beats left them. A row
mid-first-race wears the card art's own `Selected` gradient, the list sorts those to the top, and
**clicking a row watches that player** — camera on them, not on whoever their match happens to list
first. Someone already through onboarding is not listed at all, so a server of veterans shows nothing
rather than forty rows saying "onboarded".

It polls `OnboardingRoster` every 2s, but only while the Round page is the one on screen, and only
rebuilds the rows when the roster actually changed. Row clicks send `userId` rather than `target`:
the panel shell stamps the right-hand rail's selection onto every payload, and a row means the person
printed on it. `spectate` is in `SAFE_ON_ALL`, so it never asks for a confirm — watching costs the
watched player nothing.

**Plates over the grid** (`Controllers/Match/SpectatePlates`) — while you are spectating, every kart
in the match wears four lines: who is driving (and `BOT` + kart id if nobody is), `P2 lap 1 118 sp
64ms` plus SHIELD/BOOST, the ability bar with live cooldowns, and — the point of it — **which lesson
the coach has that player on** (`lesson 2/3 (Shield) — staging the threat — 1 answered`). A corner
readout names the match, its mode, its phase and your filter.

The live half rides replicated kart attributes and no remotes, because a spectator receives none (see
the consumer list in `Controllers/Lobby/Hud/ScoreboardController` for the same channel). The coaching
half comes from `TutorialService.debugOf` through `LobbyGuideService`'s existing roster remote, which
re-checks admin server-side.

**Following one person, anywhere** — `/spectate <player>`, or a click on their panel row.
`SpectateService.followPlayer` is the single entry point and decides which of two things it means: in
a match it is ordinary spectate (camera on their kart); out of one it is a **lobby follow**
(`Controllers/Match/LobbyFollowController`), which the layer machinery cannot express — everyone in
the lobby shares one layer, so there is nothing to pin and the answer is a camera plus a replication
focus. That focus is re-applied on a 1s loop, because `StreamingEnabled` is on (a player across the
lobby streams out from under the camera) and `MatchStreaming` clears `ReplicationFocus` on every
reconcile of its own.

The readout is as much the point as the camera:

```
FOLLOWING Kevin  ·  zone Lobby  ·  guide beat: merchant  ·  beat merchant
```

Zone first, because that is the value that is wrong when a race has ended and the lobby never took
them back. **K** stops it. And it **hands over rather than ending**: the moment their `MatchId`
becomes a real match, the follow stops and `MatchSpectateController` picks them up inside it — so
following someone out of the lobby, onto a queue pad and into their race is one uninterrupted watch.

**In the lobby**, the same data over people who are NOT racing is the older
`Controllers/Tutorial/OnboardingDebug` — hold **F4**, or leave *Settings > Karts > Onboarding Plates*
on. That row is the one switch both halves read: the spectate plates default to ON (you are
spectating, so the numbers are what you came for) and only an explicit OFF takes them down. Its
roster line now carries the lesson too, so `/onboarding` reports it as well.

## Predictable by design

A tutorial you are TUNING has to be the same race twice, so everything that affects how it plays is
pinned and only presentation is rolled:

| Pinned | Where |
| --- | --- |
| Map, and **no vote at all** — Match skips the Voting phase for a single-candidate ballot, so the first race goes straight to the ability pick | `TutorialConfig.MapBallot` (one entry), `TutorialConfig.MapName` |
| Player kart, and no skin / paint / ability skins | `TutorialConfig.KartId`, `plainLook` in Spawn |
| Player's selectable abilities | `TutorialConfig.AllowedAbilities`; the rack is forced to `RecommendedAbilities` order (`AbilityService.normalizeLoadout`, run when the coach starts, at every grid spawn and at GO), so a saved rack can never put another ability in slot 1 |
| Each bot's kart, skill tier and ability, in pad order | `BotConfig.Profiles.beginners.roster` |
| Which side each bot is on | `TutorialConfig.BotTeamIds` |

**Not** pinned: each bot's name and avatar, which still come from a real account. Those change how
the grid reads, never how it races — pinning them would cost the real-avatar work for no tuning gain.

## The mode

`beginners` — a 2v2 marked `hidden` in `MatchModes`, so the Play menu skips it. It is launched only by
the tutorial. It is **one timed race** (150s), the same shape as every public mode: most laps when the
timer ends wins.

**The lessons are staged by lap** (`Lessons[n].afterLap`), each waiting at most
`LapWaitCeiling` × laps from the green light:

| # | Beat | Opens | Bots |
| --- | --- | --- | --- |
| 1 | `NitroBoost` — the one ability that hits nobody | `FirstLessonDelay` after GO | **silent** (`BotsSilentUntilLesson` 2) |
| 2 | `Shield` — an opponent is told to fire at them | after lap 1 | un-muted as this beat opens, the withheld set too (`WithholdUntilLesson`) |
| 3 | `TNTDrop` — both T2 bots stationed ahead to aim at | after lap 2 | everything |

**Drift** is withheld on every device until `DriftFromLapShare` (1.5) laps are driven, then freed on
every device: the kart's `DriftLocked` attribute goes from `true` to `false` (`TutorialConfig.driftWithheld`).
On touch the ability rack sits in the Drift button's slot while it is withheld and moves back as it appears.
`TutorialCopy.DriftUnlock` is said at that moment, on every device.

The race is scripted as a win (`RoundResults = { true }`) and always ends in sudden death that only the
player's side can take (`OvertimeEveryRound`); the hidden cap is `RoundConfig.OvertimeDuration`.

All three abilities are equipped in the picker (three tabs, the recommended card pulsing per slot) and
the rack is forced to `RecommendedAbilities` anyway (`AbilityService.normalizeLoadout`). The Random tile
is hidden for anyone owning fewer than four abilities (`SelectionController.RANDOM_MIN_OWNED`), which is
every new player. Every id here is in the starter profile (`DataTemplate.OwnedAbilities`) and has to be —
a tutorial rack is repaired from what the player OWNS and loans are refused in a tutorial.

`validateConfig` budgets the lessons against `duration`: sequential, with each lap-gated lesson floored at
its lap ceiling, `StageTimeout` included for a staged one. Its bots are on the tightest pacing leash in
the game (`BotConfig.Profiles.beginners`, see `docs/bots.md`).

**A quitter replays it.** Leaving before the result saves `Tutorial.ResumeRound = 1`, and the next join
offers the first race again from the top (`TutorialService.resuming`). A value above 1 is a resume saved
by the old best-of-three and is read as finished.

## What that place loads

**Dormant while `TutorialPlaceId` is 0** — an in-lobby tutorial IS the lobby and loads all of it. This
is what the dedicated place needs when it is armed. A tutorial server runs one series and teleports the
player home, so it never grows a lobby: no shelves, no queue pads, no NPCs, no training area. `MatchmakingConfig.TutorialSkip` lists the modules that
exist only to drive those, by module name, in two halves — `Services` (ServerInit) and `Controllers`
(ClientInit). They are skipped exactly the way `MatchOnly` is skipped on a lobby server: still
`require()`-able, they just get no `Init`/`Start`. ServerInit stamps `Workspace.TutorialPlace` so the
client can apply its half (a client cannot read `PrivateServerId`, and `Kart_ForceTutorialPlace`
counts as a tutorial place too).

**Anything a RACE touches must stay off that list.** The tutorial is the same round loop as every
other match, which is why `VoltDropService`, `QuestService`, `TrainingService` (MatchManager holds it)
and `DummyRider` (BotDriver holds it) are still loaded there despite reading as lobby modules.

`InteractiblePropService` is the easiest one to get wrong: it lives under `Services/Training` and reads
as training furniture, but the box / barrel / cone / wheel knock props are tagged inside **race maps**
too and cloned with each arena, so the first race needs it and `ExplosiveBarrelController` for the
boom. The BounceBall balls genuinely are lobby furniture — found by name in the training area — so
`BounceBallService` / `BounceBallController` stay skipped.

The first thing this fixed: `CodeService` was starting on the tutorial place and reading an experience
config that place has no use for — the `ConfigService: Config value not found for key codes` line in
the server log. See `docs/codes.md` for the other half of that (`CodeConfig.UseLiveConfig`).

## Coaching

`TutorialService` polls the player's own kart every 0.5s. It reads only attributes something else
already stamps — `Place`/`Lap` (LapTracker), `Ability1`/`Cd1Until` (AbilityService), `Parked` (the
round) — plus the server's own copy of their sim state for their own drift, heading and speed. So
**the coach has no hooks into the match and cannot break it**, and a trigger
`TutorialConfig` names but `poll` doesn't implement simply never fires.

### One channel, because a driver can read exactly one

A **cue**: a key cap reading into up to three words — `[Q] to move forward` — for a few seconds. It is
the only thing this tutorial puts on screen. The objectives checklist and the `Speak` banner are gone
(see `docs/tutorial-design.md`); the checklist's ids survive as analytics only.

**A cue names a KEYBIND ACTION, never a key.** The server sends `action = "throttle"` and the words
beside it (`text`); the client resolves the glyph through `Keybinds` for the player's *active* device,
so the same row reads `W` on keyboard and the pad's own artwork on a controller, and it is **drawn
again** if they pick up a controller mid-cue — the three devices are three different widgets, so
relabelling in place would leave the wrong one up.

| Device | What draws it | Why not the others |
| --- | --- | --- |
| keyboard | `Tutorial/CueCard` — the authored `MatchUI.Cue` panel | it is the only one with room for the words |
| gamepad | `Shared/KeyHint` | a cap has to wear the engine's **own** button image: "R2" is a DualSense trigger and nothing on an Xbox pad, where the same button is printed RT |
| touch | `Shared/Pointer` on the real control | a phone has no key at all; the click icon goes **on** the pedal |
| any (combo) | `Shared/KeyHint` | the only channel that can draw two keys held together |

`CueCard` mimes the press on the authored cap and **mirrors the real one** — hold the key and the cap
stays down instead of demoing under the player's finger. The curve comes from `KeyHint.pressPhase`
rather than a second copy of the timings: the *shape* of that animation is the instruction (a cap that
sinks and stays down teaches a hold; an ability fires on the keystroke and gets a tap), so two copies
drifting apart would teach two different things.

The panel ships **two caps**: `Cap` (square, a letter) and `Long` (wide, `SHIFT`/`SPACE`). The glyph
picks one and the twin is hidden.

### The grid teaches one key

The launch cue is the **gas alone**, and that is the whole grid lesson. The rocket start (handbrake +
gas, released at GO) was taught here and was cut: a first race is where someone learns the
accelerator, and a two-key charge-and-release before they have pressed one key is a trick, not a
control.

It costs nothing, because **holding W during the countdown already IS the rocket start**.
`InputGather`'s start-line freeze forces the handbrake on and reads the throttle live ("throttle read
live so W winds the rocket-start rev"), so the burnout charges with W as the only key the player
touches, and fires when the freeze lifts at GO. Charge rate 0.7/s against a 3s countdown means holding
from the lights gives a full-charge launch.

`KeyHint` still supports a staged `next` step and a `release` set — the machinery is there if a later
lesson wants a genuine two-key beat.

Drift is **withheld for the first 1.5 laps** (`DriftFromLapShare`, measured along
RoadNodes by `TutorialService.lapShareDriven`). The server stamps `DriftLocked` on the kart, `OwnKartView`
mirrors it into the sim through `TutorialConfig.driftWithheld`, and `Kart/Sim/Tick` reads a locked kart as
one that never pressed drift — so nothing arms, nothing charges, and no release boost is owed on the tick
it lifts. It is the only drift gate in the game: every kart outside a tutorial drifts from the first race.

**There is no drift lesson.** It was timed off the AI partner starting a drift, which could never
happen (`BotPilot` pins `out.drift = false` — "BOTS DO NOT DRIFT"), then off the player's own corner,
and it was cut rather than kept. The `drift` objective still ticks when they drift, because that is an
honest observation and costs nothing — but nothing cues it and nothing waits on it.

### The field is held back until there is an answer

`TutorialConfig.WithheldBotAbilities` (Magnetizer, SlimeThrow) are kept off the bots' own cast loop
until the sequence reaches `WithholdUntilLesson` — the moment the **shield** lesson opens. Being
dragged backwards while the cue says "press this" is two lessons at once; the player learns neither
and blames the one they can see.

Driven off the lesson **index**, not a timer, so it tracks where the player actually is — a slow
first-timer is not magnetised early just because the clock ran on.

**And off whether the answer is in their hand.** The second gate holds those abilities whenever
`AnswerAbility` (Shield) is not ready, read from the same slot cooldown the bar draws. Being hit by
something you have no answer to is not a lesson, it is just losing. The loop that produces is: shield
comes up → a bot attacks → they answer → shield goes down → the field leaves them alone until it
returns. `TutorialConfig.AbilityCooldowns` shortens Shield to 6s in the tutorial only, because with
this gate a long cooldown is also a long stretch of nothing happening — and `BotConfig`'s
`castCooldownCap` (8s for `beginners`) stops Magnetizer's live 35s cooldown limiting a 90s race to
about two teachable moments.

It gates `BotDriver`'s own cast loop only. `forceActivate` is a different path and deliberately still
lands, which is what lets the staged beats fire at a player whose bots are otherwise held back. A
withheld ability is **skipped without burning its cooldown**, so the bot falls through to something it
may use rather than standing down for the whole window.

### Reactive hints — coaching after the script

**Name the kind the ability STAMPS, not the one its description implies.** SlimeThrow's server step is
`kind = "slip"`; a row reading `Slow` watched an attribute slime never writes, so the shield hint
silently never fired when you were slimed. Check the ability's `Steps`. The runtime log
`effects on you: {X} | NO REACTION ROW for {X}` is there to catch exactly this.

The three lessons are a fixed sequence. `TutorialConfig.Reactions` is what keeps coaching for the rest
of the race: any hostile effect that lands on the player lights up the ability that answers it, using
the same card pulse + arrow a lesson uses. Magnetizer (`Drain`), Bomb / Rocket blasts (`SpeedCap`), SlimeThrow / FrostBlast (`Slow`),
DiscoFever (`Disco`), UFO (`Levitate`), CutTheBrakes (`BrakesCut`) and friends all point at **Shield**.

Every entry answers with Shield because Shield genuinely answers all of them — raising it calls
`Effects.cleanseHostile`, and none of those kinds are in `CLEANSE_KEEP`, so the bubble ends what is
already riding you. **An entry whose ability could not answer its effect would teach a lie**, which is
worse than no hint; that is the one thing to check before adding a row.

`Knockback` and `Fling` are deliberately absent: one-shot impulses are over before a hint can be read.

Three rules stop it becoming noise, each of them a mistake this tutorial already made once:

- **A live lesson owns the pointer.** Lesson 3 is itself a reaction to a staged rocket, and a second
  pointer arguing with it is the same infighting shape as the old cooldown bug.
- **Never point at a card they cannot press.** `coolingIn` covers a lesson hold too (a hold *is* a
  cooldown on that slot), so this stays quiet during lessons 1 and 2 while Shield is held.
- **One at a time, with a gap** (`ReactionHold` / `ReactionGap`). A busy race lands several effects a
  second, and a card that lights every time stops being a hint and becomes part of the HUD.

### Locked, not counting down

The abilities the sequence has not reached yet are **held** (`AbilityService.holdAbility`), and that
starts at GO rather than at the first lesson. `primeRaceStart` stamps every slot with its real
recharge the instant the lights go green — nitro's is 23s — so a card counted down from 23, and then
the lesson called `readyAbility` and it snapped to usable. **A number that gets cut short teaches the
player not to read the numbers**, which is the opposite of what a first race is for.

A hold is not a cooldown to the bar: `AbilitySlots` reads `CdNHeld` and draws the card veiled with no
countdown at all. So the honest picture is what the player now sees — three locked cards, each one
lighting up as its turn arrives, and only ever counting down when they have actually spent it.

The lock is topped up as it decays rather than re-stamped every poll (4 replicated attribute writes a
second is churn every client's bar has to answer), and it is measured with `holdLeft` rather than the
slot's cooling time — an ability the player just cast carries its own long recharge, which used to
satisfy the test, leave the lock un-refreshed until it lapsed, and turn a locked card back into a
counting one mid-lesson.

### The last two lessons stage the moment they teach

Lesson 1 (boost) needs nothing but a straight. The other two would otherwise be a card lighting up with
no reason behind it, so each is given one — a threat to answer, or something worth aiming at:

| # | Ability | Staged | Where it comes from |
| --- | --- | --- | --- |
| 2 | Shield | **Rocket**, cast at the player through `AbilityService.forceActivate` | an opponent, **boosted out in front** so the missile comes down the road at you head on |
| 3 | TNTDrop | nothing is cast at the player — the staging is the TARGET | `gatherAhead` stations both T2 bots ~90 studs ahead (0.023 laps) and boosts them into the overtake; the cue waits until two are within 110 studs, inside the throw's 130-stud auto-aim |

**A lesson that stages anything is deferred**, with no flag saying so: it opens **silent, with its own
ability still locked**, and is cued once the threat is in the world (and, where the lesson measures
one, once the player has closed to it). Waiting on the *hit* would be too late by definition, and a
wall stamps no effect to wait on at all. `StageTimeout` cues anyway if the moment never arrives,
rather than hold the sequence — and the other two abilities — hostage to it.

Both **repeat** (`stageRepeat`, 6-7s) until answered. One cast is one chance at something that is over
in seconds, and a player who reached for the key a moment late pressed it against nothing: lesson
ticked, nothing taught.

### The wall is PLACED; the rocket comes from a caster

> **The wall half is RETIRED.** No lesson stages `BEWARE` any more — the jump beat was cut when the
> ladder became nitro / shield / bomb, because `Jump` is not in `DataTemplate.OwnedAbilities` and a
> tutorial rack is never filled from a loan. `dropAhead` and the arithmetic below are still in the
> code and still correct; they are kept for whoever brings that beat back. The rocket half is live.

Two ways a threat is staged, and one question decides which a lesson uses: **does it land where its
caster is standing?**

| | Wall (`dropAhead`) | Rocket (`stageMinRange`..`stageRange`) |
| --- | --- | --- |
| Where it appears | a distance the tutorial names, down the player's own heading | wherever the caster is |
| What has to be true | ground under the spot, and the player can see it | the caster is in the band, in the cone, in sight |
| How it gets there | it is simply put there | the caster is boosted into position |

**The wall could never be staged the second way, and four rounds of tuning went into finding that
out.** BEWARE drops its slab off the *caster's rear*, so a partner casting it puts the wall wherever
the partner happens to be — and that is not ours to choose: `BotGovernor` holds the ally at `allyGap`
(~20 studs now, ~58 when this was tuned) and pulls it straight back whenever anything pushes it out. Boosting it into a far band is
a fight with the pacing system, and the pacing system wins. The symptom was always the same — no wall,
then a cue for it anyway when `StageTimeout` gave up:

| Tried | Why it failed |
| --- | --- |
| Fire whenever a bot is in front | the partner sits ~58 studs up, so the slab lands ~44 ahead: unjumpable at racing speed |
| Cap the **player** to open the gap | crawling with an empty screen — and the partner then gained ~100 studs/s, clearing a 35-stud band *between two 0.5s polls* |
| Relax the band when that timed out | it fired at *whatever* range, which is a wall in your face at full speed |
| Boost the **caster** into the band | the governor pulls it back; the beat mostly never fired at all |
| **Place it** | the caster's position stops mattering |

So the tutorial names the spot and a bot still casts it — the feed, the art and the sound are all the
real thing. `BEWARE.OnActivated` takes an optional `act.dropCF`, whose `RightVector` is the "behind"
direction every caster CFrame already carries, so nothing downstream of it changed and nothing but the
tutorial ever sends one.

The two checks that replace the band are ones no bot can fail on the player's behalf: **ground under
the spot** (or the slab rises out of a ditch, off a jump lip, or beside the track on a bend) and
**line of sight** to it.

### The three distances ARE the jump arc (retired with the jump beat)

The part that was wrong the longest, and it is arithmetic rather than taste. The hop covers ~103
studs — but it is only **above** a 14-stud slab between **30 and 73 studs** from where the player
presses. It is a window, not a range.

| Studs to the slab | |
| --- | --- |
| 100 | where it is placed, and time drops with it (to ~28 studs/s) |
| **73** | *top of the window — press before this and the kart is still climbing when it arrives* |
| 70 | `cueAtDistance`: the key appears, just inside the window, so pressing on the cue clears |
| 35 | `autoAnswerAtDistance`: the last moment a hop still gets over, so the rescue goes here |
| **30** | *bottom of the window — under this nothing clears it* |

An earlier tuning cued at 96 studs on the reasoning that the hop "covers ~103". At 96 the kart reaches
the wall **4 studs off the ground, on the way back down**, and drives into it. Re-derive these from
`Jump.CONFIG` (apex 17.1, airtime 1.21s, `JumpLaunch` 85) if they are ever retuned — never from the
distance the hop travels.

The gap between the cue and the rescue is the **press window**, 1.3s at the slowed pace, and all of it
is spent watching the wall rather than arriving at it. **Two rescues, whichever lands first**: distance
is the normal one, and `autoAnswerAfter` covers the case distance never can — a player who stopped,
spun or left the racing line closes on nothing and would otherwise sit with a key on screen.

**Time drops on the cast, not on the cue.** At 138 studs/s the gap between "dropped" and "close enough
to be told" was 0.07s, shorter than the slab takes to rise — so *press jump* could be on screen over an
empty road, which teaches a first-timer that the cue is noise. `stageSettle` is the structural
guarantee that it never is; distances can be retuned into a bad state, a "no cue until the threat has
finished arriving" gate cannot.

**When it cannot stage at all, it does not pretend.** The lesson is still cued at `StageTimeout` —
leaving it shut would hold the other two abilities for the rest of the race — but the slow-mo is
skipped, because slowing time around an empty road is the loudest possible way to say the tutorial is
broken. Staging keeps retrying underneath the cue.

**No bot may cast `BEWARE` at all** (`TutorialConfig.BotBannedAbilities`, released by nothing — unlike
`WithheldBotAbilities`, which comes back at lesson 3). The partner carries it in its rack, and a wall
it drops on its own cadence arrives through none of the above: no placement, no cue, no slow-mo. The
lesson's own cast goes through `forceActivate`, which the gate does not touch.

### The approach is watched, not polled

Once the slab is down, the client outlines it for the length of the slow (`SlowMo`'s `Highlight`, the
nearest prop to the drop point — the wall is client-local, so there is no id to send). That search is
polled for ~1.5s rather than glanced at once: the window opens on the cast, when the slab is still
rising, so a single look finds nothing.

The player's distance to it is walked at **`StageWatchInterval` (0.08s), not the 0.5s coach poll**.
This is the one gate where 2Hz is not good enough: 138 studs/s is ~69 studs between ticks, so "within
70" would fire anywhere from 70 down to 1.

The server never sees the wall — `OnActivated` runs on clients only — but it knows where it put it,
and a wall does not move.

**The camera does not turn.** The wall is placed dead ahead down the player's own heading, so it is
already on screen; swinging the view off their steering in the second before they have to jump is the
one thing a driving camera must never do. The framing beat is the dolly-back and the outline.

The rocket is put in front for the same reason as the wall, and it took a round to see why. The
beginners profile parks opponents just *behind* (`enemyGap`) and this lesson originally took them
there — but a rocket from behind is a hit you never see: the `!!` marker is over your shoulder, the
bubble goes up against something you only learn about when it lands, and the beat teaches *you got
hit* rather than *you stopped it*. So the opponent is boosted past you (the same any-side fallback the
wall uses when the partner is behind) and fires back down the road, head on, for the whole flight.
`stageAheadOptional` is the safety valve: past `StageSetupSeconds` it takes the shot from behind after
all, because a rocket seen late still teaches more than a cue for a rocket that never came. Its cone
is wider than the wall's (0.85, ~32°) — a missile in the air reads well off-axis, where a flat slab
edge-on does not.

What makes the bubble's job visible either way is that it **announces itself**: `RocketLauncher`
floats a `!!` marker over an inbound missile on the targeted player's own client. What makes the bubble's job visible is
the immunity gate — every `Effects.*` the missile ends in refuses on an immune kart, so a shielded
player watches it detonate and keeps driving.

Two things this shape forces, both easy to get wrong:

- The completion test cannot run before the cue. A held ability **is** on a cooldown — that is what a
  hold is — so `coolingIn` would read the hold as a cast and tick the lesson before it was taught.
- The timeout measures from `cuedAt`, not from when the lesson opened, or the seconds spent waiting
  for the threat are charged to the player's reaction time.

An ability whose victim is named must honour `ctx.forcedVictimId` itself: `forceActivate` **skips
`CanActivate`** in that case, and `CanActivate` is the only thing that stamps the per-ability target
lock — so an ability that reads only the lock fires its VFX and applies nothing. `RocketLauncher`
reads the ctx directly and is fine; check before staging anything else.

**The magnet is not gone**, it is just no longer the script. Bot [2] still carries it and the reactive
hints below are still what coach it — the difference is that the taught beat is now something fired
*at* the player with a shield window to answer it.

### Time slows for a staged beat

A wall rises 40-odd studs ahead at 130 studs/s and a rocket closes in about a second. Neither is time
enough to find a key that has never been pressed, so both beats open a window: `Lessons[n].slowMo`
(`factor`, `seconds`, defaults in `TutorialConfig.SlowMoDefault`).

**It is the kart that slows, not the clock.** `Effects.speedCap` holds the player under a fraction of
their own top speed and the sim applies it on both ends. The render clock is the one thing this may
not touch — it slews inside a ±5% warp band against the server, so scaling `dt` to fake bullet time
would desync the pose stream.

What makes a slower kart read as slower *time* is the client half (`Controllers/Shared/SlowMo`): a
`PitchShiftSoundEffect` drops the whole SFX bus an octave, a `ColorCorrectionEffect` cools and
desaturates the grade, and `CameraPunch` pulls the lens in. The **pitch drop is the half that sells
it**; the grade is skipped outright under `PerfMode`, where a full-screen post effect costs the most
and is needed least.

**It starts on the cast and never before.** One window per threat: the cast opens it and the cue
arrives inside it, so a cue that re-opened it would leave the player crawling through a second helping
of the same beat. What it must never do is run while the beat is still *arranging* itself — a player
slowed with nothing on screen has no idea why, and if the staging then fails they were slowed for
nothing at all. An early version capped them for the whole setup window and did exactly that.

**It snaps back on the keystroke.** `AbilityService.onCast` fires for a real player cast only — bots
and the staged force-casts never reach it — so pressing the taught ability ends the window
immediately rather than half a poll later. That is the payoff of the beat, and it is also load
bearing: the cap applies every tick, airborne included, so a hop taken inside the slow is pinned to
the slow speed and lands well short of the wall it was meant to clear.

A repeat threat opens a **new** window, or the second wall arrives at full speed — which is the one
the player is least ready for.

### The authored panel

A Frame in the **`MatchUI` container** (`StarterGui/Match/MatchUI/Cue`), not a ScreenGui of its own —
that container is already `ResetOnSpawn = false`, DisplayOrder 30 and `CoreUISafeInsets`, which is
exactly what a prompt read over the road wants. Without it a keyboard falls back to `KeyHint`'s
self-drawn caps, so the tutorial still works before the art does — it just loses the words:

```
MatchUI (ScreenGui, container)
└── Cue (Frame)                  ← bottom-centre, above the speedo, out of the racing line of sight
    │                              a horizontal UIListLayout: key first, words second
    ├── Cap  (Frame)             ← the square cap, for a letter
    │   ├── Outer (Frame)        ← the outline
    │   ├── Main  (Frame)        ← the face
    │   └── …/Key (TextLabel)    ← the glyph
    ├── Long (Frame)             ← same three parts, wide: SHIFT / SPACE. Only one twin is shown
    └── …/Text (TextLabel)       ← the 1-3 words, LayoutOrder after the caps
```

`Key` and `Text` are found recursively, so they can sit inside whatever art you wrap them in. The press
moves **every direct child of the cap** — outline, face and glyph together — so a cap can be built out
of any number of layers; nest them under one of those if a piece should not travel.

**Author all three frames `Visible = false`.** `MatchUI` is enabled for every race, so a panel left on
in Studio is a permanent `[Q] to move forward` over every player's road — `CueCard` only hides it once
a cue has fired, which for anyone past the tutorial never happens.

Being a Frame in a container also makes it a unit the exclusive pass reasons about, so `CueCard` claims
it with `UI.own`: `results` blanks it at the end of the race and hands back only what its owner still
wants, or the last lesson's cap returns over the lobby.

## The end screen offers PLAY AGAIN or Return to Lobby

`MatchManager` skips `RematchService.open` for `TutorialConfig.ModeId`. The Rematch slot reads **PLAY
AGAIN** (`RematchBarController`, off `InTutorial`), and **both** buttons fire one remote —
`TutorialReturn { queue }`, PLAY AGAIN true and Leave false. `TutorialService.leaveFirstRace` is the one
door: it stamps `Completed`, releases the player, and on PLAY AGAIN queues `LobbyGuideConfig.PlayAgainMode`
(in-lobby) or sends them home with `autoQueue` (reserved server).

**Neither press gives up the lobby beats.** The guide is quiet while they race (it clears the attribute
off lobby-side zones) and picks up the moment they are back in the lobby, whichever button they chose.

The win screen shows **NEW ABILITY UNLOCKED** (`WinStatsController.shopTeaser`, keyed on `entry.tutorial`)
naming `LobbyGuideConfig.ShopItem`, the ability the first lobby beat sells. Race 1's XP is pinned under
level 2, so no level card competes with it.

## Around the race: the lobby arrows

**The race comes first.** The guide opens on join but every beat waits for `Tutorial.Completed`, so the
first thing a new player does is race. `Services/Round/Tutorial/LobbyGuideService` picks the live beat,
`Controllers/Tutorial/LobbyGuideController` draws it, `Config/LobbyGuideConfig` holds them.

| Beat | Gate (`needs`) | Points at | Satisfied by |
| --- | --- | --- | --- |
| `merchant` | the first race finished | `AbilityShop.GroupRing`, then Mini Mode's buy button | owning `MiniMode` |
| `queue` | `bought` | the lobby HUD's **PLAY** button | a ticket, the queue zone, or a match that is not the first race |
| `spray` | `raced`: a race finished since the buy (`Tutorial.GuideRacesAtBuy`) | Garage button → SPRAYS door → `GuideSpray`'s tile → BUY → the tile again to wear it | an owned spray worn on a kart |
| `leave` | `look`: `SprayLookDelay` after the spray went on | the garage's own X | the garage being shut |

The `bought` gate is what keeps a PLAY AGAIN race from answering the queue beat before anyone asked it.

**The second race unlocks the spray.** `Match.payout` asks `LobbyGuideService.unlockAfterRace` for each
human (before it counts the race into `Races`); on the first race finished since the buy it answers
`{ kind = "Paints", id = GuideSpray }`, stamped as `entry.unlock`, and the win screen shows **NEW SPRAY
UNLOCKED** after the level-2 card (`WinLevelReveal` chains a teaser behind a level card rather than
dropping it).

**The spray is BOUGHT, off-shelf.** A spray is normally sold for Volts only while the hourly shelf carries
it (`KartShopService.buySkin`); while the spray beat is live, `LobbyGuideService.sprayOffer` sells
`GuideSpray` at its tier price and `GarageStock.sprayOffer` shows the same price on the client. Both
purchase beats top the player up first, once per profile (`GuideToppedUp` to `MinVolts`,
`GuideSprayToppedUp` to the spray's price).

**The queue beat points at a BUTTON, not at a pad**, and that is the one structural difference between
the two. A `landmark` step draws the beam; a `ui` step (`{ screen, node }`) draws none at all and puts
the click icon on the HUD node itself — the same channel the merchant beat already uses once the
ability wall is open. Sending a first-timer on a ~100-stud walk to one of eight stations taught them a
route rather than a control, and the button beside them does the same thing. A player who walks onto a
pad anyway still satisfies it: the test is `MatchmakingService.HasTicket` **or** `Zones.QUEUE_ATTR`
**or being in a match that is not the one the guide opened in**.

That last clause is the only one that survives the fill, and leaving it out was a bug you could see:
a first-timer's first two queues fill instantly (`docs/bots.md`), so the ticket is gone again before
the 1s poll ever reads it — and a duel or a party pull never makes one at all. The beat then stayed
unanswered, went quiet for the race (the lobby-side pause), and pointed at PLAY again the moment they
walked back into the lobby, so the arrow was up on somebody who had just finished a match. Every beat
is also **latched** once seen, for the same reason: the state these tests read is momentary, and a
poll that misses it must not un-answer a beat. The match the guide opened in is excluded because
`TutorialService.complete` hands over while the player is still sitting in the first race.

**And the press queues, it does not open the picker.** `LobbyGuideConfig.QueueMode` (1v1 — the
smallest match in the game, so the one that fills fastest) is queued outright and the search banner is
the reply. Nine tiles is a decision, and someone who has raced once has no way to make it; the beat is
teaching a control, not a menu. The interception lives in the beat's **open guard**, not on the button,
because the guard is the one door every route goes through — the press, and the pad's ButtonX, which
opens the picker directly. That is what `queueMode` on a step means: its `allowMenu` is intercepted
rather than allowed.

Three things make the merchant beat honest rather than a dead end:

- **Mini Mode is pinned to every shelf.** `StockShopConfig.Pool.Pinned` reserves the front slots of
  every cycle before the weighted draw fills the rest, so a beat that says "buy this" can never point
  at a 10-minute shelf that isn't selling it. `Pool.Only` would have done it by pinning the *whole*
  shelf; this leaves the other four slots rotating.
- **The player is topped up to `MinVolts` (100) first**, once per session, as the beat opens. Pointing
  a new player at a purchase they cannot afford is worse than not pointing at all. The floor is double
  the 50-Volt price on purpose: the same shelf sells `crate_basic` at 49, and while the floor was
  exactly 50 one wheel spin left a player 1 Volt short of the beat they were being beamed at, with
  their single top-up already spent.
- **The purchase moves the click icon to the X, and then closes the wall.** The beam stops at the
  shelf and the icon carries it onto the card; once the ability is owned, pointing at that card again
  reads as "buy it again", so the icon jumps to the panel's close plate and the shop closes itself
  after `LobbyGuideConfig.ShopCloseDelay` (4s). Held past the beat on purpose — the server flips to the
  queue step the moment ownership lands, while the player is still standing in front of an open wall
  with the next arrow drawn out in a lobby they cannot see.
- **Neither beat is told when it is done.** They read ownership and the zone attribute — state other
  systems already write — so nothing has to call back into this file.

### The beats WAIT; they do not hold the lobby

A player being pointed at a shelf can open the garage, wander into training, or queue for a real race.
The beats used to refuse all of it, on the reasoning that a screen the arrow is not on is a screen with
no way back. That was reversed: **a first minute spent finding out what the game will not let you do
teaches something worse than the beat was teaching**, and the way back was never actually missing —
every beat is satisfied by state the rest of the game writes (ownership, a ticket, a match), so it can
simply wait, and the arrow is redrawn the moment the player is stood in the lobby with no panel up.

So nothing is refused. The beat goes **quiet** instead, in three places, and comes back on the way out:

| Quiet where | How | Comes back |
| --- | --- | --- |
| Training, a race, spectating | the server clears the `LobbyGuide` attribute for any zone `Zones.isLobbySide` says no to | on the zone change back — and the step's toast fires again, because the client dropped the step with the attribute |
| The garage, and behind any open panel | `MenuManager.anyOpen()` — the beam comes down and the click icon is dropped | on close, off the controller's own 1s sweep |

`LobbyGuideConfig.HoldLobby` is the switch (now `false`), and everything that used to refuse reads it
through `LobbyGuideService.holding`: `MatchmakingService.queueBlock`, `DuelService.isFree`,
`TrainingService.enterTraining`, and the client's `MenuManager` open guard. `LockUntilBought` is the
same switch for the purchase half — the close guard and the pinned humanoid — and is also off. Both are
left as flags rather than deleted: it is one line each, and the machinery behind them is what a future
guided purchase would want.

**The open guard is still armed**, and that is not a leftover. It does the one job that was never a
refusal: a step naming a `queueMode` **answers its own button**, so pressing PLAY on the last beat
queues 1v1 outright instead of handing somebody who has raced once a wall of nine tiles. It lives in
the guard rather than on the button because that is the only door every route goes through — the press,
and the pad's ButtonX, which opens the picker directly. During the *merchant* beat PLAY is not the
beat's button, so it opens the picker like it does for everybody else.

One rule survives from the hold and still matters: **the guide is session-live, never a profile flag.**
`LobbyGuideService.holding()` reads the running guide table, so it cannot outlive the run that raised
it — a player who owes the beats can be mid-race or in the garage with no live guide at all.

### An offer ignored is spent

`LobbyGuideConfig.MaxSessions` (3) is the ceiling on sessions that end with the beats still owed, and
`Tutorial.GuideTries` counts the offers — incremented at `start`, so a session that dies at the shelf
still spends one. Past the third, `Guide` goes to `done` and the beats never ask again.

**It counts offers that were IGNORED, not joins.** `LobbyGuideService.settle` hands the offer back on the
way out when nothing was ever asked (the guide sat behind a gate all session) or something was answered
that was not already true when the guide opened.

**Nothing is refused at any point.** `LockUntilBought` and `HoldLobby` stay off; the beat converts by
being *asked more than once*, not by holding the player in a panel until they pay.

`LobbyGuideService.dismiss` is the third door — mark the beats walked without ever running them — and
exists for `TutorialService.repairUnfinishedFirstRace`, which must close out an account that raced its
way past onboarding rather than defer it back into a walkthrough.

One consequence for the dashboard: each offer opens its own `LobbyGuide` funnel session, so a deferred
player is a **second run** at `Returned`, not a resumed one. The funnel counts runs; unique players who
ever bought is the ownership number, not step 2.

Any refusal that is still made **says so** (`Notice.fail`, throttled to one every 2s); the server's own
come back over the `LobbyGuideBlocked` remote, because a walk-into pad has nothing client-side to
notice. With the holds off, neither fires.

The arrow is **one straight `Beam`** tiled with `LobbyGuideConfig.ArrowTexture` and scrolled toward
the target. It points at the thing; it does not walk you there.

A `PathfindingService` version existed and was removed. It bent correctly around the building, but a
route is a chain of beams and **every joint restarts the chevron tiling** — each `Beam` tiles its own
texture from scratch, so legs ended mid-chevron, short legs (the merchant route produced 2-stud ones)
squashed theirs to a third of proper length, and each leg scrolled at its own speed unless converted.
Simplifying corners and snapping tile counts got the worst distortion from 67% down to 21%, and it
still read worse than a single beam with no joints at all. It also needed re-routing as the player
moved, which popped.

The straight line does pass through lobby geometry on a long run. That is the accepted trade. Two things follow from having exactly one beam: the tile count is chosen so the far end lands
on a **whole** chevron (rounded on the ratio — stretching to 1.5x and squashing to 0.75x look equally
wrong, but plain rounding always picks the stretch), and `Beam.TextureSpeed` is tiles/s while
`CFG.Speed` is studs/s, so the controller converts and flow is distance-independent.

**Beam texture orientation is not what you would guess, and it cost two wrong uploads here.** A Beam
maps the texture's **Y axis along the beam** and its X axis **across the width**, and +Y runs from
`Attachment1` back to `Attachment0`. So art that should read as "go that way" must point **down**
(`-Y`) in the image. An arrow drawn pointing right renders rotated 90°(which is what the original
`rbxassetid://79620205916135` did); one pointing up renders backwards, at the player. This was
settled by building a beam in-world between a blue "player" and a red "objective" marker and looking
at it, not from the docs. `ArrowAspect` keeps `TextureLength` tied to `Width` so a wider beam does not
stretch the chevrons. A beam and not a trail of
parts because it re-aims off its two attachments — walking away, respawning or teleporting across the
lobby needs no per-frame work. Lobby parts are replaced on every stream-in, so the target is
re-resolved on `DescendantAdded` (coalesced to one retry per frame) rather than bound once at boot.

The beat is *paused*, not finished, whenever the player is not lobby-side (`Zones.isLobbySide`) — a
beam across a world they are not standing in is noise, but they still owe the beat.

`/lobbyguide` replays the beats from the top on a profile that has already been through onboarding
(the only way to see them without a fresh account); `reset` clears the flag so they come back
naturally; `status` prints the live beat; `off` takes the arrow down.

## Tracking

Funnel `Tutorial` in `AnalyticsConfig`, spanning two places exactly as `Match` does:

| # | Step | Logged where | A drop-off here means |
| --- | --- | --- | --- |
| 1 | `Offered` | lobby | — |
| 2 | `Launched` | lobby | the launch itself was refused (no map, at capacity) |
| 3 | `Arrived` | wherever it runs | **a failed teleport** |
| 4 | `Started` | match | the grid never built them a kart |
| 5 | `Countdown` | match | they never got parked on the grid |
| 6 | `MapLoaded` | match | **they left in the ability picker** |
| 7 | `Lights` | match | they left while the map loaded |
| 8 | `Round1` | match | they left during the 3-2-1 |
| 9 | `FirstMove` | match | **they never found the accelerator** |
| 10 | `FirstLap` | match | they drove but never completed a lap |
| 11 | `Lesson2Cued` | match | they quit before the shield card |
| 12 | `Lesson3Cued` | match | they quit before the bomb card |
| 13 | `LessonsDone` | match | **they quit during the bomb lesson** |
| 14 | `RaceEnded` | match | they quit between the last lesson and the buzzer |
| 15 | `ResultsShown` | match | they quit on the podium |
| 16 | `Finished` | match | the race never let them go |

`Round1` is the race's green light (it was `Go` until 2026-09-11). The four between-round steps went when
the tutorial became one race (2026-09-26), which renumbered everything after `FirstLap`.
Past the race, the one-time `Onboarding` funnel carries `Level2` … `Level5` (the ranked unlock), so
"how far do they get" continues across sessions — see `docs/analytics.md`.

`TeleportIssued` sat at step 3 until 2026-09-04 and reported 100% — the tutorial does not travel, so
it fired in the same breath as `Launched`. `LessonsDone` was added 2026-09-08 to split the minute of
lessons out of the old `FirstLap` → `RaceEnded` gap, which was the widest drop in the ladder. It
carries `taught`/`of` fields, and `Finished` carries `result` (`won`/`lost`).

**Every step is a gate they cannot skip past, and that is a requirement rather than a style.** Roblox
auto-completes earlier steps when a later one lands, so a step that is merely *possible* rather than
*required* reads as done for everyone who gets past it. `AbilityUsed` and `Shielded` used to sit at
steps 7-8, before `Finished` — so every player who finished the race was counted as having used all
three abilities and answered with a shield, whether they had or not. Both report as **custom events**
now (`TutorialAbilityUsed`, `TutorialShielded`, plus `TutorialDrift`), where a player who never did it
is honestly absent. Before adding a step here, ask: *can a player reach the last step without doing
this?* If yes, it is a custom event, not a step.

The lobby beats are a **separate funnel**, `LobbyGuide` (`LobbyGuideService.LADDER`):

| Step | A drop-off here means |
| --- | --- |
| `Greeted` | — (the guide opened on the join) |
| `Returned` | they never came back to the lobby after the first race (quit on the win screen, or PLAY AGAIN and gone) |
| `Bought` | they were pointed at the shelf and didn't buy |
| `Queued` | **they bought but never pressed Play** |
| `Raced` | they queued but never finished that race |
| `SprayBought` | the spray was unlocked and they never bought it |
| `Wore` | they bought it and never put it on |
| `Left` | they stalled in the garage |

The account-level journey (tutorial race → first queue → second race → levels) is the one-time
`Onboarding` funnel; see `docs/analytics.md`.

`Merchant` and `Queue` — the arrows going up — were steps 2 and 4 until 2026-08-19, and every one of
their 100.00% readings was structural: the guide raises each arrow in the same tick as the step before
it. They are the same trap as `AbilityUsed` above, one level worse, because they were things the
*server* did.

Three **custom events** now carry what those steps could not, and all three are populations the ladder
used to bury inside the `Bought` drop:

| Event | |
| --- | --- |
| `GuideLeft` | they left mid-beat. Beside it, the same log shape `auditLeave` uses: a `Log` line with who and how long, and a name-free `warn` (bought, never queued) or `error` (never bought at all) row that the log view can collapse into a count. |

Alongside them, three **custom events** carry what the steps cannot, all valued by lesson index so the
three lessons read as one series: `TutorialLessonTaught` (they pressed it), `TutorialLessonStalled`
(the window ran out) and `TutorialLessonRescued` (nobody pressed, so the beat cast it for them — the
number that says whether a lesson is teaching or just carrying people). They are events rather than
steps for the usual reason: a player can reach the flag having answered none of them.

They read like three more `Tutorial` steps and were written that way first, which was wrong for a
mechanical reason: **a recurring step above 1 with no open session is silently dropped, and a session
belongs to the server that opened it.** `Tutorial`'s opens on the hub at `Offered`; the beats run
after a round trip through a reserved match server, so as `Tutorial` steps they would have recorded
nothing at all on the teleport path. Starting at step 1 opens the session on whichever lobby server
the player is standing in. The service also calls `beginSession` up front, because a player who
already owns Mini Mode starts on the queue beat and its first report is step 3.

The price is that the race→lobby drop is now a join across two funnels instead of one ladder.

Same trap on the race half, fixed the other way: `Tutorial`'s session id now travels in the teleport
payload (`tutorialSessions` in `MatchLaunch.teleportData`, adopted in `MatchService.ingestTeleportData`)
exactly as `Match`'s already did. Without it every step from `Arrived` on was dropped whenever
`MatchPlaceId` was armed — seven steps recording nothing. Adoption is safe there because
`TutorialService.arrivedForTutorial` waits on that same plan before it coaches.

Profile (`DataTemplate.Tutorial`): `Done` is set when the tutorial **launches**, not when it is
finished — a player whose teleport dies or who quits must never be fed back into it on every join.
`Completed` is the honest one and is what `Finished` reports against. `Attempts` counts launches.
`ResumeRound` 1 means a quitter is offered the first race again (0 = none; cleared by `complete()` and `/tutorial reset`).
`GuideRacesAtBuy` is `Races` when Mini Mode was bought (-1 until then) — the spray beat's gate.
`Guide` is the lobby walkthrough: `""` while it still owes beats, `"done"` once walked or once
`GuideTries` has spent all `MaxSessions` offers — a separate field so `/lobbyguide reset` can replay
the arrows without sitting through the race, though
`/tutorial reset` clears both (a reset account that raced again and then landed in an ordinary lobby
was the reason it does).

## What this does not do yet

- No skip button. The only way back in once `Done` is set is a resume (a quit before the result) or `/tutorial`.
- The lines are one-way. Nothing waits for the player to actually *do* the thing before moving on —
  a real objective system ("drift once to continue") would need the client to report the action back.
- `AutoStart` sends a first-timer in ~4s after their profile loads. If you'd rather offer it as a
  button in the lobby, set `AutoStart = false` and call `TutorialService.launch(player)` from it.
