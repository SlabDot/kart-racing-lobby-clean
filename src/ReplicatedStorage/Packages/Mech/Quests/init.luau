--!nonstrict
-- Mech/Quests: quest registry + per-player progress tracking. Quests have
-- one or more objectives, each with an integer goal. Completion fires the
-- reward callback exactly once (unless repeatable). Pure logic; caller owns
-- save/replication.
--
-- Quests.register("kill_10_zombies", {
--   title = "Zombie Slayer",
--   desc  = "Defeat 10 zombies",
--   objectives = { { id = "kills", goal = 10 } },
--   reward = function(player) ... end,
--   repeatable = false,
-- })
-- Quests.accept(player, "kill_10_zombies")
-- Quests.progress(player, "kill_10_zombies", "kills", 1)
-- Quests.complete(player, "kill_10_zombies")
-- Quests.activeFor(player) -> { { quest, progress }, ... }
-- Quests.snapshot(player) / Quests.restore(player, snap)

local Signal = require(script.Parent.Parent.Signal)

local Quests = {}
Quests.ObjectiveProgress = Signal.new()  -- (player, questId, objId, current, goal)
Quests.Accepted          = Signal.new()  -- (player, questId)
Quests.Completed         = Signal.new()  -- (player, questId)

local registry = {}  -- [id] = def
local active   = {}  -- [player] = { [questId] = { [objId] = current } }
local done     = {}  -- [player] = { [questId] = completedAt }

local function ensure(player)
	if not active[player] then active[player] = {} end
	if not done[player] then done[player] = {} end
end

function Quests.register(id: string, def)
	assert(def and def.objectives, "[Quests] def.objectives required for " .. id)
	registry[id] = {
		id         = id,
		title      = def.title or id,
		desc       = def.desc or "",
		objectives = def.objectives,
		reward     = def.reward,
		repeatable = def.repeatable == true,
	}
end

function Quests.definition(id) return registry[id] end

function Quests.accept(player: Player, questId: string): boolean
	local def = registry[questId]; if not def then return false end
	ensure(player)
	if active[player][questId] then return false end
	if done[player][questId] and not def.repeatable then return false end
	local prog = {}
	for _, obj in ipairs(def.objectives) do prog[obj.id] = 0 end
	active[player][questId] = prog
	Quests.Accepted:Fire(player, questId)
	return true
end

local function objectiveDef(def, objId)
	for _, obj in ipairs(def.objectives) do
		if obj.id == objId then return obj end
	end
	return nil
end

local function allDone(def, prog)
	for _, obj in ipairs(def.objectives) do
		if (prog[obj.id] or 0) < obj.goal then return false end
	end
	return true
end

function Quests.progress(player: Player, questId: string, objId: string, delta: number)
	ensure(player)
	local prog = active[player][questId]; if not prog then return false end
	local def = registry[questId]
	local obj = objectiveDef(def, objId); if not obj then return false end
	local current = math.min(obj.goal, (prog[objId] or 0) + (delta or 1))
	prog[objId] = current
	Quests.ObjectiveProgress:Fire(player, questId, objId, current, obj.goal)
	if allDone(def, prog) then Quests.complete(player, questId) end
	return true
end

function Quests.complete(player: Player, questId: string): boolean
	ensure(player)
	if not active[player][questId] then return false end
	local def = registry[questId]
	active[player][questId] = nil
	done[player][questId]   = os.time()
	if def and def.reward then
		local ok, err = pcall(def.reward, player)
		if not ok then warn("[Quests] reward error for " .. questId .. ": " .. tostring(err)) end
	end
	Quests.Completed:Fire(player, questId)
	return true
end

function Quests.isActive(player: Player, questId: string)
	ensure(player); return active[player][questId] ~= nil
end

function Quests.isCompleted(player: Player, questId: string)
	ensure(player); return done[player][questId] ~= nil
end

function Quests.activeFor(player: Player)
	ensure(player)
	local out = {}
	for id, prog in pairs(active[player]) do
		table.insert(out, { quest = registry[id], progress = prog })
	end
	return out
end

function Quests.snapshot(player: Player)
	ensure(player)
	local a = {}
	for id, prog in pairs(active[player]) do
		local copy = {}
		for k, v in pairs(prog) do copy[k] = v end
		a[id] = copy
	end
	local d = {}
	for id, t in pairs(done[player]) do d[id] = t end
	return { active = a, done = d }
end

function Quests.restore(player: Player, snap)
	if not snap then return end
	active[player] = snap.active or {}
	done[player]   = snap.done or {}
end

function Quests.release(player: Player)
	active[player] = nil
	done[player]   = nil
end

return Quests
