# Kart mount audit

Measured placement of the per-kart mount points across all 15 template models (7 base karts +
8 skins), taken from `ReplicatedStorage.KartTemplates` with the runtime's own resolution code.

Rebuild the lineup any time: it's a scratch `Workspace.KartAudit` folder — every model rotated to
face the same way, dropped onto a shared floor slab so heights compare directly, name-labelled, with
the real prop mounted by the same math the ability uses. Not synced by Rojo; delete it freely.

The steering variant seats a driver in each kart and sweeps the wheels left↔right. Two Edit-datamodel
traps to reproduce it: `Motor6D.Transform` writes move nothing there (no joint solver), so every
driven part is placed as `Part0.CFrame * C0 * Transform * C1⁻¹`; and the rig's parts must **all** be
anchored, because a `BasePart.CFrame` write drags the whole assembly and an unanchored `LowerTorso`
sharing the Root joint pulls the seated HRP ~1 stud off the seat. `Animator:StepAnimations(dt)` does
populate the joint `Transform`s, so the clip data itself is trustworthy.

Conventions used in the tables:

- **b** — studs behind the kart's centre (kart rear is body-local **+X**; forward is `-Body.RightVector`).
- **h** — studs above the kart's roof, i.e. the top of its bounding box. `0` = level with the roof.
- **x** — lateral offset; `+` is the kart's left.

## BackMount — balloons / rear props

`Karts.getMount(kart, "BalloonBoost", "back")` → `BalloonRig.balloonMountCFrame`. Every model has a
real `BackMount`; none fall back to the body-local offset.

| Model | b | h | x | balloon top above roof |
|---|---|---|---|---|
| Kart1 | +5.20 | **−4.46** | +0.10 | +7.3 |
| Kart1_HoverKart | +5.45 | **−3.53** | +0.10 | +8.2 |
| Kart2 | +4.18 | −1.06 | +0.10 | +10.7 |
| Kart2_Voltquad | +5.38 | −1.11 | −0.04 | +10.7 |
| Kart3 | +4.00 | −0.04 | +0.26 | +11.7 |
| Kart3_Ambulance | +4.25 | −0.62 | +0.10 | +11.1 |
| Kart4 | +7.52 | −0.65 | +0.00 | +11.1 |
| Kart4_ApexGT | +8.71 | −1.88 | +0.05 | +9.9 |
| Kart5 | +5.59 | −0.33 | −0.00 | +11.4 |
| Kart5_HotShot | +5.88 | −0.67 | +0.08 | +11.1 |
| Kart6 | +6.32 | −0.63 | +0.09 | +11.1 |
| Kart6_Hypercar | +6.48 | −0.25 | +0.00 | +11.5 |
| Kart6_ShadowDrifter | +5.73 | −0.35 | +0.00 | +11.4 |
| Kart7 | +7.68 | **−3.35** | +0.20 | +8.4 |
| Kart7_RoadHog | +8.37 | **−3.43** | −0.00 | +8.3 |

