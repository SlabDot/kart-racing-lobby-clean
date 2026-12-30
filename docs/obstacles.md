# Map obstacles and hard variants

A **hard variant** is the same map with its hazards left in. One library folder, two ballot
entries — `Desert` and `Desert Hard` both clone `ServerStorage.Maps.Desert`, and the normal one
deletes the map's `Obstacles` folder as it loads.

## The rule

Everything hard-only lives under `<Map>/Obstacles`. That is the whole variant contract: one
folder, deleted whole for the normal map. A new hazard needs no code and no config row — put it
in that folder.

`MapConfig`:

```lua
Desert     = { DisplayName = "Desert" },
DesertHard = { Folder = "Desert", DisplayName = "Desert Hard", Obstacles = true },
```

`Folder` is the library folder to clone (defaults to the entry's own key), `Obstacles` decides
whether the folder survives. `MapInstance.applyVariant` does the deletion, and it runs **before**
the knock-prop stash — the hard set carries tagged props of its own, and stashing first would hand
a normal race barrels it deleted a line later.

Hard is a separate map name, so it takes its own shared arena. Nothing needs a per-kart gate.

## What Desert's Obstacles folder holds

| Folder | Tag | Behaviour |
| --- | --- | --- |
| `Ramps` | `Ramp` | Launches, boosts, floats the arc |
| `Stones`, `Random` | `Boulder` | Stops a kart dead |
| `Explosive Barrels` | `ExplosiveBarrel` | Fuse, blast, respawn (see InteractiblePropService) |
| `Interactible Boxes` | `PropBox` etc. | Knock-props |
| `Warning Signs` | `PropSign` | Knocks over, and costs the kart speed |
| `Barriers` | — | Geometry |

## Ramps

Launching is **geometric and always was**: any surface past `MinRampAngle` (20°) throws the kart,
with the pop scaling off `tan(slope) × speed`. The `Ramp` tag does not create that — it pays for
three extras, stamped on the part by `ObstacleService` and defaulted in `ObstacleConfig`:

- `RampBoostPower` / `RampBoostDuration` — the speed, paid once on ENTRY, so the ramp drives the kart
  up its own face: a bigger launch off the lip, and the tail of it still running on landing.
  Deliberately not the pads' `BoostPower` attribute: that channel is ranked-gated, so a ramp paid
  nothing in training, and it re-fires whenever a kart re-touches the same surface, so bouncing up a
  ramp paid three times. Takes the MAX against a boost already running rather than summing.
- `RampLaunchScale` — multiplies the climb rate the kart leaves the lip with. Height.
- `RampHangScale` — gravity multiplier for the whole arc (`jumpArc`). Below 1 is hang time; arc
  height is ~1/this.

Those last two MULTIPLY into the same arc: `apex = (climb x launch)^2 / (2 x gravity x hang)`. Do the
arithmetic before raising either, and do it for DISTANCE too:

**Airtime is distance.** A kart crosses the lip at ~190 studs/s, so every extra tenth of a second
aloft is another 19 studs of track. Measured on Desert's 23 degree ramp, which drops 15 studs from
lip to landing:

| launch / hang | apex | airtime | travel |
| --- | --- | --- | --- |
| **1.0 / 1.25 (shipped)** | **15 studs** | **0.78s** | **~150 studs** |
| 1.0 / 1.0 (pure physics) | 16 | 0.89s | ~160 studs |
| 1.1 / 1.0 | 23 | 1.02s | ~197 studs |
| 1.15 / 0.85 | 25 | 1.31s | ~254 studs -- reads as flying |
| 1.35 / 0.55 | 55 | 2.9s | far past anything the camera frames |

Height is the cheap half -- it costs distance only as its square root. Float is the expensive half,
which is why `RampHangScale` sits ABOVE 1: the knob works both ways, and a ramp jump at race pace is
long before anyone asks it to be.
For a bigger jump that is not a longer one, build the ramp STEEPER: that trades forward speed for
climb at the lip rather than buying airtime outright.

A ramp launch opens the same tight `cameraFollowAirUntil` window every ability launch opens: the
loose air tau is 6x the grounded one and lags a climbing kart, which reads as the camera sinking at
the lip. It does NOT exempt itself from the asymmetric `FallGravityScale` -- that weighting is what
stops an arc sailing over a downhill, and switching it off for ramps doubled the airtime, which is
to say it doubled the distance.

The numbers are read off a LATCHED ramp, not off `lastGroundInstance`: the final grounded tick of a
jump often lands on the road past the lip, and reading the lip directly meant a ramp fired only
sometimes. `GroundedStep` records the ramp while the wheels are on it and the launch accepts it for
6 ticks after.

All four are authored-wins, so one ramp can be dialled in by hand in Studio and keep its number.

### The launch does not trust the wheels

`ObstacleService` measures the deck at load and stamps `RampSlopeTan`, and the launch derives its
climb rate from THAT (`speed x tan`), taking whichever is larger of it and the sampled rate. The
sampled rate collapses exactly when it matters: crossing the lip, or riding up with two wheels on
the ramp and two on the road, the blended normal flattens and the kart drives off the end instead of
leaving it. A ramp promises a launch, so it pays one whether one wheel is on it or four.

For the same reason, a TAGGED ramp is a ramp AT ANY ANGLE: `MinRampAngle` is what UNTAGGED terrain
has to clear to count as one, and a tagged deck never consults it. Authored ramps differ, and the
measured slope is not the ramp's own anyway. The ramp is likewise latched off the PART under the
kart rather than off that slope -- a slope-gated latch never fired on a partial contact, so those
runs got no boost either. The test is memoised per part, so it costs a table lookup per grounded tick.

Slope is measured at load, not baked into the map: a baked number goes stale the moment the ramp is
reshaped, and it fails silently. Set the attribute by hand only to override one deliberately.The service also forces `Material = "Road"` — a ramp built out of sand would hand back 0.65 speed
at the exact moment it is meant to hand out a boost.

A ramp must also be FLUSH with the ground it rises from. Past the sim's 3-stud step-climb band its
leading edge classifies as a wall, and the kart crashes into a ramp that renders perfectly and never
fires -- Desert had one floating 3.6 studs. `ObstacleService` warns once per ramp with the measured
step and the path, the same way BoostPadService warns about a buried pad.
Ramp geometry must stay between 20° (below it, no launch) and 75° (above it, the face classifies
as a wall and the kart crashes into the ramp). Desert's nine sit at 23–26°.

## Boulders

A boulder is not a barrier. `ObstacleService` stamps each part:

- `SurfaceKind = "Wall"` — a rock is a wall at every angle. Left to the normal, its lower faces
  classify as drivable and a kart rides UP the thing it is meant to crash into. Only safe because
  a boulder part is single-purpose and has no drivable face to lose.
- `CrashKeepSpeed` / `CrashStunTicks` — read by `WallBounce` off the part that was hit. A square-on
  hit keeps none of the entry speed and stuns about twice as long as a wall.

Glancing blows still take the ordinary scrape path, so clipping an edge costs speed rather than the
race.

A square-on boulder hit also costs HP: `KartHealthService.checkCrash` reads `SurfaceKind = "Wall"` through
`WallClassify.isWall`, so every face of a rock counts (see kart-health.md, wall crashes).

## Bots and the rocks

Every bot solves the SAME racing line, so on a hard map the whole field aimed at the same boulder:
crash, reverse, aim at it again, and after three tries `BotDriver` set it back on the road. The
lane/avoidance system could not help — it only knows about karts.

`BotHazards` indexes the `Boulder` tag ONCE per match layer into the units the pilot drives in
(studs off the road centre, bucketed by node index), scoped to that layer's road path by distance,
which is also what keeps one shared arena's rocks out of another's index. The pilot then shifts its
line to whichever side of the nearest blocking rock is the shorter move — one rock at a time, since
summing a pair that flanks a gap cancels and aims straight between them at whatever is in it.

Tuning is `BotConfig.Hazards`. `Clearance` is the margin on top of the rock's own radius, `Max` how
far off centre a dodge may leave the bot (wider than `Lanes.Max`: a rock parked on the line is worth
leaving the lane for, never worth leaving the road), `Slew` how fast the line may move.

The reactive half is `Shy`: after backing off something it wedged on, a bot holds a few studs of
line away from it for a couple of seconds. Reversing clears a wall because a wall is something you
back along — it does not clear a rock, because the aim that put the bot there is the aim it drives
away on.

## Signs

A sign is a knock-prop (`InteractiblePropService`), so a kart drives THROUGH it and sends it flying
like a cone; `checkTilt` stands it back up once it has been knocked over and left alone.

It is also the only prop kind that costs the kart anything. A prop lives in the kart-passthrough
collision group, so the sim never sees a wall there and the cost cannot come from the wall response
the way a boulder's does. Instead the kind carries `drag = { factor, seconds }` and the service
applies `Effects.slow` on contact: 0.45 for 2.4s, held under half top speed for well over two
seconds. That is a place lost, not a scratch -- and still not the dead stop a boulder is.

It sounds like two things at once, which is what a cost needs. The prop's own clip is the barrel's
metal (`Barrel Hit`), and on the DRIVER's own kick a second layer plays over it: `Car Bump`, the
same thud CollisionFX uses for a wall. The crash layer rides the kick only -- sweeping a sign out of
the way with the drift field is not a collision -- and each layer has its own gap, so the pair fires
once per hit rather than twice.

Weight is the other half of that, and it is NOT the `physics` density: the client kick writes
`AssemblyLinearVelocity` outright, so mass never enters the impact. How heavy a prop reads is how
far it travels, which is the kick PROFILE (`BounceBallController`) -- a sign takes about half the
kart's speed with it and drops, where a barrel takes 1.2x and rolls away. The density still matters
once it is moving, for how it settles and what it does to other props.

That contact test is the barrel's, swept along the kart's travel between samples -- at 10Hz a kart
covers over 10 studs, so testing where it happened to be at sample time misses signs it drove
straight through. The scan is gated on there being a prop that needs it (`explosiveCount +
dragCount`), so a map with neither pays nothing.

Any kind can take a `drag`: it is a property of the prop, not of signs.

## Gotchas

- A hazard outside `Obstacles` is in BOTH maps. Desert's `Interactible` folder (cones, boxes,
  pallets, wheels) is deliberately outside it: harmless scatter belongs in the normal map too.
