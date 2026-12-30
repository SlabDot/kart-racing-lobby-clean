# Kart collision and slipstream

How two karts touching is resolved, predicted, scored and made to feel like a hit, and the slipstream that
lets a kart behind overtake. What a hit DOES to HP (damage, rolls, wrecks) is
[kart-health.md](kart-health.md). The rules at the bottom each name the bug they prevent.

## The shape of the problem

- **The driver's client simulates its own kart** and streams the pose at 60 Hz; the server only checks
  that it is possible (see the anti-cheat notes, not in this repo).
- **Every other kart is drawn in the past**: interpolated behind by `RemoteKartNet.renderDelay()`
  (50-350 ms minus a small lead) — except near you: within 40 studs of the camera it is drawn at the
  present (led by its own delay, ≤ 0.15 s, fading out by 120 studs, never below 5 studs/s so a parked grid does not shake; `workspace.Kart_NearLead=false` turns it off).
- **Bots are simulated on the server.**

So two karts never agree on where the other is. Each client resolves contact **on itself only**, against
the other kart as it is drawn, and the pair converges because both run the same rule off the same masses.

## Client resolver (`Kart/Sim/Step/KartContact.luau`)

One model, run by the driver's sim for players and by the server's sim for bots (`BotContact`).

| Step | What | Knob |
|---|---|---|
| Overlap | Real OBB overlap only; nothing happens across a gap | `KartHitboxScale` 0.82 |
| Separation | The overlap relaxes away exponentially, never in one tick; depth past the slop relaxes on the hard tau; each client takes at least `KartContactSelfShare` of it | `KartContactRelaxTau` 0.08, `KartContactHardTau` 0.03, `KartContactSlop` 0.5, `KartContactSelfShare` 0.7 |
| Bounce | An episode's first tick removes closing × mass share × (1 + restitution) at once; a bounce adds at most `KartBounceMaxGain` speed | `KartContactRestitution` 0.35, `KartBounceMaxGain` 8 |
| Velocity | After that, only the CLOSING normal component is removed, smoothly, by mass share; tangential speed is untouched | `KartContactVelTau` 0.035 |
| Squeeze | With several contacts, the summed push and velocity change are clamped so neither drives into any hull we touch | — |
| Shove | What the OTHER kart drove in with pushes us sideways only, so the kart that steers in wins | `KartShoveGain` 3.6 (was 2.6) |
| Knock | A hit's server-stamped flank shove (`Effects.shove`) is carried into this solve and swept with it | `KartHealthConfig.Knock*` |
| Sweep | The whole push is capped per second and swept through `Wallcast.moveAndSlide` | `KartSlidePushPerSec` 220 |
| Episode | A touch begins an episode (keyed by the other kart's probe); the hit FX and the predicted reaction fire once at its start, if closing ≥ `KartImpactClosing` | `KartImpactClosing` 16, `KartContactReleaseSeconds` 0.25 |
| Rub | A held lean drives a continuous scrape from closing + depth | `KartRubFullClosing` 22 |
| Ram | A battering-ram window (`RamUntil`, server-granted) still flings the victim | constants in the file |
| Grace | The start-line `NoBumpUntil` window only relaxes overlap | — |

Knobs are in `Kart/Config/Tuning.luau` (code constants: a sync, not live).

## Who the resolver sees

**Client** (`Views/RemoteContactProvider.luau`): an octree of every kart, re-positioned each tick from
`KartPoseCache` (the pose the view DRAWS, stamped the frame it is drawn), so the hitbox is where the kart
visibly is. It skips karts on another layer, `Parked`, a both-sides `Effect_NoCollide_Until`, and
`NoContactUntil` (a wreck in progress, or a kart tumbling through a roll). The query
radius is sized for the slipstream pocket; everything in it is also published as `preTickNearby`.

**Contact lead** (`workspace.Kart_ContactLead`, default on): the other kart's CONTACT pose is led along its
velocity by that kart's own drawn delay (`RemoteKartNet.delayFor`, which already excludes the near-lead the view drew), capped at `KartContactLeadMax` 0.15 s (yaw by its rate, at most
20°), so both clients resolve near the present instead of each against the other's past. Only fresh,
moving poses are led. Drawing is untouched and the slipstream reads `drawnPosition`. Trade-off: you can
touch a kart a few studs before your screen shows the bodies meeting; turn the switch off to compare.

**Server bots** (`Round/Bots/BotContact.luau`): neighbours from `KartRegistry`; a human's last pose is
carried forward by at most `MAX_LEAD_SECONDS` 0.1 s.

