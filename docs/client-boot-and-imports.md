# Client boot & imports

Two systems that make client startup robust and requires location-independent. Read before adding
a controller, reorganizing the client tree, or touching `ModuleLoader`/`ClientInit`.

## Import — require modules by name, not location

`Import("Name")` finds the module named `Name` anywhere under `Controllers/`. Move or rename
folders freely; the require never changes. Supersedes `script.Parent.Parent…` and
`FindFirstAncestor("Controllers"):WaitForChild("Shared"):WaitForChild(…)` chains.

```lua
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)

local UI    = Import("UI")                        -- any module under Controllers, by base name
local Data  = Import("DataController")
local Net   = Import("Scripts/Network")           -- ReplicatedStorage.Scripts.Network
local Cfg   = Import("Config/MatchmakingConfig")  -- ReplicatedStorage.Config.MatchmakingConfig
```

- **Flat names for Controllers** — every module under `Controllers/` has a unique base name;
  `Import("UI")` resolves it wherever it lives. A **duplicate name errors loudly** at first use —
  that's intentional; keep client module names unique.
- **Namespaced form** `Import("Folder/Path")` reaches `ReplicatedStorage` subtrees
  (`Scripts/…`, `Config/…`). Use it for shared/config modules.
- **Same-folder siblings** may still use `require(script.Parent.Sibling)` — siblings move together,
  so that's not fragile. Everything cross-folder goes through `Import`.
- The one bootstrap require of `Import` itself uses the `FindFirstAncestor` anchor (it can't import
  itself). `ClientInit` also stays on explicit paths — it runs before anything is importable.

Migration status: **`Lobby/` is done; ~145 call sites remain (KartController is ~120 of them).**
Migrate folder-by-folder with leak checks, same as the Lobby reorg.

## SafeWait — bounded WaitForChild

An unguarded `WaitForChild` yields **forever** if the child never appears (a rename, a missing
authored ScreenGui, a server-dependent remote). That turns a small mistake into a permanent boot
hang with only a soft "Infinite yield possible" warning. Use `SafeWait` on anything conditional:

```lua
local SafeWait = Import("SafeWait")

local frame = SafeWait.child(gui, "InfoPanel", 10)          -- warns + returns nil on timeout
if not frame then return end                                -- callers MUST handle nil
local title = SafeWait.path(gui, {"Main", "Header", "Title"}) -- warns at the exact missing link
```

Adopt it for the ~50–60 risky UI-tree and remote waits first (Garage card UI, Scoreboard,
PlayerProfile, `KartDriveEnable`/`AdminSize` remotes). Static module-require chains that the loader
reliably satisfies are lower priority.

## Network.onClient — listening for a remote that may never exist

`Network.OnClientEvent(name)` has to resolve the remote to hand back a signal, so on the client it
`WaitForChild`s — forever, if the service that creates it is switched off in this place. Two
controllers died that way on the tutorial place (`DuelChallenged`/`DuelChallengeResult`), each
burning the loader's 20s Start budget.

Use `Network.onClient(name, handler)` instead. It binds now if the remote is there and otherwise on
the `ChildAdded` that brings it, so it never yields and never needs a `task.spawn` wrapper. It
returns a handle with `:Disconnect()` that cancels the pending bind too.

```lua
Network.onClient("RoundPhase", onRoundPhase)   -- safe directly on Init/Start
```

`FireServer`/`InvokeServer` still resolve by `WaitForChild` — those run on a player action, not on
the boot thread. If one has to run at Start, spawn it.

## Never-stuck boot

The guarantee: **the player never sees an eternal frozen loading screen.** Layers, outermost first:

1. **Top-level watchdog (`BootState`, `BootFailure`).** `ClientInit` starts a 45s timer *before*
   `ModuleLoader.Start`, on its own thread. If boot doesn't reach `Ready` in time — for any reason,
   including the loader main thread being frozen — it shows a **self-contained Rejoin card** naming
   the stalled phase. `BootFailure`/`BootState` depend on nothing the loader provides, so they work
   even if zero controllers loaded. `ClientInit` calls `BootState.markReady()` once the boot overlay
   has actually gone (the `BootScreenDone` attribute), which disarms the watchdog.

2. **Per-module timeout on ALL three passes — Load (require) / Init / Start (client only).**
   `ModuleLoader` bounds each controller's top-level `require`, `Init`, and `Start` at
   `MODULE_TIMEOUT` (20s). A controller that yields forever (e.g. an unguarded `WaitForChild` at
   module scope or in Init) is abandoned + logged so the *rest* of the client still boots —
   previously one hung controller froze the whole chain (xpcall catches errors, not infinite yields;
   and the require/Load pass had no bound at all). The server keeps its original unbounded semantics
   (its `RelocateToServerScriptService` flow depends on requires completing in place).

