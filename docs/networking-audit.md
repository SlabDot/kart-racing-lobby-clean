# Networking audit (2026-08-11)

Every client↔server channel in one place, so we can walk it one row at a time. Status column:
**OK** = measured/reasoned fine · **?** = needs a decision · **FIXED** = was a problem, now closed
(see the changelog at the bottom).

Three transports exist:

| Transport | Used for | Where |
| --- | --- | --- |
| Blink (`ReplicatedStorage/Net`) | kart pose hot path only | `network/kart.blink` |
| `Scripts/Network` (RemoteEvent/Function by name, folder `ReplicatedStorage.Events`) | ~110 named remotes, everything else | `Network.luau` |
| Replicated **attributes** (kart models, players, scene folders, `workspace`) | state spectators + late joiners must see without a remote | scattered |

---

## 1. Hot path — kart pose

| Channel | Direction | Rate | Status |
| --- | --- | --- | --- |
| `KartPoseUpdate` | driver → server, unreliable | per sim tick (~30/s) | OK — 12 B packed, one client → server, never fanned out |
| `KartPoseBroadcast` | server → clients, unreliable | 30 Hz, **one batch per match layer** | OK — 18 B/kart, culled by `matchId`, DTime/Base shared |
| `Body.CFrame` server write | server → all | — | OK — off by default (`Kart_ServerWriteBody`), clients render from the stream |
| `Speed` attribute | server → all, reliable | was ~every tick | OK — **disabled**; clients publish it locally. Rollback gate `Kart_ReplicateSpeed` |
| `Drifting` / `OnGround` / `BoostActive` attributes | server → all, reliable, **global (not match-culled)** | on change only (`setIfChanged`) | **?** — cheap now, but still global reliable writes on kart models. Consider folding into the pose `Flags` byte like `Collided`/`DriftTier` |

**Verdict: this layer is already the clean part.** The comments in `Net/Inbound.luau` document each
removal. Nothing to do here first.

---

## 2. Per-tick replicated attributes (the actual churn)

> Full attribute inventory + cadence: `docs/attribute-audit.md`.

These are reliable, replicate to **every** client in the server (attributes have no per-player
filtering), and none of them are match-culled.

| Attribute | Written by | Cadence | Status |
| --- | --- | --- | --- |
| `Place`, `Lap` on kart | `LapTracker` standings loop | polled 0.4 s, **written on change** | **FIXED** — `setIfChanged`; a stable field now costs nothing |
| `Ping` on kart | same loop | polled 0.4 s, bucketed to 10 ms | **FIXED** — was unbucketed, so it churned nearly every poll |
| `Coins` on kart | `Main.luau` on pickup | per pickup | OK |
| `Snap*` + `UnstuckTick` (4+1 attrs) | Unstuck / PoseGuard / respawn | per event | **?** — 5 reliable writes per respawn; could be one packed attribute or a targeted remote |
| `Phase`, `RaceEndsAt`, `CountdownEndsAt`, `Overtime` on scene folder | `Match.luau` | per phase edge | OK — this is the right pattern (late joiners read it) |
| `Team1Score`/`Team2Score` (football) | `FootballService` | per goal | OK |
| Player: `MatchLayer.KART_ATTR` / `VIEW_ATTR` / `VIEW_KART_ATTR`, `Zone`, `AbilitiesLocked`, `MatchGridPos`, `DuoRole`, `TeamId` | Match / Training / Spectate | per transition | OK — these are the documented state channel |

**Duplication — resolved.** The kart attributes are now the single owner of live standings: they reach
racers and spectators alike and survive a late join, and the spectator board already built itself from
nothing else. `RacePositions` carries the order only; `LapUpdated` stays as the *event* (a lap
landing), which is a different fact from the current lap count.

---

## 3. Broadcasts to everyone (`FireAllClients`)

| Remote | Trigger | Status |
| --- | --- | --- |
| `QueueSnapshot` | lobby queue tick, **only when `displayKey()` changes** | OK — change-gated |
| `StockShelfUpdate` / `KartShelfUpdate` | shelf restock (10 min / 1 h) | OK |
| `StorefrontUpdated` | storefront refresh | OK |
| `ChatAnnounce` | rare pull / cross-server news | OK |
| `WheelReveal` | admin wheel | OK |
| `AdminAnnounce` / `AdminPoll` / `AdminSize` | admin | OK |
| `PlayerReset` | per player reset | OK |

