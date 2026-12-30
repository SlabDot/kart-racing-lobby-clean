# Technology

What this repo uses, which problem each part solved, and where to look. The code excerpts are copied from this repo. `Kart/` means `src/ReplicatedStorage/Scripts/Kart/`, `KartService/` and `Round/` are in `src/ServerScriptService/Services/`.

## One kart simulation for players and bots

**Problem.** Driving has to answer in the same frame, so a kart cannot wait for the server. Bots have no client, so somebody else has to drive them, with the same physics.

**Approach.** The physics are plain [Luau](https://luau.org) without any Roblox physics object. `Tick.run` in `Kart/Sim/Tick.luau` moves one kart by one fixed step of 1/60 second: surface under four wheels, drift, boost, ground or air step, walls, other karts. The client of the driver runs it for its own kart (`OwnKartView.luau`), the server runs it for bots (`Round/Bots/BotDriver.luau`). Everything a kart can do differently is a number in `Kart/Config`.

The hardest part was contact, because no two clients agree on where the other kart is. Each client moves only its own kart, away from the other one as it is drawn. Both sides use the same rule and the same masses, so they end up apart. From `Kart/Sim/Step/KartContact.luau`:

```lua
-- The other side's share of the overlap arrives a round trip late, so each client takes most of it.
local capped = math.min(pen, stats.MaxSeparationPush)
local soft = math.min(capped, stats.KartContactSlop)
local sep = (soft * relax + (capped - soft) * hardRelax) * math.max(massShare, stats.KartContactSelfShare)
sepX += nx * sep
sepZ += nz * sep
```

**Limits.** A changed client can refuse to be hit. Moving contact to the server would fix that and cost the direct feel. More in [kart-collision.md](kart-collision.md).

## Poses as packed buffers

**Problem.** Every driver sends a pose 60 times a second, and everybody in the race needs it.

**Approach.** [Blink](https://github.com/1Axen/blink) turns the schema `network/kart.blink` into remotes that write buffers. The server does not pass a pose on at once. `KartService/Net/Broadcast/PoseBatcher.luau` keeps the newest pose of each kart and sends one packet per match, 30 times a second, with 18 bytes for each kart. Flags share one byte, and positions are 16-bit offsets:

```lua
local function packFlags(entry: Entry): number
	return (if entry.collided then F_COLLIDED else 0)
		+ entry.driftTier * F_DRIFT_TIER
		+ (if entry.drift then F_DRIFT else 0)
		+ (if entry.onGround then F_ONGROUND else 0)
		+ (if entry.boost then F_BOOST else 0)
end
```

`PoseRelevance.luau` keeps the list of who races in a match or watches it, so other players get nothing. On the other side `RemoteKartNet.luau` draws each kart a little in the past, measured from how old the newest packet is.

**What was learned.** An earlier version used five estimators for the delay, and they worked against each other. Now there is one estimator, one constant for how far to look ahead, and one place that smooths.

## Anti-cheat: a budget for distance

**Problem.** The client says where its kart is. The server did not simulate it and cannot know the right answer.

**Approach.** The server can still tell whether an answer is possible. Each kart has a budget of studs that fills at its top speed. `PoseGuard.check` in `KartService/Net/Intake/PoseGuard.luau` takes every step from it:

```lua
local travel = (position - guard.lastReported) * XZ
local step = travel.Magnitude
local dt = elapse(guard, position, now)
if step <= guard.budget then
	guard.budget -= step
	return accept(guard, position)
end

local affordable = bill(guard, player, step, dt)
if guard.strikes >= STRIKE_LIMIT then
	snapBack(inst, player, guard, now)
	return nil
end
return clampToward(guard, player, position, travel, affordable / step)
```

A step that is too long is cut and not thrown away, because a player with a bad connection looks the same for one packet. Only the ground distance counts, since falling can be fast and height wins nothing. Laps have their own check: a lap counts only if the kart visited half of the road nodes (`Round/Match/LapTracker.luau`). Nobody is kicked automatically, the server writes a record that a person can read.

**Limits.** The notes on all checks and what they do not cover are not in this repo.

## A queue that all servers share

**Problem.** The first queue was a table in one server. Two players who pressed Play in different lobby servers could never meet.

**Approach.** `Round/Matchmaking/GlobalQueue.luau` keeps the queue in [MemoryStoreService](https://create.roblox.com/docs/reference/engine/classes/MemoryStoreService). For each mode one server holds a lease of ten seconds and forms the matches. It takes a group with a conditional write, so no other server can take the same group:

```lua
mapFor(modeId):UpdateAsync(key, function(old: Entry?)
	if old and old.claim and old.claim.code == claim.code then
		won = true -- our own write landed and only the response was lost
		return nil
	end
	if not old or old.claim or old.withdrawn then
		return nil
	end
	old.claim = claim
	won = true
	return old, sortKeyOf(old.since)
end, ENTRY_TTL)
```

When all groups of a match are taken, the claims are marked as final, and each server teleports its own players. A short message through [MessagingService](https://create.roblox.com/docs/reference/engine/classes/MessagingService) makes this faster, but it also works when the message is lost. Entries run out after 90 seconds, so a server that crashes blocks nobody.

**Limits.** One mode is one partition of the store. By the numbers in [scale.md](scale.md) this is enough for about 1,500 waiting groups in a mode.

## Bots that cost nothing when nobody looks

**Problem.** Bots fill empty places, so many races run with few people in them. The full simulation needs several raycasts for each bot and step.

**Approach.** `Round/Bots/BotPilot.luau` turns the road ahead into steering and pedals and works out the speed that a corner allows from the kart's own turn rate. Each bot has a reaction time, its own lane and makes mistakes. If a race has no driver and no spectator, its bots only slide along the racing line. `ghostLayerSet` in `BotDriver.luau` asks the list of pose receivers:

```lua
if b.home or not MatchLayer.hasOwnWorld(layer) then
	set[layer] = false
else
	local rec = PoseRelevance.recipients(layer)
	set[layer] = rec ~= nil and #rec == 0
end
```

As soon as somebody watches, the full simulation goes on from there. More in [bots.md](bots.md).

## Scripts that read the code

**Problem.** Without knowledge of the place, a type checker finds almost nothing in a Roblox project: it does not know what `workspace` contains or what a `require` returns.

**Approach.** `scripts/analysis-setup.sh` makes a map of the project and downloads the Roblox types. `scripts/analyze.sh` runs [luau-lsp](https://github.com/JohnnyMorganz/luau-lsp) on the changed files and shows only their own errors. `scripts/lint.sh` runs [Selene](https://github.com/Kampfkarren/selene), which finds other mistakes: seven places where an `if` expression was expected to give two values, and one of them crashed the game.

**Limits.** The whole project still has about 15,000 type errors from before strict types. Only syntax errors make the script fail, the rest is a number that should get smaller.

## Memory with a name

**Problem.** The memory of a server grew. One loader starts all modules, so Roblox counted their memory as one script.

**Approach.** The module loader sets a memory category for each module before it starts, so its connections and loops are counted under its name. `LeakProbe.luau` in `src/ServerScriptService/Services/Core` counts all objects by class and place, and `/leak mark` and `/leak now` show what has grown between two moments. It walks the tree with its own stack, because one list of all objects would be a spike of its own:

```lua
while #stack > 0 do
	local inst = table.remove(stack) :: Instance
	n += 1
	local class = inst.ClassName
	classes[class] = (classes[class] or 0) + 1
	for _, child in inst:GetChildren() do
		table.insert(stack, child)
	end
end
```

What was found with it is in [performance.md](performance.md) and [loading.md](loading.md).

## Saves and modules

[ProfileStore](https://github.com/MadStudioRoblox/ProfileStore) locks a save to one server, and Replica copies it to its player (`src/ServerScriptService/Services/Core/DataService/init.luau`). `Import("Name")` finds a module by its name, so a file can move without a change in other files. Two modules with the same name are an error at the first use (`src/ServerScriptService/Services/Import.luau`). All tools and libraries are in [tech-stack.md](tech-stack.md).
