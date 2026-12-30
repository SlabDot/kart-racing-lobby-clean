# Kart health, wrecks and rolls

HP on every kart in a race: collisions and abilities take it, 0 HP explodes the kart and respawns it
already moving, and a big hit short of that rolls it for real. Pack racing keeps the field close enough
for any of it to happen. Collision itself (how contact resolves, the hitbox, slipstream) is
[kart-collision.md](kart-collision.md).

## Switches

| Switch | Where | Default | Effect |
|---|---|---|---|
| `KartHealthConfig.Enabled` | `ReplicatedStorage/Config/KartHealthConfig` | `true` | The whole system |
| `workspace.KartHealth` | attribute, live | unset | Overrides `Enabled` when set (`/kh on\|off`) |
| `KartHealthConfig.InTutorial` / `InTraining` | config | `true` | HP also counts in the tutorial match / the training layer |
| `workspace.KartHealthAnywhere` | attribute, live | unset | HP also counts in the lobby (`/kh anywhere`) |

HP counts on a live match layer (the tutorial too while `InTutorial`), on training while `InTraining`, and in the lobby only with the test switch.
`KartHealthService` writes `KartHealthOn = true` on every kart it currently counts for; the HP bar,
pack racing and ability damage all read that one attribute rather than re-deriving it.

## Test commands (`/kh`, admin)

| Command | Does |
|---|---|
| `/kh` | Status: switch, where HP counts, your HP, the roll variants |
| `/kh on` / `/kh off` | The whole system, live |
| `/kh anywhere [on\|off]` | HP in the lobby and training too (test on the training dummies) |
| `/kh hp <n>` | Set HP (holds regen off for `RegenDelay`) |
| `/kh hit <dmg>` | A real hit: jolt, roll at 75+, wreck at 0 |
| `/kh heal` / `/kh wreck` / `/kh roll [1-6]` | Full HP / explode now / roll a variant (random without a number; 6 forces Inferno) |

