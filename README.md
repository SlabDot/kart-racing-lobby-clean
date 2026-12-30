# Kart Racing Lobby

A multiplayer kart racer for Roblox with combat abilities, a social lobby, ranked queues and bots.

<!-- Play link here -->
<!-- GIF of a race here -->

`Kart/` means `src/ReplicatedStorage/Scripts/Kart/`. `KartService/`, `Round/`, `Core/` and `Economy/` are in `src/ServerScriptService/Services/`.

## Features

- **Own kart physics.** `Kart/Sim/Tick.luau` moves a kart in fixed steps: suspension, drift tiers, ramps, wall casts and slipstream. The same code drives players on their client and bots on the server.
- **Packed networking.** Poses travel as buffers with 18 bytes for each kart, in one packet per match (`network/kart.blink`, `PoseBatcher.luau`).
- **Checks against cheaters.** The server gives each kart a budget of distance and trims what is impossible (`PoseGuard.luau`). Laps, flying, loose physics and decoy remotes have their own guards (`LapTracker.luau`, `FlightGuard.luau`, `PhysicsGuard.luau`, `Honeypot.luau`).
- **Bots that drive the real simulation** with skill levels, reaction times and mistakes (`Round/Bots`). A race that nobody watches is simplified.
- **Matchmaking across servers** by skill, with parties, duos, rematches, best-of series and a ranked ladder (`Round/Matchmaking`, `Round/Ranked`).
- **28 abilities for players**, such as rockets, a UFO, a black hole and an oil spill (`src/ReplicatedStorage/Scripts/Abilities`), and kart health with wrecks and rolls (`KartHealthService.luau`).
- **Instant answers.** Abilities and the start line react on the key press, and the server still decides (`Predicted.luau`, `AbilityPredict.luau`).
- **Garage and economy.** Paint, skins, shops with stock and hourly offers, quests, codes and level rewards on one grant format (`Economy/`).
- **First race as a tutorial** against bots, followed by a guided lobby tour (`Round/Tutorial`).
- **Tools.** Studio plugins to check karts, maps, racing lines and ability models (`src/ServerStorage`), a leak finder (`LeakProbe.luau`) and scripts for types and lints (`scripts/`).

## Built with

| Technology | What it does here | Where |
|---|---|---|
| [Luau](https://luau.org) | the simulation in strict mode, and everything else | `Kart/Sim` |
| [Blink](https://github.com/1Axen/blink) | turns a schema into buffer remotes for the kart poses | `network/kart.blink` |
| [MemoryStoreService](https://create.roblox.com/docs/reference/engine/classes/MemoryStoreService), [MessagingService](https://create.roblox.com/docs/reference/engine/classes/MessagingService) | the queue that all lobby servers share | `Round/Matchmaking/GlobalQueue.luau` |
| [TeleportService](https://create.roblox.com/docs/reference/engine/classes/TeleportService) | reserved servers for matches | `Round/Matchmaking/MatchLaunch.luau` |
| [ProfileStore](https://github.com/MadStudioRoblox/ProfileStore) | saves with a session lock | `Core/DataService/init.luau` |
| [AnalyticsService](https://create.roblox.com/docs/reference/engine/classes/AnalyticsService) | funnels from joining to the second race | `Core/Analytics.luau` |
| [luau-lsp](https://github.com/JohnnyMorganz/luau-lsp), [Selene](https://github.com/Kampfkarren/selene) | type checks and lints from the command line | `scripts/analyze.sh`, `scripts/lint.sh` |
| [Argon](https://argon.wiki), [Rokit](https://github.com/rojo-rbx/rokit) | sync with Studio, tool versions | `default.project.json`, `rokit.toml` |

[docs/TECHNOLOGY.md](docs/TECHNOLOGY.md) shows how the main parts work, with code and limits.

## Work shown here

The repo started in April 2026 as a set of packages and two prototypes. The kart game begins on May 23 with an imported kart prototype, and its last change here is from October 22. There is about one commit per working day. The repo has 925 Luau files, 755 of them outside the library folders with about 240,000 lines (counted on December 31, 2026).

| Work | In the history | Open first |
|---|---|---|
| Shared kart simulation | May 24 to September 15 | `Kart/Sim/Tick.luau` |
| Abilities | May 26 to October 22 | `src/ReplicatedStorage/Scripts/Abilities/UFO.luau` |
| Networking with Blink | June 21 to October 7 | `KartService/Net/Broadcast/PoseBatcher.luau` |
| Matchmaking, parties, shared queue | June 28 to October 7 | `Round/Matchmaking/GlobalQueue.luau` |
| Bots | June 29 to October 7 | `Round/Bots/BotPilot.luau` |
| Guards against cheating | July 31 to October 7 | `KartService/Net/Intake/PoseGuard.luau` |
| Memory leak finder | August 24 to 29 | `Core/LeakProbe.luau` |

## Running it

Sync `default.project.json` into Studio with Argon or Rojo. Run `rokit install`, then `bash scripts/build-net.sh` after a change in `network/kart.blink`. The interface objects, maps and kart models are in the place file, which is not included.

`src/ServerScriptService/Services` is the server, `src/StarterPlayer/StarterPlayerScripts/Controllers` the client, and `src/ReplicatedStorage` the shared code and settings. The guides in `docs/` explain single systems; good starts are [kart collision](docs/kart-collision.md), [bots](docs/bots.md) and [performance](docs/performance.md).

## Credits

- Main scripter: SlabDot. SlabDot is Catalinz9 on Roblox, and 122 file headers say so.
- wharkk is the author in 19 files: the base of the save, purchase, map and voting code that came with the prototype.
- Interface, maps and models were made in Studio by the team of the game and are not in this repo.
- The kart code began from that prototype and was rewritten, see [COPYRIGHT.md](COPYRIGHT.md).
- Libraries: ProfileStore and Replica by loleris, Blink by 1Axen, Module Loader and the utility modules by crusherfire (with parts by Quenty, Eti the Spirit, sleitnick and others), spr by Fraktality, TopbarPlus by 1ForeverHD. Who wrote what is in [docs/tech-stack.md](docs/tech-stack.md).

All rights reserved. See [LICENSE](LICENSE).