Fore/aft is fine everywhere (67–94% of the way to the tail; the spread doesn't read visually) and
lateral is ≤0.26 studs. **Height is the defect**: the four bolded mounts sit inside the bodywork, so
the strings pass through the rear window on Kart7/RoadHog and converge into the chassis on
Kart1/HoverKart. Everything in the −0.04…−2.01 band reads correctly.

Proposed fix (**not applied**): raise to roughly roof − 0.6, fore/aft untouched —
Kart1 +3.9, Kart1_HoverKart +2.9, Kart7 +2.8, Kart7_RoadHog +2.8.

## NpcMountSit — rocket gunner

`RocketLauncher.rigMountCFrame` → `NpcMountSit.WorldCFrame * CFrame.Angles(0, rad(90), 0)`, rig =
`Assets.AbilityAssets.Rocket.Models.KartRPG`. Every model has one.

Hand-placed in the audit row and **written back onto the templates** — drag the `GunnerPreview` rig
where it belongs, then back the attachment out of it: the rig's pivot is its HumanoidRootPart, so the
mount is `HRP.CFrame * CFrame.Angles(0, -rad(90), 0)` re-expressed in the kart body's space.
`NpcMountSit` is parented to `Body` on all 14.

| Model | b | h | x | was (b/h/x) |
|---|---|---|---|---|
| Kart1 | +3.98 | −2.23 | +1.81 | +4.13 / −2.42 / +1.81 |
| Kart1_HoverKart | +3.73 | −2.70 | +0.57 | +4.69 / −3.11 / +0.14 |
| Kart2 | +3.79 | −0.41 | −0.12 | +4.06 / −0.35 / −0.07 |
| Kart2_Voltquad | +5.07 | −0.49 | −0.24 | +4.34 / −1.58 / +0.85 |
| Kart3 | +4.65 | −4.56 | −0.05 | +4.80 / −4.50 / −0.04 |
| Kart3_Ambulance | +4.75 | −4.36 | −0.25 | +4.59 / −4.38 / +0.15 |
| Kart4 | +7.10 | +0.10 | +0.05 | +7.22 / +0.33 / +0.06 |
| Kart4_ApexGT | +8.70 | −0.88 | +0.01 | +8.64 / −1.83 / +0.04 |
| Kart5 | +5.20 | +0.84 | −0.04 | +5.25 / +0.67 / +0.00 |
| Kart5_HotShot | +5.62 | +0.22 | +0.02 | +5.80 / −0.70 / +0.15 |
| Kart6 | +6.01 | +0.17 | +0.06 | +6.19 / +0.28 / +0.11 |
| Kart6_Hypercar | +6.04 | +0.68 | +0.14 | +6.37 / −0.25 / +0.85 |
| Kart6_ShadowDrifter | +5.38 | −0.31 | +0.00 | +5.38 / −0.31 / **−1.80** |
| Kart7 | +3.92 | −3.19 | +0.26 | +4.46 / −3.24 / +0.30 |
| Kart7_RoadHog | +4.95 | −3.33 | +0.44 | +8.35 / −3.34 / **+2.12** |

Biggest correction was RoadHog: 3.4 studs forward and 1.7 back toward centre, out of the bed wall it
was clipping. The skins mostly gained height (ApexGT +0.95, HotShot +0.92, Hypercar +0.93).

Still deep after the pass and worth a second look: **Kart3** (−4.56) and **Kart3_Ambulance** (−4.36),
which barely moved, and **Kart7** (−3.19) — its gunner sits in the cab rather than the bed, and the
mount is ~1 stud further forward than before, not further back.

### Gunner animation

Each kart wears a remapped clip set (`RocketLauncher.GUNNER_ANIM_SOURCE`), not its own name:
Kart1 → Kart7's set, Kart5 → Kart1's, Kart7 → Kart5's, everything else → Kart1's. Skins follow their
base kart. The launcher is held in the **left** hand (handle→LeftHand 0.27 studs on every set).

Previewing a clip in the Edit datamodel needs two things the editor won't do for you: a
`RunService.Heartbeat` loop calling `Animator:StepAnimations(dt)` (nothing steps animators in Edit),
and a per-frame re-apply of the launcher's mesh offsets off its `Handle` — those are plain Welds and
Edit runs no joint solver, so the weapon otherwise drifts ~8 studs out of its own grip.

## SkinMount_&lt;SkinId&gt; — per-kart placement for a skin

Some skin art can't be placed by the ability's generic mount + `Mount*` attributes, because it needs
a *different pose and size on every kart*. `Magnetizer_Voidpull` is the case that forced this: a
35 × 30 × 26 stud field, not a bolt-on prop, hand-sized 0.60–0.90 per kart.

The contract:

- Attachment named `SkinMount_<SkinId>` on the kart's `Body` **is** the prop's pivot. Nothing is
  applied on top — no axis correction, no offsets — because the pose was authored against that kart.
- Its `MountScale` attribute is the prop's size, applied with `Model:ScaleTo` before the pivot (which
  scales about the pivot, and the welds capture their C0 from the final part CFrames).
- Absent → the ability's normal `CONFIG`/attribute path, which the unskinned prop keeps.

Read by `MagnetRig.skinMountFor`. **Not** named `AbilityMount_Magnetizer`: that name wins in
`Karts.getMount` for the *base* magnet too, and `Targeting.resolveForward` reads the same attachment
as the kart's forward vector — so a skin-driven rotation there would silently re-aim targeting for
every ability.

Saved values (body-local, +X = kart rear; rotation is a uniform −90/0/0 across the roster):

