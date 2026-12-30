# Race bots

A bot is a **real kart with no Player**: `KartService:SpawnBotKart` builds the same rig a player
gets, and `BotDriver` runs the authoritative sim (`Tick.run`) for it every fixed step, streaming the
pose through the same batcher a human driver's client uses. Nothing about a bot is a special case
downstream — abilities, contact, walls, catch-up, lap counting and the scoreboard all treat it as a
racer.

## A bot carries a RACK of three

`BotConfig.Kits`, rolled **one per role** — boost / assist / fun — so every bot can both keep up and
do something to you. Three drawn from one bag routinely dealt a bot three defensive abilities (a race
where nothing happens) or three offensive ones (no chase at all).

Kit lists are **candidates, not a guarantee**: each is intersected with the live player roster, so an
id that is disabled, admin-only, misspelled or on `KitDeny` is dropped in `BotPersona` rather than
reaching a bot and failing at cast time — where the only symptom is a bot that mysteriously never
uses its ability.

`BlackHole` is denied. It takes control of the kart it catches and holds it; on the receiving end
that is not a moment, it is a pause, and a field of bots that can each do it turns a race into a
series of them.

`BotConfig.StrongKit` withholds Legendary+ abilities (UFO today) until **every** human in the match
holds `UnlockRank` (Gold I) in ranked trophies — set per layer by `BotSkill.strongKitUnlocked` at
`Match`, next to the field skill. A player who never plays ranked never meets one.

Each ability keeps **its own** cooldown, because three sharing one timer means the two short ones
wait on the longest. `BotConfig.CastFloor` is the separate floor between any two casts by the same
bot, so a full rack is spent across a lap rather than dumped in one corner. Both are multiplied by
the bot's **`Tier.castScale`** — an `elite` is back on the button in 0.72 of the time a `rookie` takes.
Two players in the same kart are told apart mostly by what they do with their abilities, so the tier
ladder has to reach the cadence and not only the driving. It is read off the HONEST tier, never the
governed copy: a bot easing off should not also stop using the thing the player is meant to see. A targeted ability with
nobody in range is **skipped**, and the bot falls through to something it can still use — which is
most of the reason a rack beats a single ability.

A profile's `roster` may pin a whole rack with `abilities = { ... }` (the tutorial does, for the same
reason it pins everything else). The older single `ability = "..."` still works, as a rack of one.

### Bots wear nothing you can buy

Every bot drives `BotConfig.KartId` — `Kart5`, the kart a new player starts on — with no kart skin and
no ability skins (`SkinChance` / `AbilitySkinChance` are both `0`). Cosmetics are the thing a player
owns; a grid wearing them reads as a showcase of the shop rather than as a field of players. Set
`KartId = ""` to go back to rolling one of the 8 numbered karts, and raise either chance to put skins
back on.

Both skin paths are still wired. Raising `AbilitySkinChance` stamps `Skin_<abilityId>` on the kart at
spawn, which is the single hook the whole skin chain reads — held prop, projectile art, victim screen
overlay and action-feed verb, all at once (admin-only skins are never rolled).

### The one exception: owner cameos

`BotConfig.OwnerChance` (1%) rolls a bot that IS one of the owners — their account name and display
name, their real avatar in the seat, and the kart + admin skin that account owns.

The ids are the `Owner` rows of `RoleConfig.Staff`; the skins are their `KartSkinConfig` entries (two
`Admin`-rarity, one `Garage`). A cameo is a *joke*, not a storefront — that is why it is the single
place a bot wears a skin at all, and why it is rare enough to be worth screenshotting.

Mechanically it is an identity like any other: `BotIdentity` prefetches the three accounts into their
own pool (built in the background, never yielding the grid), `takeOwner()` hands one out and marks it
used so no server shows two of the same dev, and `release()` gives it back. A cold or rate-limited
server simply gets no cameo. If the skin's template is missing the bot spawns on the plain kart with a
warn rather than failing — nothing about the cameo is load-bearing.

### Why the grid does not cast in unison

Three separate staggers, because `CastJitter` alone could never fix it: that is added to an ability's
cooldown **after** a cast, so it only ever separated the second cast onward. The first one was gated
on `GO + CastGrace` — the same instant for every bot on the layer — and a field that opens together
tends to stay in step for the rest of the race.

- **`CastStagger`** — rolled once per bot and added to every wait it takes, including the opening one.
  A personality, not noise: this bot is an early user, that one hangs back.
- **`RackStagger`** — slot N waits this much longer than slot N-1 *within one bot*, so its three don't
  all come up together and fire as three casts in six seconds followed by a quiet minute.
- **A jittered floor between casts**, so two bots that drift into step don't stay there held by the
  same fixed number.

`BotDriver.release` re-baselines the opening wait at GO (the grid can sit locked through a long
countdown) but **adds each bot's own offset back on** — dropping it there would re-align the whole
field on one instant, which is the exact bug the stagger exists to prevent.

Its owner id is a **negative synthetic UserId** (`-(100000 + n)`). That is the one thing to know when
reading any bot-related code: `Players:GetPlayerByUserId` returns nil for it, so every path that pays
out, messages, or reads a profile skips it for free, while everything keyed by userId (lap tracking,
teams, standings, the kart registry) works unchanged.

## Files

| File | Owns |
| --- | --- |
| `Config/BotConfig` | Skill tiers (driving AND `castScale`), identity sources, name/look pools. **Tune bots here.** |
| `Round/Bots/BotIdentity` | The pool of REAL accounts bots wear (random ids, then friends, then staff). |
| `Round/Bots/BotPersona` | Rolls one bot: name, kart, skin, rig, driver look, ability, tier. |
| `Round/Bots/BotSkill` | The player's 0..1 rating and how a race moves it. Decides WHO is on the grid. |
| `Round/Bots/BotPilot` | How a bot drives: racing line, corner speeds, drifting, reaction lag, mistakes. |
| `Round/Bots/BotContact` | Kart-vs-kart contact for bots — the server half of the client's RemoteContactProvider. |
| `Round/Bots/BotDriver` | The karts: spawn, sim step, pose stream, ability casts, lifetime, roster. |
| `Round/Race/RoadPath` | The racing line (`bendAhead` is the corner solve the pilot drives off). |
| `Scripts/DisplayName` | `forKart` / `avatarIdFor` — the only sanctioned way to name or picture a racer. |

## Looking like a player, not a bot

Every tell is closed in a specific place — check these before "the bots look fake" is treated as a
driving problem:

- **Name + avatar.** A bot wears a **real Roblox account**: `BotIdentity` keeps a prefetched pool and
  hands it out in a fixed order — a **random** sampled userId first, then a **friend** of someone in
  the server, then a **staff** account (`RoleConfig.Staff`, fetched only once a refill pass ends below
  `BotConfig.IdentityStaffFloor`). That gives a real username, display name and — the part a generated
  name can never have — a userId, so the scoreboard and win screen draw a real avatar. Past the staff
  ids (there are six, minus any held for a cameo) it falls back to generated `<Word><Word><digits>`
  handles and a blank headshot; **it never blocks a spawn**, because `take()` never yields.
  - Read the note on `BotConfig.UseFriends` before shipping: a friend's name and face on an AI kart
    can read as "they're actually here". Set it false for random accounts only.
  - `Match.new` calls `BotDriver.prewarm()` as soon as it knows it will have bots — a whole vote and
    selection before the grid — because the pool is web-backed and takes a second or two.
