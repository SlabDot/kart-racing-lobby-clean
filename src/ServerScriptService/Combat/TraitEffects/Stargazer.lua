--[[
	Stargazer — "empowered hexes" combat-start buff.

	At the start of combat, a fixed set of three "empowered hexes" is picked
	on the player board (centered on the player team's average position).
	Player allies standing on those hexes gain bonus HP and AD; Stargazer
	members get double the bonus. A periodic "spell"-keyed AoE burst pulses
	on each empowered, occupied hex for the duration of combat.

	Trigger:    onCombatStart, fires once per combat per side via the
	            ctx._stargazerApplied guard (handler runs per carrier).
	Tiers:      1 (3 units), 2 (4 units), 3 (5 units), 4 (6 units).
	Bonuses:    +5/10/15/25 % HP and AD on empowered allies; ×2 on Stargazers.
--]]

local ServerScriptService = game:GetService("ServerScriptService")

local TraitHooks = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("TraitHooks"))
local CombatVfx  = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Visuals"):WaitForChild("CombatVfx"))
local CombatBars = require(ServerScriptService:WaitForChild("Combat"):WaitForChild("Visuals"):WaitForChild("CombatBars"))

local HP_PCT_PER_TIER = { 0.05, 0.10, 0.15, 0.25 }
local AD_PCT_PER_TIER = { 0.05, 0.10, 0.15, 0.25 }
local PULSE_INTERVAL  = 2

local FALLBACK_HEXES = { {2, 2}, {3, 3}, {4, 2} }

local function isStargazer(c)
	if not c.def or not c.def.traits then return false end
	for _, t in ipairs(c.def.traits) do
		if t == "Stargazer" then return true end
	end
	return false
end

local function hexKey(col, row)
	return col .. "," .. row
end

local function pickEmpoweredHexes(combatants)
	local playerUnits = {}
	for _, c in ipairs(combatants) do
		if c.side == "player" and not c.dead and c.col and c.row then
			table.insert(playerUnits, c)
		end
	end
	if #playerUnits == 0 then
		return FALLBACK_HEXES
	end

	local sumC, sumR = 0, 0
	for _, c in ipairs(playerUnits) do
		sumC = sumC + c.col
		sumR = sumR + c.row
	end
	local centerCol = math.floor(sumC / #playerUnits + 0.5)
	local centerRow = math.floor(sumR / #playerUnits + 0.5)

	local occupied = {}
	for _, c in ipairs(playerUnits) do
		occupied[hexKey(c.col, c.row)] = true
	end

	local hexes = { { centerCol, centerRow } }
	local seen = { [hexKey(centerCol, centerRow)] = true }

	local NEIGHBOR_OFFSETS = {
		{ 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 }, { 1, -1 }, { -1, 1 },
	}

	-- Prefer neighbors actually occupied by a player ally.
	for _, off in ipairs(NEIGHBOR_OFFSETS) do
		if #hexes >= 3 then break end
		local nc, nr = centerCol + off[1], centerRow + off[2]
		local k = hexKey(nc, nr)
		if occupied[k] and not seen[k] then
			table.insert(hexes, { nc, nr })
			seen[k] = true
		end
	end

	-- Fill remaining slots with any neighbor of the center.
	for _, off in ipairs(NEIGHBOR_OFFSETS) do
		if #hexes >= 3 then break end
		local nc, nr = centerCol + off[1], centerRow + off[2]
		local k = hexKey(nc, nr)
		if not seen[k] then
			table.insert(hexes, { nc, nr })
			seen[k] = true
		end
	end

	return hexes
end

local function applyEmpowerment(c, tier)
	local hpPct = HP_PCT_PER_TIER[tier] or HP_PCT_PER_TIER[1]
	local adPct = AD_PCT_PER_TIER[tier] or AD_PCT_PER_TIER[1]
	if isStargazer(c) then
		hpPct = hpPct * 2
		adPct = adPct * 2
	end
	local newMax = math.floor((c.maxHp or 0) * (1 + hpPct))
	local hpGain = newMax - (c.maxHp or 0)
	c.maxHp = newMax
	c.hp = math.floor((c.hp or 0) + math.max(0, hpGain))
	c.ad = math.floor((c.ad or 0) * (1 + adPct))
	CombatBars.UpdateHp(c)
end

local function startPulseLoop(empoweredAllies)
	task.spawn(function()
		while true do
			task.wait(PULSE_INTERVAL)
			local anyAlive = false
			for _, c in ipairs(empoweredAllies) do
				if not c.dead and c.model and c.model.Parent then
					anyAlive = true
					CombatVfx.AoeBurst(c, 1, "spell")
				end
			end
			if not anyAlive then return end
		end
	end)
end

local function onCombatStart(self, ctx)
	if self.side ~= "player" then return end
	if ctx._stargazerApplied then return end
	ctx._stargazerApplied = true

	local hexes = pickEmpoweredHexes(ctx.combatants)
	local hexSet = {}
	for _, h in ipairs(hexes) do
		hexSet[hexKey(h[1], h[2])] = true
	end

	local empoweredAllies = {}
	for _, c in ipairs(ctx.combatants) do
		if c.side == "player" and not c.dead and c.col and c.row then
			if hexSet[hexKey(c.col, c.row)] then
				applyEmpowerment(c, ctx.tier)
				table.insert(empoweredAllies, c)
			end
		end
	end

	for _, c in ipairs(empoweredAllies) do
		CombatVfx.AoeBurst(c, 1, "spell")
	end
	if #empoweredAllies > 0 then
		startPulseLoop(empoweredAllies)
	end
end

for tier = 1, 4 do TraitHooks.Register("Stargazer", "onCombatStart", tier, onCombatStart) end

return {}
