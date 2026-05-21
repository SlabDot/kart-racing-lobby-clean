--!nonstrict
-- Mech/Achievements: one-shot milestones with points and optional hidden flag.
-- Unlock is idempotent; firing again is a no-op. Pure logic; caller owns
-- persistence and any UI. Pair with Mech/Save.
--
-- Ach.register("first_kill", { title = "First Blood", points = 5 })
-- Ach.register("rich",       { title = "Filthy Rich", points = 25, hidden = true })
-- Ach.unlock(player, "first_kill")
-- Ach.hasUnlocked(player, "first_kill") -> bool
-- Ach.snapshot(player) -> { [id] = unlockedAt }
-- Ach.restore(player, snapshot)
-- Ach.Unlocked:Connect(function(player, id, def) end)
-- Ach.totalPoints(player) -> number

local Signal = require(script.Parent.Parent.Signal)

local Ach = {}
Ach.Unlocked = Signal.new()  -- (player, id, def)

local registry = {}  -- [id] = def
local owned    = {}  -- [player] = { [id] = unlockedAt }

local function ensure(player)
	if not owned[player] then owned[player] = {} end
	return owned[player]
end

function Ach.register(id: string, def)
	registry[id] = {
		id     = id,
		title  = def.title or id,
		desc   = def.desc or "",
		points = def.points or 0,
		hidden = def.hidden == true,
		icon   = def.icon,
	}
end

function Ach.definition(id) return registry[id] end

function Ach.all()
	local out = {}
	for _, def in pairs(registry) do table.insert(out, def) end
	return out
end

function Ach.unlock(player: Player, id: string): boolean
	local def = registry[id]; if not def then return false end
	local row = ensure(player)
	if row[id] then return false end
	row[id] = os.time()
	Ach.Unlocked:Fire(player, id, def)
	return true
end

function Ach.hasUnlocked(player: Player, id: string): boolean
	local row = ensure(player)
	return row[id] ~= nil
end

function Ach.unlockedAt(player: Player, id: string): number?
	local row = ensure(player)
	return row[id]
end

function Ach.totalPoints(player: Player): number
	local row = ensure(player)
	local sum = 0
	for id in pairs(row) do
		local def = registry[id]
		if def then sum += def.points end
	end
	return sum
end

function Ach.listFor(player: Player)
	local row = ensure(player)
	local out = {}
	for id, at in pairs(row) do
		local def = registry[id]
		if def then table.insert(out, { def = def, unlockedAt = at }) end
	end
	return out
end

function Ach.snapshot(player: Player)
	local row = ensure(player)
	local out = {}
	for k, v in pairs(row) do out[k] = v end
	return out
end

function Ach.restore(player: Player, snap)
	if not snap then return end
	local copy = {}
	for k, v in pairs(snap) do copy[k] = v end
	owned[player] = copy
end

function Ach.release(player: Player)
	owned[player] = nil
end

return Ach
