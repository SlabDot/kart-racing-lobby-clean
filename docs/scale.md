# Scale audit

Where this game breaks first as concurrency grows, ranked by when you'll actually hit it. This is
an audit of *this* codebase, not general advice — every item names the file it lives in.

A decision list, except item 1 — the cross-server queue is built (`GlobalQueue.luau`).

## The shape of the problem

Roblox scales by **server count**, not server size. A single instance caps around 50–100 players
and is a fixed budget of CPU, memory and network you can't buy your way out of. "Handle a lot of
players" therefore means three separate things, and they fail in this order:

1. **Per-server headroom** — how many players and matches one instance survives.
2. **Persistence throughput** — DataStore/MemoryStore request budgets, which are *per-server* and
   scale with player count, so they get tighter as the population grows, not looser.
3. **Cross-server coordination** — matchmaking that only sees one server's players stops matching
   well the moment the population spreads across many.

Item 3 is the one that silently caps growth. It is now built for matchmaking (item 1); everything
else below is still a decision.

---

## 1. Matchmaking is per-server — **built**

**Done (`GlobalQueue.luau`): the Play menu's `global` channel. The pads are deliberately out of it.**

`MatchmakingService`'s queue was a table in one server's memory, so `global` only ever meant "reserve
a server for my own party" — two people who pressed Play in different lobby servers could never meet.
`GlobalQueue` is the shared queue they both stand in: a `MemoryStoreSortedMap` per mode ordered by
join time, published to by every lobby server.

- A group on the `global` channel now stands in **both** queues. Whichever forms first — the local
  one, needing nobody to travel, or the shared one — takes the group out of the other.
- **One matcher per mode**, by a 10s lease (`gq2lease:<mode>`). A sorted map is ONE partition
  (~30k request units/min) and a range read is billed per row, so every server reading it throttled
  at a few dozen servers. Only the holder reads (100 rows / 2s) and forms up to 8 matches a pass;
  every row may anchor, oldest first.
- Forming is a **claim, then a commit**. Each row is taken with a conditional `UpdateAsync`, then all
  are flipped `committed`; owners deliver only committed claims, so a match that loses a row midway
  never sends anyone. An uncommitted claim older than 20s frees itself.
- After a commit a MessagingService ping (`GQ2Claim`) tells the owning servers to refresh now; it is
  a hint only, the 4s refresh delivers without it.
- The claim carries the plan (access code, teams, mode), so the launch is **split across servers**:
  the claimer reserves, and each server teleports its own members into that code. `MatchHost` holds
  the far side until `expectedUserIds` has landed.
- Entries carry a 90s TTL and a `beat` re-upped every 4s; a row not beaten for 20s is a dead server's
  and is skipped, as is a claimed one, so neither blocks the head of the queue.
- Budget per mode partition: owners' refreshes (15/min per queued group) + the holder's range read
  (≤3k/min) + claims. Comfortable to roughly 1,500 groups queued in ONE mode at once; past that, shard
  the map. Lease tries go to their own map. **Zero calls when nobody here is queued** (bar a lease holder, which keeps matching for everyone).

**The pads are deliberately NOT in it.** A pad station only ever sees this server: it launches here,
on an arena, with the people who walked up to it, and a station that runs out its `PadWaitSeconds`
short-handed dresses its empty seats with AI and races here too. A pad is the thing you walk up to
with the people stood next to you — waiting on strangers in other servers, then teleporting out of
the room you came to the pad for, is what the Play menu is for.

**Armed by `MatchmakingConfig.MatchesTravel`** (on by default), because a cross-server match has to
meet on a reserved server. Turn it off and `GlobalQueue.available()` is false, every call is a no-op,
and matchmaking behaves exactly as it did.

## 2. DataStore write budget on mass leave

`DataService` is on ProfileStore, which is the correct choice — session locking, autosaves, and a
`BindToClose` that already yields until the profile table drains
(`Core/DataService/init.luau:218-232`). That part is right.

The pressure point is that DataStore request budgets are **per-server and computed from player
count**. A 50-player server shutting down fires 50 `EndSession` writes into a budget sized for a
steady trickle. ProfileStore queues and retries rather than losing data, but under Roblox's ~30s
shutdown window a large enough server can hit the deadline.

**Fix, in order of value:**
- Instrument it before changing it: log `DataStoreService:GetRequestBudgetForRequestType` at
  shutdown and during play as an `Analytics.custom` heartbeat. You may not have a problem.
- Don't add per-event writes. Every `DataService:Set` is a Replica update and a dirty profile;
  the daily-quest and kart-level paths already write on a per-race cadence, which is fine — a
  per-lap or per-ability-use write would not be.
- If it does bite: stagger `EndSession` across the shutdown window rather than firing all 50 at
  once.

**Do not** move to raw DataStores or hand-roll session locking. ProfileStore is strictly better
than anything worth writing here.

## 3. Per-server match concurrency