Every targeted command takes `[player|all]`; `all` is every kart on your layer, bots included.
Handlers live in `KartService/Admin/KartHealthCommands.luau` (AdminCommands is at Luau's local ceiling).

## Damage

**Teammates never hurt each other**: an allied pair (`Karts.areAllies`, never in FFA) still bumps, but deals no damage, tilt or roll, on the server and in the client roll prediction.

**Collisions** are detected on the SERVER from `KartRegistry` state, never taken from a client (a driver
resolves its own bumps, so a modified client could refuse every one). Detection is per pair and fires
**once per contact episode**; see [kart-collision.md](kart-collision.md#server-events).

```
dmg = 10 + 45 * min(closing / 160, 1.5)^0.8 * clamp(hitterSpeed / 160, 0, 1.5)^2.5    -- capped at 100, 0 under closing 5
```

Closing alone made race-pace hits worthless (160 into 140 closes at only 20), so the hitter's speed carries
the amount. `HitFloorDamage` 10 means any contact that tips a kart (closing ≥ `TiltMinClosing` 5) hurts.
Every kart has `MaxHP` 130 (was 100); `PlayerDamageTaken` is 1, so players and bots take the same hits (`KartHealthConfig.damageTaken` stays as the knob). HP resets to full whenever a kart is `Parked` onto a grid (every round of a series, and every spawn): `KartHealthService.resetKart`.
The same pair touching again within `RehitFloorSeconds` 1.5 loses the floor, so rubbing along a kart is
one hit, not one every 0.3 s. Bot off-road/wedge/no-progress rescues and the tutorial stall rescue skip a
kart within `KnockedGraceSeconds` 2.5 of a hit or roll (`recentlyKnocked`): a knock never teleports.

| Hit | Closing | Damage |
|---|---|---|
| Side rub, 160 vs 155 | ~6 | 13 |
| Rear bump, 160 into 140 | 20 | 19 |
| Side swipe, 160 at 15° | 41 | 25 |
| Converging at 30°, 160 vs 160 | 83 | 37 |
| T-bone at 160 | 160 | 55 |
| Nitro ram, 230 into 160 | 70 | 68 |

**The attacker wins the hit** (2026-09-26). The kart that drove in takes no damage (`HitterShare` 0) and
no knock (`HitterKnockShare` 0), and a damaging hit pays it a top-speed surge (`RamBoostMagnitude` 15 for
`RamBoostSeconds` 1.2, `Effects.boost`, under Registry's `ABILITY_BOOST_MAX`) on top of the `HIT!` pop.
Paying 30% of your own ram made hitting someone a net loss. The victim is then ghosted for
`KartGhostConfig.BumpGhostSeconds` 0.75 (`BumpGhostUntil` → ghost reason `bumped`), so the pair separates
instead of sticking and jittering.

About 4–5 normal hits or 2 hard ones take a kart from 100; a nitro T-bone (230) wrecks in one.

**Knock**: every such contact also shoves the victim along its flank (`KnockStudsPerClosing` 0.1 × closing, max
`KnockMaxStuds` 6, × side-on share × the share the other kart drove in), landed over `KnockSeconds` 0.25 by its
own sim (`Effects.shove`, swept against walls) with steering dulled; the kart that drove in gets
`HitterKnockShare` of its own (0). Flank only, so a rear ram never pushes anyone down the road. The attacker's
client draws the same knock at once (`ContactNudge.knock`).

The kart that drove in takes `HitterShare` (0) and its own speed is `hitterSpeed`. Closing speed is judged on
the approach, never on two karts already pushed together.

**Abilities** deal HP through `Abilities/Util/KartDamage` (a sink `KartHealthService` binds at Start, so
shared ability code never requires a server service). Shield and `Effect_Immune_Until` block it.

| Ability | Damage | Where |
|---|---|---|
| Bomb Throw (`TNTDrop`) | `BlastDamage` 60 at the centre, 35% at the radius edge | `TNTDrop.CONFIG` |
| Black Hole | `CollapseDamage` 35 to everyone in `LaunchRadius` at collapse | `BlackHole.CONFIG` |
| Explosive barrel (training) | `BarrelDamage` 45 at the centre, `BarrelEdgeShare` 33% at `BLAST_RADIUS` 34, before the fling | `InteractiblePropService.detonate` |
| Rocket ability blast | `RocketDamage` 45 flat (× Toughness), reported by the victim's own client over `RocketBlastHit`, rate-limited `RocketHitsPerSecond` 4. Gunner / Tank shots opt out (`ReportsHitDamage = false`) | `KartHealthService:Start` |

**Wall crashes** (`KartHealthService.checkCrash`): the server reads each kart's own state stream (pose stream
for players, sim for bots). A flat-velocity change of at least half `CrashMinSpeed` between two samples (≤0.3 s
apart) is only a crash when a wall face (the sim's Probes set, so invisible Barriers and boulders count) sits
ahead along the old travel or the lost velocity. Damage = `CrashDamage` 70 × ((into − `CrashMinSpeed` 70) /
(`CrashFullSpeed` 230 − 70))^`CrashExponent` 1.3, `into` = the speed into the face actually lost. One per
`CrashCooldown` 0.6 s; losing `CrashWreckSpeed` 150+ straight into the wall wrecks the kart outright (head-on at 160+); skipped inside a kart contact (0.5 s), a teleport, `recentlyKnocked`, a velocity-yanking
effect (stun/fling/spin/freeze/daze/shove/pull…), immunity, ghost, roll or wreck. It can wreck but never rolls,
and fires no attacker popup. `HitDir` is the wall normal.

| Into the wall | 80 | 100 | 130 | 160 | 200 | 230 |
|---|---|---|---|---|---|---|
| Damage | 2 | 8 | 20 | 33 | 53 | 70 |

At 160: a 20° graze 0, 30° 2, 40° 9, 60° 23, head-on 33. At 230: 30° 14, 60° 53, head-on 70.

**Regen**: +`RegenPerSecond` (1.5) after `RegenDelay` (7 s) without a hit: 65 → 130 HP in ~43 s.

## What damage looks like (`Race/KartDamageController`)

- HP bar cloned from the authored `ReplicatedStorage.Assets.Templates.KartHealthBar` (BillboardGui > Main > Healthbar > `Bar` fill + `Health` "hp/130" text) over any OTHER damaged kart, hidden at full HP. Size, offset and look are edited in Studio.
- Your OWN HP is on the HUD: `MatchUI.KartHUD.Stack.Content.PlayerHealth` (a copy of the template's Healthbar, authored `Visible = false`), shown whenever HP counts, full included. Without that node your own kart falls back to the billboard.
- A chassis jolt on every hit (`HitAt` / `HitDir` / `HitAmount`).
- Bands: under `SmokeBelow` 78 grey smoke; under `FireBelow` 46 fire and one wheel flies off; under
  `CrippledBelow` 20 black smoke and a second wheel. All mend as HP regenerates.

## Feedback (`Race/KartImpactFXController`)

In the world, no text over karts. The one text is for the ATTACKER, on the HUD: `KartHealthService.resolvePair`
fires `KartHitFeedback` (kind `hit`/`roll`/`wreck`, damage dealt) to the human hitter's client once per contact
episode, plain hits at most every `HitFeedbackGapSeconds` 0.4. `RaceBannerController` pops no damage number for the attacker (removed on request), only
`ROLLED!` (orange) or `KNOCKOUT!` (violet), on the RaceInfoHud text style (vertical UIGradient, 0.07 scaled black stroke; damage is red top to bottom so it never reads as the gold lap), on the +1 LAP pop motion, below the lap band. Bots and
ability damage send nothing.

Every damaging hit, for every viewer within range and on screen: sparks + chips + a spark ring at the contact
point (scaled by `HitAmount`, full at 40) and a `Car Slam` from 20 damage. Any `HitAt` (kart, wall, ability) flashes the hit kart red for 0.22 s (a pooled `Highlight`, 4 reused). The overhead HP bar punches, and the slice the hit took stays white for 0.35 s before draining (`KartDamageController`). On your own kart: a `-n HP` pop centred at `TAKEN_TEXT_Y` 0.65 (`RaceBannerController.damageTaken`), a red `HitVignette` pulse and a camera shake + rumble, all full at 40 damage.

A roll adds a shockwave ring, dust and slow-motion sparks (`TimeScale` 0.35) at the kart, plus `Car Slam`.
The victim gets a red screen-edge flash and a heavy shake. The attacker's client plays it the frame it predicts
the roll (`predictedRoll`), and the server's stamp for it is deduped.

**Inferno** (the explosive roll, see Rolls): at the hit the wreck's own boom (TNTDrop `Explosion` + `Boom`), a
fire ring to 34 studs, a spark shower, and up to 5 burning panels flung off the kart (`KartWreckController.burst`:
clones, the kart itself stays whole). The kart trails fire and black smoke (`KartImpactFXController.burn`) the
whole roll, and its first hop landing sets off a smaller pop (0.45 scale, no authored burst). The victim gets a full shake + edge flash; anyone else within 140 studs a
shake that fades with distance. One emitter rig, one render step for the edges that parks when idle; perf mode
halves sparks and skips the torn panels.

## Tilt

A side-on contact tips the shoved kart onto two wheels for every viewer. The server stamps `TiltAt` /
`TiltDir` / `TiltAmount` once per episode (`TiltMinClosing` 5 to `TiltFullClosing` 50, weighted to the
kart that drove in); `Race/KartTiltController` calls `ChassisTilt.tip`, which ignores a new kick while one
is well in progress so stamps can never pump it higher. The driver's own client predicts the tip on the
kart it hit (`ContactNudge`) and skips the server's stamp for it.

## Rolls (`Race/KartRollController`)

A hard shunt rolls the victim, and the faster you arrive the less it takes (`KartHealthConfig.rollsOnImpact`):
the kart that drove in at `RollMinAttackerSpeed` 120 or faster needs a closing of `RollImpactSide` 70 (T-bone)
to `RollImpactRear` 90 (rear ram) × sqrt(`RollRefSpeed` 160 / its speed). At full speed 160 that is 70 / 90, on nitro 230 it is
58 / 75. One hit of `RollDamage` (65) or more that does not wreck also rolls.

**The kart never leaves its spot.** A roll is a tumble drawn on the real kart, not a copy: nothing is hidden,
nothing teleports, and the kart ends exactly where its own sim has driven it. Teleport/respawn is only for a
wreck (0 HP).

**Server** (`KartHealthService.roll`): picks a variant and stamps `RollVariant`, `RollSpeed` (its speed at the
hit), `RollSide` (+1 when shoved toward its right, `KartHealthConfig.rollSide`), `RollEndsAt` and
`NoContactUntil` (`RollAt` + `seconds`), then `RollAt`. It dazes the kart for `seconds` (`Effects.daze`):
hands off the wheel, and a speed ceiling easing from `RollSpeed` down to `RollKeepSpeed` 0.75 of it, so it coasts
on through the tumble instead of braking to a stop, and the sim's walls and road decide where it goes (players
and bots alike). At `seconds` it gets the shield. The whole downtime is `seconds` (1.6-1.75), then the kart is a
contact ghost for `HitGhostSeconds` (1.5, KartGhostConfig) so it can't be re-hit straight away. When control comes back it gets `RollShieldSeconds` (4) of immunity (`Effect_Immune_Until`: no collision damage, tilt or roll, no hostile ability), shown to every viewer as the Shield ability bubble at `ShieldBubbleTransparency` 0.82 (KartDamageController; the wreck respawn immunity wears it too).

**Client** (`KartRollController`, per viewer): a Body-space offset handed to `ChassisTilt.roll`, which
composes it over the surface tilt on the same one-write render step (and skips the LOD throttle while it
runs). Timed from `RollAt`, so every viewer shows the same frame:
1. Turns `rollTurns` full turns (the variant's `turns` × `RollSpeed`/`RollTurnSpeed` 140, clamped 0.5-1.5×,
   rounded, never under 1) about the variant's axis, on a smootherstep: it starts and ends the turn at rest, so
   it tips over gently and lands exactly upright on the kart's own heading.
2. `hops` parabolic hops between 8% and 78% of `seconds`, the first `hop` studs high, each `bounce` × the last
   and quicker (airtime ∝ √height): PAM, pam, pam.
3. Lifted by the turned box's lowest corner (the kart's chassis bounds), so an edge or the roof rests on the
   road and never sinks into it. The rider stays welded in its seat; nameplate and HP bar ride the Body.
4. Each landing: `Car Slam` stepping up in pitch, a dust ring, a shake on your own kart. `Tire Screech` at the
   start, a looping `Car Scrape` with sparks while it is on its side or roof on the road. Your camera keeps
   following your kart (its pivot stays yaw-only), with a light shake.

**Predicted on the attacker's screen.** The client that resolved the bump runs the same rule on the same
inputs (`RemoteContactProvider.onContactPush` → `KartRollController.predict`) and starts the tumble that frame.
The server's `RollAt` confirms it (never replayed within 3 s); if it lands in the first 15% of the roll the
prediction adopts the server's variant, side and clock. Unconfirmed after 0.6 s it unwinds back upright over
0.3 s. While a predicted roll plays, that kart is skipped by our contact.

| # | Variant | Feel |
|---|---|---|
| 1 | Tumble | Barrel-rolls over sideways twice |
| 2 | Cartwheel | End over end |
| 3 | Pinball | All axes, four bouncy hops |
| 4 | Helicopter | Flat spins like a top, high hops |
| 5 | Pancake | One slow roll, low hops |
| 6 | Inferno | Explodes, tumbles on fire with big hops, pops again on the first landing. Never random |

**Inferno.** A roll that leaves the kart alive under `ExplosiveRollBelow` (25 HP) always uses variant 6
(`ExplosiveRollVariant`) instead of a random one (`randomRollVariant` draws from the other five). The server
applies a collision's damage before judging the roll, so it reads the HP the kart is left with; a hit that
empties it is a wreck, as before. The attacker's prediction does the same sum on the replicated `KartHP`
(and skips predicting a hit that would wreck); if its guess was an ordinary variant and the stamp says
Inferno, the running tumble is ignited in place. Same daze, timing and shield as the others; the kart keeps
burning from its damage bands afterwards.

Per-variant fields are documented above `KartHealthConfig.RollVariants`.

## Wrecks

At 0 HP.

**Server**: stamps `WreckSpeed` (its speed × `WreckLaunchScale` 1.15, at least `WreckMinSpeed` 120), clears
`WreckRespawn`, stamps `WreckedAt` and `NoContactUntil`, then dazes it for `WreckBlastSeconds` 1.6 easing to
`WreckKeepSpeed` 0.9 of that (~280 studs at 160): hands off, it carries on down its own road (its own sim, so walls
hold it and every viewer agrees). At the blast it is stunned to a stop and the server works out the respawn point
(below) and stamps it as `WreckRespawn` (a CFrame), so clients can drive the delivery kart onto it. After
`RespawnDelay` (3 s) it respawns there at `RespawnSpeed` 110 (`KartService:RespawnAfterWreck`, `BotDriver.respawn`
for bots; the lobby only restores HP). Then it stamps `RespawnedAt`, restores HP and grants `ImmunitySeconds` (3)
plus a short speed floor. Ability cooldowns carry through a wreck unchanged: a respawn that rebuilds the kart
(training has no racing line, so it rebuilds in place) gets its `Ability1..3` / `CdNUntil` mirror re-stamped by
AbilityService, which stamps every player kart as it enters a scene. From `WreckedAt` until
`WreckAutoDriveSeconds` past `RespawnedAt` every cast is refused as `wrecked` by both `CastGate` (so the client
never predicts one; the cards veil with no countdown) and `AbilityService.tryActivate`
(`KartHealthConfig.wreckCastBlocked`). A predicted cast whose verdict never arrives releases its booking after
`AbilityPredict`'s 4 s pending window instead of holding the card for the full cooldown.

**Action feed**: the wreck posts `ActionFeed.reportWreck`. A kart that hit the victim within
`WreckCreditSeconds` 3 (recorded on every non-allied contact episode, so a shove into a wall is still
theirs) gets `<attacker> WRECKED <victim>`; otherwise `<victim> CRASHED`. Pseudo ids `Wreck` / `Crash` have
no ability entry: `ActionFeedController` paints them a fixed red plate with the TNTDrop icon, and they never
reach `ActionFeed.onHit` (the garage stat sheet). Shown to everyone on the layer, attacker and victim included.

**Where it respawns**: at wreck time (before the fling) the server records the kart's position and its
road anchor (the node index it was last grounded on: `KartService:RoadAnchor` / `BotDriver.roadAnchor`).
If that position was on the road, it respawns right there on the racing line:

- projected onto the line near the anchor (`RoadPath.restPoint`, nearest in 3D so an overpass never
  wins), then pulled `WreckRespawnBackStuds` 10 back down the line, so a wreck never buys a place and
  never skips a node the lap gate hasn't seen;
- facing down the line, keeping its side offset up to `WreckRespawnLateralMax` 12;
- stepping a lane over (`WreckRespawnClearStuds` 7, up to two lanes each side) when another kart already
  sits on the point, so two wrecks never stack.

"On the road" means within `WreckRespawnRoadStuds` 35 of the line (flat), not more than
`WreckRespawnDropStuds` 20 below it, above the fall plane and outside kill volumes. Otherwise (off the
road, no racing line, training) it falls back to the rescue anchor, exactly as before.

**Client**: a small opening boom (`Race/KartWreckController`), then `Race/KartRollController` tumbles the
drawn kart end over end on fire (`KartHealthConfig.WreckTumble`: flip, 3 turns at 140, two hops from 11
studs, a pop on the first landing) as it carries on ahead, in view of whoever hit it. At `WreckBlastSeconds`,
where it stopped, the full TNTDrop boom, the kart bursting into up to `WreckDebrisMax` pieces, the rider
cloned as a flailing ragdoll that loses its hat, and the camera orbiting and zooming on it (own kart). The
respawn point is where the tumble ENDED: the road path is walked forward from the death node to the stop (the
road anchor lags a tumbling kart), snapped `WreckRespawnBackStuds` back; stopped off the road it takes the racing
line level with the stop, and only with no path where it wrecked: it already lost `RespawnDelay`, so it buys nothing.

**Delivery** (`Race/_WreckDelivery`): ~0.92 s before the respawn, every viewer in range clones the kart (tags,
attributes, scripts, sounds, emitters, joints and the shield bubble stripped; skin and paint kept) and drives it
in ALONG THE RACING LINE from `WreckDeliveryStuds` 110 behind the stamped point (RoadPath points walked back from
where the stamp projects onto the line, keeping its side offset; straight along the stamp if no nearby segment
runs that way), so it never cuts a bend. It surges +15 mid-run and settles to `RespawnSpeed` exactly at
`RespawnDelay`, its yaw easing from the road heading onto the stamp over the last 12 studs, grounded by a
downward Probes ray each frame, with `Wheel*` parts spinning. On arrival: a dust ring, a boost puff behind it,
tire screech and a landing slam, a 0.14 s suspension dip. It keeps rolling over the hidden real kart and, once that kart's snap has reached this view (within 25 studs of the copy), blends onto it over 0.12 s before the swap (at least `SWAP_SECONDS` 0.15, give up at 0.6 s), so the swap never pops back a ping's worth of road; a wreck respawn is immune, so KartGhostService opens no "respawn" ghost for it (that was a see-through flash)
while the snap reaches that view, then the real kart shows and the copy is destroyed. Skipped (plain respawn pop)
with no stamp, a thin bot, past 400 studs, off screen past 120, or in perf mode on someone else's kart (perf mode
also drops the arrival puffs); a 3 s failsafe always destroys it.

**Rider leap** (`RiderRagdoll.jumpInto`): with a delivery kart, the thrown rider stops flailing `WreckJumpSeconds`
0.55 before the respawn and leaps in: its limbs fold into the seated pose over the first 35%, one head-over-heels
flip, an arc peaking `WreckJumpApex` 10 studs up, landing on the moving delivery kart's seat exactly as it arrives
(your own camera gets a 0.25 shake). It rides the copy, then the real kart, until the swap, when the seated rider
shows. Without a delivery kart it falls back to sailing in over `DropInSeconds` 0.45 (`WreckDropArc` 8).

**Pick-up camera** (own kart, `KartWreckController`; other viewers keep their own lens): one continuous move,
no cuts. From the blast orbit it springs (`CAM_TAU` 0.3, aim `LOOK_TAU` 0.28) to a broadcast spot BESIDE the road
near the respawn point: `SIDE_SPOTS` (ahead 0-10, up 6-9, out 14-20) on both sides, kept only if a Probes AND a
world ray are clear to both the landing point and where the delivery kart starts, with headroom overhead; a spot
over ground wins, then candidate order. It pans to follow the kart arriving (aim led by the kart's velocity so it
never trails), frames the midpoint of rider and kart once the leap starts, and creeps `SIDE_DOLLY` 25% toward the
landing over 1.2 s. No clear spot: a raised chase behind the delivery kart (18 back, 10 up) on a smoothed offset.
At the swap it lets go, and `KartCamera.handoff(1)` lerps from the side shot straight onto KartCamera's live chase pose in
ONE move (no dolly, no second settle). The claim runs ~2.3 s from the blast, under KartCamera's 5 s `STALE_HOLD`.

**Auto-drive**: on your own client only, for `WreckAutoDriveSeconds` 1.5 after the respawn,
`InputGather.autopilot` holds the throttle and steers at a point 35 studs down the road (`RoadPath.aimAhead`,
full lock at 45° off, a 3° deadband, the wheel turning at most 3 per second, heading read off the kart pivot rather than the tilted Body), no brake or drift. It is only your own input, so there is nothing to cheat, and it ends
early on `Parked` (round end, regrid), a new wreck, or the kart going away. Start-line freeze and locked UI
still win (they are checked first). Bots need none: their server sim keeps driving.

**Black Hole** (`Race/BlackHoleRiderController`): inside the rim, the rider ragdolls out and is dragged into
the throat on its own path, then pulled back into the seat when the field ends. Shared ragdoll code is
`Race/_RiderRagdoll`.

## Pack racing (`Round/Catchup`)

Every reference is taken over ENEMIES only (kart `TeamId`; `FFA` means everyone else), so in a 5v5 a
teammate out front never pulls you past rivals behind you. On karts with `KartHealthOn`, catch-up is
measured against the MIDDLE enemy: behind it, up to `PackMaxBonus` 35 (+`PackTailBonus` 10 behind every
enemy); only a kart leading EVERY enemy is eased back, by up to `PackMaxPenalty` 18 at `PackPenaltySlew`
3 studs/s per second so it reads as the kart, not a brake. Governed bots never take the cut, which is why
it is leader-only: a player chasing a bot must not be slowed for being ahead of the middle.
`KartRegistry`'s honest speed ceiling reads `Catchup.MAX_BONUS`.

The band is gradual (lap ~3900 studs): nothing inside `PackDeadzoneLaps` 0.008 (~31 studs behind), then a
smoothstep ease to full strength at `PackFullGapLaps` 0.06 (~234 studs): 100 behind gets ~6, 150 ~20. A kart
a little behind catches up on its own driving. A bonus RISES at `BONUS_RISE_PER_SEC` 5 studs/s per second
(+35 takes 7 s; acceleration assist, max 0.8, at 0.2/s) and falls at 16, and the leader's cut stays at 3.
Karts without `KartHealthOn` use the plain band against the lead enemy: 0.008 (~31) to 0.07 (~273), max 35.
Bots pace (`BotDriver.pace`) against the best RIVAL human, falling back to a teammate only when the other
side has none.

Both bands (and the acceleration assist) fade to zero over the last `BotConfig.LateRaceFadeShare` (20%)
of the race, on the leader's laps against `LapGoal`, the same curve the bot governor uses; the tutorial
opts out through `LapTracker.new(..., lateFade)`.

## Attribute channel

| Attribute (on the kart) | Written by | Read by |
|---|---|---|
| `KartHP`, `KartHealthOn` | KartHealthService | HP bar, damage looks, Catchup, `/kh` |
| `HitAt` / `HitDir` / `HitAmount` | KartHealthService | KartDamageController (jolt), KartImpactFXController |
| `TiltAt` / `TiltDir` / `TiltAmount` | KartHealthService | KartTiltController |
| `RollAt` / `RollVariant` / `RollSpeed` / `RollSide` / `RollEndsAt` | KartHealthService | KartRollController, KartGhostService |
| `Effect_Daze_*` | Effects.daze (roll) | the kart sim (players' clients, bots on the server) |
| `WreckedAt` / `RespawnedAt` | KartHealthService | KartWreckController, BlackHoleRiderController, KartRollController |
| `NoContactUntil` | KartHealthService | every contact path (client, BotContact, server) |

## Files

- `ReplicatedStorage/Config/KartHealthConfig.luau` — switches and every tuning value above
- `ServerScriptService/Services/Gameplay/KartHealthService.luau` — HP, detection, damage, tilt, rolls, wrecks
- `ServerScriptService/Services/KartService/Admin/KartHealthCommands.luau` — `/kh`
- `ReplicatedStorage/Scripts/Abilities/Util/KartDamage.luau` — the ability damage sink
- `StarterPlayerScripts/Controllers/Race/` — `KartDamageController`, `KartTiltController`,
  `KartRollController`, `KartWreckController`, `BlackHoleRiderController`, `_RiderRagdoll`
- `KartService/Main.luau` `RespawnAfterWreck`, `Round/Bots/BotDriver.luau` `respawn`

## Not done

- Riders without a drawn avatar (the welded-character fallback) get the boom but no ragdoll.
- The speedometer shows the pack-racing cut on the leader.
