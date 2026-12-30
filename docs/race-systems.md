# Race systems reference

Every number that decides how a race plays: driving, collision, damage, rolls, wrecks, ghosting,
slipstream, catch-up and the bots. Values were read from the code on 2026-09-13; derived numbers were
computed from them. When you change a value, change it here too.

Narrative docs: [kart-health.md](kart-health.md) (HP, rolls, wrecks), [kart-collision.md](kart-collision.md)
(contact model and the research behind it), [bots.md](bots.md) (bot driving, tiers, racecraft).

Units: speeds are studs/s (the HUD shows the same number as km/h), distances studs, times seconds.
Assumed lap length for lap-fraction knobs: ~3900 studs.

---

## 1. System map

| System | Authority | Main files |
|---|---|---|
| Kart sim (driving) | Driver's client (players), server (bots) | `Kart/Sim/Tick`, `Step/GroundedStep`, `Step/Integrator`, `Sim/Steering`, `Step/KartStepShared` |
| Contact response | Each client on itself; server for bots | `Step/KartContact`, `Views/RemoteContactProvider`, `Round/Bots/BotContact` |
| Predicted reaction | Client (cosmetic) | `Views/ContactNudge`, `Race/KartTiltController` |
| HP, hit events, rolls, wrecks | Server | `Gameplay/KartHealthService`, `Config/KartHealthConfig` |
| Roll / wreck / damage visuals | Every client (cosmetic) | `Race/KartRollController`, `Race/KartWreckController`, `Race/KartDamageController`, `Race/_RiderRagdoll` |
| Ghosting | Server | `Gameplay/KartGhostService`, `Config/KartGhostConfig` |
| Slipstream | Driver's sim | `Step/Slipstream`, `Effects/SlipstreamFX` |
| Catch-up / pack racing | Server | `Round/Catchup` (via LapTracker) |
| Bot pace, racecraft, rivalry | Server | `Round/Bots/BotDriver`, `BotPilot`, `BotGovernor`, `Config/BotConfig` |
| Speed anti-cheat ceiling | Server | `KartService/Registry` |

## 2. Switches

| Switch | Type | Default | Effect |
|---|---|---|---|
| `KartHealthConfig.Enabled` / `workspace.KartHealth` | config / live attr (attr wins) | on | HP, damage, tilt, rolls, wrecks, pack racing |
| `KartHealthConfig.InTutorial` / `InTraining` | config | on / on | HP in the tutorial match / training layer |
| `workspace.KartHealthAnywhere` | live attr | off | HP also in the lobby (testing) |
| `KartGhostConfig.Enabled` / `workspace.KartGhost` | config / live attr | on | Situational ghosting |
| `workspace.Kart_Slipstream` | live attr | on | Slipstream (players and bots) |
| `workspace.Kart_ContactLead` | live attr | on | Collide against the led "present" pose |
| `workspace.Kart_SteerRateMul` | live attr | 1.25 | Global steering rate multiplier |
| `workspace.Kart_TopSpeedScale` | live attr | 0.8 (Tuning) | Hidden top-speed cut, all karts |
| `BotConfig.Racecraft.Enabled` / `Rivalry.Enabled` / `Pressure.Enabled` | config | on | Bot defend/attack/shove; rival-aware casting; in-race pressure read |
| `Profile.racecraft`, `Profile.rivalry`, `Profile.lateFade` | per bot profile | 1 / on / on (off for `beginners`) | Per-mode opt-outs |

## 3. Test commands (`/kh`, admin)

`/kh` status · `/kh on|off` · `/kh anywhere [on|off]` · `/kh hp <n>` · `/kh hit <dmg>` · `/kh heal` ·
`/kh wreck` · `/kh roll [1-6]` (6 = Inferno). Targeted commands take `[player|all]` (`all` = every kart on your layer).

---

## 4. Driving

### Top speed

```
top = (BaseTopSpeed + boost + drift + sustain + catchup + draft) * coinFactor * surfaceMult
```

| Term | Value | Source |
|---|---|---|
| `BaseTopSpeed` | 138 × `TopSpeedScale` 0.8 = **110.4** | `KartConfigs/Default`, `Tuning`, applied in `KartConfigs/init` |
| boost (drift release) | +18 / +32 / +46 / +63 for 1.5 / 2.0 / 2.8 / 3.5 s | `DriftReleaseBoost{1..4}Magnitude/Duration` |
| drift (while drifting) | +4 +2 per tier (`DriftTopSpeedBonus`, `…PerTier`) | Default |
| sustain | +28 after 1.2 s at ≥ 99% of the natural cap (`SustainBoost*`) | Default |
| catch-up | up to +45 (see §11) | `Round/Catchup` |
| draft | up to +8 (+4 behind a teammate), slingshot +6 (see §10) | `Tuning.Draft*` |
| coinFactor | 1 + coins × 0.015, max 10 coins = ×1.15 | `CoinTopSpeedBonusPerCoin`, `MaxCoins` |
| surfaceMult | road 1, off-road 0.55 | `Tuning.DefaultOffRoadSpeedMult` |

### Acceleration

`accel = BaseAccel 23 × lerp(ACCEL_LAUNCH_MULT 2.4, ACCEL_TOP_MULT 1.5, v/top)` (`KartStepShared`),
× `DriftAccelMult` 1.15 while drifting, × (1 + catchupAccel). Boosts use `BoostAccelLaunchMult` 4.5 /
`BoostAccelTopMult` 1.8. Computed (no drag on throttle):

| Span | Time | Was (ACCEL_TOP_MULT 0.5) |
|---|---|---|
| 0 → 50% | 1.11 s | — |
| 0 → 90% | **2.20 s** | 3.15 s |
| 0 → 99% | 2.47 s | ~4.0 s |
| 50 → 90% (after a hit) | 1.09 s | 1.88 s |
| 55 → 90% (after a wall bounce) | 0.96 s | — |

Accel is 55.2 at launch and 34.5 near the cap. `RollingFriction` 45, `ReverseTopSpeed` 100.

### Steering

`yawRate = lerp(LowSpeedYawRate 1.65, HighSpeedYawRate 1.2, (v/top)^SteerCurveExp 0.85) × clamp(v/YawRateRampSpeed 14) × STEER_RATE_MUL 1.25` rad/s.

| Speed | Turn rate | Turn radius |
|---|---|---|
| 14 | 113°/s | 7 |
| 30 | 108°/s | 16 |
| 55 | 100°/s | 31 |
| 80 | 94°/s | 49 |
| 110 (top) | 86°/s | 73 |
| 150 (boosted) | 86°/s | 100 |

