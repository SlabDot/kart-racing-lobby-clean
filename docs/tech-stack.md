# Tech stack

The tools, libraries and in-house building blocks this game is built on, and where each one lives. How the main parts work is in [TECHNOLOGY.md](TECHNOLOGY.md).

## Tools

| Tool | What it does | Where |
| --- | --- | --- |
| Argon | Syncs `src/` into Studio (Rojo-style `default.project.json`) | `default.project.json` |
| Rokit | Installs the toolchain | `rokit.toml` |
| Blink 0.18.8 | Compiles the network schema into buffer-packed remotes | `network/kart.blink`, `scripts/build-net.sh` |
| luau-lsp | Strict type checking against a sourcemap and the Roblox definitions | `scripts/analysis-setup.sh`, `scripts/analyze.sh` |
| Selene | Linting | `selene.toml`, `scripts/lint.sh` |
| Git | Version control | |

## Libraries

| Library | What it does here | Where |
| --- | --- | --- |
| ProfileStore, by loleris | Player data saving | `ServerScriptService/Services/Core/DataService/ProfileStore.luau` |
| Replica, by loleris | Syncs player data to the client | `ReplicatedStorage/Scripts/ReplicaShared` |
| Blink, by 1Axen | High-frequency kart networking (poses in, batches out) | `ReplicatedStorage/Net` (generated) |
| Module Loader, by crusherfire | Runs every module's `Init`, then `Start`, with priorities and `LOAD_MODULE` tags. Changed here so that the connections and loops of a module count under its name | `ReplicatedStorage/ModuleLoader` |
| ModuleUtils and FunctionUtils, by crusherfire | Helper library; its files name further authors (Quenty, Eti the Spirit, sleitnick and others) | `ReplicatedStorage/Scripts/Utilities` |
| spr, by Fraktality | Spring-based UI animation, wrapped by `UIAnim` | `Controllers/Shared/spr.luau` |
| Trove, by sleitnick | Cleanup of connections and instances | `ReplicatedStorage/Scripts/Utilities/ModuleUtils` |
| Octree, by Quenty | Nearby-kart lookups | `ReplicatedStorage/Scripts/Utilities/ModuleUtils` |
| TopbarPlus, by 1ForeverHD | Top bar buttons | `ReplicatedStorage/Scripts/Utilities/ClientModuleUtils/_Icon` |
| RateLimit, from Replica | Per-player remote rate limiting | `ReplicatedStorage/Scripts/RateLimit.luau` |

Low-frequency remotes stay on plain RemoteEvents (`Scripts/Network`); Blink is only worth its build step on
the hot paths.

## Built in-house

| Module | What it does | Where |
| --- | --- | --- |
| Import | Requires a module by name, so files can move freely | `Services/Import.luau`, `Controllers/Shared/Import.luau` |
| LiveAttr | Cached workspace settings, so nothing reads an attribute every frame | `Scripts/Kart/Util/LiveAttr.luau` |
| Log | Logging that is off on live servers, plus tagged channels | `Scripts/Log.luau` |
| Conns | Connections that clean themselves up when their player or object goes away | `Controllers/Shared/Conns.luau` |
| Loop | Loops that pause when idle and survive errors | `Controllers/Shared/Loop.luau` |
| SafeWait | `WaitForChild` with a timeout and a clear warning | `Controllers/Shared/SafeWait.luau` |

See `docs/client-boot-and-imports.md` for the loader and `Import`, and the anti-cheat notes for the pose stream.