- **Where names come from.** Stamped on the kart as `BotLabel` (display), `BotUser` (@handle) and
  `BotUserId` (the real account, if any). **Nothing reads those attributes directly**: go through
  `DisplayName.forKart(kart)` → `(display, handle)` and `DisplayName.avatarIdFor(kart)` → userId or 0.
  Every racer surface already does — nameplate (`TeammateMarker`, `KartNamePlate`), Tab board
  (`ScoreboardController`), race HUD (`RaceInfo`), spectate (`MatchSpectateController`,
  `SpectateController`), win screen (`WinStatsController`), action feed (`ActionFeed`). A new one
  that doesn't will print "Racer" and a broken avatar tile.
- **A driver in the seat — that account's real avatar.** Built exactly the way the RocketLauncher
  "Wingman" skin builds its friend-gunner: `Players:CreateHumanoidModelFromDescription(desc, R15)`.
  That is the **only** call that returns a jointed rig — `CreateHumanoidModelFromUserId` hands back
  loose parts that load an animation and pose nothing, and `ApplyDescription` over an authored rig
  rebuilds its body parts under the joints. The result is constraint-jointed, not Motor6D (15
  `AnimationConstraint`s, `Root` on the HRP), which is what `TrainingDummyRider` already pins.
  - Each build is a web fetch plus a rig assembly (~0.6s measured), so they happen in the background
    pool and the grid just clones a ready template.
  - A real avatar is ~17 parts + accessories + physics constraints per driver, against ~17 plain
    parts for an authored rig. **`BotConfig.UseRealAvatars = false`** is the knob if a packed grid
    ever costs too much; bots then use `Assets.Rigs` repainted with the account's skin tone.
  - **The rig never replicates.** `DummyRider.seat` stamps the kart (`BotRider` tag + `Rider*`
    attributes) and publishes real-avatar templates once to `ServerStorage.BotRigs`, sending each client (into `PlayerGui._RiderRigs`) only the bodies on its layer; each
    client's `BotRiderController` clones, welds and animates the body locally (in
    `workspace._ClientRiders`, tagged `TrainingDummyRider`, `MatchId` on the rig). A foreign
    match's riders simply never exist on your client — a replicated rider was most of a
    co-located match's traffic on a shared arena. The rig dies with its kart
    (`Destroying`/`AncestryChanged`), so the PostRace sweep can't orphan or double-kill it; the
    podium keeps its drivers because the karts survive.
  - The Humanoid stays but neutered (`EvaluateStateMachine=false`, no name, no collision):
    classic Shirt/Pants only render with a Humanoid present, so an AnimationController swap
    would strip every avatar naked.
- **Kart + skin.** `BotConfig.KartId` for everyone, no skin — see *Bots wear nothing you can buy*
  above, and the owner cameo that is the one exception. If skins are ever turned back on, resolve
  templates against **`ReplicatedStorage.KartTemplates`** — that is what the spawn path uses. There
  is a second, stale `KartTemplates` in `ServerStorage` missing skins the live one has; filtering
  against it silently drops working skins.
- **Behaviour.** Mixed skill tiers, a personal racing line a few studs off centre that wanders, a
  reaction-lagged steering hand, occasional mistakes, staggered launches off the line, and jittered
  ability cadence. A grid that starts on one frame and corners identically reads as bots however
  fast it is.

## How a bot drives

The pilot solves the corner instead of holding a speed constant. `RoadPath.bendAhead` gives the
heading change over the next ~55 studs; that bend over that distance is a **radius**, and a kart
holds a radius at `v = radius * yawRate`. So the target speed is `radius * CORNER_YAW_RATE * tier.corner`,
clamped to the tier's flat-out pace — straights are flat out, hairpins are slow, and retuning a
kart's yaw rates retunes the field with it.

**The throttle stays down.** A bot is not corner-limited on a straight, so it holds the pedal exactly
like a player holding W — and here that is worth 28 studs/s, not a rounding error. The sustain boost
(`SustainBoost*`) only builds while the throttle is DOWN and above ~99% of BASE top speed, and it ramps
back down faster than it ramps up. A bot that feathered its own cap therefore bled the one bonus every
player is carrying, all race, and pulsed between roughly 138 and 166 while the field beside it sat at
166 — which is what "the bots' top speed is wrong" turned out to be. Two rules keep it honest:

- **A tier's `pace` is a fraction of the kart's SUSTAINED ceiling** (`BotPilot.paceCeiling`: base +
  sustain, surface-scaled, or a live boost where that is higher), never of bare `BaseTopSpeed`. Sized
  against the base, every tier under 1.0 targeted a speed *below* the gate the sustain boost needs to
  start at, so it could never earn it: `casual` lifted at 130 and stayed there.
- **Every tier is `pace = 1.0`, so the throttle is simply held** whenever the corner solve is not the
  thing limiting it. A straight is a held pedal and nobody is worse at holding a pedal — a field that
  was slower in a straight line is one the player drives away from however good its corners are. The
  tiers separate on corner speed, reaction, line, mistakes, launch and cadence instead. The governor
  is the only thing that should ever make a bot slower on a straight (form < 1), and there the
  modulation is deliberate: it costs the sustain boost too, which is most of what makes `minForm`
  read as a driver having a bad race. Hysteresis (`THROTTLE_RESUME`) keeps that from chattering.

**They are also paid for never drifting.** A player's cruising speed is base + sustain **plus** the
drift bonus they carry through every corner, so "1:1" without it is a field permanently a dozen
studs/s down on anyone using the mechanic the game is built around. `BotConfig.DriftMatchTier` (0,
the flat `DriftTopSpeedBonus` alone, ~+4; it was 3 = +10, a permanent edge players felt as unfair)
hands that back as a flat top-speed term sized off the kart's own `DriftTopSpeedBonus*` numbers, so
retuning drift retunes the field with it. It rides under the chase in the same additive slot and is
kept whatever the governor is doing — a conceding bot is a driver easing off, not one that can no
longer reach the field's pace.

The same rule is why an eased-off bot (form < 1) loses its sustain as well as its target speed: that
one is deliberate, and it is most of what makes `minForm` read as a driver having a bad race.

**Bots do not drift, on purpose.** A kart mid-slide is the hardest thing on the grid to read — it is
sideways, it scrubs speed unless the drift was near-perfect, and as a teammate it is a racing line
nobody should copy. The pace a drift would have earned is paid back in the corner solve instead
(`CORNER_YAW_RATE`, the knob to move if the field reads slow through the twisty part), not in a
mini-turbo. The kart sim's drift is untouched — only the AI never asks for it. Deleting the drift
decision also took the per-tick state it needed with it.

### Every bot solves the same line, so lanes are what spread the field

