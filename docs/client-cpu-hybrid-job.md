# Client CPU: WaitingHybridScriptsJob

Where client Luau time actually goes, why the Creator Hub chart can't name the offender, and the
inventory of everything in this repo that bills to that bucket. Read before "optimising" a client
loop off a dashboard screenshot.

## The bucket is not a script

`WaitingHybridScriptsJob` is the scheduler job that resumes **every Lua thread that is not running
inside a RunService step callback**. On the client that is:

| Bills to the hybrid job | Bills somewhere else |
|---|---|
| `RemoteEvent.OnClientEvent` handlers, Blink dispatch | `Heartbeat` / `PreSimulation` / `PostSimulation` connections |
| Deferred Instance-signal callbacks: `Changed`, `GetPropertyChangedSignal`, `GetAttributeChangedSignal`, `Activated`, `ChildAdded` | `RenderStepped` / `BindToRenderStep` (render step) |
| `task.spawn` / `task.defer` / `task.delay` bodies | `GC` (its own bucket) |
| every `task.wait()` loop body, including `Loop.every` | engine work (UI layout, tweens) under Miscellaneous |
| `WaitForChild` resumptions, module require work at boot | |

Roblox's default `SignalBehavior = Deferred` is why the second row of the left column is so large: a
`:Connect` on an Instance event does **not** run at the connect site, it is resumed later by this job.

**The chart already narrows this a lot.** On the 2026-08-25 capture, `RunService.Heartbeat` was
0.440 ms and every other step bucket was ~0, against 22.7 ms of hybrid job. All connected per-frame
work is cheap. The entire cost is resumed threads: event handlers and wait loops.

## The dashboard is a dead end past this point

Client CPU on the Creator Hub supports five fixed categories (Scripts, Networking, Physics,
Animation, Miscellaneous) with fixed subcategories. There are **no custom categories, no per-script
attribution, and no CPU equivalent of `debug.setmemorycategory`**. This has been asked for on the
announcement thread and is not shipped.

Two things to get right when reading that page:

- The percentile selector is **P10 / P50 / P90**, and P10 is the *lightest* tenth of sessions. Peaks
  at P10 are a floor that hits everyone, not a device-tier tail. Always compare all three.
- There is no fleet-wide per-script view for **clients**, at all. Server-side, one live server's
  ScriptProfiler recording does cover every player on it.

## Tooling ladder

1. **ScriptProfiler** — Developer Console, tools dropdown. Works in the live game. Samples every
   executing call stack at 1 kHz (10 kHz available), Client or Server, 1/5/10 min or manual. Gives
   per-function CPU with `Source` and line number, and exports JSON. It only records functions that
   burn CPU, so sleeping threads drop out, which is exactly the filter this problem needs.
   **Start here.**
2. **MicroProfiler** (`Ctrl+F6`, `Ctrl+P` to pause) — frame-shaped rather than function-shaped. Use
   it for burst diagnosis, where ScriptProfiler's averages hide a 20 ms one-frame stall.
3. **Our own labels** — what self-describes in a capture:
   - `Controllers/Shared/Loop.luau` labels each tick `Loop <ModuleName>`, read from `debug.info(2, "s")`
     at registration (the spawned thread has no caller stack).
   - `Controllers/Shared/UIAnim.luau` labels its per-frame drivers `UIAnim gradients` / `fade` / `spin`
     / `pulse` / `breathe` / `drift`, through a `profiled(label, fn)` wrapper. A wrapper, not an inline
     begin/end pair: those bodies return early all over, and an annotation has to close on every path.
   - `Controllers/Shared/PropAnim.luau` labels each rig's step `Prop <system>`.
   - Anything still showing as a bare `Script_<name>` with raw `newindex_*` children underneath is
     therefore NOT one of those, which is most of what a label is for.
   - **Remote handlers are NOT labelled, and must not be.** `Scripts/Network.luau` says why at the
     `bind` site: an annotation lives on the current frame's stack, and a listener that yields
     (`WaitForChild`, `task.wait`, an `InvokeServer` round trip) or errors leaves the `profileend`
     with nothing open, which is "No active profile annotation" once per remote, forever. The same
     rules out wrapping `ModuleLoader`'s `Init`/`Start`, which yield by design.

   The profiler truncates a label at 63 characters, which is why `Loop` emits only the last path
   component: the full source path spends 46 characters on `Players.<name>.PlayerScripts.Controllers.`
   before reaching anything that identifies the loop.

**Never diagnose from a Play Solo capture.** The 2026-08-26 dump had `Script_ServerInit`,
`Script_BlinkServer`, `Script_BlinkClient`, plus `Script_Argon`, `Script_MoonAnimator`,
`Script_MapValidatorPlugin` and `Script_RigEdit` in one timeline. Studio plugins share the Lua
scheduler and land in this same job; Argon polls the filesystem continuously. Use `Start Player`, or
a real client.