| Model | scale | pos X / Y / Z |
|---|---|---|
| Kart1 | 0.75 | −9.74 / −0.58 / +0.00 |
| Kart1_HoverKart | 0.90 | −11.17 / −0.37 / +0.00 |
| Kart2 | 0.70 | −8.27 / +0.64 / −0.00 |
| Kart2_Voltquad | 0.80 | −9.47 / −0.41 / −0.00 |
| Kart3 | 0.70 | −8.79 / −1.29 / +0.20 |
| Kart3_Ambulance | 0.70 | −9.28 / −1.56 / −0.24 |
| Kart4 | 0.60 | −11.47 / −0.89 / +0.00 |
| Kart4_ApexGT | 0.60 | −11.89 / −0.70 / +0.00 |
| Kart5 | 0.76 | −9.96 / +0.55 / +0.00 |
| Kart5_HotShot | 0.75 | −11.59 / −1.13 / −0.39 |
| Kart6 | 0.75 | −10.46 / +0.03 / +0.00 |
| Kart6_Hypercar | 0.60 | −9.10 / +0.13 / +0.00 |
| Kart6_ShadowDrifter | 0.60 | −9.10 / +0.13 / +0.00 |
| Kart7 | 0.85 | −13.60 / +0.16 / +0.00 |
| Kart7_RoadHog | 0.90 | −14.49 / −0.58 / +0.00 |

Honoured by all three paths: the race rig (`MagnetRig.skinMountFor`) and — since both funnel through
the same local `mountModel` — the garage `Preview` and the resting `ShowPiece`
(`AbilityPreviews.mountModel`). A skin mount also suppresses the tie-hung branch there, since the
authored pose is already finished and a tie would re-rotate it.

Mounts are on the kart's lateral centreline: only body-local Z was snapped to each kart's measured
centre (Kart7 +0.20, Kart6 +0.09, ApexGT +0.05 are genuinely off-axis; the rest are 0), leaving the
authored fore/aft, height and rotation alone.

## PipeLeft / PipeRight — nitro flames

`NitroFlames.mountNitro` takes only the POSITION from these; orientation is always
`CFrame.lookAt(pos, pos - Body.RightVector, Body.UpVector)`, because every pipe attachment is
authored Look=−Z while kart forward is body-local −X — using the attachment's own facing vents the
flames out the side. Both live in a `Pipes` **Folder** under `Body`; the folder contributes identity,
so an attachment's own `CFrame` is already body-local.

Placed by hand, then mirrored: each pair shares one fore/aft and one height (the mean of the two),
with lateral equal-and-opposite about the kart's *measured* centreline — a flat ±0 would leave Kart7
(+0.20 off-axis) visibly crooked. Verified 0.0000 mismatch on all 15 pairs.

Two were badly wrong before the pass: **Kart6_Hypercar** fired from the nose (−7.74, i.e. 7.7 studs
*ahead* of centre) and **Kart7_RoadHog** from the cab roof (+8.11 above the underside). **Kart3** had
`PipeLeft` on the kart's right — the names were swapped; fixed, though flame positions are unaffected
either way since `mountNitro` treats the two identically.

## Seat — driver placement

The pose marker is the **`SeatAnchor` Attachment on Body**, NOT the Seat part. `DriverSeat.marker`
returns `anchor(kart) or part(kart)` — the Seat part is only the fallback for a kart that ships no
anchor (or whose anchor fails the sanity check: further from the pivot than the kart's largest
dimension, which is how Kart1's ~800-stud stray anchor gets ignored).

Seating is then a **two-step chain**, and both steps have to be reproduced to predict the pose:

1. `DriverMount.mount` puts the HRP at `DriverSeat.cframe(kart) * SEAT_OFFSET`, `SEAT_OFFSET =
   (0, 1.5, 0)`. The weld still hangs off the Seat part because a `Weld` needs a BasePart, but the
   anchor is folded into `C0 = seatPart.CFrame:Inverse() * sit` — so **the Seat part's own CFrame
   cancels out**. Moving the Seat part on a kart that has a SeatAnchor changes nothing at all.
2. `DriverAnimator` pins the Root joint (HRP→LowerTorso) every RenderStepped to
   `CFrame.new(Kart_DriverSeatFix)`, default **(0, 0.6, 0.6)**. This both kills the clip's baked root
   motion and seats the body, so `LowerTorso = SeatAnchor.WorldCFrame * (0,1.5,0) * fix * C1⁻¹`.

Per-kart placement therefore lives in the **`SeatAnchor` attachment**; the two offsets are global
nudges. The Seat-part figures below predate this and describe the fallback path — check which marker
a kart actually resolves to before trusting them.

- **The garage used to disagree** — `GarageDriver` seated at a single `Garage_DriverSeatFix` of
  (0, 1.6, 0) and never applied the root lock, so the podium showed a pose nobody drove in and the
  clip's root motion drifted the body around the chair. It now runs the same two steps off the same
  attributes. Fixed.
- Seats are laterally centred everywhere (|lat| ≤ 0.23) but fore/aft flips sign: most seat the driver
  behind centre, while Kart7 (−1.41), RoadHog (−1.12), HotShot (−1.22) and ApexGT (−0.67) seat them
  ahead of it.
- **Two models have no `Motor6D_SteeringWheel`** — Kart5_HotShot and Kart7_RoadHog — though their
  base karts do, so the driver's hands grip nothing. (An earlier pass listed Kart3_Ambulance and
  Kart4_ApexGT here too; both do have the joint, they just name the grip part `Steering Wheel` and
  `SteelingWheel`. Resolution is by joint name, so the odd part names are cosmetic.) Measured grip
  offsets are in the steering section below.

