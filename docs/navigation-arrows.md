# Navigation arrow — the way home for a lost driver

ONE flat neon arrow floating over the driver's own kart, turned down-track. Owned by
`Controllers/Race/NavArrowController`, cloned from `ReplicatedStorage.Assets.Templates.NavigationArrow`,
Racing phase only, local to the driver and purely advisory — the server is never told and never asked.

## Lost, not losing

Four conditions raise it. Every one is *you are not getting round the track*; none of them is
*you are behind*.

| Reason | Test | Sustained | Clears when |
| --- | --- | --- | --- |
| `wrongWay` | travel · road tangent < `-0.3`, above `MIN_SPEED` | time **and** distance, see below | **latched** — see below |
| `offLine` | > 100 studs from the nearest road node, **or** a slow surface under the wheels (`OFF_SURFACE_TIME`) — beginners only | 2.5s / 1.6s | back on the road |
| `stopped` | under 8 studs/s | 4s | moving again |
| `stalled` | moving, but < 4 studs/s of *forward progress along the chain* | 5s | progress resumes |

`stalled` is the one that is not obvious: it catches driving hard into a wall and circling on the
spot, neither of which reverses and neither of which leaves the road. It needs no "am I facing a
wall" query — a kart making no progress along the racing line is not getting anywhere by definition.

Arrows for last place were considered and rejected: that puts a permanent overlay on the road of
whoever is already having the worst race. A slow-but-correct driver never sees them.

## The same detector arms the steering rescue

**This is now the only steering help most players ever get.** `KartTuning.MobileDefaults.assist` is
`off` on every device including phones — steering is the game, and an assist holding the line by
default is playing it for them. What replaced it is `MobileAssist.setRecovery`, driven from this
controller's own diagnosis:

| | |
| --- | --- |
| Armed by | `wrongWay`, `stalled`, `offLine` (`RESCUE_REASONS`) |
| Not armed by | `stopped` — the assist stands down under its own `ASSIST_MIN_SPEED` anyway, so arming it for a parked kart could only fight them pulling away |
| Held for | `RESCUE_HOLD` (3s) past the last lost tick — longer than `ARROW_HOLD`, because an arrow is a direction you can ignore and this one is holding the wheel |
| Strength | `MobileAssist.RECOVERY` — `gain` 1 with `floor` 0.5 in a race, 0.9 in the tutorial |
| Device gate | none. A lost keyboard player is just as lost |

`stalled` is the one that earns its place here: spinning on the spot is exactly the case a player
cannot drive out of and exactly the case the old wiring missed, because the rescue used to be armed by
`wrongWay` alone — a driver doing 360s never reverses far enough up the track to qualify.

It is **silent**. Nothing is said and no toast is raised: the arrow is already showing them where to
go, and a banner announcing that the game has taken the wheel reads as an accusation. `setRecovery` is
called every tick rather than on a change, because the tick that has to drop the rescue is one where
nothing changed.

## How far wrong is wrong: time AND distance, per context

`wrongWay` needs **both** thresholds met — seconds against the track *and* studs actually covered back
up it (`WRONG_PROFILE`):

| | Time | Distance |
| --- | --- | --- |
| Normal round | 2.2s | 120 studs |
| Tutorial (`InTutorial`) | 0.9s | 20 studs |

Time alone cannot tell a driver who has **turned round** from one nudging backwards for a moment, and
there are ordinary reasons to do the latter: dropping back to a team-mate, backing off a wall, lining up
a shortcut. A red screen for any of those is the feature being wrong. Measured against the real gate:

| Scenario | Normal round | Tutorial |
| --- | --- | --- |
| Drop back to a team-mate (60 studs of reverse) | silent | fires @0.9s |
| Back off a wall (2s at 12 studs/s) | silent | fires @1.8s |
| Reposition for a shortcut | silent | fires @0.9s |
| Actually turned round (70 studs/s reverse) | fires @2.2s | fires @0.9s |
| Nudge back, then race on | silent | fires @0.9s |

Distance is the honest half, and it is measured as travel projected **back along the road**, so a wide
line or a sideways slide barely counts while genuinely driving up the track the wrong way racks it up
fast. Both accumulators reset the moment the driver is heading forward again (`dot > FORWARD_DOT`).

The tutorial keeps the prompt numbers deliberately: a first-timer facing the wrong way is lost, not
tactical, and seconds of confusion are the one thing onboarding cannot afford (`docs/tutorial-design.md`).
`InTutorial` is read live rather than cached — TutorialService stamps it on the server, so it can arrive
after this controller starts.

