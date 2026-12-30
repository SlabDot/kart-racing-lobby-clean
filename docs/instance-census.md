# Counting instances: how many, and where

Paste-able console snippet for "the server is holding a million objects, where are they". Also wired
as `/leak now` and `/leak <path>` (Core/LeakProbe) if you would rather not paste.

## The snippet

Set `ROOT = workspace` for Workspace only. Paste into the command bar or F9.

```lua
local ROOT = nil -- nil = whole game, or workspace
local TOP = 20

local S = game:GetService("Stats")
local cnt = {}
local function count(x) local n = 1 for _, c in x:GetChildren() do n += count(c) end cnt[x] = n return n end
local roots = {}
if ROOT then roots = { ROOT } count(ROOT) else for _, s in game:GetChildren() do if pcall(count, s) then roots[#roots + 1] = s end end end
local total = 0
for _, r in roots do total += cnt[r] - 1 end

local MIN = math.max(100, math.floor(total * 0.01))
local hot = {}
local function walk(x)
	local big = 0
	for _, c in x:GetChildren() do if cnt[c] > big then big = cnt[c] end end
	if cnt[x] >= MIN and big < cnt[x] * 0.6 then hot[#hot + 1] = { path = x:GetFullName(), n = cnt[x] } end
	for _, c in x:GetChildren() do if cnt[c] >= MIN then walk(c) end end
end
for _, r in roots do walk(r) end
table.sort(hot, function(a, b) return a.n > b.n end)

local out = { string.format("TOTAL %d   |   %d orphans (parented to nothing)", S.InstanceCount, S.InstanceCount - total), "" }
for _, r in roots do if cnt[r] - 1 >= MIN then out[#out + 1] = string.format("%8d  %s", cnt[r] - 1, r.Name) end end
out[#out + 1] = ""
out[#out + 1] = "WHERE IT PILES UP:"
for i = 1, math.min(TOP, #hot) do out[#out + 1] = string.format("%8d  %s", hot[i].n, hot[i].path) end
print(table.concat(out, "\n"))
```

## Reading it

**TOTAL** is `Stats.InstanceCount`, the engine's own number: every instance this peer holds. Run it on
the client and it includes CoreGui and your PlayerGui; on the server it does not. The two answers are
different questions, so know which one you asked.

**orphans** is TOTAL minus everything reachable from a service. A big number here is the invisible
leak: instances created, unparented, and still held by a Lua table so the GC cannot take them. They
appear in no Explorer and no tree walk.

**WHERE IT PILES UP** skips chains. A node is listed only when its biggest child holds under 60% of
it, so `Lobby > LobbyUI > FullscreenShop > Main` collapses to the one line where the count actually
fans out, instead of four lines saying the same thing.

## Baseline (2026-08-29, place open in Studio, nothing running)

| | |
|---:|---|
| 40,006 | engine total |
| 10,911 | StarterGui |
| 9,301 | ServerStorage |
| 6,969 | ReplicatedStorage |
| 6,245 | Workspace |
| 1,694 | orphans |

Live workspace during a match measured **17,607** — the extra is `Arenas` holding the loaded maps and
one `Props_M<matchId>` copy per running match (~503 each; `MapInstance.stashProps` hands every match
its own copy of the knock-props so one match cannot move another's).

## What to compare

Run it once, play a race, run it again. **Static size is not a leak; growth is.** Two things worth
watching by name:

- `Props_M*` folders under `Workspace.Arenas.<map>` outliving the match that owns them.
- `orphans` climbing race over race, which no walk will localise: that is a Lua table holding
  destroyed instances, and `docs/client-cpu-hybrid-job.md` lists the usual suspects.

## Orphans: you cannot list them, only weigh them

There is no API that enumerates instances with `Parent == nil`. They are invisible to the Explorer,
to `GetDescendants`, to every walk -- the census can only COUNT them (engine total minus reachable).
Measured 2026-08-29 on a live server: **1,110,455 orphans of 1,341,810 instances**, with LuaHeap at
643 MB.

An orphan is alive because a Lua table still references it. `Destroy()` unparents; it does not free
while a reference is held. So the question is not "where are they" but "who is holding them", and the
answer is memory attribution:

`ModuleLoader` calls `debug.setmemorycategory("Module::<Name>")` before each module's `Init` and
`Start`, and deliberately does NOT reset it -- a new thread inherits the category of the thread that
made it, so every connection, loop and closure a module opens is billed to that module for the rest of
the session. Read it in **F9 -> Memory**, or:

```lua
local m = game:GetService("Stats").PerformanceStats.Memory.PlaceScriptMemory
local rows = {}
for _, c in m:GetChildren() do
	local ok, v = pcall(c.GetValue, c)
	if ok and type(v) == "number" then rows[#rows+1] = { c.Name, v } end
end
table.sort(rows, function(a, b) return a[2] > b[2] end)
for i = 1, math.min(20, #rows) do print(string.format("%8.1f MB  %s", rows[i][2], rows[i][1])) end
if #rows == 0 then warn("no categories with a numeric value -- live client/server, not Edit") end
```

The module at the top of that list is holding the heap. `MemoryCategory_<n>` with 0.0 MB means the
categories were never set -- you are reading an Edit datamodel where nothing ran.

## Not a leak, worth knowing

`Players.<name>.PlayerGui` measured **10,542** instances each, and StarterGui is 10,541: every player
carries a copy of the authored UI. Sixteen players is ~170,000 instances of PlayerGui alone. That is
by design, but it is why StarterGui's size is a per-player cost rather than a one-off.