## Inventory: what bills to the job in this repo

Counts over `StarterPlayer` + `ReplicatedFirst` + `ReplicatedStorage/{Scripts,Config}`.

| Surface | Count | Shape | Notes |
|---|---:|---|---|
| `task.delay(` | 314 | burst | one-shots, concentrated in abilities + panel UI |
| `task.spawn(` | 286 | burst | |
| `task.wait(` | 161 | steady | |
| `task.defer(` | 86 | burst | |
| `GetAttributeChangedSignal(` | 136 | event | deferred resumption |
| `GetPropertyChangedSignal(` | 101 | event | 19 of them on `AbsoluteSize` |
| `Loop.every(` | 15 | steady | parked when `active()` is false |
| `Network.onClient("…")` | 52 | event | 17 fired during the 2026-08-26 capture |

### The 15 `Loop.every` sites, by interval

| Interval | Sites |
|---|---|
| 1/15 s | `Race/RaceHUDController` |
| 1/10 s | `Race/InGameHud/RaceInfo` |
| 0.25 s | `Match/MatchesBoardController`, `Match/MatchHudController`, `Menu/SelectionController`, `Menu/VotingController` |
| 1 s | `Lobby/Panels/StockShopController`, `Lobby/Panels/TasksPanelController`, `Lobby/World/AbilityShopDisplay`, `Lobby/World/KartStandDisplay` |
| named const | `Race/CountdownController`, `Race/NavArrowController`, `Race/OtherPlayersController`, `System/NetInfoController` |

## Confirmed by profile

**2026-09-06 — the first one.** A MicroProfiler capture during Selection named
`Heartbeat -> delayedThreads -> Script_main -> namecall_QueryDescendants`, **8.769 ms in one frame**.
The caller was `MatchViewController.mapReady`: `#Workspace:GetPartBoundsInRadius(pos, 200) > 0`, with no
`OverlapParams`, polled every 0.15 s from the selection-phase stream wait — a broadphase walk of a
200-stud sphere over a streamed arena, plus a table of every part in it, to compare a count against zero.

Measured on 854 parts in range:

| | cost |
|---|---:|
| no `OverlapParams` (`MaxParts` defaults to 0 = unlimited) | 1.7689 ms |
| `OverlapParams.MaxParts = 1` | 0.6028 ms |
| one downward `Workspace:Raycast` | **0.0031 ms** |

**`MaxParts` caps the result table, not the traversal** — capping it is a 2.9x win, the ray is 570x. It
is now `MapReady.ground(pos)`, a single ray, which is also the better question (floor under the grid,
where a sphere says yes to a lamp post). Two lessons for the next one: a bounds query in a poll loop is
the shape to look for, and `MaxParts` is not the fix.

For reference, over this place's 6760 Workspace descendants:
`FindFirstChild(name, true)` is **0.19 ms** on a miss and 0.037 ms on a hit, against 0.00015 ms for a
direct child. There are 218 recursive finds on the client; they are fine at bind time and expensive in
a loop.

**2026-09-06 — the second, and it is this job's biggest single frame.** A boot capture shows
`Thread (FG) 69.515ms -> WaitingHybridScriptsJob 69.144ms -> deferredThreads 68.959ms -> a dozen
`Script_ClientInit` blocks` (the first 15.4ms), i.e. **the entire client boot in one 69ms frame**
(68-80ms across captures).

Cause: `ModuleLoader` runs every module's `require`, then every `Init()`, then every `Start()` in one
thread, and `task.spawn` resumes synchronously — so a module that does not yield hands straight back
and the next starts in the same frame. The load loop had a yield every 25th module (added for Roblox's
10s script timeout); **the Init and Start loops had none at all**.

Fixed with a time budget: `breathe()` yields whenever the boot thread has held the frame for
`BOOT_FRAME_BUDGET` (8ms, overridable via the `BootFrameBudget` attribute), called after every module
in all three loops. Budgeted by time rather than module count because module cost varies by two orders
of magnitude. Total CPU is unchanged — it just stops landing in one frame. Expect boot wall-clock to
grow by roughly the number of extra frame boundaries (~9 at 60fps, tens of ms against a 7-8s boot).

Watch for: a module that assumed its `Init` and `Start` ran in the same frame now has real time
between them. Nothing may — a single yielding module already broke that — but it is the one
behavioural edge this change has.
## Ranked suspects

Ranked by structural risk, **not** by measurement. Nothing below is confirmed.