A driver crawling backwards very slowly reaches neither threshold quickly (12s at 10 studs/s), which is
fine: `stalled` already raises the **arrow** after 3s. They get the guidance without the banner, which is
the right split — the arrow helps, the banner accuses.

## The arrow outlives the diagnosis; the banner does not

Every reason clears the moment its test stops being true, and the banner and red wash go with it —
they are a **statement about the driver** ("you are going the wrong way"), and holding one after they
have turned round makes it a false statement.

The arrow is not a statement, it is a direction, so it stays up for `ARROW_HOLD` (2s) after the
last lost tick. They used to vanish on the same frame the driver stopped being lost — which is the
frame they *started following them*: the guidance disappeared exactly as the answer to it began. It
read as a glitch, and it punished the correction — swing back, and the thing you were swinging back
at is gone before you arrive.

The hold is measured from the last lost tick, not from when the arrow first went up, so an
on/off/on wobble is one continuous showing rather than three. The heading is **re-read** throughout, so it
tracks the road the driver is now taking instead of freezing where they were when they were lost.

## Wrong way latches, and only driving back clears it

The other three reasons come and go with their test. `wrongWay` **latches**: once raised it is held
until the driver has made `RECOVER_STUDS_PER_SEC` (6) of forward progress along the chain for
`RECOVER_TIME` (0.75s).

This is the important rule and it was got wrong first time round. Clearing on the mere *absence* of
the wrong signal made the warning useless: the wrong-way timer resets below `MIN_SPEED`, and slowing
down is the first thing anybody does to turn around — so the banner vanished about two seconds in,
while the player was still pointing backwards and had not moved an inch back up the track. Recovery
has to be a **positive fact**, not the disappearance of a negative one.

Two details that follow from that:

- Recovery credit is **not** reset when the driver dips below the rate, or a three-point turn re-arms
  the banner it just earned its way out of.
- There is a second door: `WRONG_STILL_CLEAR` (3s) of genuine stillness also retires the latch.
  Without it, a kart parked facing backwards sits under a red screen for the rest of the race. Past
  that they are `stopped`, not going the wrong way, and the arrow carries it without words. It is
  sized well clear of a normal turnaround, which only dips below `AFK_SPEED` for a moment.

## The two things wrong way says

`wrongWay` is the only reason that speaks, and it speaks twice:

- the flashing `WRONG WAY!` panel — authored art, see below;
- a **red screen-edge wash**, via `HitVignette.pulse` — the same vignette every hostile effect paints,
  and authored art in its own right (`StarterGui.HitVignette > Root > Wash`; see below).

### One panel, authored, for both spoken reasons

`StarterGui.MatchUI.LostWarning` — restyle and reword it in Studio, never here:

```
MatchUI.LostWarning       Frame, full-screen, Visible=false, Active=false
└─ Root                   the box a designer moves / resizes (HudScale attaches here)
   ├─ Title               red, TextScaled — the line that flashes
   │  ├─ UIStroke
   │  └─ UITextSizeConstraint
   └─ Message             white — what to do about it, static
```

Attributes on the **frame** carry the words, one pair per reason:

| Attribute | Value |
| --- | --- |
| `Title_wrongWay` | `WRONG WAY!` |
| `Message_wrongWay` | `You're going the wrong way! Turn around!` |
| `Title_offLine` | `OFF THE ROAD!` |
| `Message_offLine` | `Get back on track! Your speed is reduced.` |

This was **two** Frames (`WrongWay` and `OffRoad`) at byte-identical positions saying different words:
two things to restyle, two to keep in sync, and nothing gained. Adding a third spoken reason is now a
`Title_<reason>` / `Message_<reason>` pair plus one line in `PANEL_BEAT`; a reason with no attributes
keeps whatever the labels were authored with rather than going blank.

**Size, font, colour, stroke and every string live in Studio.** The controller only decides *which*
reason is up and flashes it. Nothing in code hardcodes "WRONG WAY".

### The flash: three things move, none of them is transparency

Both panels share one animator (`captureFlash` / `drawFlash`), and **nothing in it touches
transparency**. A warning that fades spends half of its own cycle being hard to read, which is the
opposite of what it is for. What moves instead, both fully opaque at every frame:

| | From | To |
| --- | --- | --- |
| `TextColor3` | whatever the designer authored | white |
| `UIScale.Scale` on the label | its authored value | `× (1 + punch)` |