- Tag the PART for a ramp, the part or the model for a boulder, the MODEL for a sign.
- A knock-prop is authored ANCHORED. The service unanchors it, welds it into one assembly and gives
  it its physics; leaving it unanchored in Studio just means it settles before the service sees it.

## Boost pads are the exception

Pads live OUTSIDE `Obstacles`, in both variants, and their per-kart gate
(`BoostPadConfig.activeForLayer`) pays them in **ranked matches OR any map running its obstacle
set**. Deleting them with the hard set instead would take them away from ranked races on the
normal map, which is the one case they were built for. An unpaid pad is painted hidden by
BoostPadController, so a casual normal race never sees one.

The verdict reads the scene's `Map` and `Mode` attributes, both written by `Match.phase`. `Map` is
written FIRST: the controller repaints off the `Mode` change, and needs `Map` already there when
that signal lands.

## The OZN invasion

Ships patrol the lap and hunt whoever comes near them. **OFF by default** -- `/ozn` arms it on this
server (`OznConfig.Attr` on Workspace), and even armed it only opens on a map carrying its obstacle
set (`/ozn anymap` lifts that for a session). `Match` opens a session at the flag and closes it when
the racing ends; arming also opens one on whatever is already running.

**It shows no text.** No banner, no `LOCKED ON`, no `ABDUCTED`: the ship colours (blue / purple / red)
and the road rings are the whole telegraph. A bomb hits every kart inside `BlastRadius` (32),
costing `Damage` HP at the centre falling to `DamageEdge` at the rim (30 to 12, under `RollDamage`, so it
never rolls) and a small `Effects.shove` away from the blast -- no fling, tumble or
stun. A kart the raid just caught gets `HitGrace` seconds before it can be bombed again.

