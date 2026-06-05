--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--[[
# Kart Framework -- Architecture

## Overview

The kart framework is the shared substrate every chassis variant rides
on (Default, Heavy, future Speedster / Glider / ...). It is layered:
artist-authored Model templates under `ReplicatedStorage.KartTemplates`
are the visual + structural blueprint, per-kart stats descriptors under
`Shared/Kart/KartConfigs/<Id>.luau` are the gameplay tunables, the
spawn lifecycle in `KartService/Lifecycle/Spawn.luau` stitches the two
together and stamps replication attributes, and the driver client runs
the integrator + camera + FX stack against the resolved Stats bag every
fixed step. The framework solves the problems every kart variant would
otherwise re-invent: validating templates, merging per-kart + world +
net constants into one frozen bag, owning collision-group assignment,
and routing the same simulation code through every chassis without
per-kart branching.

The flow is template (`KartTemplates/<Id>`) + descriptor
(`KartConfigs/<Id>.luau`) -> spawn (`Spawn.buildKartInstance`) ->
ticker (`Tick.run` + integrator) -> driver client view + spectator view.

## Kart Lifecycle

Spawn-to-tick sequence, end to end:

  1. Player joins. `DataService` loads the profile, which carries
     `EquippedKart` (string id) and `OwnedKarts` (array of ids).
     Default-template profile starts with `EquippedKart = "Default"`
     and `OwnedKarts = { "Default" }`.

  2. `CharacterAdded` fires. `Lifecycle.onCharacterAdded` waits for
     the profile, then calls `spawnKart(player)`.

  3. `spawnKart` resolves the kart id (`resolveKartIdForPlayer` --
     gates EquippedKart against `KartConfigs.exists` + the OwnedKarts
     list; falls back to "Default" with a warn on mismatch). It claims
     a spawn part, then calls `buildKartInstance(kartId, spawnCFrame)`.

  4. `buildKartInstance`:
       a. Look up `templatesFolder:FindFirstChild(kartId)` --
          falls back to Default if missing.
       b. `KartValidator.validateAndLog(template, kartId)` -- structural
          gate: must have a BasePart named "Body" that is Anchored, a
          non-collapsed bounding box, at least one Seat / VehicleSeat
          (warn), FrontMount / BackMount / AbilityMount_* attachments
          (warn). Errors block the spawn outright; warnings print and
          continue.
       c. Clone the template. Set attributes `KartId` and `Coins=0`.
       d. `CollisionGroups.prepareKartModelCollision(kartModel, body)`
          assigns every BasePart to the non-colliding `KartVisual` group.
       e. PivotTo the spawn CFrame.
       f. Body is the ONE anchored part. Every other BasePart in the
          model is unanchored and either preserves its original joint
          (Motor6D / Weld / WeldConstraint) or gets a fresh
          WeldConstraint to Body. Joint graph walk avoids double-welding
          wheels that already ride a Motor6D.
       g. Build the wall-detection `_overlapProbe` part -- a yaw-oriented
          box sized to the kart's OBB footprint, Y band from body bottom
          to OBB top. Lives in collision group `Probes` (G.Kart) which
          is the actual collision representative.
       h. Build the `_hitboxViz` part (transparent by default; flips on
          when `workspace.Kart_HitboxViz` is set).
       i. Call `KartConfigs.resolveForModel(kartId, kartModel)` to merge
          PerKart + World + Net + bbox half-extents into a frozen Stats
          bag, then `Tick.initialState(body.CFrame, 0)`.
       j. Build a server-side World (rcParams + overlapParams +
          isClient=false) for unstuck raycasts.

  5. Back in `spawnKart`: stamp the replication attributes on the kart
     Model:
       * `OwnerUserId`     = player.UserId
       * `Skin_<AbilityId>` for each entry in profile EquippedAbilitySkins
       * `TeamId`          = profile TeamId or "FFA"
     Parent the model under `workspace.Karts`. Mount the driver via
     `DriverMount.mount(seatPart, player.Character)`.

  6. Driver client `OwnKartView` starts: bootstraps its predicted
     KartState from Body.CFrame, spawns the sibling controllers
     (`KartCamera`, `ChassisTilt`, `KartFX`, `AbilityClient`,
     `AbilityHUD`, `TeamSwitchHUD`, `WheelAnimator`, `TeammateMarker`,
     `CollisionFX`, `DebugHUD`, `RemoteContactProvider`).

  7. Spectator clients (`RemoteKartView`) clone the same template for
     visual reference and lerp Body.CFrame; cosmetic-only, no integrator.

  8. Each fixed step (60 Hz), driver runs:
       `Tick.run(state, input, world, stats)` -- surface query +
       drift state machine + integrator branch (grounded vs airborne)
       all in one entry point.
       `Effects.apply(state, kartModel, stats)` -- pumps ability
       Effect_* attribute windows into state THIS tick.
     Then `PivotTo(post-tick CFrame)` writes the visible pose. Body is
     anchored, so the write replicates atomically to every peer.

## Folder Structure

  src/ReplicatedStorage/
    KartTemplates/            Studio-authored kart Models (Default, Heavy, ...)
                              Each Model must contain a BasePart named "Body".
    Shared/Kart/
      KartConfigs/            Registry-loaded per-kart stats.
        init.luau             Catalog loader + Stats type + resolveForModel.
        Default.luau          One file per kart variant.
        Heavy.luau
      Tuning.luau             Global World + Net tuning (merged in by
                              resolveForModel).
      Types.luau              KartState / Input / Snapshot / World shape.
      Tick.luau               Fixed-step orchestration.
      Integrator.luau         Main physics simulation (ground / air branch).
      Steering.luau           Yaw-rate computation.
      Wallcast.luau           Kart wall sweeps (box sweep + overlap query).
      WallClassify.luau       Wall vs ramp vs floor classification.
      WallProbe.luau          Helper around the welded _overlapProbe part.
      SurfaceFollow.luau      Ground tracking (surface raycast + slope info).
      MathUtil.luau           Shared math: shortestArcDelta, etc.
      KartValidator.luau      Template structure validator (Spawn gates on
                              this before cloning).
      DebugFlags.luau
      ARCHITECTURE.luau       This doc.
    Shared/Abilities/ ...     Abilities framework (separate doc:
                              Abilities/ARCHITECTURE.luau).
    Events/                   Vanilla RemoteEvents under ReplicatedStorage
                              (KartCoinDelta, KartUnstuckRequest, ...).

  src/ServerScriptService/Services/KartService/
    Main.luau                 Service entry; wires Lifecycle + Physics + Net.
    Lifecycle/                Build / mount / destroy kart instances.
      Spawn.luau              buildKartInstance + spawnKart + setEquippedKart.
    Physics/
      Groups.luau             Collision groups: KartVisual / Probes / Track /
                              Ramps / PlayerCharacter / PickupTrigger /
                              MagnetActive. Setup + per-part assignment.
    Net/                      Pose updates, snapshot publishing.
    AdminCommands.luau        /equipkart, /respawnkart, /grantkart.
    Config.luau

  src/StarterPlayer/StarterPlayerScripts/Controllers/KartController/
    init.luau                 Boots OwnKartView for the local player.
    OwnKartView.luau          Driver-side integrator loop.
    RemoteKartView.luau       Spectator-side cosmetic loop.
    KartCamera, ChassisTilt, KartFX, WheelAnimator, ...
                              Cosmetic / camera / input controllers.

## Stats Schema

`KartConfigs.PerKart` (declared at the top of KartConfigs/init.luau) is
the per-kart gameplay descriptor. World + Net + Extents are folded in by
`resolveForModel` at spawn time.

  Identity:
    Id                       string  catalog key; matches the file name
                                     (Default.luau -> Id = "Default")
    Name                     string  HUD label
    Description              string  HUD subtitle
    Icon                     string  emoji / glyph for UI

  Mass + Accel:
    Mass                     number  kg-ish; used in kart-vs-kart impulse math
    BaseTopSpeed             number  studs/sec, pre-boost
    BaseAccel                number  studs/sec^2 forward
    BrakeAccel               number  studs/sec^2 when braking
    RollingFriction          number  studs/sec^2 passive decel
    ReverseTopSpeed          number  studs/sec backward
    ReverseAccel             number  studs/sec^2 backward thrust
    OverspeedDecay           number  studs/sec^2 bleed when above effective top

  Steering (rates in rad/sec):
    LowSpeedYawRate          number  yaw rate cap at low speed
    HighSpeedYawRate         number  yaw rate cap at top speed
    YawRateRampSpeed         number  speed at which yaw curve transitions
    SteerCurveExp            number  shape of the low->high taper (< 1 = bowed)

  Drift:
    DriftMinSpeed            number  entry/exit speed gate (hysteresis 0.8x in)
    DriftYawMultiplier       number  yaw amp while drift is active
    DriftMaxSlipAngle        number  rad cap on yaw - velDirAngle
    DriftReleaseTau          number  s, ease back to facing after drift ends
    DriftHopSpeed            number  studs/sec verticalVel injected on hop
    DriftSteerInwardMul      number  yaw-rate mul when steer aligns with driftDir
    DriftSteerNeutralMul     number  yaw-rate mul when neutral (auto-arc)
    DriftSteerOutwardMul     number  yaw-rate mul when steer opposes driftDir
    DriftChargeRate          number  charge units / sec at full alignment
    DriftChargeOutwardScale  number  multiplier when outward (<1)
    DriftTier1Charge         number  threshold for tier 1
    DriftTier2Charge         number  threshold for tier 2
    DriftTier3Charge         number  threshold for tier 3
    DriftReleaseBoost1Magnitude  number  studs/sec added to BaseTopSpeed (T1)
    DriftReleaseBoost1Duration   number  s (T1)
    DriftReleaseBoost2Magnitude  number  T2
    DriftReleaseBoost2Duration   number  T2
    DriftReleaseBoost3Magnitude  number  T3
    DriftReleaseBoost3Duration   number  T3

  Sustain boost (auto-boost for sustained top-speed throttle):
    SustainBoostEnabled            boolean
    SustainBoostHoldTime           number  s of held throttle before kick-in
    SustainBoostMagnitude          number  studs/sec target bonus
    SustainBoostSpeedThreshold     number  fraction of naturalTopSpeed gate
    SustainBoostRampUpRate         number  studs/sec per sec on
    SustainBoostRampDownRate       number  studs/sec per sec off (set > up)

  Air / ramps:
    AirYawRateMultiplier      number  steer authority while airborne
    RampLaunchVelocityScale   number  scale of takeoff impulse on ramps
    RestingYOffset            number  height above ground at rest

  Coins:
    CoinTopSpeedBonusPerCoin  number  fraction of BaseTopSpeed per coin held
    MaxCoins                  number  cap; CoinService enforces

## Spawn-Time Stats Resolution

  KartConfigs.resolveForModel(kartId: string, model: Model): Stats

Merges:
  1. The kart's PerKart descriptor (`KartConfigs/<Id>.luau`).
  2. `Tuning.World` (Gravity, MinRampAngle, Restitution, KartRestitution,
     KartHitboxScale, ...).
  3. `Tuning.Net` (FixedDt = 1/60).
  4. Computed half-extents from `Model:GetBoundingBox`:
       KartHalfLength = bbSize.X / 2
       KartHalfHeight = bbSize.Y / 2
       KartHalfWidth  = bbSize.Z / 2
       KartCenter     = primary.CFrame:ToObjectSpace(bbCFrame).Position

Returns a frozen (`table.freeze`) table typed
`PerKart & Tuning.World & Tuning.Net & Extents`. Frozen so an accidental
write later doesn't desync the bag between client and server -- the
Stats are the single source of truth every consumer indexes into.

Errors loudly when:
  * kartId is unknown to the catalog ("unknown kartId %q").
  * the model has no PrimaryPart and no BasePart named Body
    ("kart model %q has no PrimaryPart or Body part").

Catalog inspection API:
  KartConfigs.exists(kartId)            -> boolean
  KartConfigs.allKartIds()              -> { string }  (sorted)
  KartConfigs.massOf(kartId)            -> number      (defaults to 1.0)
  KartConfigs.descriptorOf(kartId)      -> { Id, Name, Description, Icon }?
  KartConfigs.allDescriptors()          -> { Descriptor }  (for UI listings)

The overlap *probe* shape is NOT a Stats field. It is computed in
Spawn.luau directly from the kart's bbox + Body height. Per-kart probe
geometry stays a property of the spawned instance, not the config.

## Collision Groups

`KartService/Physics/Groups.luau` owns every collision group used by
karts and the per-pair collidability matrix.

Group constants (`KartCollisionGroups.Groups`):
  Kart            "Probes"          actual colliding kart representative
                                    (the overlapProbe sits here).
  KartVisual      "KartGhost"       non-colliding visual chassis parts.
                                    Body + every welded cosmetic part.
  PlayerCharacter "PlayerCharacter" the driver character; non-colliding
                                    with karts so the rider can clip
                                    through the seat without hitching.
  Track           "Track"           static track geometry.
  Ramps           "Ramps"           CollectionService-tagged ramp parts;
                                    ramp-only branch in integrator.
  PickupTrigger   "PickupTrigger"   coins, panels, item boxes; non-colliding
                                    with karts (sensor only).
  MagnetActive    "MagnetActive"    temporary swap for the Magnetizer's
                                    pull effect. MagnetActive vs MagnetActive
                                    is non-colliding so puller / pulled
                                    don't bump each other; MagnetActive vs
                                    Track stays colliding so they don't
                                    fall through the world.

Pair matrix (read setup() top to bottom):
  KartVisual      vs all            non-colliding (Body never collides)
  PlayerCharacter vs Track/Default  colliding
  PlayerCharacter vs Kart           non-colliding
  Kart            vs Kart           colliding (probes bump probes)
  Kart            vs Track/Ramps    colliding
  PickupTrigger   vs Karts/Chars    non-colliding (sensor reads CanQuery)
  MagnetActive    vs MagnetActive   non-colliding
  MagnetActive    vs Kart           colliding (passes-through only for paired)

Per-part API:
  prepareKartVisualPart(part)           Set CollisionGroup=KartVisual,
                                        all Can* = false, Massless = true.
  prepareKartModelCollision(model, body) Walk model, prepare all BaseParts,
                                        leave Body anchored + non-massless.
  classifyTrackPart(part, opts)         Auto-tag track parts at world-load:
                                        CollectionService "Ramp" -> Ramps,
                                        else Anchored+CanCollide -> Track.
  setKartGroup(kart, groupName)         Swap every G.Kart part on the kart
                                        to groupName; saves the original to
                                        `SavedCollisionGroup` attribute on
                                        each part. Used by Effects.noCollide.
  restoreKartGroup(kart)                Restore from SavedCollisionGroup.

## Attribute Conventions

Karts live as Model children of `workspace.Karts`. The Model carries
attribute state that crosses the network and is read by other systems.

  Attribute name           Set by                Type      Purpose
  ---------------------    -------------------   -------   -----------------------
  OwnerUserId              Spawn                 number    UserId of the driver
  KartId                   Spawn                 string    "Default" | "Heavy" | ...
  Coins                    Spawn / CoinService   number    coin count
  TeamId                   Spawn / TeamService   string    "Red" | "Blue" | "FFA"
  Skin_<AbilityId>         Spawn / equip RPC     string    cosmetic per-ability skin
  Drifting                 pose handler          boolean   cosmetic flag (replicated)
  OnGround                 pose handler          boolean   cosmetic flag
  BoostActive              pose handler          boolean   cosmetic flag
  DriftTier                pose handler          number    0..3 cosmetic
  Speed                    pose handler          number    live forward speed (60Hz)
  Effect_<Kind>_*          Abilities/Effects     mixed     ability effect window
                                                           (see Abilities/ARCHITECTURE)
  LockedTarget_<id>        Abilities/Targeting   number    target lock UserId
  SavedCollisionGroup      Groups.setKartGroup   string    pre-swap group restore
                                                           (attribute lives on the
                                                           swapped part, not Model)
  SnapPosition / SnapYaw   Unstuck / respawn     mixed     server-driven teleport
  SnapVelocity / SnapTick                                  state, consumed by
                                                           OwnKartView re-bootstrap
  UnstuckTick              Unstuck (server)      number    bumped on each teleport;
                                                           drives client re-bootstrap
  Kart_HitboxViz           dev toggle (workspace)boolean   flips _hitboxViz part
                                                           transparency live

Per-kart mount attachments (read by Abilities/Util/Karts.getMount):
  AbilityMount_<id>        per-ability mount, set in Studio
  FrontMount / BackMount   generic mount, set in Studio
  (KartValidator warns when these are missing.)

Naming conventions:
  * Attribute names are PascalCase.
  * Per-ability suffix the ability id: `LockedTarget_Magnetizer`,
    `Skin_NitroBoost`, `AbilityMount_TripMine`.
  * Effect kinds prefix `Effect_` so consumers can enumerate by walking
    the attribute table for `Effect_(.+)_Until`.

## How to Add a New Kart (Runbook)

Hypothetical: a "Speedster" kart variant -- low mass, high top speed,
twitchy steering, small drift payoff.

  1. Author the kart Model in Studio:
       * Build the assembly: a `Body` BasePart + cosmetic parts welded
         to Body (wheels on Motor6D for spin animation, the rest on
         WeldConstraint).
       * Name the root chassis part exactly "Body" (case-sensitive --
         the validator string-matches).
       * Set `Body.Anchored = true` in the template (validator errors
         on `BodyNotAnchored`).
       * Set `Model.PrimaryPart = Body` (warn-only if missing; Spawn
         auto-resolves but artists should set it).
       * Add a `Seat` or `VehicleSeat` descendant for the driver mount.
       * Add Attachments named `FrontMount` and `BackMount` on Body
         (ability props anchor here). Per-ability override attachments
         can be added later as `AbilityMount_<id>`.

  2. Save the Model under `ReplicatedStorage.KartTemplates.Speedster`.

  3. Create `src/ReplicatedStorage/Shared/Kart/KartConfigs/Speedster.luau`
     returning a table with `{ Id = "Speedster", Name, Description, Icon,
     <all PerKart fields> }`. Copy Default.luau and tweak: bump
     BaseTopSpeed, drop Mass below 1.0, tighten YawRate / DriftHopSpeed,
     scale down DriftReleaseBoost*Magnitude. No KartConfigs/init.luau
     edit required -- the loader walks `script:GetChildren()` and
     indexes whatever ModuleScript returns a table with a string `Id`
     field.

  4. Grant the kart in dev: `/grantkart Speedster` (admin command in
     `KartService/AdminCommands.luau`; appends to OwnedKarts).

  5. Equip it: `/equipkart Speedster` -- calls
     `KartService.SetEquippedKart`, which persists EquippedKart through
     DataService and respawns the kart so the change is immediately
     visible.

That's it. Spawn.luau auto-validates the template (KartValidator catches
missing Body / mounts / Anchored bit / collapsed bbox), KartConfigs
auto-discovers the new file via the registry pattern. No edits to
existing files required.

## File Map (Quick Reference)

  ReplicatedStorage.KartTemplates.<Id>        Studio Model template
  Shared/Kart/KartConfigs/<Id>.luau           per-kart stats descriptor
  Shared/Kart/KartConfigs/init.luau           catalog loader + resolveForModel
  Shared/Kart/Tuning.luau                     World + Net constants
  Shared/Kart/Types.luau                      KartState / Input / Snapshot
  Shared/Kart/Tick.luau                       Tick.initialState + Tick.run
  Shared/Kart/Integrator.luau                 ground + air physics branch
  Shared/Kart/Steering.luau                   yaw-rate from speed + steer
  Shared/Kart/SurfaceFollow.luau              ground raycast + surface info
  Shared/Kart/Wallcast.luau                   box sweep + overlap query
  Shared/Kart/WallClassify.luau               wall vs ramp vs floor
  Shared/Kart/WallProbe.luau                  helpers for the _overlapProbe
  Shared/Kart/MathUtil.luau                   shortestArcDelta, etc.
  Shared/Kart/KartValidator.luau              template structure validator

  ServerScriptService/Services/KartService/
    Main.luau                                 service entry; SetEquippedKart
                                              public API
    Lifecycle/Spawn.luau                      buildKartInstance + spawnKart +
                                              respawnKart + setEquippedKart
    Physics/Groups.luau                       collision-group setup, per-part
                                              assignment, setKartGroup swap
    AdminCommands.luau                        /equipkart /grantkart /respawnkart

  StarterPlayer/.../Controllers/KartController/
    OwnKartView.luau                          fixed-step driver loop;
                                              Tick.run + Effects.apply + PivotTo
    RemoteKartView.luau                       spectator cosmetic loop
    KartCamera / ChassisTilt / KartFX /
    WheelAnimator / AbilityClient / ...       cosmetic + camera + input

  ReplicatedStorage/Events/                   vanilla RemoteEvents
    KartCoinDelta                             server -> driver coin updates
    KartUnstuckRequest / KartUnstuckResult    driver-initiated teleport-to-track
    KartPoseUpdate                            driver -> server pose stream
                                              (UnreliableRemoteEvent)

  ServerScriptService/Services/DataService/
    DataTemplate.luau                         EquippedKart + OwnedKarts profile
                                              fields (default "Default" / { "Default" })

]]

return {}