The scale punch is what makes it register at the edge of vision, where a colour change alone can be
missed.

The **`UIStroke` is left exactly as authored**. An earlier build swung it too (black toward the text's
red, opposite to the text): the black outline is what holds the word legible against a bright road at
*both* ends of the cycle, and animating it took away the one part that wasn't moving.

The wave is **smoothstepped**, not raw sine: it holds at red and at white and snaps between them, which
is a warning light. A plain sine spends most of its time in the pink middle, which is a fade.

Everything is captured once at `Init` from the authored art and restored on hide, so a flash can never
leave a panel the wrong red or the wrong size. The `UIScale` goes on the **label**, never on `Root` —
Roblox honours one `UIScale` per object and `HudScale` already owns Root's.

Two rules the capture enforces on its own:

- **A label authored white is left alone** (it has nowhere to swing to). That keeps `Message` still
  under a flashing `Title`: the line you read once moves, the line you read through doesn't.
- **The two reasons are deliberately not the same beat** (`PANEL_BEAT`) — `WRONG_FLASH` is 1.35Hz with
  a 6% punch, `OFFROAD_FLASH` 0.85Hz with 3%. Wrong way is the emergency, off-road is the advisory, and
  two alarms at the same tempo read as the same alarm.

Both are **slow**, and the first build wasn't: a fast strobe is what an arcade warning wants to be, and
it is wrong here. This sits on screen for seconds at a time while the player is trying to read the road
*through* it, so the beat has to be something you can drive under.

This replaced a `TextLabel` owned by `Notice.setWarning`, which put one feature's look behind another
module's API. `Notice.setWarning` and its `Notice.Root.Warning` label still exist but are now called by
nobody — safe to delete if nothing else ever adopts them.

The wash is *re-armed every tick* rather than pulsed once, because `pulse` holds for `holdSec` and then
ebbs; a hold of two ticks keeps it steady for exactly as long as the latch is up and lets it fall away
on its own the moment we stop asking. Strength escalates from 0.45 to 0.85 over `WRONG_RAMP` (3s), so
it reads immediately but gets harder to keep driving through.

Only wrong way gets either. `stopped` and `stalled` stay wordless, and framing the screen for merely
being off the racing line would tint half of every race. Both outputs hang off this one detector, so
the word and the arrow can never disagree.

### `offLine` speaks too

The same panel, wearing the `offLine` words and the slower beat, raised by that reason and no other.

It gets **no red wash**: at 100 studs off the chain the driver is off-piste and slower for it, but they
are still racing in the right direction.

It is also the one reason gated to **beginners** (`InTutorial`). Besides the distance test it reads the
sim's own surface multiplier (`SurfaceState.slow`, `OFF_SURFACE_TIME`), which catches every clipped grass
corner — a full-screen panel for a two-wheel cut across a kerb would be on more often than off for a
driver who already knows they are on the grass.

## Direction comes from RoadNodes, not Checkpoints

`Import("Scripts/RoadPath")` — the chain a map author lays with the RoadPath plugin. The nodes are
scrubbed invisible by `MapInstance.prepGameLogic` but they still **replicate**, so the client reads
the same racing line the bots and the lap tracker use.

The maps carry 46–221 nodes against **four** Checkpoints. A chord between two of four checkpoints can
point tens of degrees off the road you are actually standing on, which is why the checkpoint-based
wrong-way test this replaces read ordinary corners as going backwards.

The tangent is taken at the driver's own **tracked** chain coordinate, never
`RoadPath.headingAt` (which re-scans for the spatially nearest node). On a hairpin the nearest node is
the one on the *other leg*, pointing the opposite way — a false wrong-way call at exactly the corner
that needs the arrow most.

## Finding the map

Races run on arena **clones** under `Workspace.Arenas`, each stamped with its `MatchId`. Only the
legacy single-map path uses `Workspace.CurrentMap`. Resolve in that order — arena matching
`MatchLayer.viewLayer(player)` first, `CurrentMap` as the fallback.

This is not a detail. The two guides this replaces (`WrongWayController` and
`CheckpointArrowController`) looked at `CurrentMap` alone, so **neither had ever fired in a real
match** — or in the tutorial, which is an in-lobby arena whenever `MatchmakingConfig.MatchPlaceId` is
0, i.e. always in Studio.

## One arrow, over the kart