**Verdict: no unthrottled global broadcast.** Fine.

---

## 4. Match-scoped fan-out (`send` / per-player `FireClient`)

`LapTracker` and `VoteSession` fan out to *their* match's members + spectators, never
`FireAllClients` — correct.

| Remote | Rate | Status |
| --- | --- | --- |
| `RacePositions` | 0.4 s, flat array of userIds in rank order | **FIXED** — was a table per racer carrying `name` (never changes) + `lap` + an unread `nextCp`. Rank is the index; name and lap are read off the kart |
| `LapUpdated` / `LapRejected` | per lap | OK |
| `Scoreboard`, `RaceOvertime`, `RacerFinished`, `Countdown` | per event | OK |
| `AbilityActivated` | per cast, per-recipient loop with layer culling | OK |
| `KartAnimRelay` | client → server → every other client in layer | **FIXED** — the one N× amplifier here. `ANIM_RELAY_MIN_INTERVAL` 0.15 → 0.4 s: worst case at 12 karts drops from ~880 events/s to ~330, still well above the ~1/s the two anims can legitimately land at |
| `AbilityCooldownSet` | per cast + resync loop | OK |
| `AbilityForceApply` | per forced effect | OK |

---

## 5. Client → server requests (~60 remotes)

All of shop / garage / party / queue / duel / rematch / gifting / settings / crates goes through
one-shot request remotes, and **most are rate-limited** (`Scripts/RateLimit`).

Handlers that had an `OnServerEvent` and **no** `RateLimit`:

| File | Remote(s) | Status |
| --- | --- | --- |
| `Match/SpectateService` | `Spectate` | **FIXED** — 6/s. Each accepted call writes 2 replicated player attributes and re-pins streaming |
| `Gameplay/AbilityService` | `AbilityActivateRequest` | **FIXED** — 10/s. The server cooldown refused a spammed cast *with a `FireClient`*, making it a reflection amplifier; over-rate requests now drop silently |
| `Core/DeviceService` | `ReportDevice` | **FIXED** — 1/s. Writes a replicated `DeviceType` attribute |
| `World/HubRemotes` + `MatchManager` | `RoundPhaseSyncRequest` | OK — **already** limited to 4/s in MatchManager, which is the listener that does the work. The hub listener is unlimited but only sets a bool |
| `Round/Matchmaking/MatchService` | `MatchExit` | OK — already limited to 2/s in MatchManager |
| `Round/Match/Match` + `DuoMode` | `MapLoaded`, role select | **?** — still open: confirm they're idempotent |
| `Admin/AdminActions` | admin remotes | OK — admin-gated |
| `Core/Honeypot` | decoy remotes | OK — by design |
| `_NetDebugServer.server.luau` | `NetDebugGate` | **FIXED** — deleted. Nothing referenced it: the client panel that drove it was already gone, so it was a dead dev remote that could flip server-wide kart gates |

