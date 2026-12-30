# Client require conventions

How client controllers (`StarterPlayerScripts/Controllers/**`) reference each other so that
**moving a file between folders never breaks a require**. Read this before reorganizing the
client tree or adding a controller.

## The problem this fixes

The old rule ("cross-folder uses `:WaitForChild(...)`; same-folder uses `script.Parent`")
hard-codes each file's depth into its requires. A snapshot of the client tree:

- 116 `script.Parent.Parent` chains (14 go three deep, `script.Parent.Parent.Parent`)
- 97 `WaitForChild("Scripts")` chains reaching sideways to the shared helper folder

Every one of those is a landmine: drop a controller into a new subfolder and its depth-counted
paths silently point at the wrong instance. That is why `Lobby/` (23 files flat) was scary to
subdivide. The anchor pattern below removes the landmine — a file can sit at any depth under
`Controllers` and its cross-folder requires are unchanged.

## The rule

Resolve the require by **what it is**, not by **where the caller sits**.

### 1. Same-folder sibling — relative is fine

Siblings move together, so a local reference is legitimately local.

```lua
local GarageCamera = require(script.Parent.GarageCamera)
-- or, equivalently, require-by-string:
local GarageCamera = require("./GarageCamera")
```

### 2. Anything else inside the `Controllers` tree — anchor on `Controllers`

Cross-folder helpers (`Scripts/*`), `DataController`, another cluster's controller, etc.
Anchor once at the top of the file with `FindFirstAncestor`, then dot-index:

```lua
local Controllers = script:FindFirstAncestor("Controllers")

local UI    = require(Controllers.Scripts:WaitForChild("UI"))
local Data  = require(Controllers.DataController)
local Notice = require(Controllers.Scripts:WaitForChild("Notice"))
```

This is **depth-independent**. The same three lines work whether the file lives at
`Controllers/Lobby/X`, `Controllers/Lobby/Garage/X`, or five folders down. Keep the
`:WaitForChild` on `Scripts` children — they may not have replicated yet on a fresh client;
`FindFirstAncestor("Controllers")` itself never yields, because the caller is already a
descendant of `Controllers` when it runs.

Do **not** write `script.Parent.Parent...` or `script.Parent.Parent:WaitForChild("Scripts")`.
Those are the depth-counted forms this rule replaces.

### 3. Global modules in `ReplicatedStorage` — absolute service path

`Config`, `ModuleLoader`, `Network`, shared `Enums`, vendored libs. Anchor on the service:

```lua
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local MatchmakingConfig = require(ReplicatedStorage.Config.MatchmakingConfig)
```

Equivalently `require("@game/ReplicatedStorage/Config/MatchmakingConfig")`. Prefer the service
form for consistency with existing code. (`@game` can't cleanly reach `PlayerScripts`, so it is
not a substitute for rule 2.)

## Why `FindFirstAncestor`, not require-by-string relative paths

Require-by-string works at runtime (enabled Jan 2026) and is already used under
`ReplicatedStorage/Scripts/Utilities`. But `require("../../Scripts/UI")` still counts `..`
levels — it is exactly as depth-fragile as `script.Parent.Parent`. Only anchoring on a named
ancestor is move-invariant. Custom `.luaurc` aliases (which *would* be move-invariant) are not
yet supported in the Roblox runtime — only the built-in `@self` and `@game`.

Anchoring also keeps the `require(instance)` form, so Luau type inference and Script-Editor
autocomplete keep working. A string-keyed "require by name" registry would lose both.

## Adding a controller — checklist

- Cross-folder deps: `local Controllers = script:FindFirstAncestor("Controllers")` + dot-index.
- Same-folder deps: `require(script.Parent.Sibling)`.
- Lives in a group folder (`Lobby/`, `Menu/`, …)? It loads only via its sibling `.meta.json`
  carrying `Tags: ["LOAD_MODULE"]` + `ClientOnly` — the loader's `FolderSearchDepth` is 1, so
  depth-2+ controllers are invisible without the tag. See `ClientInit.client.luau`.

## References

- Roblox Lua Style Guide — prefer absolute paths, avoid deep `Parent` traversal:
  https://roblox.github.io/lua-style-guide/
- Kampfkarren Luau guidelines — "avoid going up more than one Parent"; `FindFirstAncestor`
  makes a script movable: https://github.com/Kampfkarren/kampfkarren-luau-guidelines
- Require-by-string (runtime, Jan 2026) + aliases status:
  https://devforum.roblox.com/t/introducing-require-by-string/3405078 ·
  https://rfcs.luau.org/require-by-string-aliases.html
