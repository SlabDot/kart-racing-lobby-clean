--!strict
--[[
# Kart Abilities Framework -- Architecture

## Overview

The abilities framework is the shared substrate for every kart power-up in
the roster (Magnetizer, NitroBoost, Shockwave, TripMine, etc.). It is
intentionally layered: each ability is a tiny descriptor table that
declares a handful of lifecycle hooks, and the heavy lifting (targeting,
effect stamping, asset cloning, trap watchers) lives in shared Util
modules. The server gates activation and broadcasts; clients render and
simulate. The framework solves three problems that every ability would
otherwise re-invent: cooldown / equip / target gating, a server -> client
effect channel that survives replication lag, and a uniform way to
author VFX / sounds / models per ability.

The flow is descriptor (Abilities/<Name>.luau) -> utils (Abilities/Util/*)
-> integrator (Kart/Integrator pulled in via Effects.apply each tick).

## Ability Lifecycle

Activation sequence, end to end:

  1. Local player presses ability key. AbilityClient (StarterPlayerScripts
     /Controllers/KartController/AbilityClient.luau) fires the
     `AbilityActivateRequest` RemoteEvent under `ReplicatedStorage.Events`
     with the ability id.

  2. Server `AbilityService.tryActivate(player, abilityId)`
     (ServerScriptService.Services.AbilityService) runs the gates in
     order:
       a. profile loaded
       b. ability id known to the catalog
       c. player owns it (`DataService.OwnedAbilities`)
       d. player has it equipped (`DataService.EquippedAbility`)
       e. cooldown expired (in-memory `cooldowns[player][abilityId]`)
       f. `cfg.CanActivate(ownerId)` returns true (per-ability gate, runs
          BEFORE cooldown is committed so a no-target Magnetizer cast
          doesn't punish the player).

  3. On accept: server commits the cooldown, multicasts
     `AbilityActivated:FireAllClients(ownerId, abilityId)`, then calls
     `cfg.OnServerActivated(ownerId)` once. The driver also receives
     `AbilityActivateResult(true, abilityId, "Ok", cooldownDur)`.

  4. Every connected client (driver included) handles `AbilityActivated`
     by dispatching `cfg.OnActivated(ownerId, abilityId, kartModel)`.
     This is where VFX / props / world art spawn -- once per client, so
     spectators see what the activator did.

  5. The driver client ALSO runs `cfg.Apply(state)` against its OWN
     kart's integrator state when it receives `AbilityActivateResult`
     success. This is the driver-authoritative simulation mutation
     (NitroBoost pumps boostMagnitude/boostTimer here).

Summary: `CanActivate` -> 1x server. `OnServerActivated` -> 1x server.
`Apply` -> 1x on the driver's client only. `OnActivated` -> N times,
once on every connected client.

## Descriptor Shape

Each ability ModuleScript under `ReplicatedStorage.Shared.Abilities`
returns an Ability table (typed in `init.luau`). Fields:

  Id           : string                  -- catalog key; matches DataService EquippedAbility
  Name         : string                  -- HUD label
  Icon         : string                  -- emoji / glyph for HUD
  Description  : string                  -- HUD subtitle
  Cooldown     : number                  -- seconds, server-enforced

  CanActivate? : (ownerId)            -> (boolean, reason?)
                                          -- Server-side. Refuses a cast
                                          -- without burning cooldown. Use
                                          -- for target-required abilities
                                          -- (Magnetizer needs a kart in
                                          -- front; stamp the lock with
                                          -- Targeting.stampLockedTarget).

  Apply?       : (state: KartState)   -> ()
                                          -- Driver-client only, runs on
                                          -- AbilityActivateResult success.
                                          -- Mutates the local integrator
                                          -- state. NitroBoost path:
                                          -- pumps boostMagnitude / boostTimer.

  OnServerActivated? : (ownerId)      -> ()
                                          -- Server-side, runs ONCE after
                                          -- the multicast. Use to stamp
                                          -- Effect_* attributes on kart
                                          -- Models so the effect window
                                          -- replicates to every client.
                                          -- Don't put VFX here -- this is
                                          -- the data lane.

  OnActivated? : (ownerId, abilityId, kartModel?) -> ()
                                          -- Every client (driver +
                                          -- spectators). VFX, props,
                                          -- trap watchers, sound. Read
                                          -- locked targets, allocate
                                          -- Scope, spawn beams. If absent,
                                          -- the HUD draws a fallback
                                          -- coloured-sphere burst.

  Config?      : table                    -- by convention, ability-private
                                          -- tuning constants. Not read by
                                          -- the framework -- just a place
                                          -- to keep magic numbers.

  Disabled?    : boolean                  -- roster kill-switch. The ability
                                          -- stays in the catalog (saved
                                          -- profiles + admin force-cast VFX
                                          -- still resolve) but is hidden from
                                          -- playerIds() (HUD dev panel, admin
                                          -- NORMAL list) and refused by
                                          -- tryActivate / dev-equip /
                                          -- /grantability / /equipability.
                                          -- AbilityService scrubs disabled ids
                                          -- out of loadout slots on profile
                                          -- load. Both Runtime.compile and
                                          -- Kit.define pass it through.

## Active Roster

Enabled:  Jump, NitroBoost, BalloonBoost, Magnetizer, DiveStomp, GiantMode,
          MiniMode, BlackHole, Invisibility, CloneCar, BEWARE, TNTDrop, Rocket.
Parked (Disabled = true): CutTheBrakes, FreakyFriday, FrostBlast, FrostNova,
          IceLance, OilSpill, Shatterwave, Shield, Shockwave, SlimeThrow,
          SmokeScreen, SpikeStrip, TripMine, UFO.
To re-enable one, delete its `Disabled = true` line — everything else
(ownership, profiles, assets) picks it back up automatically.

Example layering (Magnetizer):
  CanActivate         -> picks closest valid ally/enemy via Targeting.find
                         and stamps `LockedTarget_Magnetizer` on the
                         activator kart.
  OnServerActivated   -> reads the lock back, calls Effects.boost on both
                         allies OR Effects.slow on enemy + Effects.noCollide
                         on participants.
  OnActivated         -> per-client; reads the lock back, welds the magnet
                         prop, draws the arc beam from the activator to
                         the locked target.

Example minimal (NitroBoost):
  Apply               -> max-rule into state.boostMagnitude / boostTimer
                         (driver only).
  OnActivated         -> per-client flame trail VFX (asset-clone or
                         procedural ParticleEmitter fallback).

## Effects System

`Abilities.Util.Effects` is the server -> client effect channel. The
server STAMPS attributes on the target kart's Model; the owning client
calls `Effects.apply(state, kartModel, stats)` each fixedStep (after
Tick.run) which reads those attributes, mutates state THIS tick, and
auto-clears effects whose `Until` deadline has passed.

Attribute namespace: `Effect_<Kind>_<Field>`. The convention exists so
two concurrent effects don't stomp each other's slots, and so a new
effect kind is just a new prefix.

Server API:
  Effects.pull(kart, sourceUserId, mode, durationSec)  -- Magnetizer home-on-source
  Effects.noCollide(kart, durationSec)                 -- swap kart to MagnetActive group
  Effects.speedFloor(kart, floorSpeed, durationSec)    -- clamp state.velocity to >= floor
  Effects.boost(kart, magnitude, durationSec)          -- top-speed bonus + boost-timer fuel
  Effects.slow(kart, factor, durationSec)              -- multiplicative cap on velocity
  Effects.clear(kart, kind?)                           -- yank one or all effect kinds

Client-side single entry point:
  Effects.apply(state, kartModel, stats)               -- pumps all kinds; clears expired

Current effect kinds:
  Pull        -- home this kart toward a source kart (park-front or
                 park-behind mode). Yaw-biased to face the source.
  NoCollide   -- swap kart to "MagnetActive" collision group so puller
                 and pulled don't bump each other. Restore is owned by
                 the server timer (CollisionGroup writes from client
                 don't replicate).
  SpeedFloor  -- clamp state.velocity to a minimum each tick.
  Boost       -- pumps state.boostMagnitude + state.boostTimer (reuses
                 NitroBoost's existing channel; max-rule).
  Slow        -- multiplies forward velocity by factor in [0,1]. Reverse
                 (negative velocity) untouched.

## Targeting System

`Abilities.Util.Targeting` resolves "who is the target right now". All
direction math is XZ-plane only (ramp pitch never culls a target you
can clearly see).

Forward axis resolution (override > mount > body):
  1. `forwardOverride` if the caller passes one.
  2. `Karts.getMount(activator, abilityId).WorldCFrame.RightVector` --
     the per-ability mount attachment's +X. Artists rotate the
     attachment in Studio to set ability facing without code.
  3. Body's local -X axis (kart visual front).

Quadrant classification (relative to forward, signed angle in degrees):
  front   = +/-45 deg around forward
  right   = 45..135 deg
  behind  = beyond +/-135 deg
  left    = -45..-135 deg

API:
  Targeting.lineOfSight(fromPos, toPos)            -- raycast excluding
      workspace.Karts, endpoints lifted 3 studs so the ray doesn't graze
      the road on banked turns. Returns true if clear.

  Targeting.classify(activator, target, abilityId?, forwardOverride?)
      -> { direction, angleDeg, distance, hasLineOfSight, ally }

  Targeting.findAll(activator, FindOpts) -> { Target } sorted nearest first
      FindOpts gates: minStuds/maxStuds, directions, coneHalfAngleDeg,
      requireLineOfSight, allyFilter ("ally"|"enemy"|"any"), limit,
      custom filter predicate.

  Targeting.find(activator, opts)                  -- closest match, nil if none
  Targeting.findInCone(activator, opts)            -- legacy 180-deg front pick (back-compat)
  Targeting.findInSphere(opts)                     -- point-anchored AoE
  Targeting.findSphereAroundActivator(activator, radius, extra?)
                                                   -- convenience: AoE on me
  Targeting.findInConeFrom(opts)                   -- point-anchored cone (wavefronts)

Target lock channel (server stamp -> client read-back):
  Targeting.stampLockedTarget(activator, abilityId, target)  -- in CanActivate
  Targeting.getLockedTarget(activator, abilityId)            -- in OnActivated / OnServerActivated
  Targeting.clearLockedTarget(activator, abilityId)
  Attribute name: `LockedTarget_<abilityId>`, value is the target's
  OwnerUserId. Keyed by ability id so two abilities never clobber each
  other.

## Traps Scaffolding

`Abilities.Util.Traps` factors out the "drop a thing on the road and
watch it" pattern (OilSpill, SpikeStrip, TripMine, TNTDrop).

Architecture: traps spawn on EVERY client via the OnActivated multicast.
Each client also runs the trap's hit watcher, but the watcher only
checks the LOCAL player's own kart. Result: server doesn't have to
arbitrate hits (kart positions lag on server), no duplicate triggers,
the victim's local integrator gets the effect on the right tick.

API:
  Traps.placementBehind(body, behindStuds, downStuds?, kart?, abilityId?)
      -> CFrame. Uses Karts.getMount(..., "back") if available so each
      kart's BackMount (or `AbilityMount_<id>`) attachment defines the
      rear drop offset. Falls back to body math.

  Traps.loadProp(abilityId, modelPath, placeCFrame, buildProcedural)
      -> { container, trigger, fromAsset }. Asset-or-procedural loader,
      scrubs collidability on the result.

  Traps.scrubCollidable(inst)                      -- CanCollide/Query/Touch off recursively

  Traps.watchPoint(scope, activatorId, container, getPoint, radius, opts)
      -- sphere around a moving point (oil puddle, mine center).
  Traps.watchAnyPart(scope, activatorId, container, parts, radius, opts)
      -- sphere around any of N trigger parts (spike row).
  Traps.watchSegment(scope, activatorId, container, getA, getB, radius, opts)
      -- point-to-segment distance (tripwire laser). TripMine uses this.

  Traps.fuse(container, trigger, seconds, onDetonate)
      -- timer detonator. Runs on every client; onDetonate uses
      -- applyLocalAoE for per-client victim reactions.

  Traps.applyLocalAoE(activatorId, originPos, radius, react)
      -- local-victim-only AoE. Activator client is skipped.

  Traps.bindLifecycle(scope, container)            -- wires Destroying -> scope:Clean
  Traps.lifetime(container, seconds)               -- Debris-based auto-cleanup
  Traps.tagAsKartProbe(inst)                       -- CollectionService tag so
      welded VFX parts aren't treated as walls by the kart wall-sweep.

Existing trap abilities: OilSpill, SpikeStrip, TripMine, TNTDrop.

## Asset Loader

`Abilities.Util.Assets` clones artist-authored Instances from
`ReplicatedStorage.Shared.AbilityAssets.<AbilityId>.<Category>.<Name>`.
Category is conventional (`VFX`, `Models`, `Sounds`) but free-form --
anything the ability drops under its folder works.

Skin overlay: each ability folder may contain `Skins/<skinId>/...`
mirroring the root layout. When a skinId is supplied, `Skins/<skinId>/<path>`
wins, then the default `<path>`, then nil (caller draws procedural
fallback). The kart Model carries the skin choice via the
`Skin_<abilityId>` attribute (stamped by Spawn from the player's
profile); `Karts.getSkin(kart, abilityId)` reads it.

API:
  Assets.get(abilityId, path, skinId?)        -> Instance? (clone)
  Assets.has(abilityId, path, skinId?)        -> boolean
  Assets.getFolder(abilityId, path?)          -> Folder? (LIVE, do not mutate)
  Assets.spawnVFX(abilityId, name, parent, cframe, lifetime, skinId?)
      -- clones VFX/<name>, positions, Debris-cleans
  Assets.playSound(abilityId, name, parent, volume?, skinId?)
      -- clones Sounds/<name>, plays, Debris-cleans

No yields (FindFirstChild walks, never WaitForChild) so a missing asset
is detected immediately and the procedural fallback runs. Assets are an
UPGRADE, not a hard requirement -- the game runs end-to-end with zero
authored assets.

## Kart Model Attributes (Namespacing Conventions)

Karts live as Model children of `workspace.Karts`. The Model carries
attribute state that other systems read.

  OwnerUserId          : Spawn lifecycle              -- owning player's UserId
  TeamId               : Spawn / KartSetTeam RPC      -- "Red" | "Blue" | "FFA"
  KartId               : Spawn lifecycle              -- kart chassis skin id
  Skin_<AbilityId>     : Spawn lifecycle              -- ability cosmetic skin id
  LockedTarget_<id>    : Targeting.stampLockedTarget  -- target UserId stamped by CanActivate
  Effect_<Kind>_*      : Effects.<kind>               -- typed effect window (see Effects)
  SavedCollisionGroup  : Groups.setKartGroup          -- pre-magnet group, restored on expiry
  Speed                : pose handler (server)        -- live forward speed scalar (per pose update)
  Drifting / OnGround / BoostActive / DriftTier
                       : pose handler                 -- cosmetic flags for spectators
  SnapPosition / SnapYaw / ...
                       : server pose / unstuck system
  MountWarned_<id>_*   : Karts.getMount               -- one-shot warn flag, prevents log spam

Conventions:
  * Attribute names are PascalCase.
  * Per-ability stamps suffix the ability id (`LockedTarget_Magnetizer`,
    `Skin_NitroBoost`, `AbilityMount_TripMine`).
  * Effect kinds prefix `Effect_` so `Karts.getActiveEffects(kart)` can
    enumerate them by walking the attribute table for `Effect_(.+)_Until`.

Per-kart mount attachments (Karts.getMount lookup order):
  1. `AbilityMount_<id>`              -- per-ability mount
  2. `<id>Mount`                      -- alt name for per-ability mount
  3. `FrontMount` / `BackMount`       -- generic mount for the requested direction
  4. `Front` / `Back` / `FrontAttachment` / `BackAttachment` -- common typos accepted

## How to Add a New Ability (Runbook)

Hypothetical: "FlashFreeze" -- freezes the closest enemy in front for 2 sec.

  1. Create `src/ReplicatedStorage/Shared/Abilities/FlashFreeze.luau`.
     No registry edit needed -- `Abilities/init.luau` walks its children
     and indexes whatever ModuleScript is dropped in.

  2. Decide which hooks you need:
       CanActivate         -- gate cast on a valid target; stamps lock
       OnServerActivated   -- stamps the freeze effect (data lane)
       OnActivated         -- per-client VFX (the visible "ice burst")

  3. In CanActivate, use Targeting:
       local target = Targeting.find(activator, {
           abilityId = "FlashFreeze",
           minStuds = 5, maxStuds = 40,
           directions = { "front" },
           coneHalfAngleDeg = 30,
           allyFilter = "enemy",
           requireLineOfSight = true,
       })
       if not target then return false, "no-target" end
       Targeting.stampLockedTarget(activator, "FlashFreeze", target.kart)
       return true

  4. In OnServerActivated, read the lock back and stamp an effect:
       local target = Targeting.getLockedTarget(activator, "FlashFreeze")
       if target then Effects.slow(target, 0.0, 2.0) end
     (Or add a new Effect_Freeze kind to Effects.luau if you need
     freeze-specific semantics -- zero out steering, lock yaw, etc.
     That's the "add an effect kind" path: stamp Effect_Freeze_Until on
     the server, read it in Effects.apply and zero out state.steerInput
     this tick, auto-clear on expiry.)

  5. In OnActivated, spawn art:
       local body = Karts.getBody(Karts.findByOwner(ownerId))
       local target = Targeting.getLockedTarget(activator, "FlashFreeze")
       if target then
           local tbody = Karts.getBody(target)
           Assets.spawnVFX("FlashFreeze", "Burst", workspace, tbody.CFrame, 0.5)
           Assets.playSound("FlashFreeze", "Crack", tbody, 0.8)
       end

  6. Optionally drop artist assets into
     `ReplicatedStorage.Shared.AbilityAssets/FlashFreeze/VFX/Burst` and
     `.../Sounds/Crack`. Without them the ability still works (procedural
     fallback drawn from VFX util).

  7. Test in dev mode: `workspace.AbilityDevMode` defaults to true. Use
     the K dev panel (or `/grantability FlashFreeze` + `/equipability
     FlashFreeze`) to equip and try.

Total ability code: ~50 lines. The framework owns cooldown, ownership,
multicast, replication, asset cloning, target lookup, and effect
expiry.

## File Map

  src/ReplicatedStorage/Shared/Abilities/
    init.luau                 -- catalog loader; Ability type definition
    Magnetizer.luau           -- reference: full CanActivate +
                                 OnServerActivated + OnActivated path
    NitroBoost.luau           -- reference: Apply-based (driver-only)
    TripMine.luau             -- reference: trap-based watchSegment
    OilSpill, SpikeStrip,
    TNTDrop, BlackHole,
    Shockwave, Shield, ...    -- one descriptor per ability
    Util/
      Karts.luau              -- workspace.Karts lookups, team/skin/mount
      Effects.luau            -- server -> client effect channel
      Targeting.luau          -- direction / cone / sphere / target lock
      Traps.luau              -- placement, prop load, local watchers
      Assets.luau             -- AbilityAssets clone + skin overlay
      Scope.luau              -- lifetime/Connect/Clean bag (used by
                                 OnActivated to clean up VFX)
      VFX.luau                -- procedural burst / ring / sound helpers
      Scale.luau              -- kart scale helpers (MiniMode etc.)

  src/ServerScriptService/Services/AbilityService/
    init.luau                 -- tryActivate gate, cooldown table,
                                 AbilityActivateRequest handler, dev
                                 equip endpoint

  src/StarterPlayer/StarterPlayerScripts/Controllers/KartController/
    AbilityClient.luau        -- fires AbilityActivateRequest, runs Apply
                                 on Result, dispatches OnActivated on
                                 AbilityActivated multicast
    AbilityHUD.luau           -- icon/cooldown HUD; fallback activation FX

  src/ReplicatedStorage/Shared/AbilityAssets/<AbilityId>/
    VFX/<Name>                -- artist-authored particle / part / model
    Models/<Name>             -- props (mine, magnet, oil puddle)
    Sounds/<Name>             -- one-shot SFX
    Skins/<SkinId>/...        -- overlay subtree; same shape as root

  src/ReplicatedStorage/Events/
    AbilityActivateRequest    -- client -> server (vanilla RemoteEvent)
    AbilityActivateResult     -- server -> driver (vanilla RemoteEvent)
    AbilityActivated          -- server -> all (vanilla RemoteEvent)
    AbilityDevSetEquipped     -- dev-mode equip swap

]]

return {}