**Bombing is the RAID's clock, never a ship's.** Bombs fall on their own interval whatever the fleet is
doing; a lock only decides WHO is bombed first, never whether anyone is. Hanging every bomb off a lock
means one fault anywhere in the hunt -- a ship on a stale arena, an aggro ring nobody enters, a
cooldown that never clears -- is a raid that drops nothing at all, and that shipped twice.

**Ask KartRegistry where a kart is, never the model.** The server does not move the Body -- the
registry's own header says so -- so `model:GetPivot()` on the server returns where a kart was BUILT.
The raid measured every distance off that: it read the karts 178,000 studs from their own road, locked
nobody, and refused to open on a perfectly good arena. Anything server-side asking "where is this
kart" wants `KartRegistry.positionByModel`.

**The road must be under the karts.** `start` refuses a path whose nearest node is over 2500 studs
from the karts, and `openLive` picks the arena whose road actually runs under them rather than the
first clone claiming the layer. Arena slots sit tens of thousands of studs apart, and a recycled layer
id on a clone still being torn down flew an entire raid 178,000 studs from the race: ships in the sky,
nothing near anybody, nothing ever locked.

**The loop is: get near one, wear it.** A ship on patrol flies the racing line at `PatrolSpeed`,
well under a racing kart. A kart inside `AggroRadius` gets LOCKED -- that ship turns, chases at
`ChaseSpeed` (under a boosted kart, near a cruising one) and is then the only thing bombing you.
Two ways out, and both are yours to earn: hold `EscapeRadius` for `EscapeSeconds` and it gives up,
or take one on the chin -- a bomb that catches its own target satisfies the ship and it lets go.
Either way it will not re-take you for `LockCooldown`. One ship, one kart: a pack all locked by the
same ship is one bombing run pretending to be four.