Input response: gamepad `STEER_RESPONSE_RATE` 26/s; keyboard `KEY_STEER_ATTACK` 5.5/s (~0.18 s to full
lock), `KEY_STEER_RELEASE` 14/s. Airborne yaw × `AirYawRateMultiplier` 0.4.

### Drift

| Knob | Value |
|---|---|
| `DriftMinSpeed` | 4 |
| `DriftMaxSlipAngle` | 15° (tame mobile drift keeps 10°) |
| `DriftSteerInwardMul` / `NeutralMul` / `OutwardMul` | 1.0 / 0.4 / 0.15 (steer picks the arc: tight / medium / wide, never straight), eased over `DRIFT_BLEND_TAU` 0.12 s (`GroundedStep`); body drawn a further 18° into the slide (`ChassisTilt.DRIFT_YAW_DEG`, visual only) and hopped on entry (`ChassisTilt.DRIFT_ENTRY_HOP` 20 studs/s into the jolt spring, visual only) |
| `DriftChargeRate` / `DriftChargeNeutralScale` | 150/s / 0.75 (rate scales with inward steer; straight or outward earns 75%) |
| Tier thresholds | 90 / 200 / 420 / 700 |
| Charge time, full steer in | **0.60 / 1.33 / 2.80 / 4.67 s** |
| Charge time, straight or steering out | 0.80 / 1.78 / 3.73 / 6.22 s |
| Drift bar (`DriftBoost.REVEAL_DELAY`) | hidden for the first 2 s of a slide; the charge runs from the first tick |
| Chain | +5 per link, max 3 links, within 4 s, from tier 1 |
| Flip | `DriftFlipSteerThreshold` 0.55, hold 0.1 s, ease 0.06 s (`Kart_DriftFlip` default on, uncommitted) |
| Release / exit | `DriftReleaseTau` 0.07, `DriftExitTau` 0.12, `DriftExitAlignBias` 0.5 |

### Walls (`Tuning`, `Wall/WallBounce`)

| Knob | Value |
|---|---|
| `WallBounceMinSine` | 0.64 (bounce only past ~40° incidence; shallower scrapes) |
| `WallBounceMinApproach` | 6 |
| `WallBounceKeepSpeed` | 0.55 |
| `WallBounceStunTicks` | 6 (~0.1 s) |
| `WallScrapePerSec` | 1.2 |
| `WallSlideCollapseFraction` | 0.25 |
| `WallFxMinImpactSpeed` | 22 |

Speed lost at 110 (computed from the wall model): 10° graze ~2% (held 1 s: 19%); 20° graze ~7% (held 1 s:
34%); 35° ~19% (scrape; was a 76% bounce); 45° ~49% (bounce; was 76%).

---

## 5. Speed ceiling (anti-cheat, `KartService/Registry`)

```
honestSustained = (base + SustainBoostMagnitude + max(DraftMaxBonus, DraftSlingshotBonus) + Catchup.MAX_BONUS) × maxCoinFactor × HONEST_SLOP
honestPeak      = honestSustained + max(ABILITY_BOOST_MAX, DriftReleaseBoost3Magnitude) × maxCoinFactor × HONEST_SLOP
plausibleTopSpeed = max(honestPeak, base × SPEED_HEADROOM)
sustainedTopSpeed = max(honestSustained, base × sustainedHeadroom)
```

`HONEST_SLOP` 1.05, `ABILITY_BOOST_MAX` 52, `SPEED_HEADROOM` 2.0, `SUSTAINED_HEADROOM_DEFAULT` 1.6
(`workspace.Kart_SustainedHeadroom`), `Catchup.MAX_BONUS` 45. Default kart: **sustained 231,
plausible 294** (was 246 / 308). Any new speed bonus must be added here, or honest drivers get flagged.

---

## 6. Collision

### Per-tick pipeline (client, own kart)

1. `RemoteContactProvider.captureContacts`: re-position every neighbour, skip the ones that must not
   touch, lead the contact pose, fill `preTickContacts` + `preTickNearby`.
2. `Slipstream.step` reads `nearbyKarts`.
3. `KartContact.resolve`: overlap → separation, closing removal, shove, episode FX, ram.
4. `OwnKartView` publishes FX (`impactReaction`, CollisionFX, RubFX) and the pose.

A pair is skipped when: different layer, `Parked`, both in `Effect_NoCollide_Until`, either `Ghosted`,
either inside `NoContactUntil`, or the other kart's hull does not overlap in height (airborne, levitate).

### Resolver (`Tuning`)

