--!nonstrict
-- Mech/Levels: XP / level container with a configurable curve. Pure logic;
-- persistence is the caller's job (pair with Mech/Save). Handles multi-level
-- ups in a single addXp call and fires Levelled once per level crossed.
--
-- Levels.configure({
--   curve = function(level) return 100 * (level ^ 1.5) end,  -- xp to reach level+1
--   maxLevel = 100,
-- })
-- Levels.addXp(player, 50, "kill")
-- Levels.get(player) -> { level, xp, xpToNext, progress01 }
-- Levels.setLevel(player, n)
-- Levels.Levelled:Connect(function(player, newLevel, oldLevel) end)
-- Levels.XpGained:Connect(function(player, amount, source) end)

local Signal = require(script.Parent.Parent.Signal)

local Levels = {}
Levels.Levelled  = Signal.new()
Levels.XpGained  = Signal.new()

local cfg = {
	curve = function(level) return 100 * (level ^ 1.5) end,
	maxLevel = math.huge,
}
local rows = {}  -- [player] = { level, xp }

local function ensureRow(player)
	local r = rows[player]
	if not r then r = { level = 1, xp = 0 }; rows[player] = r end
	return r
end

local function costFor(level)
	return math.max(1, math.floor(cfg.curve(level)))
end

function Levels.configure(c)
	if c.curve then cfg.curve = c.curve end
	if c.maxLevel then cfg.maxLevel = c.maxLevel end
end

function Levels.get(player)
	local r = ensureRow(player)
	local need = costFor(r.level)
	local atCap = r.level >= cfg.maxLevel
	return {
		level     = r.level,
		xp        = r.xp,
		xpToNext  = atCap and 0 or math.max(0, need - r.xp),
		progress01 = atCap and 1 or math.clamp(r.xp / need, 0, 1),
	}
end

function Levels.addXp(player: Player, amount: number, source: string?)
	if amount <= 0 then return Levels.get(player) end
	local r = ensureRow(player)
	Levels.XpGained:Fire(player, amount, source or "")

	r.xp += amount
	while r.level < cfg.maxLevel do
		local need = costFor(r.level)
		if r.xp < need then break end
		r.xp -= need
		local old = r.level
		r.level += 1
		Levels.Levelled:Fire(player, r.level, old)
	end
	if r.level >= cfg.maxLevel then r.xp = 0 end
	return Levels.get(player)
end

function Levels.setLevel(player: Player, n: number)
	local r = ensureRow(player)
	local old = r.level
	r.level = math.clamp(math.floor(n), 1, cfg.maxLevel)
	r.xp = 0
	if r.level ~= old then Levels.Levelled:Fire(player, r.level, old) end
	return Levels.get(player)
end

function Levels.setXp(player: Player, xp: number)
	local r = ensureRow(player)
	r.xp = math.max(0, xp)
end

function Levels.snapshot(player: Player)
	local r = ensureRow(player)
	return { level = r.level, xp = r.xp }
end

function Levels.restore(player: Player, snap)
	if not snap then return end
	rows[player] = {
		level = math.clamp(snap.level or 1, 1, cfg.maxLevel),
		xp    = math.max(0, snap.xp or 0),
	}
end

function Levels.release(player: Player)
	rows[player] = nil
end

return Levels