3. **Bounded server-ready handshake.** The client's wait on `workspace.ServerLoaded` now times out at
   `SERVER_WAIT_TIMEOUT` (30s) and proceeds in a degraded boot, instead of a bare `:Wait()` that let
   one hung *server* module freeze *every* client forever.

4. **Phase reporting.** The loader reports `WaitServer`/`Init`/`Start` + module name to `BootState`
   (via `ModuleLoader.OnProgress`), so the watchdog's failure message says *what* stalled.

### Tunables (attributes on the `ModuleLoader` script, read in `init.luau`)

| Attribute | Default | Effect |
|---|---|---|
| `ModuleTimeout` | 20 | Per-module client Init/Start budget before abandon |
| `ServerWaitTimeout` | 30 | Client wait for `ServerLoaded` before degraded boot |
| (BootState) `WATCHDOG_SECONDS` | 45 | Top-level boot backstop before the Rejoin card |

Keep the watchdog > server-wait + a couple module budgets so a healthy (even slow) boot always
reaches `Ready` first and the Rejoin card never shows on a working client.

## The loading screen, and the second time it goes up

There is **one** loading screen: `ReplicatedFirst.Loading` (the logo intro, the tip rotator, the
percentage), driven by `ReplicatedFirst/LoadingScreen.client.luau`. It holds on four things —
`game.Loaded`, `DataReady`, its own `IntroDone`, and `ClientBootReady` — then fades, destroys itself
and stamps `BootScreenDone` on the LocalPlayer. That attribute is the "the overlay is really gone"
signal; `BootGate` and `BootState.markReady` both hang off it, and anything that must not start
under the overlay (MusicController) waits on it.

**The logo sequence does not start with the screen.** The backdrop and tips are up from the first
frame — the percentage is not, it still only appears once the sequence has played, so nothing asks the
player to watch a number before the logo. The animation waits for a cue with three parts, all sharing one 10s deadline: the
logo's own images confirmed resident (`PreloadAsync`'s per-asset callback — a blind timeout is what
shipped a wordmark reading "VERTAKE", since the wheel *is* the O and is on screen first), `game.Loaded`,
and a run of frames under 40ms. It is a per-frame simulation — letters fly in on gravity — so a frame
it doesn't get is a letter that teleports. `ClientInit` holds `AssetPreload.warm`
until the sequence reports done (`BootIntroDone` on the LocalPlayer) for the same reason. While it
plays, the screen carries `IntroPlaying`, which buys the boot script's 30s give-up an extra grace so
it can't cut the animation off.

Because the live copy is destroyed, the boot script first parks a pristine clone at
`ReplicatedStorage.LoadingSpare` — **ReplicatedStorage specifically, because LocalScripts don't run
there**; a spare under ReplicatedFirst would play the whole logo sequence, sting and all, into a
screen nobody is looking at.

`Controllers/System/TeleportScreen` is what raises that spare again, over a teleport into a match
(`MatchLaunchStatus`, or the `TeleportPending` attribute). It sets `SkipIntro` on the clone before
parenting, so the intro script jumps straight to the settled pose (`Settle.apply`) and keeps only
the ambient motion — the letters have already flown in for this player once, and a boot sting on
every match launch is not a transition. The status line comes from the `StatusText` attribute
instead of the boot percentage, because a teleport reports where it is in words, not in percent.

The same spare, with the pose baked in and the script stripped, is handed to
`TeleportService:SetTeleportGui` — **no scripts run in a teleport GUI**, so that copy is a still
frame by necessity.

All of it is dormant while `MatchmakingConfig.MatchPlaceId` is 0: nothing teleports, so nothing
raises it. `StarterGui.LoadingScreen` (a *different*, deleted GUI) used to drive a round-phase
overlay — "WAITING FOR PLAYERS" / "LOADING \<map\>" — and that overlay no longer exists.

### Adding a controller — the boot rules

- Never do a bare unguarded `WaitForChild` on conditional content in `Init`/`Start` — use `SafeWait`.
- Long work (waiting on server data, big scans) belongs **off the Init thread** (`task.spawn`) with
  its own failsafe — mirror `TeleportScreen:Init`.
- If your controller owns a full-screen overlay, drive its teardown from a guaranteed path, not one
  deep coroutine, so a mid-flow error can't leave it stuck on screen.