The corner solve reads the same `RoadNodes` for every bot, so left alone the whole grid converges
onto one ribbon a couple of studs wide: they run inside each other, most visibly in the tutorial
where the grid is small and the camera is close. A tier's `lineOffset` never fixed this — it is
rolled independently per bot around the **same** centre line, so three bots wandering randomly are
stacked about as often as not.

Two things separate them, both in `BotConfig.Lanes`:

- **A lane.** `BotDriver.laneFor` deals each bot a fixed offset from centre in spawn order — 0, +5,
  -5, +10, -10 — held for the whole race, and the ladder restarts half a lane over once it runs out
  of road (`Max`). The tier's wander then rides on top of that at `Wander` (45%) of its old size: it
  is texture on a real position now, not the only thing keeping two karts apart.
- **Local avoidance.** A lane is a plan, and two bots at different speeds still meet. A bot that
  finds someone in the box ahead of it (`AvoidLead` / `AvoidBack` / `AvoidWidth`) slides its aim
  point sideways to go round — hardest for a kart directly ahead, half weight for one alongside,
  where the answer is a lift rather than a swerve into them. Solved on the corner-solve cadence and
  slewed in at `AvoidSlew`, so it reads as a line change and not a flinch.

The sum of lane + wander + avoidance is clamped to `Lanes.Max`, which has to stay inside the
narrowest road on the roster. Sense-driven maps (no `RoadNodes`) get neither.

### Racecraft: bots race the karts around them

Lanes and avoidance only stop bots running through each other; they never fight for a place. Racecraft
(`BotPilot.racecraft`, `BotConfig.Racecraft`) is a fourth lateral channel on the same offset sum, picked
on the corner-solve cadence and slewed in, so every move is a line change the corner solve, lane clamp
and hazard dodge all still bound. Priority each solve: strike, then shove, then attack, then defend.

- **Strike** (`BotPilot.strike`). A real hit on an enemy HUMAN whose damage counts (`KartHealthOn`), never
  one shielded, immune, ghosted, parked, hidden or rolling. A **swipe** throws the line through a kart
  alongside (`StrikeOverlap` fore/aft, `ShoveMinGap`..`StrikeSideGap` across) with `StrikeOvershoot` at
  `StrikeSlew` for `StrikeSeconds`; a **ram** lines up on one ahead (inside `StrikeRange` x `StrikeWidth`) for
  `StrikeRamSeconds` and sets `ramUntil`, and BotDriver's cast loop fires a held `RamAbilities` boost
  (NitroBoost) into it; while a human rival is near and strikes are left, that boost is not spent on
  anything else. Rolled at `StrikeChance`/s x strike aggression, after `StrikeGrace` past launch, above
  `StrikeMinSpeed`, off a tight corner. Rationed by a per-layer ledger reset at GO: `StrikeBudget`
  attempts per human per race (profile `strikeBudget`), `StrikeHumanGap` between any two bots' strikes on
  the same human, `StrikeCooldown` per bot. The victim's lateral is re-read every solve while committed.
- **Shove.** A rival alongside (inside `ShoveOverlap` fore/aft, `ShoveMinGap`..`ShoveMaxGap` across), above
  `ShoveMinSpeed`, off a tight corner: a roll of `ShoveChance`/s puts a burst of line straight at it for
  `ShoveSeconds` at `ShoveSlew`. The contact resolver's sideways shove is what makes it count.
- **Attack.** A rival ahead inside `AttackRange` x `AttackWidth`: sit in its wake (the slipstream pocket)
  until `AttackPullOut`, then pull `AttackClearance` out the side it isn't on, held `AttackCommitSeconds`.
- **Defend.** A rival within `DefendRange` behind and closing at least `DefendMinClosing`: after
  `DefendReaction`, shadow its lateral line by up to `DefendMaxShift`, one move per `DefendCommitSeconds`
  (no weaving), dropped for any corner tighter than `CalmRadius`. Scaled by governor form under 1: an
  easing bot that also blocked the player would make the band visible.

**Aggression** is `BotPilot.aggressionFor`: the tier's `level` above `LevelFloor` (rookie 0, casual
0.23, solid 0.55, ace 0.83, elite 1) times the profile's `racecraft` (`beginners` 0, `default` 1). Since the
tiers are dealt by `BotSkill`, a better player meets a field that fights harder. Bot rivals count at
`BotRivalScale`, allies (`Karts.areAllies`) and `Ghosted` karts are ignored, and a ghosted bot races clean.
Ghost-tier bots never reach the pilot at all.

**Strike aggression** is separate (`BotPilot.strikeAggressionFor`): the same level curve floored at
`StrikeMinAggression` (every tier hits a little) times the profile's `strikeScale`. `beginners` keeps
`racecraft` 0 and `strikeBudget` 0: bots never strike in the tutorial (a swipe could land mid-lesson).

What a strike is worth (damage `10 + 45 × (closing/160)^0.8 × (bot speed/160)^2.5`; roll at attacker ≥120
needing closing 90 x sqrt(160/speed) from behind): the old shove moved the line at 26 studs/s, lateral closing
~10-20, **~15 HP and never a roll**. A swipe at `StrikeSlew` 48 closes ~35-45 sideways, **23-26 HP**. A nitro
ram (+52) on a human at the same pace closes ~52 at ~212, **~47 HP**; on a human slowed to ~130 (wall, corner)
the bot at ~210 closes ~80 against a needed ~78, **~61 HP and a roll**.

Expected per race at `default` (one human, three enemy bots, ~150 s): strike opportunities (a bot alongside or
lined up within 40 studs at ≥100) run most of a packed race, so the 5-attempt budget is usually spent,
spaced ≥14 s apart. About half land cleanly: **~2-3 hits, ~50-80 HP total, a roll in maybe one race in
three.** `beginners`: at most 2 swipes, **~1 hit of ~23-26 HP**.

| Knob | Default | |
|---|---|---|
| `Enabled` / `LevelFloor` / `BotRivalScale` | true / 0.2 / 0.4 | who fights, and how hard |
| `CalmRadius` | 80 | no block or shove into a tighter corner |
| `DefendRange` / `DefendMinClosing` / `DefendReaction` / `DefendMaxShift` / `DefendCommitSeconds` | 45 / 2 / 0.35 / 7 / 1.6 | |
| `AttackRange` / `AttackWidth` / `AttackPullOut` / `AttackClearance` / `AttackMaxShift` / `AttackCommitSeconds` | 60 / 9 / 22 / 7 / 10 / 2.2 | |
| `ShoveOverlap` / `ShoveMinGap` / `ShoveMaxGap` / `ShoveChance` / `ShoveSeconds` / `ShoveOvershoot` / `ShoveMinSpeed` | 6 / 3.5 / 9 / 0.35 / 0.45 / 2.5 / 45 | |
| `Slew` / `ShoveSlew` | 9 / 26 | studs/s the racecraft line moves |
| `StrikeMinAggression` / `StrikeBudget` / `StrikeChance` / `StrikeGrace` / `StrikeCooldown` / `StrikeHumanGap` | 0.3 / 5 / 0.6 / 10 / 9 / 14 | who strikes, how often, how rationed |
| `StrikeMinSpeed` / `StrikeOverlap` / `StrikeSideGap` / `StrikeOvershoot` / `StrikeSeconds` / `StrikeSlew` | 100 / 8 / 14 / 5 / 0.6 / 48 | the swipe |
| `StrikeRange` / `StrikeWidth` / `StrikeRamSeconds` / `RamAbilities` | 40 / 5 / 1.4 / NitroBoost | the ram |

