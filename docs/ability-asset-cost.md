# What ability assets cost to spawn

Measured 2026-08-10, Studio Edit mode, against the live place. Edit-mode clone timings are somewhat
pessimistic vs a running client, but the instance counts they come from are exact — and the count is
what the cost is made of.

## The measurement

Clone cost of the thing one cast actually clones:

| asset | ms/clone | instances | parts | MeshParts | emitters |
| --- | --- | --- | --- | --- | --- |
| `Shield/VFX/Bubble` | **6.0** | 339 | 150 | 148 | 6 |
| `UFO/Models/Mothership` | 3.8 | 334 | 22 | 3 | 49 |
| `Rocket/Models/KartRPG` | 3.0 | 229 | 32 | 30 | 32 |
| `BlackHole/VFX/BlackHole` | 1.2 | 91 | 0 | 0 | 79 |
| `Rocket/Models/Ammo` | 0.6 | 32 | 3 | 3 | 25 |
| `Rocket/VFX/RocketExplosion` | 0.5 | 40 | 0 | 0 | 37 |
| `NitroBoost/VFX/DefaultNitro` | 0.35 | 27 | 0 | 0 | 23 |

The whole `AbilityAssets` tree is 2670 instances / 854 emitters across 25 abilities.

Two things this rules OUT, both of which looked plausible first:

- **The post-clone sweeps are free.** `Assets.get` runs `VFX.tuneSound` and `SoundKit.route`, each a
  full `GetDescendants()` pass. One pass over the *biggest* asset in the game is **0.015 ms** — three
  orders of magnitude under the clone. Don't "optimise" these into one pass; it buys nothing.
- **Nothing sweeps descendants per frame.** The ability and kart-controller render binds were checked;
  the only `GetDescendants` near a bind is in a sibling function.

The cost is the clone itself, and it lands on **every client that renders the cast**, in the same
frame as that cast's particles, sound, and (for the victim) the hit reaction.

## Warm spares

`Assets` keeps one ready-made clone parked per key and hands it over on the next `get()`, then builds
the replacement ~0.6 s later — while the shield is already up and nothing else is happening. Measured
on `Shield/VFX/Bubble`: **~6-10 ms inline → 0.02-0.05 ms** at the cast.

Each parked clone is still used exactly once, so this is a **pre-build, not an object pool**: nothing
is reset, no live effect is ever shared, and a caller cannot tell the difference. That is deliberate —
the shell is deeply stateful (per-hex tweens, crystal `ScaleTo`, a render bind, sweep ordering), and
reuse would mean auditing all of it for stale state.

A key arms itself when it is used **twice** AND has **≥24 descendants**. Both conditions matter: size
alone would park a clone of everything the garage previews as a player browses (each previewed once,
never again), and repeat-use alone would warm trivia. `Assets.prewarm(id, path, skin?)` arms one
explicitly for a caller that knows a calm moment.

Refills are queued, deduped, and spaced (`REFILL_SPACING`), so a grid casting at once cannot stack
every rebuild into one frame.

## Preloading (the other half of a first cast)

Warm spares fix instance *construction*. They do nothing about **content** — a mesh or particle
texture that isn't resident yet stalls when it is first rendered, which is why a race's first Shield
used to pop in as untextured hexagons and the first rocket as an invisible missile.

`Controllers/Shared/AssetPreload` already owned this and covered UI art at boot; `warmAbility` covered
that ability's **Sounds only**. It now collects every content holder under the ability folder —
Sounds, MeshParts, ParticleEmitters, Decals, Textures, Beams, Trails, skin overrides included — in
`BATCH`-sized pcall'd fetches, then calls `Assets.prewarmAbility` so the same pass also parks the
expensive clones. Content and construction, one trigger.

Where it fires:

| moment | what warms |
| --- | --- |
| Selection pick | the ability just picked (existing) |
| Training panel pick / entry | that ability (existing) |
| **Loading / Countdown** | **every ability on the grid** — `AssetPreload.warmRacers()` |

`warmRacers` reads each kart's `Ability1..3` (the attributes the HUD already mirrors while
spectating, which bots stamp too), so it covers **what the field carries, not just what you picked** —
the cast that stutters is usually the one aimed at you. It hangs off the phase rather than the
picker's `close()`, so a duo match and the tutorial get it as well.

Measured: `prewarmAbility("Shield")` spends ~20 ms spread across yielded frames during the countdown,
and the first cast then costs **0.011 ms** instead of ~6-10 ms.

## Still on the table

- **148 MeshParts is the real number.** The shield is 148 individually-tweened hex tiles, so the count
  is intrinsic to that effect as authored — warm spares hide the cost, they don't remove it. A cheaper
  shell (fewer, larger tiles; or a shader-ish single mesh for the membrane with tiles only where they
  ripple) would remove it. Art call, not a code one.
- **True pooling** for the shell would drop even the background rebuild. It needs the state reset the
  pre-build deliberately avoids, so it is worth doing only if the rebuild spike ever shows up in a
  profile.
- `Rocket/Models/Ammo` is per shot. Warmed after two shots like anything else, but a sustained fire
  rate can outrun a 0.6 s refill and fall back to the inline clone — which is exactly today's cost, so
  it degrades to no-worse rather than to bad.

## What every client downloads at join

ReplicatedStorage is fully replicated to every client before they play, and — unlike Workspace — it is
**never streamed**. Anything parked there is a mandatory download and a permanent resident in client
memory, whether or not a client ever reads it.

Measured 2026-08-10: **36,591 instances**, of which ~40% was duplicate map data nothing referenced
(`ReplicatedStorage.Folder`, two stray `Underwater` copies, an orphan `RocketLauncher` module).
Deleted → **21,911**.

Of what remains, `Assets.Maps` is **14,214 instances — 65% of the whole tree**, and no client code
reads it. `MapService` clones the chosen map on the **server** into `Workspace.CurrentMap`, and that
clone replicates from Workspace by itself (Roblox does not de-duplicate: the ReplicatedStorage copy
buys the workspace copy nothing). So the library belongs in **`ServerStorage.Maps`**, where it is
invisible to clients and the in-world copy can stream normally.

`MapService.library()` is the single resolver: **`ServerStorage.Maps` first, `ReplicatedStorage.Assets.Maps`
second** with a one-time warn, so a place that hasn't moved yet still runs. Every consumer
(`Load`, `LoadInstance`, `Exists`, `/map` admin matching, the MapValidator plugin's "Send to Maps")
goes through it — four hand-written copies of the path is exactly how a move ends up half-done.

**The move itself is a Studio drag** (maps are place-only instances): drag `Assets.Maps` onto
`ServerStorage` and rename it `Maps`. Expect ReplicatedStorage to land near **7,700 instances**, ~79%
below where it started.

`KartTemplates` (3,250) stays where it is — `OwnKartView` / `RemoteKartView` / the garage read it on
the client.