**Hitbox**: `Karts.chassisBounds` (the whole model incl. wheels/bumpers) × `KartHitboxScale`, the same on
all three paths; the server adds `CONTACT_SLOP` 0.75 (was 0.25, which missed contacts both clients drew: the
server judges pose-stream estimates, and 0.75 is still inside the bodywork the 0.82 hitbox trims away).

## Predicted reaction (`Views/ContactNudge.luau`)

Our own kart reacts the tick it touches; the kart we hit is drawn a round trip late. So at the START of an
episode the resolver calls `world.onContactPush`, and the view draws a single eased offset on the other
kart that fades over ~0.3 s while the real movement arrives, plus a predicted two-wheel tip. The server's
tilt stamp for that kart, arriving shortly after, is skipped (`ContactNudge.recentlyTipped`). The server's
knock is predicted the same way (`ContactNudge.knock`: eased in over `KnockSeconds`, faded as the real pose
arrives). Only the picture is predicted; positions, damage and rolls stay authoritative.

## Server events

`KartHealthService` detects every pair on a live layer from `KartRegistry` state and keeps an **episode
latch per pair**:

- A pair within `PairApproachStuds` 6 records its approach closing speed.
- On first overlap it fires ONE event: tilt, knock, damage (at least `HitFloorDamage` 10 once it tilts, scaled by the hitter's speed) and the
  roll check, judged on `max(closing now, approach)`.
- Nothing fires again until the pair has been more than `PairReleaseMargin` 1.5 studs apart for
  `PairReleaseSeconds` 0.3; a pair not seen that long (hidden, parked) re-arms.
- Hidden, wrecked, rolling, parked, immune and no-collide karts are not contactable.

## Feel

- `OwnKartView.impactReaction`: camera shake, FOV punch, dolly, chassis jolt, sparks, face hit.
- `Effects/CollisionFX.luau`: the thud, 0.08-0.6 volume over closing 16-120 (exponent 1.8), 1.5 s
  cooldown, other karts at half volume.
- `Effects/RubFX.luau`: the held scrape, silent below intensity 0.35, max 0.18, others at 40%.
- Tilt: see [kart-health.md](kart-health.md#tilt).

## Slipstream (`Kart/Sim/Step/Slipstream.luau`)

Behind a kart travelling your way (at least `DraftLeadSpeedShare` of your speed), inside a pocket from
`DraftMinGap` to `DraftRange` studs ahead that is `DraftWidth` half-wide plus `DraftSpread` per stud:

- A charge fills over `DraftChargeSeconds` and pays up to `DraftMaxBonus` top speed, scaled from
  `DraftFarShare` at the far end to full tucked in.
- Leaving the pocket fully charged fires `DraftSlingshotBonus`, fading at `DraftFadePerSec`.
- It only ever brings you ALONGSIDE: the kart that gave the tow is remembered (`KartContactInfo.source`),
  and once your front edge is one kart length past its front edge (`PASS_CLEAR_LENGTHS`) the charge drops
  and the bonus fades at `DraftFadePerSec`. If that kart leaves range, the same fade applies.
- `DraftGraceSeconds` forgives weaving so the slingshot doesn't fire early.
- A teammate tows at `DraftAllyShare`, so drafting pulls you onto the other side, not through your own.

| Knob | Value |
|---|---|
| `DraftRange` / `DraftWidth` / `DraftSpread` | 280 / 10 / 0.15 |
| `DraftMinSpeed` / `DraftLeadSpeedShare` | 50 / 0.4 |
| `DraftChargeSeconds` / `DraftLoseSeconds` / `DraftGraceSeconds` | 1.1 / 1.5 / 0.5 |
| `DraftFarShare` / `DraftMaxBonus` / `DraftSlingshotBonus` / `DraftFadePerSec` / `DraftRisePerSec` | 0.6 / 16 / 10 / 7 / 9 |
| `DraftAllyShare` | 0.5 (a teammate's pocket, `KartContactInfo.ally`) |

- Runs in each kart's own sim off `world.nearbyKarts`: the driver's client for players, `BotDriver` (via
  `BotContact.nearby`) for bots. Bots draft at `BotConfig.Rivalry.DraftScale` 0.85 of the tow and slingshot
  (via `world.draftScale`); near-symmetric on purpose, so a pass can be answered and the tow draws you
  alongside rather than through.
- The bonus is in `GroundedStep`'s top speed and mirrored in `Kart/TopSpeed`.
- `KartRegistry`'s honest sustained ceiling adds `max(DraftMaxBonus, DraftSlingshotBonus)`, so drafting
  never trips the pose budget.
- Live switch: `workspace.Kart_Slipstream = false`.
- `Effects/SlipstreamFX.luau`: streaks and air rush scale with the tow, turn cyan when the slingshot is
  ready, burst with a boost pop when it fires, and snap off when drawing level cuts the bonus.

## Rules, and the bug behind each

- **Never remove overlap in one tick.** A one-tick pop left the late-drawn other kart overlapping again
  next tick, which popped again: karts "pulsing" inside each other.
- **Fire hits once per episode, never on a cooldown.** Timers re-fired damage, tilt and impacts while two
  karts stayed pushed together; damage past `RollDamage` rolled the kart, so a pinned kart was launched upward over and
  over.
- **Judge a hit on the approach, not on contact that is already resolving.** Separation motion reads as
  closing speed.
- **Push only on real overlap.** Anticipating an approaching kart shoved it across a visible gap.
- **One hitbox for client, bots and server damage.** The server once used the whole model plus 1.5 studs
  of slop and scored hits ~3 studs before the bodies touched.
- **Lead contact by the kart's OWN delay, never `renderDelay()` + ping.** That is the grid's worst delay (one
  stalled kart pins it), so every hitbox sat at the cap, ahead of the server's pose.
- **Don't extrapolate far.** A 0.2 s lead put a human ~28 studs down a line they had already left, and bots
  bumped air.
- **Rolling and wrecked karts are not solid.** A wrecked kart's real body sits hidden at the hit spot and a rolling one tumbles out of control;
  without `NoContactUntil` every path collided with it.
- **Land the opening hit in one tick; relax only what remains.** Removing closing speed over ~5 ticks at half
  share let a kart sink studs into the other first: it read as driving through them.
- **A squeezed kart's pushes may not point into another hull.** Summed per contact, the push off one kart
  drove it into the other, which pushed back: jitter between two karts.
- **Leave tangential speed alone.** Bleeding it made trading paint while overtaking cost the pass.
- **Every new speed bonus goes into `KartRegistry`'s honest ceiling**, or honest drivers get flagged.

## How other games do it

Researched 2026-09-13. Claims marked *inferred* have no primary source.

| Model | Who uses it | Trade-off |
|---|---|---|
| **Server-authoritative, every client predicts and replays** | Rocket League (fixed 120 Hz, input buffering, replayed corrections; [GDC 2018](https://media.gdcvault.com/gdc2018/presentations/Cone_Jared_It_Is_Rocket.pdf)), Photon Fusion Karts ([docs](https://doc.photonengine.com/fusion/current/game-samples/fusion-karts)) | Needs a deterministic, replayable sim. Psyonix: prediction "works well with ball, not as well with cars", corrections are "expensive" — car-vs-car is its weak spot too |
| **Owner-authoritative, each client resolves locally** (ours) | Mario Kart 8 Deluxe (peer-to-peer on Pia; players report hits with no effect, [Kotaku](https://kotaku.com/mario-kart-8-deluxes-got-connection-issues-1794922387)), most Roblox chassis games ([DevForum](https://devforum.roblox.com/t/vehiclescars-driven-by-different-players-fling-sometimes-when-colliding/2791026)); MK DS / KartRider / PGR3 per a forum post, *unverified* ([GameDev.net](https://www.gamedev.net/forums/topic/631479-racing-game-multiplayer-networking-with-physics/4981383/)) | Cheap and responsive; the two screens disagree, which shows up as flings, karts stuck together, one-sided hits |
| **Authority handed to whoever caused the interaction** | Gaffer on Games' networked physics ([article](https://gafferongames.com/post/networked_physics_in_virtual_reality/)) | Conflicts "rare in practice even under significant latency"; needs sequence numbers and an ownership protocol |
| **Ghosting / no collision** | Trackmania (none at all), Forza Motorsport and Gran Turismo Sport (situational) | Kills grief and desync; removes contact gameplay. Players call inconsistent ghosting "unfair" and "floaty" |

**Tricks for feel**: react locally at once (FX, camera, own recoil) without waiting for anyone
([GameDev.net](https://www.gamedev.net/forums/topic/631479-racing-game-multiplayer-networking-with-physics/4981383/));
a few simple hitbox shapes separate from the visual mesh (Rocket League's presets). *Inferred*: fixed
bumper-car impulses instead of continuous correction, a per-pair latch, predicting the other car's reaction.

**Anti-grief — Forza Motorsport "Advanced Ghosting"**
([Update 14 notes](https://forza.net/news/forza-motorsport-update-14-release-notes)) ghosts:
- the FASTER car when a high-speed crash is predicted;
- a car rejoining the track, until it reaches a minimum speed;
- a car that is too slow or stopped;
- a car going the wrong way or at an extreme angle.

Gran Turismo Sport ghosts repeat offenders for a while
([Kotaku](https://kotaku.com/gran-turismo-sport-will-turn-you-into-a-ghost-car-if-yo-1819719751)).
Show ghost state clearly (a translucent car), or it reads as a bug.

### Where we stand, and what is left

Rollback (Rocket League's model) is not realistic for a custom Luau sim, and even it struggles with cars.
We stay owner-authoritative and borrow the rest.

| Idea | Status here |
|---|---|
| React locally at once | Done: impact FX, own recoil, `ContactNudge` predicted push + tip |
| One event per contact, per-pair latch | Done: client episodes, server pair episodes |
| Simple shared hitbox | Done: one chassis box × `KartHitboxScale` on every path |
| Ghost during race start / wreck / roll | Done: `NoBumpUntil`, `NoContactUntil` |
| Ghost after respawn, until up to speed | Done: `KartGhostService` (`respawn`) |
| Ghost wrong-way karts | Done: `KartGhostService` (`wrongWay`). Stopped karts are NOT ghosted: a see-through kart just for standing still read as a bug |
| Ghost a kart whose pose stream is stale (lagging player) | Done: `KartGhostService` (`stale`, humans only) |
| Show ghost state (translucent kart) | Removed: ghosts draw solid, the fade read as a bug |
| Collide against an extrapolated "now" pose instead of the drawn one | Done: contact lead, behind `Kart_ContactLead` |
| Fixed impulse per episode instead of continuous relaxation | Done (2026-09-15): opening bounce by mass share, relaxation after; both clients agree off the same masses |
| Server rewinds the victim to the hitter's render delay | **Tried and removed (2026-09-15)**: a lagging victim was hit at a spot already driven past and felt dragged back |
| Server-validated bump message to the victim (attacker's view wins) | **Not done**: the victim feels it one round trip late, but only one resolver owns the hit |

Suggested order, cheapest first:
1. Ghosting rules: after respawn, wrong way, stale pose (stopped removed). Show the ghost state.
2. Test extrapolated contact against the drawn pose.
3. Only then consider the attacker-owns-the-bump message.

## Ghosting (`Gameplay/KartGhostService.luau`)

On live match layers (and anywhere with `KartHealthAnywhere`), the server sets `Ghosted` / `GhostReason` on a
kart every `EvalInterval`, and every contact path skips a pair where either kart is ghosted: the client
provider (after the `preTickNearby` insert, so ghosts still draft), `BotContact`, and `KartHealthService`.
Ghosts draw solid: nothing fades them.

| Reason | Detected by | Knobs (`KartGhostConfig`) |
|---|---|---|
| `respawn` | `UnstuckTick` / `RespawnedAt` change, or a position jump past what it could drive; held until `RejoinSpeed` | `RejoinSpeed` 70, `RejoinMaxSeconds` 4, `TeleportStuds` 25 |
| `stale` | humans: `KartRegistry.lastPoseAt` older than the limit | `StalePoseSeconds` 0.6 |
| `bumped` | the server's `BumpGhostUntil` stamp on the victim of any damaging kart hit, so the pair separates instead of sticking | `BumpGhostSeconds` 0.75 |
| `recovering` | the server's `RollEndsAt` stamp (KartHealthService `roll`): ghosted from the moment the roll hands control back | `HitGhostSeconds` 1.5 |
| `wrongWay` | travel · `RoadPath.headingAt` below `WrongWayDot` for `WrongWaySeconds` (the navigation arrows' test) | `WrongWayDot` -0.3, `WrongWayMinSpeed` 8, `WrongWaySeconds` 1 |

Switch: `KartGhostConfig.Enabled`, overridden live by `workspace.KartGhost`. Off for any kart whose scene
`Phase` is `PostRace` (win screen and round breaks): the frozen podium karts would read as `stale` / `respawn`.

## Debugging

- `HitLog` (`Kart/Util/HitLog`) reports each ram and kart hit.
- `workspace.Kart_ContactLog = true` (verbose logs) dumps contact geometry per trigger.
- `[StuckDiag]` lines in the client output show what the kart is overlapping when stuck.
- **Contact Debug** (Settings > Karts, `workspace.Kart_ContactDebug`, `Debug/ContactDebug`): fades every kart
  and draws its hitbox where it is drawn (green), where our resolver collides with it (yellow, grey if
  ghosted), our own sim (blue) and, for admins, the pose `KartHealthService` judged (red, streamed at 15 Hz
  by `KartContactDebugService`, inflated by `CONTACT_SLOP`). The readout gives the nearest kart's gaps.