It sits `HOVER_HEIGHT` (9) studs above the local kart's pivot, kept **level** — up is world Y, not the
kart's — and turned to the road direction. Position tracks the kart exactly; only the *turn* is
smoothed (`POINTER_SMOOTH`), because the road tangent steps at every chain node and an unsmoothed
`PivotTo` turns each step into a snap. A slow `BOB_STUDS` / `BOB_PERIOD` hover keeps it reading as
something the kart is carrying rather than scenery it is driving under. It updates on `RenderStepped`;
anything slower drags visibly behind its own roof at 130 studs/s.

Rolling it with the kart was tried and is wrong: through a drift or a launch it turns a direction into
an attitude readout, and the one thing it owes the driver is *which way*.

**What this replaced, and why.** There used to be a lane: one arrow pinned ahead of the camera on the
road plus three more laid down-track at 36-stud spacing. Two problems, and both are inherent to
painting guidance on the road rather than on the player:

- the lane runs down-track *from where they are on the road*, so a driver who has turned round — the
  main customer — has the whole thing squarely **behind them**;
- five neon arrows across the track is a lot of screen, on top of a red wash and a flashing banner.

A marker over your own kart has neither problem: it is always in frame, because the camera is always
looking at the kart.

`AlwaysOnTop`, unlike that lane. Occluded was right for paint on a road; for a marker it means the
arrow is cut in half by exactly the wall the driver is stuck against.

It never gets skipped for a streaming hole, and falls back to `RoadPath.headingAt` if the tangent where
the driver stands is unusable. Showing nothing is the exact failure this whole feature replaced.

## Sizing, and why it is in code

The template is only 9.8 studs long, which is nothing at 130 studs/s — the first build genuinely went
unnoticed in play. `POINTER_SCALE` 2.0 takes it to 19.6 × 11.2 studs, which reads over a kart without
covering the road past it.

Scale lives in code rather than in the asset because the template is shared, unscaled, source art.
`Model:ScaleTo` is safe **here specifically**, unlike on a kart: this is a client-only clone of a
template the server never scales, so there is no replicated `Model.Scale` baseline for it to resolve
against (which is the trap `docs/skins.md` warns about).

`MAX_SEGMENT_STUDS` (200) still guards the chain walk `pointAhead` does for the heading: a longer step
is a hole in the chain rather than road, since on a client the far side of the track may simply not
have streamed in. The longest *authored* segment across all four maps is 145.7 studs (Studs, at the
closing seam), so the guard has real headroom.

## Rate maths uses REAL elapsed time, and the reposition guard sits clear of top speed

Both halves of this caused the same bug — the warning working when the player crawled and switching off
when they were quick — so they are one rule.

`sample()` takes a `dt` and divides by **that**, never by `SAMPLE_INTERVAL`. `task.wait(0.15)` returns
*at least* 0.15s, so dividing by the constant inflates every speed whenever the client is under load,
which is exactly when a kart is also fast.

The reposition test (a rescue / respawn / unstuck, where direction is meaningless) needs **two**
conditions, because either alone is wrong: a speed bound alone catches ordinary fast driving, and a
distance bound alone catches one long frame. So it is `speed > 300` **and** `moved > 40 studs`.

300 rather than 150, because 150 is *below the game's normal top speed*: `BaseTopSpeed` is 138 and
NitroBoost adds 52, so ~190 studs/s is a routine straight, and the server's own anticheat treats
anything under `BaseTopSpeed × 2` as plausible. Measured against the old code:

| True speed | Actual dt | Old computed | Old verdict |
| --- | --- | --- | --- |
| 190 (boosting) | 0.15 | 190 | **fired** |
| 138 (top speed) | 0.22 | **202** | **fired** |
| 190 (boosting) | 0.25 | **317** | **fired** |
| 600 (real rescue) | 0.15 | 600 | fired ✓ |

And when the guard *does* fire, it no longer returns "not lost". It judges nothing off an invalid
sample but keeps a live latch, because a rescue is not the player driving back onto the racing line.

## The chain must be RE-READ as they drive

This is the bug that made the guide draw nothing at all, and it is easy to reintroduce.

Laps here are 3300–6600 studs against a streaming radius of about 1000, so **a client never holds more
than a fraction of the RoadNodes**. Read the chain once at the grid and the snapshot is the nodes
around the *start*; it is stale within a few hundred studs. Gap-closing then joins the last streamed
node to the first, a jump of thousands of studs, and the forward walk hits the 200-stud guard and
silently places nothing.