1. **TopbarPlus v3 (`ClientModuleUtils/_Icon`)** — live in `AdminPanel`, `LeaderboardController` and
   `SettingsController`, and present as `Script__Icon` in the capture. It owns 10 of the 19
   `AbsoluteSize` watchers plus its own `task.delay` cluster across `Widget`, `Caption`, `Utility`
   and `Overflow`. Vendored, never audited, and layout-reactive: the worst combination here.
2. **Ability bursts** — `RocketLauncher` (10), `MiniMode` (8), `UFO` (7), `SlimeThrow` (7),
   `GiantMode` (7), `FreakyFriday` (6), `DiscoFever` (6) scheduler calls each, plus `Util/VFX`.
   Spike-shaped, and the chart's spikes are spike-shaped.
3. **Panel open/close** — `ExclusiveShopController` (11), `GarageUnlock` (11), `MenuManager` (10),
   `TransitionCoverController` (8), `StockShopController` (8), `LobbyUIController` (8).
   One frame of cost, but a frame the player is looking at.
4. **`Race/RaceBannerController`** — 17 scheduler calls, the highest of any single controller.
5. **`AbsoluteSize` reactors outside `_Icon`** — 9 sites, each firing per layout pass.

## Already fine. Do not "optimise" these.

Confirmed by reading, so that nobody burns a day here:

- **Loops are parked.** `Loop.every` sleeps at `idle` (1 s) whenever `active()` is false, and 14 of
  the 15 sites pass one. A parked loop costs one wakeup a second. See `docs/` note on client loops.
- **Only one un-migrated wait loop remains** on the client (`MatchesBoardController`, and it already
  varies its own poll between a fast and a slow rate). The `while true do` hits elsewhere are the
  free-thread runner idiom inside `Signal` / `Maid`, not polling.
- **The standings channel is already cheap.** `LapTracker` broadcasts `RacePositions` at
  `POSITION_INTERVAL = 0.4` s (2.5 Hz), writes `Place` / `Lap` / `Ping` through `setIfChanged`, and
  buckets ping before writing. Attribute watchers on the client are all low-frequency
  (`Role`, `OwnerUserId`, `TeamId`, `MatchId`).
- **Pose is off this path.** Kart pose runs over Blink with one dispatcher, LOD and 30 Hz culling.
- **UI motion is on the render step**, not in wait loops. `UIAnim` drives springs off render-step
  connections, which bill to a different bucket.

## Playbook

When the profile does name something, in preference order:

1. **Delete the work.** A reactor that recomputes on `AbsoluteSize` when nothing it draws depends on
   size is pure cost.
2. **Gate it.** Anything zone-scoped belongs behind `Transitions` enter/exit or a `Loop.every`
   `active` predicate rather than running everywhere. See `docs/zones-and-transitions.md`.
3. **Coalesce.** Many `AbsoluteSize` / attribute reactors firing into one relayout should set a dirty
   flag and do the work once on the next step, not once per signal.
4. **Move it to the step it belongs on.** Per-frame work belongs on a connection, not a
   `task.wait()` loop: a connection is cheaper to schedule and lands in a bucket the dashboard can
   actually chart.
5. **Only then, make it faster.**

## Open

- One profile hit is now confirmed (above). Everything in "Ranked suspects" is still inference from
  call-site census.
- **The vendored barrel.** `Utilities/ModuleUtils/init.luau` eagerly `require`s all 35 vendored modules
  — 38,770 LOC, headed by `_Zone` (4803), `_Promise` (2241), `_Quaternion` (2068), `_FastCastRedux`
  (1170), `_CollisionParticles` (1138) — and ~15 client controllers require the barrel. Our code uses
  **four** of them: `Trove` (12 refs), `Octree` (2), `Batcher` (1), and `_Icon` (required directly).
  None has module-scope side effects, so this is boot CPU and resident memory, not a running loop. The
  per-module require cost is **unmeasured** — a clone-and-require benchmark errors out — so measure in a
  real client before refactoring the barrel to lazy `__index` or pointing the 15 call sites at the three
  modules directly.
- **Per-frame code is clean.** A sweep of all 109 client per-frame binds for recursive finds,
  `GetDescendants`, spatial queries and per-frame allocation returned no true positives — the two hits
  were one-shot callbacks inside the same function. Do not spend another pass here.
- Client-side fleet-wide attribution does not exist on the platform. If it is ever needed, the design
  is an `os.clock()` accumulator on the two labelled choke points, sampled at 1-2 % of sessions and
  keyed by `Zone`, reported to a DataStore hour bucket. **Not** through `AnalyticsService`: funnel
  custom fields cap at 8,000 unique value-combinations experience-wide, and timings would burn that
  in an afternoon and take the eight real funnels down with them. See `docs/analytics.md`.