**Corners are solved against the GRADIENT**, not against a flat road. `RoadPath.shapeAhead` returns
the bend and the average rise/run over the same window, and the pilot folds `Gravity * sin(theta)`
into the braking authority it assumes it has — the same term `GroundedStep` adds to the kart past
`RampRollbackMinAngle`. Underwater is what made this necessary: 25 degree descents that end in a 35
degree turn, where a flat-road answer put the whole field in the sea every lap. The solved target is
also **held** (`Mind.speedTarget`), because the bend window is measured from the node *ahead*: the
moment a bot noses into a corner the window has stepped past it and reads straight, which on a
75-stud-a-node map is full throttle at the apex. It may drop instantly and only climbs back at a rate.

**Speed limits** are deliberately not the pilot's job: `KartRegistry.plausibleTopSpeed` bounds a bot
exactly like a player, so a bot cannot outrun the lap tracker's teleport test.

### When a bot leaves the road anyway

Two recoveries sit behind the pilot, and neither is a teleport anybody watches.

**Off the road** (`onRoad` in `BotDriver`). A fall plane can only ask *how low*, and on a map whose
scenery sits just under the track it never fires: Underwater's seabed is 68 studs below the road at
the corners bots actually miss, and the plane is 150 down. Such a bot landed, stayed **grounded**, and
drove around down there for the rest of the race — while the grounded sampler quietly re-anchored its
own recovery to the seabed, so even the plane could not have saved it. The test is distance from the
node the bot is *tracking*: more than `OFF_ROAD_DROP` under it, or `OFF_ROAD_SLACK` out sideways, for
`OFF_ROAD_TICKS`. The grounded sample is gated on the same test, so the anchor can only ever be road.

**A knocked bot is never rescued.** Off-road, wedge and no-progress timers do not run while
`KartHealthConfig.recentlyKnocked` (within `KnockedGraceSeconds` 2.5 of `HitAt`, `RollEndsAt` or
`NoContactUntil`) or while an effect is live; the no-progress clock restarts instead. Only the fall
plane still recovers a hit bot, so a knock never ends in a teleport.

**Wedged on the same thing** (`WEDGE_GIVE_UP`). Reversing clears a wall, because a wall is something
you back along. It does not clear a **post**: the reverse backs the kart off it and the pilot's own
aim — still pointed at the racing line straight through it — drives it back on, and the bot has a
pillar for the rest of the race. Each unwedge within `WEDGE_MEMORY` of the last counts as the same
obstacle, the escape steer flips side every retry, and after three the bot is put back on the road.

The recovery itself follows the **chain** from the last on-road sample (`Bot.lastRoadIdx`), never a
nearest-node search — nearest is an XZ question and Underwater's legs run back over each other. Same
rule, and the same reason, as the player rescue's anchor (the anti-cheat notes gate 9).

## Staying level with the player (BotGovernor)

`Round/Catchup` cannot do this, and adding to it would be wrong. Catchup is **one-way on purpose** —
it helps whoever is behind and never drags a leader, because earning a lead should never make your
kart feel worse. That is right for humans and useless for keeping a race close: what a losing player
needs is for the car ahead to be *reachable*, and no amount of assist to them achieves that once the
gap is a straight. A bot has no feelings to protect, so it can be governed from both sides.