## Steering mesh — hand grip

Measured on the same lineup with a driver seated in every kart by the real chain (`SeatAnchor` →
`SEAT_OFFSET` → `Root` pinned to `Kart_DriverSeatFix`), each playing its resolved pack's steer loop,
with the steering mesh turned by `WheelAnimator`'s own math. Figures are **studs from the hand to the
mesh's rim** at full lock: `0` is a hand on the rim, `+` floats off it, `−` sits inside it.

| Model | steering | worst | right lock L/R | left lock L/R |
|---|---|---|---|---|
| Kart2 | bar | **−0.24** | −0.58 / −0.42 | −0.35 / −0.24 |
| Kart2_Voltquad | bar | **−0.57** | −0.93 / −0.73 | −0.74 / −0.57 |
| Kart1 | wheel | +0.70 | +0.70 / −0.06 | −0.13 / +0.68 |
| Kart6 | wheel | +0.87 | +0.87 / +0.07 | −0.04 / +0.48 |
| Kart4 | wheel | +0.97 | +0.97 / +0.04 | −0.02 / +0.59 |
| Kart6_ShadowDrifter | wheel | +0.97 | +0.97 / −0.04 | −0.04 / +0.55 |
| Kart1_HoverKart | wheel | +1.03 | +0.97 / +0.10 | +0.02 / +1.03 |
| Kart6_ArminSupercar | wheel | +1.10 | +1.10 / +0.49 | +0.38 / +0.68 |
| Kart4_ApexGT | wheel | +1.15 | +1.15 / +0.44 | +0.23 / +0.96 |
| Kart3 | wheel | +1.47 | +1.47 / −0.06 | +0.33 / +0.83 |
| Kart3_Ambulance | wheel | +1.56 | +1.56 / +0.04 | +0.42 / +0.99 |
| Kart6_Hypercar | wheel | +1.68 | +1.68 / +0.83 | +0.73 / +1.29 |
| Kart5 | wheel | +1.86 | +1.86 / +1.03 | +1.27 / +1.60 |
| Kart7 | wheel | **+2.42** | +2.39 / +0.10 | +2.42 / +0.89 |
| Kart5_HotShot | **none** | — | — | — |
| Kart7_RoadHog | **none** | — | — | — |

The only two karts whose hands actually make contact are the two handlebar karts — and those are
exactly the two `DriverGripIK` covers, since it returns early unless `steering.isBar`. Every
disc-wheel kart runs on the canned clip poses alone, so the hands land wherever the animation puts
them regardless of where that kart's wheel is.

The miss is also mirrored: at right lock the **left** hand flies off, at left lock the **right** one
does, by roughly the same amount. Only the inside hand reaches.

Worth separating before any fix, because they want different treatment:

- **Kart7** misses with the left hand in *both* directions (+2.39 / +2.42) — it never makes contact
  at all, which tracks with its steering sitting much further forward than its neighbours'.
- **Kart5** and **Kart6_Hypercar** miss with *both* hands in both directions.
- The rest miss on one hand only, and by under a stud on Kart1/Kart6/Kart4/ShadowDrifter.

Two structural gaps found alongside:

