--[[
	CombatStats — stat composition + time helpers.

	  Now()           — server clock for buff/stun/shield expiry.
	  PickByStar(v,s) — read v[star] if v is a per-star table, else passthrough.
	  GetStat(c,name) — base value with active timed multipliers folded in.
	  CleanupTimed(c) — drop expired buffs + expired shield (mutates c).
	  IsStunned(c)    — true if c.stunnedUntil is in the future.
	  ApplyItemStats(stats, items) — fold equipped-item bonuses into stats.

	Extracted from CombatSim. No state of its own.
--]]

local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Items = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Items"))

local CombatStats = {}

function CombatStats.Now() return Workspace:GetServerTimeNow() end

function CombatStats.PickByStar(value, star)
	local v
	if type(value) == "table" then v = value[star] or value[1] else v = value end
	-- Replicator trait: scale echo-cast effect amounts down.
	if v and caster and caster._replicatorScale then
		v = v * caster._replicatorScale
	end
	return v
end

function CombatStats.GetStat(c, statName)
	local base = c[statName] or 0
	if not c.buffs then return base end
	local t = CombatStats.Now()
	for _, b in ipairs(c.buffs) do
		if b.stat == statName and t < b.expiresAt then
			base = base * (b.multiplier or 1)
		end
	end
	return base
end

function CombatStats.CleanupTimed(c)
	local t = CombatStats.Now()
	if c.buffs then
		for i = #c.buffs, 1, -1 do
			if t >= c.buffs[i].expiresAt then table.remove(c.buffs, i) end
		end
	end
	if c.shield and c.shieldExpiresAt and t >= c.shieldExpiresAt then
		c.shield = 0
	end
end

function CombatStats.IsStunned(c)
	return c.stunnedUntil and CombatStats.Now() < c.stunnedUntil
end

-- Apply equipped-item stats on top of base champion stats. Read-only over
-- the stats table; never mutates the slot. Reads through Items.AggregateStats
-- so adding a new stat field is a one-line addition in Items.lua + here.
function CombatStats.ApplyItemStats(stats, items)
	if not items or #items == 0 then return stats end
	local bonus = Items.AggregateStats(items)
	stats.hp = stats.hp + (bonus.hp or 0)
	stats.ad = stats.ad + (bonus.ad or 0)
	if bonus.asMult and bonus.asMult ~= 0 then
		stats.as = stats.as * (1 + bonus.asMult)
	end
	return stats
end

return CombatStats
