# Loading and replication

What a join costs, what preloading is actually for, and the four place settings that decide whether
a phone can hold the game. Measured against this place on 2026-08-20; re-measure before trusting a
number, the scripts to do it are at the bottom.

## What a join costs today

| Where | Instances | Streamed? |
| --- | --- | --- |
| `ReplicatedStorage` | 7150 — Assets 3446, KartTemplates 2967, Scripts 383, Sounds 175, DriverAnimations 115, Config 49 | **No.** Replicates in full before `game:IsLoaded()` returns |
| `StarterGui` | 9980 — Shared 3998, Lobby 3500, Match 2105, Debug 377 | **No.** Cloned into every `PlayerGui` on spawn |
| `Workspace` | 10849 | Yes |
| `ReplicatedFirst` | 56 | No — and the client blocks on it |

Re-measured 2026-09-06: `ReplicatedStorage` 7457, **`StarterGui` 12834** (up from 9980),
`ReplicatedFirst` 56. The unsheddable half of the join has grown by ~2900 instances, and it competes
for the same memory the world is being evicted from.

Roughly 17k instances land on every client, phone included, before anyone can play. Nothing in
`ReplicatedStorage` or `StarterGui` streams; the only lever there is not putting it in — see
"Delivering UI instead of shipping it".

`KartTemplates` has to stay client-side — `OwnKartView` / `RemoteKartView` resolve the sink offset off
it, and GarageShowroom, KartStandDisplay and PrizeModel all clone from it.

## A failed fetch is permanent

The single fact that turns a slow join into a broken session: **the client never retries a content id
it has already failed.** Auto-retry was removed around 2017 and staff have said it is not coming back.
The refusal is cached against the URL, so re-requesting the same id resolves straight back to
`Failure`, and reassigning the same string to `Image` is a no-op.

So a bad join does not merely load slowly, it loads *wrongly and permanently* — while the world, which
the engine does keep retrying, fills in behind it. That asymmetry is why "the icons never came back but
the map did" is the normal shape of the bug.

An asset the engine fetches on its own — authored art that ships visible, anything assigned at
runtime outside a warm pass — fails outside this module: nothing records it, nothing heals it, and the
"never fetched" warning does not count it. That is why a session can end with a blank shop while the
log names one missing asset. Warming an image is what puts it under the healer.

- **Images can be healed** by cache-busting: `rbxassetid://<id>` expands to
  `assetdelivery.roblox.com/v1/asset?id=<id>`, so `rbxassetid://<id>&retry=1` is a different URL that
  misses the failure cache. Assign the busted URL to the property. `AssetPreload` does this, capped at
  3 attempts.