- **Kart5_HotShot and Kart7_RoadHog ship no `Motor6D_SteeringWheel`** — their steering mesh cannot
  move, so no grip work reaches them until the joint exists.
- **Kart6_Hypercar has no `WheelRL`/`WheelRR`** (fronts only), so its rear wheels never spin or take
  the `REAR_STEER_SHARE`. `Kart1_HoverKart` has no wheels at all, which is correct — it is a thruster
  kart and dispatches to `ThrusterAnimator`.

Grip part names are inconsistent but harmless, since resolution is by joint: `SteeringWheel`
everywhere except `Kart3_Ambulance` (`Steering Wheel`) and `Kart4_ApexGT` (`SteelingWheel`). The
`SpinAxis` attribute is authored only on the base karts; every skin leaves it unset and relies on
`SteeringMesh`'s `xAxis` default, which happens to match.

Wheel joint rest vs authored placement (`Body * C0 * C1⁻¹` against the part's own CFrame) is within
0.26 studs everywhere — Kart1 is worst at 0.26, the other base karts 0.05–0.12, every skin exactly
0.00 — so no kart visibly snaps its wheels when the animator takes over.

### Driver animation packs

`ReplicatedStorage.DriverAnimations.<Pack>`, 11 clips each. Resolution (both `DriverAnimator` and
`GarageDriver`): the kart's `DriverAnims` attribute → pack named after the kartId → `Kart4`.

- **Kart5_HotShot** and **Kart1_Skate** have their own packs; every other skin inherits its base
  kart's. Kart1_Skate is 17 clips — the 9 required plus drift/jump/pull-away — and carries
  `SeatFix` (0, 1.2334, -0.3712) and `SeatRot` (0, 90, 0) for its sideways standing pose.
  `SeatRot` composes AFTER `SeatFix` on the Root joint. It agrees with a hand-placed rig only
  because the Root `C0` is a pure Y translation, which commutes with a yaw — add pitch or roll and
  the two stop matching.
- **Every Kart6 model is pinned to Kart4** by an explicit `DriverAnims` attribute (base, Hypercar,
  ArminSupercar, ShadowDrifter), so the **`Kart6` pack exists but nothing selects it**. Deliberate
  override or leftover — undecided.
- Kart5's Idle is **6.98s** against everyone else's 1.65–2.23s, so it reads much slower.

## Outstanding

Measured but **not fixed**:

- **Steering grip** — no disc-wheel kart's driver reaches its wheel with both hands; `DriverGripIK`
  covers handlebars only. Per-kart figures in the steering section; Kart7, Kart5 and Kart6_Hypercar
  are the outliers, and Kart5_HotShot / Kart7_RoadHog have no steering joint at all.
- **`Kart6_Hypercar` rear wheels** — `WheelRL`/`WheelRR` are absent from the model.
- **`BackMount`** — the four bad mounts in the balloon table above are still where they were.
- **Wheel trail geometry** — Kart6's trail root sits 0.57 *below* the kart's underside and Kart5 at
  0.00 (the "trail sinks into the road" failure `WheelTrails`' own comment warns about), and the
  left/right span *direction* is mirrored on only half the roster (Kart1/2/3/4/ApexGT/Kart6 at ~157°,
  the other eight at 0°). Colours are done; see below.
- `Kart3` (−4.56) and `Kart3_Ambulance` (−4.36) gunners stayed deep after the placement pass — they
  moved under half a stud, so possibly just missed.
- `Assets.WheelTrails` has an orphan **Kart8** entry (longer 2.95 span) with no matching template.

## Wheel trails

`Assets.WheelTrails.<name>` — an Attachment holding the `Trail` objects plus one child Attachment
whose offset is the ribbon's span. Cloned onto `VFXContainer` at spawn (never the wheels: Motor6D
spins them and whirls a two-point trail).

Lookup is model name → kartId → `Default`. A **skin restyles rather than replaces**: its entry holds
a `TrailColor` ColorSequence and no `Trail` children, so the ribbons — textures, widths, lifetimes,
layer count — still come from the kart, and retexturing the kart's trail in Studio flows through to
every skin on it. A skin needing genuinely different ribbons can author `Trail` children, which win
outright.

Skin colours: RoadHog blue→white→yellow tail · Hypercar red→yellow · HotShot red→blue→yellow tail ·
ApexGT red→white · Ambulance white→red→blue · Voltquad white→blue · HoverKart white→purple.