`ProfileRequest` (RemoteFunction, client can ask for any userId's profile) — **?** it *is* rate
limited; confirm what fields it returns.

---

## 6. Structural notes

- **~110 remotes in one flat `ReplicatedStorage.Events` folder.** Every client `WaitForChild`s by
  name; nothing is namespaced. Works, but there's no way to see who owns what. **?** — left alone;
  renaming 110 remotes is its own change.
- **Remote creation — convention settled: `Scripts/Network`.** `AbilityService`, `AdminActions` and
  `KartService/Net/Inbound` each carried a private copy of the same folder-and-remote factory; all
  three now delegate to `Network.getRemoteEvent`. `_TypedRemote` in the vendored utilities is **used
  by no game code** (only re-exported by `ModuleUtils`) — it's part of the `Scripts/Utilities` bloat,
  not a competing convention.
- **Replica does NOT overlap the attribute channel.** `ReplicaServer` carries the player's *private*
  profile (inventory, Volts, settings) and is subscribed to that player alone; attributes carry
  *public* state everyone must see. `DataService.syncPublicAttrs` is the deliberate bridge between
  them — the few profile fields that must be public become attributes. Correct split; no action.

---

## Changelog — 2026-08-11

All seven review items closed. Syntax-checked against the synced DataModel.

1. `Ping` bucketed to 10 ms + written on change (`LapTracker`).
2. `RacePositions` slimmed to a flat userId array — no `name`, no `lap`, no `nextCp`.
3. Kart attributes made the single owner of live standings; three client consumers
   (`RaceInfo`, `RaceHUDController`, `MatchHudController`) read name/lap off the kart.
4. Rate limits added: `Spectate` 6/s, `AbilityActivateRequest` 10/s, `ReportDevice` 1/s.
   `RoundPhaseSyncRequest` and `MatchExit` were already limited.
5. `ANIM_RELAY_MIN_INTERVAL` 0.15 → 0.4 s.
6. `_NetDebugServer.server.luau` deleted (dead; nothing referenced it).
7. Remote-creation convention settled on `Scripts/Network`; three duplicate factories collapsed.

Still open: whether `MapLoaded` / DuoMode role select are idempotent, and whether the
`Drifting`/`OnGround`/`BoostActive` attributes should fold into the pose `Flags` byte.

---

## Changelog — 2026-08-20 (what a client receives from matches it is NOT in)

Sections 1-5 above only cover REMOTES. The recv that scales with concurrent matches/bots is
instance replication, and isolation there rests on exactly two mechanisms: the match-culled pose
stream, and `PersistentPerPlayer` + `MatchStreaming` pinning on kart models. Everything else on an
arena is distance-streamed and merely made invisible by `LayerVisibilityController` — you receive
it, then pay again to hide it. With shared arenas ON (default) every match on a map shares one
clone, so "distance" separates nothing between them.

| Gap | Status |
| --- | --- |
| **Bot rider rigs** (`DummyRider.seat` → `Matches/<layer>/Riders`) — a full R15 per bot, no streaming mode, never pinned. A racer received every neighbouring match's drivers | **FIXED** — `PersistentPerPlayer` before parenting + `MatchStreaming.registerLayerModel`, on a real match layer only (a free-roam/training rig must stay distance-streamed or it reaches nobody) |
| **The flag marshal was animated and `PivotTo`'d server-side every frame** — a ~15-part assembly's CFrame to the whole layer for ~4s per match | **FIXED** — server publishes four timestamps as rig attributes (`MarshalWalkAt/RaiseAt/UpAt/GoAt`) + a `FlagMarshalRig` tag; `Controllers/Race/FlagMarshalController` draws the walk, the pose and the clips locally. State is a pure function of server time, so a late spectator joins mid-show |
| **`MapService:Load` loaded at baked coords.** Map boxes sit 664-707 studs from `Workspace.Lobby` (Desert intersects `Workspace.Training`), i.e. inside every lobby player's streaming radius. Real matches were never affected (`LoadInstance` + a ≥50k arena slot); the MatchDebug SIM path was, which also made the isolation sim a false negative | **FIXED** — `Load` takes an offset and `MatchManager.ensureMap` allocates a real arena slot |
| Other matches' **player characters** on a shared arena | **FIXED** — `Kart_LocalRiders` (`PlayerRider`) now defaults ON: the account's avatar is published once into `ServerStorage.BotRigs` and sent only to clients on its layer (`DummyRider` → `PlayerGui._RiderRigs`), every client draws the driver itself, and the real character is destroyed. `Match.pinCharacter` stows it at CLAIM (it used to be anchored in the lobby through the vote + selection, and only spawn stowed it); `PlayerRider.park` then moves the kart out of every streaming region. Falls back to the old welded body for anyone whose avatar never published (`PlayerRider.canDraw`) |

Ability VFX/SFX/Props cost nothing across layers: `Abilities/Util/Runtime` is never required on the
server, so all of it is client-local.

`_NetProbeHUD` (StarterPlayerScripts, temporary) now has a second page — **F8** — censusing every
match scene and arena present in the local DataModel, flagged against the layer the client is on,
plus instances arriving/leaving per second by top-level container. **F7** dumps it to the output.