`MatchManager` caps at `MAX_CONCURRENT = 50` arenas, each a full map instance translated
`SLOT_SPACING = 20000` studs away. A dozen simultaneous maps in one server's Workspace is a lot of
instances and a lot of physics.

**Raised from 6 on 2026-08-19.** A live server hit the cap six times in half an hour, and there is
no waiting state: a party that fills past it is dropped with `begin-failed`, which the pad reads as
"the countdown restarts" and global matchmaking reads as an error. The old 6 was really a geometry
limit — slots were laid out in a LINE, so slot 5 sat at `x = 100000` and a seventh could not exist.
`allocSlot` now walks a grid of 54 slots (x within +/-80000, z on rows at +/-50000/70000/90000, same
20000-stud separation), so the cap is a perf number rather than a wall.

**Order the slots by distance from the origin.** This is the part that bites. float32 resolution
~140k studs out is coarser than the epsilons the kart's collide-and-slide sweep works in
(`leftover = 0.001`), and a kart out there sits on the track with the throttle down and does not
move — it reads as "spawned outside the map". The old line started at `x=0, z=100000` and only
reached the bad corner on its sixth match; a raw grid handed the FIRST match `(-100000, 100000)`,
which is exactly that failure. `slotPositions` is now sorted by magnitude, so slot 0 sits at
`(0, 50000)` — closer in than the old layout's first slot — and the far corners are only reached
under real load. Any future change to this table has to keep that property.

12 is still unmeasured. Before raising it again, measure per-arena cost with the existing
`/matchmaking` debug sim (`Round/Debug/MatchDebug.luau`) and watch server frame time and memory;
an `assert` at the top of the file stops it exceeding the grid. Before lowering it, note that the
in-lobby arena path is what runs when `MatchmakingConfig.MatchesTravel` is off — including all of
Studio testing, which can never reserve a server.

The drop-instead-of-queue behaviour above the cap is untouched and is the next thing to fix here.

### Shared arenas (`MatchShareArenas`, ON)

One loaded map serves every match that voted for it, instead of one clone per match: three matches
on Underwater cost one ~7000-instance arena rather than three. Set the workspace attribute
`MatchShareArenas = false` to go back to a clone per match (the old path, unchanged).

It works because the dynamic half of a match is already scoped and the static half is all a match
reads from the map:

| already safe | why |
| --- | --- |
| karts | `PersistentPerPlayer` (`Lifecycle/Spawn`), pinned per layer by `MatchStreaming` — not distance-streamed, so a co-located match's karts never reach you |
| ability VFX / SFX / props | live in the match's own `MatchScene` folder, outside the arena |
| lap + checkpoints | `LapTracker` polls its OWN racers' positions; it does not listen to the lap part |
| podium | `PodiumShowcase` only reads spot CFrames and moves the match's own karts onto them |
| fall plane, road nodes | already keyed per layer (`SetFallRescueYForLayer`, `SetRoadNodesForLayer`) |
| barriers | `BarrierShieldController` is client-side and driven by the local player's distance to a tagged wall — nothing is written into the map |

Two things needed building:

- **The flag marshal** is one authored rig, and each match runs its own start sequence on it.
  `MapInstance.acquireFlagMarshal(layerId)` hands a shared arena a per-match COPY, stamped and
  `PersistentPerPlayer`. It is registered with `MatchStreaming.registerLayerModel` rather than
  pinned to the member list, so spectators on the layer get it too. An exclusive arena still uses
  the authored rig, untouched.
- **Volt drops.** A bolt is no longer an instance the server owns. `VoltDropService` keeps the list
  (position, value, layer) and sends each client only the rows it may collect; `VoltPickupController`
  builds the models locally. Getting here took three passes, and the first two are the lesson: the
  bolts were distance-streamed (a co-located match saw and drove through bolts it could never
  collect), then `PersistentPerPlayer` — which still leaked, because the mode was set AFTER the model
  was parented and the thing had already replicated. **Visibility is a send, not a streaming flag.**
  Alongside: `crowded()` and the event restock count are per LAYER (three finales at the same
  coordinates each suppressed the others until only the first match had bolts), and a shared arena is
  scattered once per match on it rather than once per map.
- **Finding your arena from a client.** A shared clone carries no `MatchId` stamp, so the
  stamp-equality lookups (nav arrows, barrier shields) found nothing and silently fell back to the
  lobby. Each match now also tags its arena `Layer_<matchId> = true`, and `MatchLayer.arenaFor(layer)`
  is the one lookup both modes go through. Walk-UP code still reads `MatchId`: a prop copy finds its
  own match's container stamp, and lobby scenery finds nothing and stays free roam.