- **Meshes cannot.** `MeshPart.MeshId` / `MeshContent` are not writable at runtime (collision geometry
  can't be rebuilt). `TextureID` is. For meshes the only defence is fetching them early — which is what
  `AssetPreload.warmKart` exists for.
- `Enum.AssetFetchStatus` has five items, not four: Success, Failure, None, **Loading**, TimedOut. Only
  Failure and TimedOut are verdicts.
- `PreloadAsync` reports `Failure` for a `Sound` whose load pipeline never started, so sound ids give
  false failures — `AssetPreload` tracks and skips them.
- The callback can report `Failure` on an asset still in flight, so re-check `GetAssetFetchStatus`
  before acting on one.

## Why it doesn't recover

Streaming keeps trying, so a half-built lobby should fill in a second later. When it doesn't, it is not
that the geometry never arrived — it arrived and was **thrown back out**.

`StreamOutBehavior` defaults to `LowMemory`, which means: *"the client only streams out regions beyond
the minimum radius in a low memory situation."* Minimum radius defaults to 64 studs. So a client under
memory pressure sheds everything past ~64 studs and keeps shedding, while `Persistent` models — which
"are never streamed out" — stay. A world that streams in and is immediately evicted never completes,
and the player sees a stable, permanent hole.

That is the signature to recognise: **the things still standing are the Persistent ones.** A garage
showing the podium (authored `Persistent`) floating in nothing, with a few props inside the 64-stud
floor, is not a slow load. It is a client at its memory ceiling.

Two different budgets get confused here, so keep them apart.

**Graphics memory** is what actually reaches a ceiling, and it is driven by *distinct assets*, not by
how many instances reference them. This place has **1166 distinct meshes and 276 distinct textures**
across Workspace, ReplicatedStorage, StarterGui and Lighting. That is where hundreds of megabytes go,
and it is the number to attack for low-end devices: fewer unique meshes, fewer unique textures, reuse
over variety.

**Instance count** is a replication and join-time cost, and lands in its own much smaller memory
category. It still matters, because none of it can ever be reclaimed by streaming:

| Unsheddable | Instances |
| --- | --- |
| `ReplicatedStorage` | 7150 |
| `PlayerGui` (the engine's copy of StarterGui, made on first character spawn) | ~9980 |
| `ReplicatedFirst` | 56 |

Whether the client *also* holds `game.StarterGui` with its contents is unverified — check with
`print(#game:GetService("StarterGui"):GetDescendants())` on a live client before assuming it doubles.

Note the tension preloading creates: **it raises resident graphics memory**, so on a client already at
the ceiling, warming more assets works against this. Warm what will certainly be used (menu icons, the
equipped kart) and nothing speculative.

To confirm it on a live client: F9 → Memory tab, and read total usage against the device. If
`GraphicsTexture` + `GraphicsMeshParts` + `Instances` are near the ceiling, this is the bug and no
loading change will fix it.

## What preloading is for

Roblox's performance guidance names overusing `PreloadAsync` — "loading the entire Workspace" — as the
mistake that makes joins slow, and scopes it to three things: loading-screen images, menu button and
icon images, and assets in the starting area. It also says to pass **one table in one call** and read
progress off the callback, rather than calling it in a loop.

What we preload, and nothing else:

| Pass | Contents | Count |
| --- | --- | --- |
| `warm()` | map vote images + race banner words + the 3/2/1/GO ids (`COUNTDOWN_IDS`), nothing else. Cut 2026-08-21: all icons (they draw inside panels the player opens; the heal sweep repairs a refused one) and the UI/Summon sounds (a replicated Sound is engine-loaded eagerly anyway — measured, see docs/audio.md). The old catalog starved the join pipe into TimedOut | 17 |
| equipped kart | the meshes and liveries of the kart we will actually race | ~94 |
| `warmAbility(id)` | one ability's folder, on demand when a cast becomes likely | ~51 avg |
| `watchKarts()` | each kart as it spawns, template-deduped | usually free |

The countdown numbers and the banner words are then **primed**: fetched is not drawn, so `primeImages`
draws each id at one pixel under everything else for a few frames and holds it a second, because the
rasterise is asynchronous and a same-frame teardown throws the decode away. That is the whole reason
3/2/1/GO used to pop in exactly once. Their ids are listed in `AssetPreload` rather than read off
`SharedUI.Countdown`, so the warm never waits for that screen; a swap in Studio not mirrored there
costs the warm, not the countdown.

Each pass is one call, and each waits while `ContentProvider.RequestQueueSize` is above 32 so it never
piles onto an engine that is still fetching the map. Back off on the queue, but **never wait on it as a
"done" signal** — it rises and falls as the world streams, so it never reaches zero.

**The world is not preloaded and should not be.** `LoadingScreen.warmMap` is the one exception: a tight
ring around the grid (120 studs, 300 parts) on a reserved match or tutorial server, where the player
lands seconds before a race they never chose to load. It is gated on `workspace.RaceServer`, so on the
public lobby it does nothing at all.

## The boot screen

`ReplicatedFirst/LoadingScreen` holds until the world has replicated (`game:IsLoaded()`), the profile
has landed (`DataReady`), the logo intro has finished, and the client is dressed (`ClientBootReady`).

`game:IsLoaded()` means the initial DataModel arrived. Under StreamingEnabled it says **nothing** about
whether the lobby around the spawn is here — which is how a join used to land in a grey void with a few
props floating in it. So the screen also waits for ground under the character (a downward ray, capped
at 8s). `RequestStreamAroundAsync` is not usable for this on the client: it errors there, so a
client-side wait on it is a silent no-op (see `GarageStreaming`).

**On a match server it also holds for the race.** A reserved server has a lobby in it, but it is
scenery — nobody queues there and the party is only standing in it while `MatchHost` waits for the rest
of the grid. Opening onto it showed one arrival as three: loading screen, lobby, then the map vote.
So the screen stays up until the match's first phase. Two attributes carry it, because this script
runs before `ReplicatedStorage` has replicated and cannot hear a remote: `MatchExpected`
(`MatchService`, off the arriving plan — so an ordinary join between races is never held) and
`MatchPhase` (`Match`, on every phase it broadcasts).

**The hold is bounded by silence, not by a clock.** A flat 30s cap was shorter than the arrival it
covers — `ArrivalTimeout` (25s) for the roster, then every client reporting in, and only then a first
phase — so a ranked party watched the screen lift onto the reserved server's lobby mid-wait, walked
off it, and arrived in the training area. `MatchHost` now narrates the wait on a third attribute,
`MatchArrivalStatus` ("Waiting for players (2/4)… 12s", then "Getting everyone ready…", then
"Starting the match…"), and that stamp is both the label's text and the proof the host is alive:
`RACE_HOLD` (30s) is measured from the last one, with `RACE_HOLD_MAX` (90s) as the backstop for a host
that is talking but stuck. Every path out of `MatchHost`'s loop clears it, or the screen would hold for
news that stopped coming. The percentage readout stands aside while it is set (`Settle.STATUS_ATTR`,
the same line the teleport screen writes) and comes back if it is cleared.

**And the skip is refused for as long as the hold is up.** "Click anywhere to skip!" is armed after
6s of any wait, and on an arrival a press put the player straight into the reserved server's lobby —
the one thing the hold exists to prevent. The prompt is not offered while a race is still coming, a
press is dropped rather than deferred (the tutorial decides a join gets a race *after* the profile
lands, well past that 6s, so the prompt can already be up), and it is withdrawn and re-offered rather
than left on screen doing nothing. Once the hold gives up on a race that never came, the wait is an
ordinary one and gets its way out back.

`MatchHost` also plants the party where they land — `WalkSpeed`/`JumpPower`/`JumpHeight` 0 until
`MatchManager:Begin` — and `TrainingService` refuses the pad on a reserved match server outright. A
reserved server ships the whole lobby build, so an arrival who walks off the spawn during the wait can
be standing in the training area when the grid is built, which is a racer the round never gets.

The hold is **not** gated on `Workspace.RaceServer`. A first race hosted on this server — the tutorial
with `MatchmakingConfig.MatchPlaceId` at 0, and the Studio walk-through — is the same arrival and was
the one still shown as loading screen, lobby, then match; `TutorialService` stamps `MatchExpected`
itself the moment it decides the join gets a race, and clears it if nothing launches. That is also why
there is no longer a `StartDelay` beat in the lobby: nobody is looking at the lobby to spend it on.

The two sides must not wait on each other. The host holds the ballot until every client reports in, so
on a match server `ClientInit` reports `ClientBootDone` at **`ClientBootReady`** rather than at
`BootScreenDone` — the controllers are up, which is what the server actually needs to know. The vote
then lands *under* the cover, and `BootGate` releases on `BootScreenLifting` (stamped as the fade
starts, half a second before `BootScreenDone`) so the ballot and the grid camera are up and running by
the time the fade reveals them.

## Delivering UI instead of shipping it

`StarterGui` is copied wholesale into every player's `PlayerGui` on first character spawn. There is no
partial copy, so anything authored there is paid for by every player whether or not they can ever open
it. For UI with a hard eligibility rule, stage it where it does not replicate and hand it out instead.

The admin panel is the worked example: `Admin` (1106 instances) moved from
`StarterGui.Debug.DebugUI` to **`ServerStorage.UIStaging.Admin`**, and `AdminAuth.mark()` clones it
into an admin's `PlayerGui.DebugUI` alongside stamping `IsAdmin`. `AdminPanel.attach()` finds no frame
for an ordinary player and returns a silent no-op handle, re-attaching off `DebugUI.ChildAdded` if the
clone lands later — it must not block, it runs on KartController's `Init`.

Two things to keep right if you do this again:

- **The screen must stay in StarterGui**, only the panel moves. `DebugUI` also carries `KartDebugHUD`
  and the legacy `AdminPanel` frame, and that legacy frame ships `Visible = true` — `attach()` is what
  puts it away, so the early return has to come *after* that, not before.
- **`Archivable` must be true** on the staged copy or `Clone()` silently returns nil.

Studio-only UI keeps working: `AdminAuth.isAdmin` returns true under `RunService:IsStudio()`, so a
playtest always gets the panel delivered.

## "The code never finds it"

Every world-binding controller in the lobby has hit the same bug, and it has one cause.

`ModelStreamingBehavior` defaults to **Legacy**, which replicates *"the Model container and non-BasePart
descendants immediately"* while *"BaseParts stream based on distance"*. So at join, every Model in
Workspace is already in the client's DataModel — **empty**. Tags resolve. `FindFirstChild` succeeds.
`GetTagged` returns all of them. And there is nothing inside any of them.

That is why "the code never finds it" is the wrong description: the code finds the container instantly
and paints a shell. What it does next decides whether the feature ever works:

| Controller | What it found | What went wrong |
| --- | --- | --- |
| `AbilityShopDisplay` | the panel BasePart, no gui | `consider` filtered to BaseParts, so the SurfaceGui landing later was ignored — panel blank for the session |
| `KartStandDisplay` | the stand folder, no billboard | `paint` ran once from `bind`; its only other trigger is a KartId change, one per restock hour |
| `SpotlightWatcher` | the Model, 0 parts | gave up after 30s and never looked again |

All three are fixed to re-arm on arrival. The rules that keep it fixed:

1. **Never latch a resolution of world content.** Re-resolve on every use. `KartStandDisplay.sceneRoot()`
   is the shape; a cached `root` is a bug waiting for the first stream-out.
2. **Drive from a sweep or an arrival signal, never from a one-time bind.** If a repaint is only
   reachable from `bind()` or from a rare data change, it will eventually run against a shell.
3. **"Not found" is a timing state, not an error.** Warn only after a bounded deadline, and re-arm
   rather than give up — a give-up is how a feature stays dead for a whole session.
4. **Look the root up recursively** (`FindFirstChild(name, true)`). A direct-children lookup works right
   up until someone nests the room.

Setting `ModelStreamingBehavior = Improved` removes the hollow-container case at the source: a model
with BaseParts then *"streams in only when a BasePart becomes eligible"*, so a container never arrives
empty. Do the code fixes first regardless — under Improved the arrival signals become the only path in,
so a controller that does not re-arm gets worse, not better.

## Place settings — Studio only

These five are **not scriptable in this engine build** (`workspace.StreamingTargetRadius` and friends
raise "not a valid member"). Set them in Studio's Properties panel on Workspace and save the place; a
runtime write is not an option and would not persist anyway.

| Property | Set to | Why |
| --- | --- | --- |
| `StreamingEnabled` | `true` | already on |
| `ModelStreamingBehavior` | **Improved** | models with BaseParts stream only when a part is eligible; the `Legacy` default replicates every model container on join. Cuts memory and network load |
| `StreamOutBehavior` | **Opportunistic** | the `LowMemory` default only sheds content under pressure. Opportunistic drops everything past the target radius and, per Roblox, "significantly reduces memory usage and helps prevent out-of-memory crashes" — the mobile setting |
| `StreamingIntegrityMode` | **PauseOutsideLoadedArea** | a player who outruns the stream is paused instead of dropped through the floor. Customise the pause with `Player.GameplayPaused` |
| `StreamingMinRadius` | **leave at 64** | the engine scales between min and target per device; raising the minimum is how you take that away from low-end hardware |
| `StreamingTargetRadius` | **leave at 1024** | balances visibility against footprint. Never set it equal to the minimum — the gap is what stops a network stall becoming a pause |

## When a map counts as "loaded"

Measured 2026-09-06, one LongHallway race in Studio — a desktop client against a local server, which is
the best case there is. `NavArrowController` logs the road chain it can actually see, once a second:

```
[Match M1] phase: Racing (120s)
[NavArrow] chain 0 -> 82 nodes streamed      <- the green light
[NavArrow] chain 504 -> 510 nodes streamed   <- the finish
```

**82 of 510 road nodes at the start, still arriving at the flag.** A map does not "load"; it trickles,
for as long as the player keeps driving into it. On a phone — whose radius the engine scales down, and
whose memory makes `Opportunistic` evict behind them — the same trickle is slower and lossy, and that
is what gets reported as "the map didn't load".

Both gates that were supposed to catch this answered a different question:

- The client's loading-gate ack asked whether the **part count near the grid had stopped changing** for
  0.6s. Under a trickle it plateaus constantly, so the ack fired at 82 nodes and `Loading` cleared in 1s.
- The transition cover asked whether the player was **mounted on a kart**, which is true the instant the
  server seats them — and the server seats them after a 6s prefetch that logs "spawning anyway" when it
  expires. The one case the cover exists for is the one it could not see.

### The contract: `Scripts/MapReady`

One shared answer, used by both. Ready means:

1. **Ground under the arrival point** — a downward ray. True of a grid pad, a training floor and a lobby
   slab alike, which is why it is the half that runs everywhere.
2. **Unbroken road ahead of it** — `ROAD_AHEAD` (400) studs walked along `RoadPath`, refusing any step
   longer than this chain's own median spacing × 3. The road nodes are the one authored thing that says
   where the track goes, so if the nodes in front of the grid are here, so is the ground they were laid
   on. The threshold is measured per chain because node spacing is a plugin setting and differs per map.

**Ask with a ray, not a sphere.** `mapReady` used to be `#GetPartBoundsInRadius(pos, 200) > 0`, polled
every 0.15s, and it showed up in the MicroProfiler as an 8.8ms `QueryDescendants` frame. Measured over
854 parts: uncapped **1.77ms**, `OverlapParams.MaxParts = 1` **0.60ms** (the cap saves building the
table, not the broadphase traversal — `MaxParts` defaults to 0, meaning no limit), a single downward
raycast **0.003ms**. The ray is also the better question: floor under the grid is what a camera needs,
where a sphere answers yes to one lamp post. `MapReady`'s chain read is cached for 0.4s behind weak
keys for the same reason — the transition cover polls it 20 times a second.

`MapInstance.prepGameLogic` stamps `RoadNodeCount` on GameLogic at load: a client cannot otherwise tell
an unstreamed chain from a map that never had one. A map with fewer than two nodes warns at load and
falls back to the bare ground check.

| Caller | Was | Now |
| --- | --- | --- |
| `MatchViewController.reportMapLoaded` | part count settled for 0.6s, 12s ceiling | `MapReady.check` at the grid, 18s ceiling (inside `RoundConfig.MapLoadTimeout` = 20) |
| `TransitionCoverController.grounded` | "mounted on a kart" | `MapReady.check` at the kart's `SnapPosition` — ground only outside a match, since training and the lobby have no GameLogic |

Neither traps anyone: the ack still sends a partial once its ceiling is up, the cover still lifts at
`MAX_HOLD`. Both now **warn** when they do, and so does the cover (`[Cover] lifted on an unfinished
world`, naming the gate that was still holding). Those three lines are the report this failure never
had — before them, a player whose map never arrived produced no output on either side.

### Hold an area; asking for it once is not enough

`RequestStreamAroundAsync` is a hint. Roblox's own announcement: *"this API does not guarantee what will
be streamed around the requested location… Other conditions in the engine, such as limited client
memory, may prevent the request from being fully satisfied"* — and repeat calls can cancel earlier ones,
which matters here because four callers can overlap on one player. The thing that keeps a region
resident is a replication focus, and `AddReplicationFocus` / `ReplicationFocus` are **server-only** (no
effect from a LocalScript).

Training is the case that needed one: **1923 studs from the lobby**, so nothing of it is resident when
you walk onto the pad, and **1955 × 2826 studs** in size — its far corner 2332 studs from the entrance,
over twice `StreamingTargetRadius`, so it can never all be here at once either. It had the one-shot
prefetch and nothing else, with a cover fade, a character wait and a kart spawn in between.
`TrainingService.holdArea` adds a focus on `TrainingSpawn` for the session, released on every exit path
including the ones that never call `leaveTraining` — the same thing `GarageStreaming` does for the
showroom. The kart's own `ReplicationFocus` follows the player from there.

Two silent holes closed alongside it:

- `MatchStreaming`'s stray-focus audit now covers **any layer that owns its world** (`hasOwnWorld`), not
  just matches. Training was excluded, which is why every streaming fault there was silent.
- `refocus` no longer refuses layer `""` for a player with **no character**. `PlayerRider.stow` takes the
  body away for any seated kart, not just a match one, and a nil focus with no body does not mean
  "follow the character" — it means no streaming anchor at all.

### What is still wrong, and it is content

| | instances | loose parts | Default models | Atomic |
| --- | --- | --- | --- | --- |
| Forest | 1520 | 306 | 120 | **0** |
| Underwater | 1772 | 308 | 66 | **0** |
| Studs | 1217 | 152 | 94 | **0** |
| Desert | 1478 | 274 | 152 | **0** |
| LongHallway | **11628** | 812 | 469 | **0** |
| `Workspace.Training` | — | 237 | 192 | 5 |

**No map contains a single `Atomic` model**, so every structure arrives part by part in whatever order
the region grid hands it over. And `Model.LevelOfDetail` is unused across the entire place — it is
Roblox's own fill-in for content past the radius ("lightweight composite or imposter meshes, making the
world look visually complete"), and it needs Models to hang off, which loose parts are not. Both are
Studio work, and together they are worth more than any further code change here. Start with LongHallway:
it is 8× the next map and it is what the ballot picks.

Also open: LongHallway's pines reference `rbxassetid://123452801707646`, which this experience is not
authorised to use (`Unable to load … User is not authorized to access Asset`), so those meshes render
untextured for everyone on every device — see `docs/asset-access.md`. And the five place settings below
have never been verified as actually applied; they are not scriptable, so read them off the Properties
panel.

## Open, ranked

1. **Re-measured 2026-09-06: 1764 distinct meshes and 336 distinct textures** (was 1166/276 — up 51%).
   Client-resident before any map loads: 646 unique meshes in `Workspace` plus 478 more that only
   `ReplicatedStorage` has, of which **`KartTemplates` alone is 409 unique meshes across 3243
   instances** and cannot stream. An arena adds up to 640 more. This is the graphics-memory bill, and it is what puts
   a phone near the ceiling where the world starts getting evicted. Reducing unique assets — reusing a
   mesh instead of authoring a variant, sharing a texture across props — buys more than any amount of
   loading faster. Measure per-category in a live client with F9 → Memory before deciding what to cut.
2. **The unsheddable instance payload** (re-measured 2026-09-06: `ReplicatedStorage` 7457, `StarterGui`
   **12833** — `Shared/SharedUI` 4104, `Lobby/LobbyUI` 3268, `Shared/ModalUI` 1891, `Match/MatchUI` 673,
   `Debug/DebugUI` 375): `ReplicatedStorage` 7150 and the `PlayerGui` copy ~9980,
   neither reclaimable by streaming. The admin panel is already delivered rather than shipped (below).
   Remaining: `DebugUI.AdminPanel` is a **dead** 355-instance frame that still ships `Visible = true`
   and is only put away by client code every session — deleting it is free. `StarterGui.Match` (2105)
   and `SharedUI.SettingsPanel` (1417) are the next candidates, but both need the UI loader to handle
   a screen that is not present until first open.
3. **The lobby has no atomicity.** `Workspace.Lobby` holds 149 loose BaseParts that stream individually
   by distance, plus 890 parts across 137 Models — **every one of them `ModelStreamingMode = Default`**.
   78 of the loose parts are in `Spawn Area`, the ground you stand on. Group each coherent structure
   into a Model and set it `Atomic` so it arrives whole. Do not reach for `Persistent` to paper over
   memory pressure at scale: it is unsheddable too, so it moves the problem rather than fixing it.

   `Persistent` is right in one narrow case — **a small thing that a Persistent thing depends on**.
   The garage's `Led Lights` were `Default` while the podiums they light were `Persistent`, so under
   pressure the stands stayed and the fixtures were evicted, and the garage opened onto lit-from-nowhere
   podiums with `[KartShowcase] Garage['Led Lights'] has no ring fixtures` in the console. Both halves
   of a ring have to carry the same rule. All 11 fixtures are Persistent now and `GarageStreaming`
   audits `Led Lights` alongside `Podium`, so the next one added Default warns instead of going dark.
   A fixture must be a **Model** to carry the mode at all — `Legendary Light` was a Folder, which also
   meant `resolveLights`' `fixture:GetPivot()` fallback would have errored on it had its lenses ever
   been removed.
4. **A mesh that misses its fetch is gone for the session.** `warmKart` narrows the window; nothing
   closes it. `AssetService:CreateMeshPartAsync` + `MeshPart:ApplyMesh` is the only route and it costs a
   lag spike.
5. Three driver animations are pending moderation or owned by another account
   (`115615630751883`, `93305610506282`, `78150038176250`) — they load and have no length. Re-upload
   under the place owner; no code fix exists. See `docs/asset-access.md`.

## Diagnosing a bad session

`AssetPreload.audit()` separates the three causes that look identical on screen — not replicated
(streaming), replicated but hidden (`LocalTransparencyModifier`), or replicated and visible with content
that never arrived — and reports boot state, because a controller the loader abandoned at its 20s
timeout never writes its icons and that looks exactly like a failed fetch. It prints itself once,
automatically, when the healer gives up.

`KartController.audit()` does the same for karts: a scene that never replicated, a kart that replicated
but never got a view, or a view on a silent pose stream.

**Studio Edit mode cannot test any of this** — every id, valid or bogus, reports `Failure` from the
callback and `Loading` from `GetAssetFetchStatus`. Verify in a real client.

### Re-measuring

```lua
-- join payload
for _, svc in { "ReplicatedStorage", "StarterGui", "ReplicatedFirst" } do
	print(svc, #game:GetService(svc):GetDescendants())
end
-- lobby atomicity: loose parts stream one at a time
local lobby, loose = workspace.Lobby, 0
for _, d in lobby:GetDescendants() do
	if d:IsA("BasePart") then
		local a, inModel = d.Parent, false
		while a and a ~= lobby do
			if a:IsA("Model") then inModel = true break end
			a = a.Parent
		end
		if not inModel then loose += 1 end
	end
end
print("loose parts", loose)
```