`LapTracker.onStandings` feeds `BotDriver.pace` the same leader-first list Catchup gets. Each bot's
gap to the **nearest rival human** (nearest ally human if the other side has none; was the best human, which held a bot beside a friend out front and 50-100 studs clear of the human racing it) becomes a `form` scalar, slewed so the band's result shows and the band
itself never does. **Bots ignore Catchup entirely while governed** (`BotDriver.writeBot` skips the
mirror) — two bands pulling opposite ways surge, the exact failure Catchup's own header warns about.
Instead a governed bot gets that same assist derived from *its own* form: `chaseBonus` / `chaseAccel`
(the profile's studs/s and accel fraction) scaled from 0 at form 1 to full at `maxForm`. Without it a
chase is empty — form only raises what the pilot **asks for**, and a bot already flat out has nothing
left to ask, so a player half a lap clear was chased by karts that could not physically close.

Form is not a speed cap. Below 1 a bot is **worse**, not just slower — `BotPilot.applyForm` spreads
it across pace, corner speed, line wander, reaction lag and mistake rate at once, so a bot that has
been eased off drives sloppily rather than merely slowly. A bot that only lost top speed would still
corner perfectly, and a car that brakes on the straight then nails the apex reads as scripted to
anyone watching. The governed tier is cached on the mind and rebuilt only when form moves — it is
read 60 times a second and changes a fraction of a unit per second.

Each bot aims at its own **target gap**, not at the player's bumper: `allyGap` for a bot on the
reference human's side, `enemyGap` for an opponent, plus per-bot jitter so the field doesn't ease off
in one visible block. In `default` teammates trail slightly and opponents sit level to slightly ahead,
so the player races IN the enemy side; at 0 / 0 the teammates the player drafted sat inside the ahead
deadzone all race and the opponents fell behind, leaving nobody to fight. A teammate also chases at
only `allyChaseScale` (0.5) of the form above 1 and its assist, so a dropped opponent closes firmly
and a dropped teammate only drifts back up.

**The band is asymmetric on purpose.** Easing off (`full`) is gradual — a bot that sheds pace the
instant it noses ahead reads as braking for you. Pressing back (`fullBehind`, roughly half as wide)
engages sooner, because a dropped bot has to be visibly chasing or the race is over for the player
watching it. `maxForm` is well above 1 for the same reason — but on its own that only means *never
lift*, which a bot already flat out was doing anyway. The speed to actually close comes from the
chase band above. Corner speed is deliberately **capped** at `FORM_CORNER_CEIL` while form is high: a
chasing bot that scaled its corner yaw rate too found the wall, and a recovering bot is slower than
one that just drove the corner.

Profiles live in `BotConfig.Profiles`, keyed by `MatchModes` id, falling back to `default`.

**The `default` band is tight on both sides — the field is meant to be level with you.** Difficulty in an ordinary match is
still chosen *before the lights* (below), but a leash on one side only is a field that vanishes over
the horizon the moment the player fluffs a corner. Ahead: a ~12 stud deadzone, then `minForm` `0.66`
by ~70 studs clear (`full` `0.018`) — spent across corner speed, line and mistakes rather than top
speed alone. Both were looser (`0.78` by ~117): a bot that got a clean start was still at most of its
pace while already out of sight, and kept extending — the 250-studs-ahead complaint. A chase is let go of fast: form above 1 falls at `BotConfig.ChaseReleaseSlew` `1.6`/s once the bot
is no longer behind (`BotGovernor.approach`), where the profile's `0.45` let a `Pressure` 1.8 chase run ~1.8 s
and carry the bot ~70 studs past the player (a `maxForm` 1.5 chase ~36); now ~0.5 s and ~20 (~10). Behind: `maxForm` `1.4` (was 1.5) and full chase by ~47 studs (`fullBehind` `0.012`), so a dropped bot starts closing
while it is still in the mirror. `full` used to be ~1750 studs, which is
the same as no ease-off at all; the chase deadzone used to be ~390 studs with full chase at ~780, by
which point the field was off the screen and the abilities had nobody to be used on — which is the
whole reason the band exists.

Two smaller numbers do as much for how *near* the field feels as the band does. `enemyGap` is
`0.002` (~8 studs up) and `allyGap` `-0.004` (~16 back), so the opponents are the karts beside you.
And `jitter` — each bot's own fixed scatter around its station — is `0.003` (~±12 studs). At `-0.011`
/ `0.012` opponents sat 43 studs back scattered 4 ahead to 90 behind: they only filled the mirror, and
players reported not feeling any competition.

`chaseBonus` is what decides whether pressing does anything, and it is sized against what a PLAYER
runs rather than against the bot. A bot never drifts, so its honest ceiling is base + sustain (166),
while a drifting player stacks the drift bonus on top of that and a boosting one goes far higher: at
`38` a full chase did not cover even the drift bonus, so a "chasing" bot still lost ground every lap.
It is `45` now (was `65`, and `90` before that) with `slew` `0.35`, and `Pressure.ChaseBonus` — the ceiling a
fast player lifts it to — is `60` (`Pressure.MaxForm` `1.6`): a chase closes over a straight instead of
rocketing past. Fair AI loses ground on its mistakes, not by being handed speed.

**The chase fades out for the finish.** Over the last `BotConfig.LateRaceFadeShare` (20%) of the race,
measured on the leader's laps against the karts' `LapGoal`, a governed bot's CHASE form (above 1) eases to
1 (so its chase bonus goes to 0 too). Easing off never fades: when it did, a bot that happened to be ahead
at the 80% mark drove its honest tier for the last lap and was the kart that "goes ahead". Player catch-up (`Round/Catchup`) fades on the same curve, so the
last stretch is decided by driving. A profile with `lateFade = false` (Beginners) and a live concession
keep their bands; a mode with no lap goal never fades.

**There is a hard ceiling on both**, and it is not a taste judgement: `KartRegistry.plausibleTopSpeed`
(~317 on the default kart, coin stack included) is what `LapTracker` measures a racer's progress
against, and it bounds a bot exactly as it bounds a player. Base + sustain + drift match + a fully
pressed chase is ~283 and inside it; much past that is a bot whose own laps stop counting.

**`castCooldownCap` is no longer tutorial-only.** `default` caps a bot's abilities at 16s (times its
tier's `castScale`, so ~11.5s for an `elite` and ~19 for a `rookie`). Live cooldowns are balanced for
a player who picks their moment; a bot on a 35s Magnetizer uses it twice a race, and a field you never
feel is not a field you are racing. The floor between any two of a bot's own casts still holds
underneath, so a rack is spent across a lap rather than dumped in one corner.

The tutorial's own profile is untouched: that mode has
a lesson to protect and the tight leash is the lesson.

### Reading the player mid-race (`BotConfig.Pressure`)

The tier roll happens before the lights and cannot be revisited, so a player who turns out to be much
better than their rating would otherwise walk away from that grid for the whole race. `BotDriver.pace`
therefore watches one thing per poll: how fast the best human is **pulling away from the best bot**
(`BotGovernor.readPressure`, on a 1.5s-smoothed gap because lap progress arrives quantised to the
road's node spacing). Sustained daylight for `RiseSeconds` raises a 0..1 pressure; anything else lets
it decay over `FallSeconds`.

Pressure feeds `BotGovernor.pressed`, which returns the mode's profile with a bigger chase folded in
(`maxForm`, `fullBehind`, `chaseBonus`, `chaseAccel`) — quantised to 20 steps and rebuilt only when
the step moves, the same way the concession band is. It only ever **lifts**: a mode already tuned
harder keeps its own numbers, and `minForm` / `full` / the target gaps are never touched, because a
field that gets harder while you are losing is the one thing this must not be. A conceding layer
(tutorial sudden death) still wins over it.

### Bots draft

A bot runs the same `Kart/Sim/Step/Slipstream` as a player. `BotDriver` hands its sim
`world.nearbyKarts` from `BotContact.nearby` (every peer within `DraftRange`, one reused entry per
peer, a human led by its pose age like contact is), so a bot tucked in behind you charges a tow and
slingshots past. BotPilot paces off `TopSpeed.live`, which includes `draftBonus`, so it does not
throttle against the old cap. Ghosts still leave a pocket, as on the client.

### Bots get slimed (`BotConfig.Slimed`)

Slime's real weapon is the splat over a player's screen; the Slip kind under it (vague wheel, weave, 0.85
cap) is mild on purpose. A pilot steers off the road path, not the screen, so on a bot the weave was
corrected the next tick and the cap sat above its pace: slimed bots visibly shrugged it off. While the
Slip window is live, `BotDriver.driveSlimed` blinds the pilot instead: steering is only re-read every
`ReactionSeconds` (corners late and wide) and it lifts to `SpeedShare` of its own top speed.

### Traps, projectiles and rockets hit bots too

A trap or projectile hit is victim-authoritative (`Traps.applyLocalAoE` / `watchLocal` react on the
local player's own kart), and a bot has no client. So each of those has a **server copy that only ever
lands on bots**, while humans keep their own client's hit — nobody is hit twice:

- `Runtime` `trap` / `projectile` / `sequence` prims carry a `bots` run (TarTrail, HomingSwarm). A step opts
  out with `bots = false` — SlimeThrow's projectile does, because its server slip step already covers bots.
- Hand-rolled traps call `Traps.watchBots` (OilSpill's ribbon, FartCloud, BananaPeel), placed with
  `Traps.poseBehind` because the server never moves a Body.
- `RocketLauncher.onServerActivated` flies the Rocket's missiles without a rig; `fireBotShot` does the
  gunner and tank shots from their services. A bot blasted by a Rocket takes `RocketDamage` directly
  (`KartDamage.hit`) instead of through `RocketHitRemote`.

The server's shot flies off its own pose copy, so it can land a few studs from where a client drew it.
TNTDrop is server-authoritative for everyone and needs none of this.

### Rivals fight back (`BotConfig.Rivalry`)

Casting used to take the first ready ability on a fixed cadence. Near a rival (`NearStuds`, a human
preferred over a bot by `BotTargetPenalty`) a bot now:
- raises a defence (`Defensive`: Shield, Jump, BalloonBoost) when the rival is within `ThreatStuds` behind;
- else aims an offensive (targeted) ability at them;
- waits `NearCastScale` of its usual floor between casts and `NearCooldownScale` of the cooldown.

`NearStuds` is `140` (was 90) and `BotTargetPenalty` `2.0` (was 1.4), so the human is who gets aimed at.
A lined-up strike ram fires first (pass 0), and a `RamAbilities` boost is held back from the "anything
usable" pass while a human rival is near and strikes on them are left. A bot whose form is at least
`ChaseCast.MinForm` 1.2 (behind its station) spends a `ChaseCast.Abilities` boost (NitroBoost) to close
(pass 2), and holds it otherwise; this one pass also runs on a `muteAbilities` layer, so the tutorial's
silent round 1 still sees bots boost back into the race without anything fired at the player. Both scale with the tier's `level`
from `MinAggression`, so a rookie stays tame. It never casts while
its own kart is `Ghosted`, never aims at a ghost or a kart hidden mid-wreck/roll (`NoContactUntil`),
and a profile with `rivalry = false` (the tutorial) keeps the old policy. `withholdAbilities` /
`muteAbilities` still win.

## Difficulty is the FIELD, not the band (BotSkill)

`BotGovernor` can only bend a kart that is already racing, and bending it is the thing a player can
see. Picking **who turns up** costs nothing to watch and lets every bot drive its own tier honestly
for the whole race.

Each profile carries `BotSkill` (0..1, `DataTemplate`, default `0.34`). It is low deliberately: this is
the rating a player's FIRST matchmade grid is drawn around, and a newcomer meeting `solid` reads as a
game that does not want them. After every race that isn't the tutorial, `BotSkill.record` blends in
where that player finished across the whole field, bots included — first of four is `1.0`, last is
`0.0` — at `Learn` `0.18`, so the field climbs over about seven races rather than three.

`Match.new` averages the rating over the humans in the match (`BotSkill.forField`) and hands it to
`BotDriver.setSkill` before a single persona is rolled. `BotConfig.rollTier` then multiplies each
tier's own weight by how close its `level` sits to that rating (`BotConfig.Skill.Spread`, with a
`Floor` so the field is never three copies of one tier). A beginner meets `rookie` and `casual`; the
top of the table (`ace` at `level` `0.86`, `elite` at `1.0`) is reachable rather than theoretical.
The tier is fixed at roll time and never revisited — a bot's skill is what it turned up with.

**A win streak is read twice.** Once as acceleration on the rating (`StreakFrom` `3` / `StreakLearn`
`0.12`, ceiling `LearnMax` `0.45`, and only ever on a result *above* the current rating, so a streak
never makes a loss cost more), and once as a direct lift on the grid being drawn right now
(`StreakBumpFrom` `3` / `StreakBump` `0.05`, capped at `StreakBumpMax` `0.15`). The second one is the
answer to a player stacking wins while the running average catches up several races later: it is never
stored, and it is gone the race the streak breaks. Both are casual-only — a ranked streak is already
paid in trophies, and the ladder picks that field. **Both start at the third win**, not the first: one
good race is not yet evidence, and reacting to it is what made the second race feel like a punishment.

**And some grids are just hot.** `SpikeChance` (`0.12`) of the time the field is drawn above what the
rating asks, by `SpikeBoost` (`0.10`–`0.22`). Only ever upward, rolled once for the grid rather than
per player, and skipped in ranked where the ladder is the promise. Kept low and narrow because a spiked
grid lands on a beginner as readily as on anyone, and early on it is indistinguishable from a bug.

It is an estimate of a player, never a rank: it is not shown anywhere and nothing else reads it.

## The AI votes on the map

A bot-filled match reserves its field **before the ballot** rather than at the grid:
`BotDriver.reserveGrid` rolls the personas early and holds them, and `addBot` takes from that queue
in spawn order — so the names and faces on the vote tiles are the racers that turn up. Each casts
once, on its own 1.5–6s delay (`VoteSession.addBots`), and counts in the tally like anybody else. A
ballot can only be **hurried** once the bots are in, or it would close before the thing it is showing
had happened.

They count, but they never WIN a tie. `VoteSession.close` drops every tied map that only bots voted
for before rolling among what is left, so a player alone against a grid of AI gets their own pick on
a 1-1. The AI votes to make a solo ballot read as a lobby, not to outvote the person who is there;
outright (2-1 against one human) it still carries, the same as any other racer.

The reservation waits up to four seconds for `BotIdentity` to have real accounts in the pool
(`BotDriver.awaitIdentities`) — off the ballot thread, so the only cost of a cold pool is that the
AI votes a little later. Personas held for a match that is called off during the vote are released
in `clearLayer`, or the accounts stay out of the pool.

## A new player never waits for a queue

`MatchmakingConfig.OnboardingMatches` (2) is a window counted per profile as `MatchmadeRaces`, spent
only by the Play-menu queue — the tutorial and the pads don't touch it. Inside it, a group's bot-fill
deadline is `OnboardingBotFillSeconds` (6) instead of the usual `BotFillSeconds` (90), on its own `onboard` queue, so the match
forms the instant they press Play, and `OnboardingRunsHere = true` keeps it on an arena in THIS
server rather than teleporting a newcomer out and back for each of their first races. The field is drawn around their rating, so it is a race
and not a demo.

It applies only when **every** member of a queuing party is inside the window: a newcomer who pressed
Play with a friend already has the human this exists to replace. The wait is per GROUP
(`Group.fillAfter`), so an instant group and a minute-long group can sit in the same queue without
either one dragging the other's clock.

**The onboarding window is the Play-menu queue only** — a pad race neither spends it nor gets the
instant start. The pads do fill with bots, on their own switch: `PadBotFillSeconds` (15, per-mode in
`PadWaitSeconds`) means one occupied pad starts the countdown and the empty seats become AI racers
when it fires. Two numbers rather than one so the waits can differ; set the pad one to 0 and a station
goes back to needing two occupied pads and launching human-only.

## The Beginners mode (tutorial)

`beginners` is a 2v2 whose AI is on the tightest leash in the game: a pinned roster, a 0.01-lap
deadzone, and a floor of `minForm = 0.62`, so a first-time player can always see someone ahead of
them. That floor was 0.40 — 55 studs/s off a 138 base, which does not read as a beatable field, it
reads as a broken one. The player still wins on the gap targets and the overtime concession below;
neither needs the floor dragged down to a crawl.

**It is meant to look like three ordinary players, not a script** (2026-09-26). The opponents are
`solid` and `casual`, not the `elite`/`ace` the roster used to pin — the top tiers drive a rail-tight
line with almost no mistakes, which a first-timer reads as a bot or as unbeatable. A dropped bot closes
gently (`maxForm 1.3`, `chaseBonus 30`, partner at `allyChaseScale 0.5`): at 1.6/45 an opponent the
player had just passed came flying back by. And `pressure = false` opts the mode out of
`BotConfig.Pressure`, because a first-timer pulling away is the result the tutorial wants, not a rating
to correct. The race is still scripted as a win (`TutorialConfig.RoundResults`).

### Sudden death is conceded (tutorial only)

*What sends a match to overtime at all* is `Match.overtimeContenders`, and it is per-mode. **FFA:**
the racers sharing the top lap count. **Teams (2v2, 3v3, the tutorial):** the *sides* level on total
lap credit — the same number `scoredWinnerTeam` picks the winner by. Reading it as "two racers share
the top lap count" in a team mode sent almost every 2v2 and 3v3 to sudden death, because 10+10+9
against 10+8+7 still has a racer from each side on lap 10; it also called two *teammates* on the same
lap a tie, so a team that had already won raced sudden death against itself. In a team overtime
**every** racer on a level side is a contender: the next lap any of them completes is the credit that
breaks it, and their whole side takes the match.

A grid that completed **no laps** is not a tie either. It used to be one — every racer sat on lap 0,
which read as level — so a race nobody drove bought an overtime window and still ended with no winner
(`scoredWinnerTeam` pays nothing on zero credit). Sudden death breaks a tie between racers who earned
one; it is not a retry for a race that never happened.

A first-timer who reaches overtime has raced the whole 90 seconds level with the field. Losing that
lap — worse, losing it to their own partner, which the normal `allyGap` actively arranges by holding
the partner *ahead* — teaches them nothing. So sudden death is conceded, in **two stages that look
nothing alike**, via `BotConfig.Profile.overtime` → `BotDriver.concede(layer, progress)`, driven from
`Match`'s sudden-death loop.

**Stage 1, `hold`, at the banner.** Nothing here slows anyone down; it stops them *gaining*.
`allyGap 0.005 → 0` (the partner keeps station instead of driving away) and `maxForm 1.6 → 1.0` (no
bot chases). A car that merely stops pulling ahead is a change with nothing to see.

**Stage 2, `concede`, blended in over `startAt 0.45 → fullAt 0.8` of the window.** This is the half
that *is* visible — actually shedding pace — so it happens where a car losing time is the most
ordinary sight in racing: the last drag to the flag. `allyGap → -0.05`, `enemyGap → -0.06`,
`full → 0.12`, `minForm → 0.6`, `slew → 0.3`.

Measured on a 30s window, partner level with the player:

| t | stage | partner | opponent |
|---|---|---|---|
| 0–13.5s | `hold` | 138 studs/s | 134 studs/s |
| 18s | ramping | 126 studs/s | 115 studs/s |
| 24–30s | full | 118 studs/s | 113 studs/s |

Net across the window: the partner finishes **242 studs behind** the player. Untouched it finishes
**835 studs ahead**.

Two things here are load-bearing and easy to get wrong:

- **Stage 1 is not optional.** Ramping alone was tried and measured: the partner spends the first
  half of the window at form 1.20 driving away (a positive `allyGap` is an instruction to get ahead)
  and finishes **182 studs up** despite the late concession. You cannot ease off enough at the end to
  pay back a lead the band itself asked for at the start.
- **`full` decides whether this is watchable.** It is the gap error at which the ease-off is at full
  strength. Left at the mode's own `0.05` while the target moves to `-0.05`, a bot merely *level*
  with the player is already saturated — so every bot drops to the floor, at the same instant, in
  front of a player driving past them. That shipped once and read exactly as it sounds:

| partner is… | `full 0.05`, floor `0.25` | `full 0.12`, floor `0.60` |
|---|---|---|
| 200 studs ahead | 35 studs/s | 92 studs/s |
| 100 studs ahead | 35 studs/s | 105 studs/s |
| level | 35 studs/s | 118 studs/s |
| 60 studs behind | 73 studs/s | 125 studs/s |

The left column is a flat crawl at every distance — a wreck, not a car — and identical for all three
bots at once. The right is a gradient, so three bots at three slightly different gaps give up three
different amounts at three different times, which is what the per-bot `jitter` was always meant to
buy and could not while everything saturated.

It moves targets only: the player still has to drive the lap, and a spin on it still loses it.
**This is not a result override** — no bot is prevented from crossing the line, and if the player is
beaten anyway the normal ranking stands.

Every other mode's profile has no `overtime` band, so `concede` is a no-op there. Sudden death
against humans is never touched. The band is also skipped when no human is among the tied leaders —
an all-bot overtime has nobody to concede to.

Two things this mode still needs that are not code here:

- An authored tile — the Play menu finds `BeginnersButton` in `StarterGui.ModalUI.GamemodeHolder`;
  without it the mode is config-only and never shows.
- The teaching layer itself (prompts, objectives, "hold drift here"). The mode and its pacing exist;
  what to *say* to a new player does not.

## Why a bot used to look jerkier than a player

A bot is server-simulated, so nobody owns it locally: every screen draws it from the pose stream, the
same machinery that draws remote players (buffer → interpolate → predict). That machinery is only as
good as the **timestamp** on each pose, and the bot's used to be wrong.

The sim is fixed-step. After a frame's substeps, `accumulator` seconds of real time are still
unsimulated, so the state written that frame describes `now - accumulator`, not `now` — up to one sim
step, 16.7 ms, roughly **4 studs at racing pace**. Stamping it "now" put a sawtooth on the kart's
timeline that beat against the server's frame rate. Every consumer is built on that stamp:
interpolation segment length, the derived yaw rate, and the self-measured prediction error that
decides how far a kart may be predicted — so the wrong stamp did not merely jitter the kart, it also
convinced each viewer its own prediction was bad, which cut the prediction and made the bot sit
*further* behind. Jerky and late, one cause.

Both stamps are honest now (`BotDriver.writeBot` for bots, `OwnKartView` for the driver's own stream),
so consecutive poses land an exact multiple of the sim step apart — a uniform timeline, which is the
smoothest input an interpolator can get. **If you touch either sender, stamp the instant the pose
describes, never the instant you sent it.**

The other half was a second rate limiter: bots throttled their enqueues to a per-mode `poseHz` on top
of the batcher's flush. Two constant rates in series beat — whichever pose was pending when the flush
came round was sometimes one frame old, sometimes two. Bots now enqueue every stepped frame and the
flush (latest-wins) sets the wire rate, so every batch carries the newest pose that exists, for the
same bandwidth. `poseHz` is gone; `Kart_PoseHz` (the batcher's own flush rate) is the real knob and it
moves every kart together. One catch this creates: `collided` is an EVENT, and a pose carrying one can
be overwritten before it flushes — so it is ORed forward while `PoseBatcher.isPending` says the last
pose is still queued.

Interpolation itself is NOT the enemy and can't be skipped: a bot's pose still crosses a network, so
some buffer is always needed. It is measured (`JITTER_*`) rather than fixed, and it shrinks on its own
once the stream it measures is regular.

## What a bot costs the server

`/botperf` is the number, and everything below is a guess without it. It reports ms/frame the whole
loop spends, split racers vs parked dummies; `/botperf reset` restarts the window (do it once the
grid is racing — otherwise the peak is the spawn).

A bot is expensive for one reason: it runs the **same authoritative kart sim a player's client runs**,
raycasts and all, at `FixedDt`. What has been taken off that per-tick path so far:

- **Nothing runs twice for one answer.** The workspace debug/rollback gates (`Kart_ReplicateAttrs`,
  `Kart_PoseBroadcast`, …) are read once per Heartbeat into `gates`, not once per bot; the racer
  count rides the same pass that prunes dead bots; the pose stamp reads the server clock once.
- **No per-tick garbage.** The pilot's input table and its governed-tier copy are allocated once per
  bot and reused — at 60Hz across a grid those were thousands of short-lived tables a second.
- **No writes that change nothing.** `Drifting` / `OnGround` / `BoostActive` are compared in Lua and
  only written when they actually move.
- **Rested dummies cost nothing.** A settled training dummy skips its step (`REST_AFTER_TICKS`) and
  now its write as well — it has no new pose to publish.
- **`MAX_TICKS_PER_FRAME` is 2, half the client's.** A hitching server catching up 4 full steps per
  bot multiplies the hitch by its own cause. A bot loses a few studs after a spike; nobody loses input.

The next lever, unmeasured and NOT done: the sim reads ~30 `workspace:GetAttribute` debug flags per
tick (`Kart_SimSusp`, `Kart_WallV2`, `Kart_DriftFlip`, the SurfaceFollow overrides…). Harmless on a
client driving one kart, ×N×60 on the server. Caching them behind `AttributeChanged` would be one
shared change touching player-facing sim code, so measure with `/botperf` first.

## Collision

**`BotConfig.BotContact` is `"bots"`.**

There are two halves to a bump, and they are resolved by different machines. *You* being pushed by a
bot is your own client's job (`RemoteContactProvider`) and is **always on** — a player feels every
hit whatever this setting says. The *bot* being pushed is the server's job, and that is the half this
switch controls:

| value | effect |
| --- | --- |
| `"off"` | Bots are pushed by nobody. They still shove you; you drive through them. Cheapest — the whole per-tick capture is skipped. |
| `"players"` | Bots are pushed by humans but never by each other. No AI pile-ups on lap one. |
| `"bots"` | **Current.** Bots are pushed by each other, never by a player. |
| `"all"` | Everything pushes everything (what `BotContact` was written for). |

Why not the player half: those two sides resolve against **different instants** — yours against a bot
your client is already predicting forward, the bot's against your last uploaded pose.
`BotContact.livePosition` narrows that by carrying a human peer forward by the age of their pose, but
the result still read worse than no bot-side contact at all.

Why the bot half is on: two bots are simulated by the same server on the same tick, so none of that
applies to them. Lanes and avoidance keep the field apart before it ever comes to a shove; this is
the backstop for when they touch anyway.

The peer list itself is built **unfiltered** whatever the mode says, because the pilot's avoidance
reads the same list. `BotContact.capture` is what drops the peers this mode will not let push.

Everything below still applies whenever it is not `"off"`.

A bot is bumped, rammed and separated exactly like a player — but only because `BotContact` exists.
The bot's server `world` shipped with no `getKartContact`, so `KartContact` never ran for it: bots
were pushed by nobody and drove through players and each other. Each side of a bump still resolves
independently (your client resolves yours, the bot's server sim resolves its own), which is the same
arrangement two players have.

It cannot mirror the client's provider, because **the server does not move a kart's Body** — a
physical overlap query here finds probes frozen at their spawn pose. Instead the neighbour list comes
from the authoritative `inst.state` every kart publishes to `KartRegistry`, and `preTickContacts` is
handed to `KartContact` directly so it never runs a spatial query. Peer *membership* is rebuilt once
per Heartbeat; positions are read live through it every substep.

Abilities already worked both ways and are untouched: `Karts.opponents` scans kart Models, so a bot
is a legal target, and `BotDriver.stepBot` pumps `Effects.apply` so a bot reacts to what lands on it.

Maps with no `RoadNodes` fall back to road-sensing (feelers probing for drivable ground). It keeps a
kart on the track and nothing more — no corner solve, no drifting. **A map without a road path gets
visibly worse bots**; that is the fix, not a pilot change.

## Teams, scoring, and playing 2v2 against them

Three ways in, all producing the same thing — you on team 1, bots in every other seat:

- **Queue timeout.** `MatchmakingConfig.BotFillSeconds`, **currently 90s** (early launch held to `EarlyLaunchAfterSeconds` 30 + the global lead). Nonzero and both
  queues honour it: the Play-menu queue (`MatchmakingService`) starts everyone still waiting once the
  longest wait passes it, and a pad station (`LobbyQueueService`) fills its empty seats when its wait
  timer fires — including for a lone player. At 0 no queue ever launches against bots: the Play-menu
  queue waits for humans, and a pad station's timer doesn't start until **two pads are occupied**, so
  a player alone on a station sees no countdown at all.
- **`/matchmaking 2v2`** (also `1v1`, `3v3`, `2v2v2`, `ffa6`, …) — the debug entry, immediate.
- Anything else that hands `bots` + `botTeamIds` to `MatchLaunch`.

The bot seats are worked out per SIDE, not as a lump — the tag is the team index — so the fill lands as
a team rather than as loose bots.

**The AI never outnumbers the humans.** `MatchmakingConfig.MaxBotsPerHuman` (1) caps the fill at one bot
per player, and `BotFill.shape` shrinks the format to the biggest field that cap allows instead of
seating the mode's full grid: one player who queued 5v5 races a **1v1**, three race a 3v3, two who
queued 1v1v1 keep all three sides with one bot between them, and one player on a 2v2 pad station races a
1v1. It shrinks `teamSize` first and drops a SIDE only when the seat count leaves no choice, and it
never splits a party across teams. The mode id, its payouts and its race clock are unchanged — the
player queued for that mode and it is still that mode, on a smaller grid. Raise the number (or
`math.huge`) to go back to filling every empty seat. The **tutorial is exempt**: its one-human-three-bots
grid is built by `TutorialConfig.BotTeamIds` and never goes through a queue.

A bot-filled match always runs **in-lobby** whatever channel
was picked — bots are simulated by the server running the match, and a reserved match server neither
receives them in its teleport data nor still has a round loop to race them in.

The format maps to a `MatchModes` row where one exists, so the race clock and payouts are that mode's.

For a bot side to actually *score*, three things have to hold, and all three are wired:

1. `Match.new` reads `botTeamIds` up front and reserves each side's roster + start size. This must
   happen before the grid spawns: `teamTagFor` runs during player assignment, and the FFA test is
   measured over the full sides — a 2v2 arriving as one human team plus a bot side would otherwise
   read as FFA and lose the team colours, ally plates and team board.
2. Straight after `spawnOnPads`, `BotDriver.roster(id)` hands back the owner ids, which join
   `teamOf` / `teamRoster`. Everything that scores a team is keyed by userId from there.
3. `LapTracker` takes the bots alongside the humans, so they earn laps, lap credit, standings and
   result rows. **Without this a bot side scores nothing and a 2v2 against AI is decided before it
   starts** — which is exactly what it used to do.

Bots also cast at the right people: a targeted ability is fired with an explicit `forcedVictimId` on
the nearest kart *not on the bot's team*, because an ability's own nearest-target pick is as likely to
hit its partner.

Bots are paid nothing (the payout loop skips anything without a Player) but still get result rows —
name, handle, kart, team, place — so the win screen shows the real field.