**Three colours, and they are the whole language.** Every ship holds a pool of light on the road
under it: BLUE it has nobody, PURPLE it has someone, RED it has YOU. A bomb's ring speaks the same
way -- purple while it falls, red the moment it commits, with a second inner ring when the bomb is
yours.

**The fleet is SERVER-OWNED**, unlike everything else the raid draws. Where a ship is decides who it
locks and who it bombs, so it cannot be a per-client flourish: positions go out a few times a second
(`ShipSendHz`) and the clients smooth between them (`ShipLerpTau`). The ship that dropped a bomb is
named on the bomb's own row, so the beam comes out of the one that actually did.

**It picks people up.** A ship that has locked you and is genuinely overhead (`GrabRange`) holds its
beam on the kart for `GrabWindUp`, lifts it with `Effects.levitate` (the UFO ability's own tractor
lift, so the kart behaves exactly as it does when a player casts it), carries it, and lets go. The
fall is most of what it costs. It is rare on purpose: a per-ship cooldown and a longer per-victim one,
because a showpiece that happens every ten seconds is a mechanic people learn to hate, and being
picked up repeatedly is not driving.

**The marker is a clock.** The ring closes on the impact point until `CommitAt`, then snaps red and
stops shrinking: before it, "something is coming"; after it, "move".

**Small and often, in front.** `BlastRadius` is 20 against the explosive barrel's 34 -- a raid is many
little bombs, not one big one, and a 34-stud circle on a 60-stud road is a hit you were never offered
a way out of. Aim is the road the target covers *while it falls*, biased a shade long, scattered
around the line that kart is actually on (clamped by `MaxLateral`, or a flung kart drags the aim off
the map). Roughly a third are a salvo: three bombs walking down the road.

**A ROAD NODE IS ON THE ROAD; the ray is only an accuracy pass.** The impact ray is cast wide (250
up, 900 down) because nodes are authored wherever the map's author put them, and a miss falls back to
the node's own height rather than cancelling the bomb. Cancelling is what once turned a whole race
into `no ground under the aim` with solid road under every one of them.

