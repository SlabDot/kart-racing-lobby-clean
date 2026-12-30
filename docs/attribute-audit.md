# Replicated attributes — what we write and how often

Companion to `docs/networking-audit.md`. **~162 literal + ~56 config-named attribute names** are
written from server/shared code (69 of them are the `Effect_*` family).

Two rules that decide whether a write costs anything:

- A **server** `SetAttribute` on a replicated instance goes to **every client in the server**,
  reliably. There is no per-player or per-match filtering, ever.
- A **client** `SetAttribute` replicates to nobody — it's a local variable with a change signal.
  All 61 client writes are free. Only the server list below matters.

Cadence buckets: **HOT** (continuous) · **POLL** (periodic) · **EVENT** (per gameplay beat) ·
**ONCE** (spawn/session/transition) · **FLAG** (config, ~never).

---

## HOT — continuous writes

| Attribute | On | Rate | Note |
| --- | --- | --- | --- |
| ~~`GunnerAimYaw`, `GunnerAimPitch`~~ | rider Player | — | **RETIRED 2026-08-27.** Was 12 Hz each, reliable and global, for a *pose*. The aim now rides `GunnerAimRelay` (`GunnerConfig.AimRelayRemote`): unreliable, and addressed to the match layer that can see the kart. `GunnerConfig.Enabled` is back on |

**Nothing on the server writes continuously any more.** `Speed` and the per-tick kart bools were
retired earlier, `Place`/`Lap`/`Ping` are change-gated as of the networking pass, and the gunner's
aim left the attribute system entirely. Keep it that way: a value that changes every frame belongs on
a stream, not on an attribute.

## POLL — periodic, change-gated

| Attribute | On | Rate |
| --- | --- | --- |
| `Place`, `Lap` | kart | polled 0.4 s, written only on change |
| `Ping` | kart | polled 0.4 s, bucketed to 10 ms |

## EVENT — per gameplay beat

| Group | On | Written when |
| --- | --- | --- |
| `Effect_*` (**69 names**: `_Until`, `_Mag`, `_Dir`, `_Pos`, …) | kart | per ability hit — 2–6 attributes per landing |
| `Cd1Until`/`Cd2Until`/`Cd3Until` + `Cd1Held`…`Cd3Held` | kart | per cast + on resync |
| `Drifting`, `OnGround`, `BoostActive` | kart | on flip only (`setIfChanged` in `Net/Inbound`) |
| `SnapPosition`, `SnapYaw`, `SnapVelocity`, `SnapTimestamp`, `UnstuckTick` | kart | 5 writes per respawn / unstuck / PoseGuard snap |
| `Coins` | kart | per pickup |
| `ShieldActive`, `RamUntil`, `NoBumpUntil`, `Drowning`, `Parked` | kart | per effect start/end |
| `Team1Score`, `Team2Score` | football root | per goal |
| `DetonatedAt`, prop `Owner` | training props | per interaction |

## ONCE — spawn, session or phase transition

| Group | On | Written when |
| --- | --- | --- |
| `KartId`, `PoseSlot`, `PoseOrigin`, `OwnerUserId`, `ModelSkin`, `PaintSkin`, `Skin_<ability>`, `Toughness`, `KartName`, `TeamId`, `MatchId` | kart | at spawn |
| `MatchKartId`, `ViewMatchId`, `ViewKartId` (`MatchLayer.*_ATTR`) | Player | per match / spectate transition |
| `Zone`, training / queue / garage / cruise flags (`Zones.*`) | Player | per zone change |
| `Phase`, `RaceEndsAt`, `CountdownEndsAt`, `Overtime` | scene folder | per phase edge |
| `AbilitiesLocked`, `MatchGridPos`, `DuoRole`, `DuoPartner` | Player | per match beat |
| `DeviceType`, `IsAdmin`, `Role`, `UserId`, `DisplayName`, `Username` | Player / rows | at join |
| `Rarity`, `PriceRobux`, `Stock`, `Shelved`, `ResetsAt`, `ChangesAt`, `OfferSlot`, `Volts` | shop stands | per restock |

## FLAG — config / dev gates on `workspace`

`Kart_ServerWriteBody`, `Kart_ReplicateAttrs`, `Kart_ReplicateSpeed`, `Kart_PoseBroadcast`,
`Kart_PoseFreeRoam`, `Kart_PoseMatch`, `Kart_CollisionLog`, `Kart_PoseEpoch`, `Kart_AntiCheat`,
`KartDevMode`, `AbilityDevMode`, `RaceServer`, `LapDebug`, volt-rush.
Set at boot or by an admin command. Free.

---

## So should we stop using attributes?

**No — and replacing them would make things worse.** An attribute is the right tool for state that

- many clients read (every kart HUD, nameplate and spectator board reads the same kart), and
- a **late joiner or spectator must see without a handshake** — the value is just *there* on the
  instance.

A remote has neither property: it fires once, to whoever was listening, and anyone who arrives later
gets nothing. That is exactly why `Place`/`Lap` ended up living in three places at once — the remote
couldn't serve spectators, so an attribute was added next to it and both were kept.

The rule worth adopting is narrower:

1. **Never write an attribute continuously.** A value that changes every frame belongs on the pose
   stream (unreliable, packed, match-culled). → fix `GunnerAim*`.
2. **Always change-gate the write** (`setIfChanged`). Cheap, and it makes a polled write cost nothing
   when the value is stable.
3. **If exactly one client reads it, use a remote to that client.** The `Effect_*` family is the open
   question here: ~69 attributes, written on the kart (so: broadcast to everyone), but the header of
   `Abilities/Util/Effects` says *the owning client* reads them to drive its integrator. If that's
   strictly true, every ability hit is broadcasting the victim's physics state to the whole server for
   one reader. Worth checking what other clients actually read before changing it — some of it likely
   drives VFX everywhere.

### Next actions

1. ~~Move `GunnerAimYaw`/`GunnerAimPitch` onto a pose-style stream.~~ Done 2026-08-27: an unreliable,
   layer-addressed relay (`GunnerAimRelay`), and the ride is enabled again.
2. Audit which `Effect_*` fields are read by non-owner clients; move owner-only ones to a
   `FireClient`.
3. Apply `setIfChanged` to the remaining EVENT-bucket writes that can be re-written with the same
   value (`ShieldActive`, `Parked`, `Drowning`).