It failed *silently and selectively*, which is why it looked like a rendering problem: the tangent
lookup (`pointAhead(..., 0)`) returns on its first step, so the banner and the red wash kept working
perfectly while the guide drew nothing. Measured with the path frozen at the grid and the driver a
third of a lap away: **Forest 0 of 6 placements**, Desert and Studs 3 of 6. With a 1s refresh, all four
maps give 6 of 6 at every node position around the entire lap.

Two rules fall out:

- Refresh the path on a timer (`PATH_REFRESH`), not just when the map changes.
- **Drop the tracked index on every refresh.** Indices are positions in the ordered array, not the
  authored `Index`, so when the streamed set shifts, entry 5 becomes a different node entirely and
  carrying it over teleports the driver's tracked position. Zero forces a re-scan — O(nodes) once a
  second, which buys correctness for nothing.

For the same reason, forward progress (recovery and `stalled`) is measured as the driver's travel
**projected on the road tangent**, not as a node-index delta. A partial chain's mean spacing — the
units-to-studs factor a node delta needs — is inflated by that gap-closing segment, so every threshold
measured through it drifted. A projection needs no such factor.

The clone lives in a `NavArrows` folder under `MatchScene.localPropsParent()`, so `destroyScene` sweeps
it. It pulses on a looped reversing tween, so the breathe costs nothing per frame.

## The template

`ReplicatedStorage.Assets.Templates.NavigationArrow` — `Arrow` (shaft) + `ArrowHead1`, flat, thin in
Y, **tip toward local +Z**. That last fact is load-bearing: the orientation is built from explicit
axes via `CFrame.fromMatrix`, *not* `CFrame.lookAt`, whose `LookVector` is `-Z` and would face every
arrow back down the track.

Replacing the art is safe as long as it keeps that contract: flat, thin in Y, tip toward +Z, pivot
near the middle.

**Colour and base transparency belong to the asset, not the code.** It is Neon `255,45,45` at
transparency `0.3` — the same red as `WRONG_TINT` and the banner, so the whole wrong-way language is one
colour. Authored transparency is the *faint* end of the pulse and the bright end is `BRIGHT_FACTOR`
(0.2) of it, so `0.3` breathes between 0.3 and 0.06. Recolour the template to recolour the arrow; the
controller does not override it.

**The outline is the one part of the look the code owns.** Each clone gets a `Highlight` in `newArrow`
— fill fully transparent, white rim at `OUTLINE_REST` (0.45), `DepthMode.Occluded`. It exists because
the red reads cleanly on asphalt and vanishes into a red rock map or a sunlit surface; the rim gives the
arrow an edge against whatever is behind it. The rim rides the same pulse tween as the parts
(`OUTLINE_REST × BRIGHT_FACTOR` at the bright end), or it would sit at full strength around a body that
is fading and the arrow would read as an empty outline at the bottom of every breath.

The arrow is red for **all four** reasons, not just wrong way. If the guide ones (`stopped`, `offLine`)
should ever read as help rather than warning, that is a per-reason tint at clone time in `newArrow` —
deliberately not done, because one colour is one less thing to decode at speed.

## Interaction with the tutorial

Nothing tutorial-specific. `TutorialConfig`'s `stopped` cue (the throttle key glyph at
`StuckHintSeconds`, then `RecoverToTrack` at `StuckRescueSeconds`) is complementary and deliberately
left alone: the key cap says *what to press*, the arrow says *where to go*. The tutorial gains the
arrow purely from the arena fix above.

## Looking at it: `/navarrow`

`/navarrow <wrongway|offroad|stopped|stalled|off>` holds one reason down on the caller's client until
`off` (or the race ends). Earning any of them for real means driving backwards for two seconds or
parking 100 studs off the line, neither of which you can do while looking at the art.

It is a **forced reason, not a mock**: the client runs the same `tick`, so the banner, the panel, the
wash and the arrow all come up exactly as they would in a race. `sample()` still runs underneath it —
it owns the tracked chain position, and skipping it would leave the real detector reading a stale one
the moment the preview is switched off.

A preview arms the sample loop by itself, so the panels can be checked from the lobby. The arrow still
needs a map: with no RoadNodes reachable there is no heading to point, and the per-tick log says so.

## Related

- `docs/tutorial.md` — the stopped cue and the stuck rescue.
- the anti-cheat notes — `Kart_OffTrackGuard`, a different (and off-by-default) use of the same
  "distance from the racing line" measure.