**Bots flinch.** `BotDriver.scatter` holds a line away from a committed bomb for about a second
(`BotPilot.shy`, the unwedge's own channel). Deliberately a flinch, not a solve: the pilot cannot see
a bomb, and without it a raid is eight AI karts driving into every ring on the road.

**Diagnosing one that does nothing.** Every refusal in `start` names its gate; the first bomb logs
itself *with the viewer count* (a bomb committed to nobody looks, from the server, exactly like a
bomb the clients ignored); `/ozn debug` walks the path one short line at a time (the console wraps
past ~42 characters); `/ozn now` locks the nearest ship onto you and bombs immediately.

Assets are borrowed, not new: the crate, explosion and boom are `TNTDrop`'s, the ship hull and hover
loop are the `UFO` ability's, and a procedural disc stands in when the asset is missing. Per frame
the whole raid is ONE `BulkMoveTo` (rigs are captured once as parts + offsets, never `PivotTo`d),
lights are capped to the nearest few, crates past `CrateRange` are not built, perf mode drops the
trail, fuse, flash and scorch, and both loops park when nothing is raiding.

## The Rift Storm

The raid's opposite number, and the second event on the same switch shape (`/rift`, `/rift anymap`,
`/rift now`, OFF by default, hard maps only). Wells tear open on the road ahead of the field and drag
whatever drives near them off its line -- `Effects.singularity`, the ability system's own vortex.

The OZN aims at you from the sky and is dodged sideways at speed; a well sits on the road and is
dodged by giving up a line early. **The mouth is the clock**: it widens over `OpenSeconds` with no
grip on anything (that window is the whole fairness of it), holds while it pulls, then closes. The
pull is re-stamped per tick and lasts a fraction of a second, so driving out of one ENDS it rather
than serving a sentence, and a well never opens within `ClearOfKarts` of anybody.

Teal, because purple is the OZN's and red means "it lands now". Same contract as the raid: wells are
the server's, three numbers on the wire, and the clients build the look.

## The running order

A hard race's events are a RUNNING ORDER, not a pile: `RaceEventDirector` walks `RaceEventConfig.Plan`
-- 30s of clean racing, a raid for 2 to 3 minutes, a quiet minute, the rocks for one, quiet again,
another raid, and then the finish belongs to the racing.

**One act at a time**, and each act stops the other event before it starts rather than trusting that
nothing else is running. Two events at once is not twice the event, it is neither of them: the saucers
are read by looking up and the rock is read by looking back, and a driver asked to do both does one of
them badly and blames the game. The quiet between acts is doing work too -- an event you hear coming
and see leave is a beat in the race, where a constant one is weather.

Nothing starts with less than `MinRunway` left on the race clock: an act the flag cuts off halfway is
one the race only ever hears the opening of. Each service keeps every gate it had, so a stood-down
event simply does not take its turn and the plan carries on without it.

## Who a switch speaks for

Three doors, and they are deliberately different sizes.

| Door | Reach |
| --- | --- |
| `OznConfig.Enabled` / `BoulderRunConfig.Enabled` + `HardOnly` | every hard race, everywhere |
| Admin panel, Chaos page | every race on this server |
| `/ozn`, `/boulder` | the ONE race the admin is standing in |

A chat command is aimed by the person who typed it: they are in a match, not running the server, so
`/ozn off` stands the raid down for *their* race and leaves the others alone (`/ozn all off` is the
old server-wide behaviour). It is a per-layer override that beats the server switch, cleared when the
race ends -- a recycled layer id would otherwise hand the next race the last one's argument -- and a
panel toggle clears every override, because a server-wide switch is meant to be the last word.

## What a hard race ships with

`OznConfig.Enabled` is **ON** with `HardOnly`, so every hard race gets the OZN raid with no command
run -- twice, per `RaceEventConfig.Plan`. Boulder Run is parked for now (`BoulderRunConfig.Enabled =
false`, no act in the plan; `/boulder` still arms it by hand), and so is the Rift Storm.

**Neither exists at the flag.** The raid opens 30 seconds into the race and the run a minute in
(`OpenDelay` on each), and until then there is no session at all -- no ships, no rock, nothing to
stream. A hard race has to be a race before it is an event, and everything the world is read for (who
is last, where they are) is read when the thing opens rather than on a grid that has not moved yet.
An admin arming one by hand opens it immediately: they are asking to see it, not to wait for it.

**Any event text goes through the warning panel every race already has** --
`StarterGui.MatchUI.LostWarning` via `NavArrowController.notify`, never a bespoke banner. The OZN
raid currently sends none.

## Boulder Run