- **Interactive props** (the knock-props: 45-57 per map) are PER MATCH, the same way the marshal is.
  `MapInstance` lifts the authored set out of a shared clone into a `ServerStorage` stash before the
  clone is parented — so nobody ever sees the originals — and `acquireProps(layerId)` hands each match
  a copy of it in one `PersistentPerPlayer` container Model, stamped with the layer and registered
  with `MatchStreaming`. A barrel one race knocks over is still standing in the race beside it. Copies
  from different matches stand in the same spot, so they run in their own collision group
  (`Groups.LayeredProp`) that does not collide with itself — a group per match is impossible (32
  allowed, 50 matches), so two props in ONE match don't bump each other either.
  A prop tagged after the stash was taken belongs to no match: `layerOf` returns `"shared-arena"`,
  which matches no scene, so it stays inert rather than answering to the lobby.

`MatchStreaming.registerLayerModel` / `unregisterLayerModel` is the general form of this: any Model
that belongs to a layer but is not a kart rides the kart pin path, and unregisters itself on
`Destroying` so no caller has to remember it.

`MatchManager:AcquireArena` / `:ReleaseArena` own the registry. Slot handling is deliberately
UNCHANGED from the exclusive-arena design: a match still reserves its own slot in `Begin` and frees
it in `release()`, and only a shared arena takes a slot of its own (it outlives whichever match
loaded it). An attempt to move slot ownership into the registry broke launching outright and was
reverted — with the toggle off, every line of this path is what it always was. Release takes a match
id and looks the handle up (a match whose first-choice map failed to load holds a different one than
it asked for) and is idempotent, so the match's teardown and the manager's `release()` backstop can
both call it.

Not measured yet. That is the only thing still owed here.

Streaming already helps: `MatchStreaming` and the `StreamingIntegrity` fix
(`docs`-noted, `ServerInit`) keep clients from loading arenas they aren't in.

## 4. Kart pose replication

Already the most-optimised path in the codebase: `PoseBatcher` rebroadcasts one batched event per
match layer at 30Hz decoupled from the 20Hz upload, `PoseRelevance` culls by `MatchId`, and write
rate is LOD'd. `Net/Broadcast/PoseBatcher.luau:22-27` documents why the flush rate must stay ≥ the upload
rate.

The remaining win is the one already scaffolded and not wired: **Blink payload packing**
(`network/kart.blink`, `rokit.toml`). Poses currently ship as Luau tables through the standard
remote path; Blink packs them into buffers. That's a meaningful bandwidth cut on the hottest path
in the game and the infrastructure is already in the repo.

Priority: do this *after* the matchmaking work. It improves an already-working system; matchmaking
is blocking growth.

## 5. Smaller things, worth knowing

- **`Import` index build.** `Import.buildIndex` walks every descendant of `Services` on first use,
  and rescans once on a miss (`Services/Import.luau:15-31`). One-time and bounded, but a miss in a
  hot path pays for a full rescan. It's cached after; not a problem, just don't call `Import` inside
  a loop.
- **Server-authoritative displays.** `QueueDisplay` rebuilds screens server-side and
  `LobbyQueueService.tick` JSON-encodes the whole snapshot every 250ms to diff it
  (`LobbyQueueService.luau`, `local key = HttpService:JSONEncode(snap)`). Cheap at 8 stations,
  and it correctly avoids re-broadcasting unchanged state — but it is a full serialise per tick and
  would want a cheaper dirty-check if station count grows.
- **`ProfileInfo` / leaderboard fan-out.** Anything that replicates all-player state to all players
  is O(n²) in a full server. Worth a look before adding another one.
- **MessagingService fan-out is capped per SERVER, and the cap scales with that server's own player
  count** — not with the universe's. Anything where every server publishes to every other server is
  therefore O(servers) received per server per second, and breaks somewhere around fifty servers.
  The admin poll was built that way (each server republishing its subtotal once a second) and at
  ~2.5k CCU reported about 200 votes out of a far larger real count — the closing burst, where every
  server publishes its final tally in the same instant, was the most likely thing to be dropped.
  Fixed on 2026-09-05 by moving the tally to MemoryStore (`Services/Admin/PollTally`): each server
  writes its own row and reads the map, so a lost write costs one refresh instead of a wrong total.
  **Use MessagingService for a nudge, never for a running total** — and pair the nudge with a durable
  record, or a server that misses it (throttled, or started afterwards) silently shows its players
  nothing at all.

## 6. What to instrument (do this first)

Everything above is a guess until measured, and the analytics layer that just landed is the vehicle
for measuring it. Add as `Analytics.custom` heartbeats from a server-side ticker:

- server FPS (`Heartbeat` delta) and `Stats():GetTotalMemoryUsageMb()`
- player count and live arena count
- DataStore request budget at shutdown
- time from `QueuePad` to `MatchArrived` — the Match funnel already gives you the *conversion*;
  this gives you the *latency*

Custom events take a numeric `value`, so these chart directly. Keep the custom **fields**
low-cardinality (see `docs/analytics.md`) — bucket a frame time, never send the raw number as a
dimension.

## Recommended order

1. Instrument (§6). Cheap, and it tells you whether §2 and §3 are real.
2. Cross-server matchmaking (§1). This is the actual growth blocker.
3. Blink pose packing (§4). Already scaffolded.
4. Revisit `MAX_CONCURRENT` (§3) with real numbers.