| Knob | Value | Meaning |
|---|---|---|
| `KartHitboxScale` | 0.82 | Footprint = chassis bounds × this, on every path |
| `KartContactRelaxTau` | 0.08 | Overlap drains 18.8% per tick, 95% in 0.24 s |
| `KartContactHardTau` / `KartContactSlop` | 0.03 / 0.5 | Overlap past 0.5 studs drains 42.7% per tick |
| `KartContactRestitution` | 0.35 | Episode's first tick removes closing × mass share × 1.35 at once (equal karts: 67.5%) |
| `KartBounceMaxGain` | 8 | Speed a bounce may add (rear-ended kart) |
| `KartContactSelfShare` | 0.7 | Least share of the separation each client takes on itself |
| `MaxSeparationPush` | 2.5 | Penetration counted per contact |
| `KartContactVelTau` | 0.035 | Closing speed drains 38% per tick, 95% in 0.105 s (was 0.05) |
| `KartShoveGain` | 3.6 (was 2.6) | Sideways shove from what the OTHER kart drove in with |
| `KartSlidePushPerSec` | 220 | Cap on the whole push per second (swept) |
| `KartImpactClosing` | 16 (was 25) | Closing needed for hit FX at episode start |
| `KartContactReleaseSeconds` | 0.25 | Apart this long ends a client episode |
| `KartRubFullClosing` | 22 | Scrape loudness reference |
| `KartContactLeadMax` | 0.15 | Cap on the contact lead (each kart's own drawn delay) |
| `RemoteKartNet.NEAR_LEAD_*` | full ≤ 40 studs, none ≥ 120, ≤ 0.15 s, τ 0.2, only above 5 studs/s | Near rivals are DRAWN at the present so the hit is seen where it resolves (`Kart_NearLead`) |

`KartContact` constants: `RAM_KNOCKBACK` 95, `RAM_SEPARATION` 1.2, `RAM_VICTIM_STUN` 14 ticks,
v2 `RAM_KNOCKBACK_PER_CLOSING` 1.4 clamped 35–110 with `RAM_VICTIM_STUN_V2` 3, `RAM_MAX_SPEED_GAIN` 15,
`RAM_REFRACTORY` 1.2, `RUB_PER_STUD` 0.5.

### Who is seen where

| Where | Knob | Value |
|---|---|---|
| `RemoteContactProvider` | `SNAP_MAX_AGE` | 0.25 (older pose → fall back to the Body) |
| | lead | `renderDelay() + ping/2`, ≤ 0.15, only above `LEAD_MIN_SPEED` 5, yaw ≤ `LEAD_MAX_YAW` 20° |
| | `PING_SAMPLE_SECONDS` | 0.5 |
| | query radius | hull + margin + 150 (sized for the slipstream pocket) |
| `BotContact` | `NEAR_STUDS` | 40 (contact broad phase) |
| | `MAX_LEAD_SECONDS` | 0.1 (humans carried forward by pose age) |

### Predicted reaction (`Views/ContactNudge`)

| Knob | Value |
|---|---|
| `STUDS_PER_CLOSING` / `MAX_STUDS` | 0.04 / 2.5 |
| `RISE_TAU` / `DECAY_TAU` / `LIFETIME` | 0.05 / 0.3 / 1.2 |
| `PREDICTED_TIP_WINDOW` | 0.8 (server tilt for the same kart skipped) |

The offset peaks at 62% of its size 0.11 s after contact (60 closing, full side hit: 1.5 studs).

### Collision FX

| File | Knob | Value |
|---|---|---|
| `Effects/CollisionFX` | `SOFT_IMPACT` / `HARD_IMPACT` | 25 / 120 |
| | `MIN_VOLUME` / `MAX_VOLUME` / `VOLUME_CURVE` | 0.08 / 0.6 / 1.8 |
| | `REMOTE_VOLUME_SCALE` | 0.5 |
| | `OWN_ROLLOFF_MIN` / `REMOTE_ROLLOFF_MIN` | 30 / 12 |
| | `COOLDOWN_S` | 1.5 |
| `Effects/RubFX` | `MAX_VOLUME` / `AUDIBLE_FROM` / `REMOTE_VOLUME_SCALE` | 0.18 / 0.35 / 0.4 |
| | `MAX_RATE` / `RELEASE_PER_SEC` / pitch | 26 / 3.5 / 0.85–1.15 |

Thud volume by closing: 16 → 0.08, 40 → 0.12, 60 → 0.19, 80 → 0.30, 100 → 0.43, 120+ → 0.60.

---

## 7. Hit events and damage (server, `KartHealthService`)

### Pair episodes

| Knob | Value | Meaning |
|---|---|---|
| `PairApproachStuds` | 6 | Within hull + this, the approach closing speed is recorded |
| `PairReleaseMargin` | 1.5 | Must be this far past the hulls to count as apart |
| `PairReleaseSeconds` | 0.3 | …for this long before the pair re-arms |
| `CONTACT_SLOP` | 0.75 (was 0.25) | Added to the hull reach for "touching"; still inside the bodywork the 0.82 hitbox trims |
| `BROAD_STUDS` | 40 | Pair broad phase |
| `MAX_LEAD_SECONDS` / `MAX_POSE_AGE` | 0.1 / 0.5 | Human pose lead; staler poses are skipped |
| `LAYER_RECHECK_SECONDS` / `NOT_LIVE_RECHECK_SECONDS` | 5 / 0.5 | How often a layer's "live (tutorial per InTutorial)" is re-read; a not-live answer is re-read fast so round 1 is never dead |

On first overlap the pair fires ONE event, judged on `impact = max(closing now, approach)`: tilt (if
impact ≥ `TiltMinClosing`), then an impact roll check for each kart (§8), then damage.

### Damage

```
damage = HitFloorDamage 10 + HitDamage 45 × min(impact / HitRefSpeed 160, 1.5)^HitClosingExponent 0.8
         × clamp(hitterSpeed / 160, 0, 1.5)^HitSpeedExponent 2.5          -- ≤ MaxHP; 0 under TiltMinClosing 5
```

Impact alone (the speed difference along the normal) read race-pace hits as nothing: 160 into 140 is 20. The
hitter's own speed now carries the amount, and any contact that tips a kart deals the floor. A pair
`MaxHP` 130, `PlayerDamageTaken` 1 (players and bots equal). Hits to wreck from 130 HP: rear bump 160→140 (18.5) 8; side swipe (25.3) 6; T-bone 160 (55) 3; nitro ram 230 (67.5) 2. HP resets on `Parked` (round regrid, spawn).
re-touching within `RehitFloorSeconds` 1.5 gets no floor (rubbing = one hit). `KnockedGraceSeconds` 2.5:
bot off-road/wedge/no-progress rescues and the tutorial stall rescue ignore a recently hit or rolled kart.

| Hit | Impact | Damage (was: MinClosing 12 / FullClosing 150 / exp 1.15 / MinHitDamage 5) | Damage | Hitter |
|---|---|---|---|---|
| Side rub, 160 vs 155 | ~6 | 5 | 13.3 | 4.0 |
| Rear bump, 160 into 140 | 20 | 5 | 18.5 | 5.6 |
| Rear bump, 120 into 100 | 20 | 5 | 14.2 | 4.2 |
| Side swipe, 160 at 15° | 41 | 16.9 | 25.3 | 7.6 |
| Converging at 30°, 160 vs 160 | 83 | 46.4 | 36.6 | 11.0 |
| T-bone at 160 | 160 | 100 | 55.0 | 16.5 |
| Nitro ram, 230 into 160 | 70 | 36.9 | 67.5 | 20.3 |
| T-bone at 230 | 230 | 100 | 100 | 30 |

- A kart from 130 HP goes down in ~6–8 normal hits or 3 hard ones.
- The kart that drove in takes `HitterShare` 0.3 of it.
- A **damage roll** needs one hit ≥ `RollDamage` 65 (was 75): a nitro ram, or a T-bone at ~175+.

### Knock

`studs = min(impact × KnockStudsPerClosing 0.1, KnockMaxStuds 6) × side-on share × drive-in share`, along
the victim's flank only, landed over `KnockSeconds` 0.25 (`Effects.shove`, order 73, carried into
`KartContact`'s swept push, steering × 0.6 per tick while it lands). The kart that drove in takes
`HitterKnockShare` 0.35 of its own; `KnockMinStuds` 0.3 floor.

Sideways displacement of a side-hit victim over 0.5 s (computed: contact shove summed over the decaying
closing, both karts equal mass, full drive-in share):

| Closing | Shove before (gain 2.6) | Shove now (3.6) | Knock | Total now |
|---|---|---|---|---|
| 20 | 2.3 | 3.2 | 2.0 | 5.2 |
| 40 | 4.6 | 6.3 | 4.0 | 10.3 |
| 80 | 9.2 | 12.7 | 6.0 | 18.7 |
- Abilities: Bomb Throw `BlastDamage` 60 (35% at the radius edge) plus a pop (`BlastPopUpStudsSec` 34, out 16) and a 0.75 speed ceiling for 1.2 s, all scaled by the falloff; Black Hole `CollapseDamage` 35.
- Regen: +`RegenPerSecond` 1.5 after `RegenDelay` 7 s: 65 → 130 HP takes ~43 s.
- Wall crash (server, `checkCrash`): `CrashDamage` 70 × clamp((into − 70) / 160)^1.3, `CrashCooldown` 0.6, no roll. Speed lost straight into the wall ≥ `CrashWreckSpeed` 150 wrecks outright (head-on at 160+, ~60° at 175+).
  Into 80 / 100 / 130 / 160 / 200 / 230 → 2 / 8 / 20 / 33 / 53 / 70. Gate: Δv ≥ 35 within 0.3 s AND a Probes-group
  wall face ahead (reach speed × gap + half length + 4). Skipped: kart contact 0.5 s, teleport, `recentlyKnocked`,
  velocity effects, immunity/ghost/roll/wreck.
- Explosive barrel: `BarrelDamage` 45 centre → 15 at the 34-stud edge (`BarrelEdgeShare` 0.33), via `KartDamage.hit`.
- Rocket ability: `RocketDamage` 45 per blast (victim-reported, `KartHealthService`), plus a speed cap of 58% top speed for 1.8 s (`RocketLauncher.HitCapFactor` / `HitCapSeconds`).

### Tilt

| Knob | Value |
|---|---|
| `TiltMinClosing` / `TiltFullClosing` / `TiltMinAmount` | 5 / 50 / 0.15 (was 8 / 80) |
| amount | (0.35 + 0.65 × strength) × side-on share × share the other kart drove in |
| `ChassisTilt.TIP_FREQ` / `TIP_ZETA` / `TIP_KICK` | 1.8 Hz / 0.3 / 10 rad/s (was 8.5) |
| `TIP_MAX` / `TIP_BUSY` | 35° / 12.25° (a new kick is ignored while past this) |
| `KartTiltController` | `STALE_SECONDS` 0.5, own-kart shake `OWN_SHAKE` 0.35 × amount |

A full kick peaks at ~34° after 0.12 s (was 29°). Side-on peak by closing: 10 → 14° (was 11°), 20 → 19° (13°),
30 → 24° (16°), 50 → 34° (21°).

---

## 8. Rolls

### Triggers (`KartHealthService.impactRoll`, `damage`)

A kart rolls at most once per pair episode, and never while ghosted, immune, hidden (`NoContactUntil`) or
already rolling (the pair only resolves `contactable` karts; `roll` ignores a kart mid-roll).

- **Impact roll** (`KartHealthConfig.rollsOnImpact`, shared by server and client prediction): the kart that
  drove in (speed `a` ≥ `RollMinAttackerSpeed` 120) rolls the other one when
  `min(drove, impact) ≥ (RollImpactRear 90 + (RollImpactSide 70 − 90) × side-on share) × sqrt(RollRefSpeed 160 / a)`.
- **Damage roll**: one hit ≥ `RollDamage` 65 (a nitro ram at 230 into 160, or a T-bone at ~175).

| Attacker speed | 120 | 140 | 160 (full) | 190 | 230 (nitro/drift) |
|---|---|---|---|---|---|
| Closing needed, rear ram | 104 | 96 | 90 | 83 | 75 |
| Closing needed, T-bone | 81 | 75 | 70 | 64 | 58 |
| Rear ram rolls a kart doing ≤ | 16 | 44 | 70 | 107 | 155 |
| Swerve angle that rolls a kart alongside | 42° | 32° | 26° | 20° | 15° |

So pack bumps and side rubbing at full speed never roll; a roll takes a real T-bone (26°+ at 160), ramming a
slow kart, or a nitro kart ramming one at race pace, and nothing under 120 rolls anyone.

**Prediction.** The attacker's client runs the same rule on its own velocity and the drawn victim
(`RemoteContactProvider.onContactPush` → `KartRollController.predict`) and starts the tumble that frame. The
server's `RollAt` confirms it (`PREDICT_REPLAY_SECONDS` 3 blocks a replay; inside `ADOPT_BEFORE_SHARE` 0.15 of
the roll the prediction adopts the server's variant, side and clock); with no stamp inside `CONFIRM_SECONDS` 0.6
it unwinds upright over `CANCEL_SECONDS` 0.3.

### In place: no copy, no teleport

The kart is never hidden or moved by a roll; teleport/respawn is for wrecks (0 HP) only. The server stamps
`RollVariant`, `RollSpeed` (forward speed at the hit), `RollSide` (`rollSide`: +1 shoved toward its right),
`RollEndsAt` / `NoContactUntil` = `RollAt` + `seconds`, and dazes it for `seconds` (`Effects.daze`, kind order
71): throttle held, steer 0, no brake or drift, speed ceiling eased linearly from `RollSpeed` to × `RollKeepSpeed`
0.6. So the sim keeps the kart moving along its heading, slower (160 → 96 over the roll), and its walls and road
decide where it ends; every viewer sees the same position. At `seconds` it gets `RollShieldSeconds` immunity
(skipped if it wrecked, parked or rolled again).

### Variants (`KartHealthConfig.RollVariants`)

| # | Name | seconds | axis | turns | hops | hop (studs) | bounce |
|---|---|---|---|---|---|---|---|
| 1 | Tumble | 1.7 | roll | 2 | 3 | 5 | 0.5 |
| 2 | Cartwheel | 1.75 | flip | 2 | 3 | 6 | 0.5 |
| 3 | Pinball | 1.6 | tumble | 2 | 4 | 5 | 0.6 |
| 4 | Helicopter | 1.75 | flat | 3 | 2 | 7 | 0.45 |
| 5 | Pancake | 1.7 | roll | 1 | 2 | 3.5 | 0.4 |
| 6 | Inferno | 1.75 | tumble | 2 | 3 | 9 | 0.5 |

Variant 6 is `explosive`: never random (`randomRollVariant` draws 1–5); picked whenever a roll leaves the kart
alive under `ExplosiveRollBelow` 33 HP (collision damage is applied before the roll is judged), or by `/kh roll 6`.

Turns at a speed (`rollTurns` = round(turns × clamp(speed / `RollTurnSpeed` 140, 0.5, 1.5)), min 1):

| Variant `turns` | 60 | 100 | 140 | 160 | 230 |
|---|---|---|---|---|---|
| 1 | 1 | 1 | 1 | 1 | 2 |
| 2 | 1 | 1 | 2 | 2 | 3 |
| 3 | 2 | 2 | 3 | 3 | 5 |

Axes in Body space (forward −X, world-right −Z): roll = X (sign −side, tips toward the shove), flip = Z (nose
over), flat = Y (sign side), tumble = unit(−side, 0.6, 0.35·side).

### Client (`Race/KartRollController` → `ChassisTilt.roll`)

| Group | Knobs |
|---|---|
| Turn | smootherstep over `seconds` (zero angular speed at both ends); rotation about the chassis-bounds centre |
| Hops | parabolas between `HOP_FROM_SHARE` 0.08 and `HOP_TO_SHARE` 0.78 of `seconds`; hop k is `hop` × bounce^(k−1) high and lasts ∝ bounce^((k−1)/2) |
| Ground | lifted by the turned chassis box's lowest corner minus its half height, so it never sinks |
| Render | offset composed over the surface tilt in ChassisTilt's single Body write, ahead of its LOD throttle; the pivot stays yaw-only, so KartCamera is untouched |
| Landings | `Car Slam` 0.35 + 0.55 × bounce^(k−1), pitch +`LAND_PITCH_STEP` 0.07 each; dust ring to `DUST_STUDS` 16; own kart `LAND_SHAKE` 0.6 × the same fade |
| Scrape | up vector Y < `SCRAPE_UPRIGHT` 0.35 and hop < `SCRAPE_MAX_HOP` 0.3 and speed > `SCRAPE_MIN_SPEED` 10; volume `SCRAPE_VOLUME` 0.7 × clamp(speed / `SCRAPE_FULL_SPEED` 60, 0.2, 1); sparks at the chassis bottom |
| Start | `Tire Screech`, own kart `HIT_SHAKE` 0.4 |

| Variant | Downtime (`seconds`) | No contact incl. `recovering` ghost |
|---|---|---|
| Tumble | 1.7 s | 3.2 s |
| Cartwheel | 1.75 s | 3.25 s |
| Pinball | 1.6 s | 3.1 s |
| Helicopter | 1.75 s | 3.25 s |
| Pancake | 1.7 s | 3.2 s |
| Inferno | 1.75 s | 3.25 s |

---

## 9. Wrecks and ghosting

### Wreck timeline (from the server's `WreckedAt`)

| t | Event |
|---|---|
| 0 | Opening boom (0.6 scale); `WreckSpeed` = max(speed × `WreckLaunchScale` 1.15, `WreckMinSpeed` 120); daze easing to `WreckKeepSpeed` 0.9 (~280 studs at 160) for `WreckBlastSeconds` 1.6, `NoContactUntil` 3 s; `WreckRespawn` cleared |
| 0 → 1.6 | Kart carries on down its road tumbling (`WreckTumble`: flip, 3 turns, hops 11 studs × 0.45, 1.75 s, fire trail, pop on first landing); own camera stays on it (KartCamera) |
| 1.6 | Blast where it stopped: full boom, debris burst, rider ragdoll; server stun to a stop (until 2.7); respawn point computed and stamped `WreckRespawn`; own camera claim starts |
| 1.6 → 2.08 | Rider flails every `WreckFlailInterval` 0.18; own camera orbits the body |
| 2.08 → 3.0 | Delivery kart (`_WreckDelivery`) drives in along the racing line from `WreckDeliveryStuds` 110 behind the stamped point (~0.92 s, surging +15 mid-run, settling to `RespawnSpeed` 110). Own camera: springs from the blast orbit to a side spot beside the road near the stamp (`SIDE_SPOTS`, both sides, Probes + world line of sight to the landing and the incoming start, headroom) and pans with the arriving kart, aim led by its velocity; no clear spot = raised chase behind it (18 back, 10 up) |
| 2.45 → 3.0 | Rider leaps in (`RiderRagdoll.jumpInto`, `WreckJumpSeconds` 0.55, apex `WreckJumpApex` 10, one flip), landing on the delivery kart as it arrives; the flail stops as it starts. Own camera: aim moves to the rider/kart midpoint while the side lens creeps `SIDE_DOLLY` 25% toward the landing |
| 3.0 | Server respawn onto the stamped point at `RespawnSpeed` 110, `RespawnedAt`, HP full, `ImmunitySeconds` 3, speed floor 0.6 s |
| 3.0 → 3.15 | Arrival: dust ring, boost puff, tire screech + landing slam, suspension dip, own camera shake 0.25; the copy rolls `SWAP_SECONDS` 0.15 over the hidden real kart, then swaps (no delivery kart: the arc-back, `DropInSeconds` 0.45, `WreckDropArc` 8) |
| 3.15 → 4.15 | Own camera: at the swap the wreck lens lets go and KartCamera.handoff(1) lerps from the side shot straight onto its own live chase pose: ONE transition, nothing settles after |
| 3.0 → 4.5 | Own client auto-drives (`WreckAutoDriveSeconds` 1.5: throttle held, steering down the road; casts blocked); the camera is back on KartCamera by ~4.1. Hands-off ~4.5 s; the claim runs ~2.3 s from the blast, under KartCamera's 5 s `STALE_HOLD` |

Other wreck knobs: `WreckEjectUp` 95, `WreckEjectOut` 30, `WreckEjectSpin` 14, `WreckBounce` 0.6,
`WreckFlailImpulse` 40, `WreckHatPop` 45, `WreckDebrisMax` 14, `WreckDebrisSpeed` 55,
`WreckDebrisLife` 4.5; controller `PEAK_STUDS` 34, `CAM_FAR` 30, `CAM_NEAR` 13, `CAM_UP` 10,
`CAM_ORBIT` 0.6, `CAM_TAU` 0.18, `LOOK_TAU` 0.1, `HANDBACK_BACK` 16, `HANDBACK_UP` 6. The own-camera claim (blast to
the end of auto-drive) must stay under KartCamera's 5 s `STALE_HOLD`.

Respawn point (`KartHealthService.wreckSpawn`, position + road anchor captured before the fling): on the
road it is the wreck position projected onto the racing line (4 segments behind to 1 ahead of the
anchor), `WreckRespawnBackStuds` 10 back, side offset kept up to `WreckRespawnLateralMax` 12, stepping
`WreckRespawnClearStuds` 7 per lane (±2 lanes) off another kart, lift ≤ 3. "On the road" = ≤
`WreckRespawnRoadStuds` 35 flat off the line and ≤ `WreckRespawnDropStuds` 20 below it (players also:
above the fall plane, outside kill volumes). Off the road: the rescue anchor node, as before.

### Ghost rules (`KartGhostConfig`, evaluated every `EvalInterval` 0.2 s)

| Reason | Rule | Knobs |
|---|---|---|
| `recovering` | For `HitGhostSeconds` after a roll's `RollEndsAt` | 1.5 |
| `respawn` | After `UnstuckTick` / `RespawnedAt` change or a jump > `TeleportStuds` + travel, until speed ≥ `RejoinSpeed` or `RejoinMaxSeconds` | 70 / 4 / 25 |
| `stale` | Human whose last pose is older than `StalePoseSeconds` | 0.6 |
| `wrongWay` | travel · road heading < `WrongWayDot` for `WrongWaySeconds`, above `WrongWayMinSpeed` forward (reverse gear never counts) | −0.3 / 1 / 8 |

Ghosts draw solid (a see-through kart read as a bug) and skip all contact but still leave a slipstream pocket. Nothing is ghosted while the scene's `Phase` is
`PostRace`: the frozen clients stop posing (`stale`) and the podium teleport reads as a `respawn`.

---

## 10. Slipstream (`Tuning.Draft*`, `Step/Slipstream`)

| Knob | Value |
|---|---|
| `DraftMinGap` / `DraftRange` | 4 / 280 (was 150; `RemoteContactProvider`'s query radius follows it) |
| `DraftWidth` / `DraftSpread` | 10 + 0.15 per stud (half-width; was 8 + 0.18) |
| `DraftMinSpeed` / `DraftLeadSpeedShare` | 50 / 0.4 |
| `DraftChargeSeconds` / `DraftLoseSeconds` / `DraftGraceSeconds` | 1.1 / 1.5 / 0.5 (was 1.4 / 0.8 / 0.3) |
| `DraftFarShare` | 0.6 (tow at the far end) |
| `DraftMaxBonus` / `DraftSlingshotBonus` / `DraftFadePerSec` | 16 / 10 / 7 (was 10 / 6 / 14): a 10 slingshot lasts ~1.4 s |
| `DraftRisePerSec` | 9 (was 6; the bonus climbs to what the draft is worth, never steps) |
| `DraftAllyShare` | 0.5: a teammate's pocket (`KartContactInfo.ally`, `Karts.areAllies`, never in FFA) tows at half |
| Bots | × `BotConfig.Rivalry.DraftScale` 0.85 |

Full charge, `tow = FarShare + (1 − FarShare) × (1 − (d − MinGap) / (Range − MinGap))`:

| Distance behind | Pocket half-width | Tow | Player bonus (enemy / ally) | Bot bonus (enemy / ally) |
|---|---|---|---|---|
| 4 | 10.6 | 1.00 | 16 / 8 | 13.6 / 6.8 |
| 30 | 14.5 | 0.96 | 15.4 / 7.7 | 13.1 / 6.5 |
| 60 | 19.0 | 0.92 | 14.7 / 7.4 | 12.5 / 6.2 |
| 120 | 28.0 | 0.83 | 13.3 / 6.7 | 11.3 / 5.7 |
| 200 | 40.0 | 0.72 | 11.5 / 5.7 | 9.7 / 4.9 |
| 280 | 52.0 | 0.60 | 9.6 / 4.8 | 8.2 / 4.1 |

Raised so a same-speed kart ahead can actually be caught and passed. Pass timings have not been re-measured
since the old ~5 s to draw level from 30 studs (at 10 / 6 / 150).

**The draft carries you a kart length past, then lets go.** While in the pocket the sim remembers which kart
gave the best tow (`KartContactInfo.source`: the probe on the client, the bot inst on the server). Tow itself
only applies while that kart is ≥ `DraftMinGap` 4 ahead. Once out of the pocket, the draft is cut when your
front edge is `PASS_CLEAR_LENGTHS` 1 kart length past its front edge (was: the instant you drew level). The
charge drops and the bonus fades at the plain `DraftFadePerSec` 7/s (no faster cut fade any more). If that
kart leaves `nearbyKarts` the same fade applies. Past that the pass is on pace and line. Same code for players and bots.
`SlipstreamFX`: the rush snaps off with the cut (`set(..., cut)`). `STREAK_RATE` 90, `SLINGSHOT_BURST` 45, `MAX_VOLUME` 0.4, `POP_VOLUME` 0.6, pitch
0.9–1.2 (+0.15 ready), `RISE_PER_SEC` 3, `FALL_PER_SEC` 1.2.

---

## 11. Catch-up, pack racing, late-race fade (`Round/Catchup`)

| Branch | Applies to | Knobs | In studs (3900 lap) |
|---|---|---|---|
| Pack (karts with `KartHealthOn`) | measured against the MIDDLE ENEMY | `PackDeadzoneLaps` 0.008, `PackFullGapLaps` 0.06 (smoothstep), `PackMaxBonus` 35, `PackTailBonus` 10 | starts 31 behind, full at 234 |
| Leader cut | a kart ahead of EVERY enemy | `PackMaxPenalty` 18 at `PackPenaltySlew` 3/s | reaches −18 in 6 s |
| Normal | against the lead enemy | `DEADZONE_LAPS` 0.008, `FULL_GAP_LAPS` 0.07 (smoothstep), `MAX_TOP_SPEED_BONUS` 35, `TAIL_RANK_BONUS` 10, `MAX_ACCEL_BONUS` 0.8 | starts 31 behind, full at 273 |
| Far (really behind) | both, on top of either band, off the gap to the LEAD enemy | `FULL_GAP_LAPS` 0.07 → `FAR_GAP_LAPS` 0.2 (smoothstep), `FAR_BONUS` 25, `FAR_ACCEL_BONUS` 0.4 | starts 273 behind, full at 780 |
| Rates | both | rise `BONUS_RISE_PER_SEC` 7 (was 5), `ACCEL_RISE_PER_SEC` 0.2; fall `BONUS_SLEW_PER_SEC` 16, `ACCEL_SLEW_PER_SEC` 0.3 | +35 in 5 s, +60 in 8.6 s, back to 0 in 2.2 s |

| Studs behind | 25 | 50 | 100 | 150 | 200 | 270 | 400 | 600 | 780 |
|---|---|---|---|---|---|---|---|---|---|
| Pack bonus | 0 | 0 | 6 | 20 | 32 | 35 | 39 | 53 | 60 |
| Normal bonus | 0 | 0 | 4 | 15 | 26 | 35 | 39 | 53 | 60 |

Pack columns past 270 assume the middle enemy is as far ahead as the lead; last place adds up to `TailBonus` 10 on top.

Teams: every reference (lead, middle, tail share) counts only karts on another `TeamId` (`FFA` = everyone
else), so a teammate ahead never pulls you past rivals behind you. Bots pace against the best rival human
(`BotDriver.pace`), a teammate only when the other side has no human.

Late-race fade: this band and the bots' CHASE (never their easing off) are scaled by
`clamp((LapGoal − leaderLaps) / (LapGoal × LateRaceFadeShare 0.2), 0, 1)`: gone over the last 20% of the
race (2340 studs of a 3-lap race). Governed bots skip Catchup. `Catchup.MAX_BONUS` = 70 (45 + `FAR_BONUS`). The bands are
sized to bring a dropped player back INTO the pack, not through it.

---

## 12. Bots

Tiers, persona, corner solve and `BotSkill` live in [bots.md](bots.md). The race-feel knobs:

### Pace (`BotConfig` default profile)

| Knob | Value | Meaning |
|---|---|---|
| `deadzone` | 0.003 (~12) | Free racing either side of the target |
| `full` | 0.018 (~70, was 0.03 / ~117) | Full ease-off this far ahead of the NEAREST rival human (was the best human) |
| `ChaseReleaseSlew` | 1.6/s | Chase form (above 1) shed once no longer behind; overshoot past the player ~20 studs (was ~70) |
| `fullBehind` | 0.012 (~47) | Full chase this far behind |
| `minForm` / `maxForm` | 0.66 (was 0.78) / 1.4 | Pace range (spent on corners, line and mistakes, not top speed alone) |
| `slew` | 0.35 | Full swing in ~1.7 s |
| `allyGap` / `enemyGap` / `jitter` | −0.004 (~16 back) / 0.002 (~8 up) / ±0.003 (±12) | Teammates trail, opponents sit level to just ahead |
| `chaseBonus` / `chaseAccel` / `allyChaseScale` | 45 / 1.1 / 0.5 | Extra top speed / accel at full chase; a teammate gets half the chase |
| `DriftMatchTier` | 0 (+4, flat drift bonus only) | Permanent "drift-equivalent" bonus |
| `Pressure` | `GainPerSec` 0.003, `RiseSeconds` 3.5, `FallSeconds` 14, `MaxForm` 1.6, `FullBehind` 0.018, `ChaseBonus` 60, `ChaseAccel` 1.3 | Chase ceiling raised against a fast player |

### Racecraft (`BotConfig.Racecraft`)

Aggression = tier level mapped 0–1 (rookie 0, casual 0.23, solid 0.55, ace 0.83, elite 1) × profile
`racecraft`; floor `LevelFloor` 0.2. Bots count other bots at `BotRivalScale` 0.4. No moves inside a corner
tighter than `CalmRadius` 80.

| Move | Knobs |
|---|---|
| Defend | `DefendRange` 45, `DefendMinClosing` 2, `DefendReaction` 0.35, `DefendMaxShift` 7, `DefendCommitSeconds` 1.6 |
| Attack | `AttackRange` 60, `AttackWidth` 9, `AttackPullOut` 22, `AttackClearance` 7, `AttackMaxShift` 10, `AttackCommitSeconds` 2.2 |
| Shove | `ShoveOverlap` 6, `ShoveMinGap` 3.5, `ShoveMaxGap` 9, `ShoveChance` 0.35/s, `ShoveSeconds` 0.45, `ShoveOvershoot` 2.5, `ShoveMinSpeed` 45 |
| Line | `Slew` 9, `ShoveSlew` 26 |
| Strike (enemy humans) | `StrikeMinAggression` 0.3 (× profile `strikeScale`), `StrikeBudget` 5/human/race (`beginners` 2, no ram), `StrikeChance` 0.6/s, `StrikeGrace` 10, `StrikeCooldown` 9, `StrikeHumanGap` 14, `StrikeMinSpeed` 100 |
| Chase boost (`BotConfig.ChaseCast`) | `MinForm` 1.2, `Abilities` NitroBoost: spent only while chasing (cast pass 2), held otherwise; runs even on a muted layer (tutorial round 1) |
| `beginners` stations | `allyGap` 0.005 (~20 ahead, was 0.015 / ~58), `enemyGap` −0.004 (~16 behind, was −0.012 / ~47), `jitter` 0.008 (±31, was ±58): partner-to-opponents spacing ~36 studs (was ~105) |
| Swipe | `StrikeOverlap` 8, `ShoveMinGap` 3.5..`StrikeSideGap` 14, `StrikeOvershoot` 5, `StrikeSeconds` 0.6, `StrikeSlew` 48 |
| Ram | `StrikeRange` 40, `StrikeWidth` 5, `StrikeRamSeconds` 1.4, fires a held `RamAbilities` NitroBoost (+52) |

| Hit | Closing | Damage | Roll |
|---|---|---|---|
| Old shove (line 26/s) | ~10-20 | 1-4 | never |
| Swipe (line 48/s) | ~35-45 | 13-19 | no |
| Nitro ram, human at same pace | ~52 | ~24 | no (needs ~78 at 210) |
| Nitro ram, human slowed to ~130 | ~80 | ~45 | yes |

Expected at `default`: ~2-3 landed hits per human per race (~35-55 HP), a roll in about one race in three;
`beginners` ~1 swipe (~10-15 HP).

### Rivalry (`BotConfig.Rivalry`)

`NearStuds` 140 (was 90), `ThreatStuds` 45, `NearCastScale` 0.55, `NearCooldownScale` 0.8, `MinAggression` 0.25,
`RetrySeconds` 0.4, `BotTargetPenalty` 2.0 (was 1.4), `DraftScale` 0.85, `Defensive` = Shield, Jump, BalloonBoost.
A lined-up strike ram casts its boost first; a `RamAbilities` boost is held back while a human rival with
strikes left is near.

### Slimed (`BotConfig.Slimed`)

While `Effect_Slip_Until` is live on a bot (on top of the Slip kind itself): steering re-read every
`ReactionSeconds` 0.3 (held in between), lifts above `SpeedShare` 0.7 × `BaseTopSpeed`. Racers only; dummies
and a reversing bot are untouched.

---

## 13. Damage looks and misc visuals

| File | Knobs |
|---|---|
| `KartHealthConfig` | `SmokeBelow` 78, `FireBelow` 46 (1 wheel off), `CrippledBelow` 20 (2 wheels off) |
| `KartDamageController` | HP bar from template `Assets.Templates.KartHealthBar` (authored 8 × 2 studs, StudsOffset +3.4 Y so it sits under the TeammateMarker name at +5, MaxDistance 200); `WHEEL_FLY_UP` 40, `WHEEL_FLY_OUT` 30; `JOLT_FULL_DAMAGE` 40 |
| `BlackHoleRiderController` | `CHECK_INTERVAL` 0.1, `EJECT_UP` 30, `EJECT_SPIN` 6, `PULL_SPEED` 55, `ORBIT_SPEED` 30, `THROAT_LIFT` 6, `THROAT_STUDS` 4 |
| `ChassisTilt` jolt | `JOLT_FREQ` 3.6, `JOLT_ZETA` 0.3, `JOLT_PUSH` 9, `JOLT_ROT_MAX` 14° |

---

### Hit and roll feedback (`Race/KartImpactFXController`)

No text or damage numbers.

| Knob | Value |
|---|---|
| Ranges | hit FX 260, roll FX 320 studs (and on screen), Inferno 450 |
| Hit scale | `FULL_HIT_DAMAGE` 40; `Car Slam` from `SLAM_SOUND_DAMAGE` 20 |
| Victim of a roll | shake 0.5, red edge flash 0.4 s at 0.45 |
| Roll burst | ring 2 to 22 studs, 34 slow sparks (`TimeScale` 0.35), 14 dust; perf mode 12 sparks, no dust; a predicted roll's stamp deduped for 1.5 s |
| Inferno launch | wreck boom, fire ring 3 to 34 studs, 60 sparks + 40 slow sparks, 5 burning panels flung off the kart as clones (0.6 burn); perf mode 25 + 14 sparks, no panels |
| Inferno trail | the kart burns at scale 1.4 for the roll: fire 40/s, black smoke 16/s (perf 18 / 6) |
| Inferno landing pop | first hop landing: boom at 0.45 scale (sphere only), 30 sparks |
| Inferno shake | victim 1 (+ edge flash); others 0.7 fading to 0 at 140 studs; pop × 0.45 |

## 14. Attribute channel

| Attribute (on the kart) | Written by | Read by |
|---|---|---|
| `KartHP`, `KartHealthOn` | KartHealthService | HP bar, damage looks, Catchup, `/kh`, contact predictions |
| `HitAt` / `HitDir` / `HitAmount` | KartHealthService | KartDamageController, KartImpactFXController |
| `TiltAt` / `TiltDir` / `TiltAmount` | KartHealthService | KartTiltController |
| `RollAt` / `RollVariant` / `RollSpeed` / `RollSide` / `RollEndsAt` | KartHealthService | KartRollController, KartGhostService |
| `Effect_Daze_Start` / `_Until` / `_From` / `_Keep` | Effects.daze (roll) | kart sim |
| `WreckedAt` / `RespawnedAt` | KartHealthService | KartWreckController, BlackHoleRiderController, KartRollController, KartGhostService |
| `NoContactUntil` | KartHealthService | every contact path |
| `Ghosted` / `GhostReason` | KartGhostService | every contact path |
| `CatchupBonus` / `CatchupAccel` | Catchup | OwnKartView sim, BotDriver |
| `SnapPosition` / `SnapYaw` / `SnapVelocity` / `UnstuckTick` | KartService (respawn/unstuck) | OwnKartView, RemoteContactProvider, KartGhostService |
| `Parked`, `NoBumpUntil`, `RamUntil`, `Effect_*` | KartService, AbilityService, Effects | sim, contact providers |

---

## 15. Timelines at a glance

| Situation | You lose control for | Can't be hit for |
|---|---|---|
| Kart bump (below the roll triggers) | 0 | 0 (episode re-arms after 0.3 s apart) |
| Wall bounce (> 40°) | 0.1 s stun, ~1 s back to 90% | — |
| Roll (at 160: T-bone ≥ 70, rear ram ≥ 90, or ≥ 75 dmg) | 1.6–1.75 s coasting in place (no teleport) | 3.1–3.25 s (`NoContactUntil` + `recovering` ghost) |
| Item hit (Bomb) | fling/speed cap per ability | — |
| Wreck | ~3 s + drop-in ~0.9 s | 3 s hidden; `ImmunitySeconds` 3 blocks damage after (see known issue 1) |
| Roll shield | `RollShieldSeconds` 4 after the hand-back | `Effect_Immune_Until`, faint Shield bubble (`ShieldBubbleTransparency` 0.82) on every immune kart |

## 16. Known issues and open items

1. **Ghost after a wreck ends at once.** `respawn` lasts until speed ≥ `RejoinSpeed` 70, but a wreck
   respawns at `RespawnSpeed` 110, so the contact ghost clears on the next 0.2 s evaluation. Damage immunity
   still applies for 3 s. Fix: use the `recovering`-style timer for `RespawnedAt`, or drop `RejoinSpeed`
   for wreck respawns.
2. Decals on ghosted parts stay opaque; a roll or wreck that un-hides a ghosted kart shows it solid until
   the ghost state next changes.
3. `BotPilot.CORNER_YAW_RATE` 1.40 predates `STEER_RATE_MUL` 1.25 (the sim now turns at ~1.5 rad/s), so bots
   brake slightly early.
4. Uncommitted drift tuning makes drifting harder; the driving audit ranks it among the reasons players
   fall behind. `DriftMaxSlipAngle` 45° → 10° (Default; MobileAssist 35° → 10°), `DriftSteerOutwardMul`
   0 → 0.3, `DriftFlipEaseTime` 0.12 → 0.06, `Kart_DriftFlip` default off → on.
5. The welded-character rider fallback gets no ragdoll.
6. The speedometer shows the leader's pack-racing cut.
7. Wall speed-loss figures are computed from the wall model, not measured in play.
8. Not built: the attacker-owns-the-bump message ([kart-collision.md](kart-collision.md#where-we-stand-and-what-is-left)).
9. **Fixed: bots teleporting ahead early in round 2+.** `BotDriver.parkAt` regrids a bot, but a locked pilot
   never re-tracks, so it kept round 1's `nodeIdx`, `lastRoadCF`/`lastRoadIdx` and `progressIdx`. A
   no-progress recovery (6 s, +4 nodes) or a fall check then put it back at its round-1 position.
   `parkAt` now resets all of these to the pad and clears effects. Also, `SeriesRoundEndTime` (3 s) equals
   `RespawnDelay`, so a late wreck's speed floor drove a regridded bot off its pad, or a late roll's
   estimate teleported it. Both delayed callbacks now skip a `Parked` kart.

## 17. Regenerating these numbers

- **Constants:** grep `^local [A-Z_]+ =` and the `*Config.X =` lines in the files of §1.
- **Derived numbers** (damage table, accel times, turn radius, pocket, catch-up distances, roll downtime,
  tip/nudge peaks, speed ceiling) are simple closed forms of the values above. Recompute them whenever a
  knob moves.