One enormous rock rolls the lap behind the field and sheds smaller ones as it goes (`/boulder`, same
switch shape as the other two, OFF by default).

**It punishes both ends, and that is the whole design.** The roller paces off whoever is LAST and
rubber-bands to hold `TrailStuds` behind them: drop off the back and it closes on you, drive and it
sits where it is. Its catch-up speed is deliberately under a racing kart -- a rock nobody can outrun
is not a chase, it is a countdown. Meanwhile every rock it sheds rolls FORWARD faster than the pack
and sweeps up through the field until it reaches the leader, so no position on the road is safe by
itself. Without that second half the event would just be a tax on whoever is already losing.

**It comes in WAVES**, and between them there is no rock at all -- not parked somewhere, gone.
`WaveOn` / `WaveOff` (roughly half a minute each), and every wave drops it in fresh behind whoever is
last, so each one is a new chase rather than a resumption. A rock that is simply always there stops
being an event and becomes the weather: you stop looking behind you, because looking does not change
anything. The relief is half of what makes the next rumble work.

**It grows as it rolls** -- snowball rules, `Radius` to `RadiusMax` across `GrowSeconds` -- so it
enters a wave as a nuisance and leaves it as a disaster. The server sends its radius with its
position, so the rock you can see is always the rock that flattens you.

**Progress, not distance.** "Who is last" and "how far back is the rock" are measured in node index
along the racing line (`RoadPath.loopDelta` handles the wrap), because two karts on opposite sides of
a hairpin are twenty studs apart and half a lap apart at the same time.

**You feel it before you see it.** A gravel rumble (the skid loop pitched down) rides the distance, so
the warning arrives before the rock does. It BOUNCES, squashing on each landing, and the camera takes
ONE thud per landing rather than a shake every frame -- a continuous shake is not a rumble, it is a
vibrating screen, and it says nothing about how close the thing is. A bigger rock hops slower, which
is where the weight comes from. Each rock also spins at the rate its own travel implies, so it grips
the road instead of sliding along it like a marble.

A shed rock that hits somebody **shatters**: it has done its job, and one that keeps rolling through
the pack takes out two more drivers who never saw it coming. It also reads as the rock being solid
rather than as the game deciding to hit you twice. They are sparse by design (three at most) so each
one is a thing you steer around rather than a field of gravel.

Getting run over is harder than a bomb -- it is the thing the event is about -- but on a `HitGrace`,
so a racer it catches is not ground into the road for the rest of the lap.

## Hard races are longer races

A hard map stretches the mode's clock (`MapConfig.DurationScale`, applied in `Match`) and raises its
lap goal. Desert Hard runs **1.25x** and **4 laps**: 25% longer than the normal map's 3 laps / 2 to 4
minutes, depending on the mode. Both numbers move together -- a longer clock with the same three laps just
means the field finishes early and the clock never runs, and the hazards are only worth learning if
you are out there long enough to learn them.

## Hard pays more

A hard map pays **1.5x** the placement + finish bonus (`Rewards.HardMapPayoutMultiplier`, applied in
`Match`'s payout next to the VIP and bot-field multipliers). Laps, overtime and bolts are paid live
at face value and are untouched, and `MaxVoltsPerRace` still caps the race. Without it the red tile
was all risk and no reason.

## On the ballot

Position is pinned: `MapConfig.OrderBallot` puts `Desert` in the first map tile and `DesertHard` in
the last one whenever they are on the ballot (`BALLOT_FIRST` / `BALLOT_LAST`). Random is not affected
-- it has its own authored `Shuffle` tile in the grid.

A hard variant is voted for like any other map, but it does not get a tile that says "Desert Hard":
`VoteSession` sends `displayName = MapConfig.VoteName` (the BASE map's name) plus `hard`, and the
client draws the tile's authored hard state — `MapName.Hard` (name above the strip, the strip itself
the red HARD MODE tag) and the red `WashState` over the card. Both ship on the tile template hidden,
so a new hard variant needs no UI work.

The parked `old` tile in the grid holds an unused second design (three difficulty pips). Anything
hidden in that grid is parked, not live — a spare tile left Visible is on the ballot.
