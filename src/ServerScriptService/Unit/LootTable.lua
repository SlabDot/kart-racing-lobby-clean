--[[
	LootTable — runtime interpreter for LootData.

	This file owns the LOGIC of the loot system. The DATA lives in
	ReplicatedStorage/LootData.lua. Strict split:

	  • LootData      — what tiers/outcomes exist, what they drop per stage,
	                    how many orbs spawn per win. Pure tables, no code.
	  • LootTable     — given the stage, roll a tier, then an outcome from
	                    that tier's stage-band; resolve an outcome key into
	                    a { grant, popup, popupColor } runtime triple.
	  • PickupService — spawns the visual orb, owns the Touched handler,
	                    applies the outcome's grant to PlayerState.

	Adding a brand new effect type (e.g. "+champion of cost N") requires
	one new outcome `kind` registered here AND new outcomes in LootData
	referencing it. Adding a new outcome of an existing kind is purely a
	data edit.
--]]

local ReplicatedStorage   = game:GetService("ReplicatedStorage")

local Items    = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Items"))
local LootData = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("LootData"))

local LootTable = {}

-- ─── Kind grants ─────────────────────────────────────────────────────────
--
-- Per-kind grant function. Returns true on success, false if the effect
-- couldn't be applied (e.g. component on a full bench). PickupService
-- keeps the orb live and tells the player "INVENTORY FULL" on false.

local function pushOneComponent(state)
	local comps = Items.AllComponents()
	if not comps or #comps == 0 then return false end
	local id = comps[math.random(1, #comps)]
	for i = 1, Items.BenchSize do
		if state.itemBench[i] == nil then state.itemBench[i] = id; return true end
	end
	return false
end

-- Each grant takes (state, def, ctx). ctx is supplied by PickupService and
-- carries per-pickup callbacks that need more than just `state` (e.g.
-- spawning a champion needs the podium + ShopPool + UnitService).
local KIND_GRANTS = {
	gold = function(state, def, _ctx)
		state.gold = (state.gold or 0) + def.amount
		return true
	end,
	xp = function(state, def, _ctx)
		state.xp = (state.xp or 0) + def.amount
		return true
	end,
	component = function(state, def, _ctx)
		-- Attempt to place each component; succeed if at least one landed.
		local any = false
		for _ = 1, (def.count or 1) do
			if pushOneComponent(state) then any = true end
		end
		return any
	end,
	champion = function(_state, def, ctx)
		if not ctx or not ctx.spawnChampion then return false end
		local any = false
		for _ = 1, (def.count or 1) do
			if ctx.spawnChampion(def.cost) then any = true end
		end
		return any
	end,
	completedItem = function(state, def, _ctx)
		local completed = Items.AllCompleted and Items.AllCompleted() or nil
		if not completed or #completed == 0 then return false end
		local any = false
		-- Track the last granted item name for the popup
		def._lastGrantedName = nil
		for _ = 1, (def.count or 1) do
			local id = completed[math.random(1, #completed)]
			for i = 1, Items.BenchSize do
				if state.itemBench[i] == nil then
					state.itemBench[i] = id
					def._lastGrantedName = (Items.Get(id) and Items.Get(id).name) or id
					any = true; break
				end
			end
		end
		return any
	end,
	-- Composite outcome — applies a sequence of inner grants (e.g.
	-- "champion + gold"). Mirrors TFT's bundled orb drops like
	-- "1× 4-cost + 4 gold". Inner items are { kind, ...same fields }.
	-- Succeeds if at least one inner grant succeeded.
	bundle = function(state, def, ctx)
		if not def.parts then return false end
		local any = false
		def._popupParts = {}
		for _, part in ipairs(def.parts) do
			local innerGrant = KIND_GRANTS[part.kind]
			local innerPopup = KIND_POPUPS[part.kind]
			if innerGrant and innerGrant(state, part, ctx) then
				any = true
				if innerPopup then table.insert(def._popupParts, innerPopup(part)) end
			end
		end
		return any
	end,
	-- Item Anvil — offers a 5-item pick UI via AnvilService. The actual
	-- grant happens async when the player picks; here we just open the
	-- picker. Returns true so the orb consumes successfully.
	item_anvil = function(_state, _def, ctx)
		if not ctx or not ctx.offerAnvil or not ctx.player then return false end
		return ctx.offerAnvil(ctx.player, "completedItem") ~= nil
	end,
	-- Component Anvil — offers all 9 components.
	component_anvil = function(_state, _def, ctx)
		if not ctx or not ctx.offerAnvil or not ctx.player then return false end
		return ctx.offerAnvil(ctx.player, "component") ~= nil
	end,
	-- Drop a specific utility item id onto the bench (Reforger, Lesser
	-- Duplicator, Masterwork). `def.utilityId` selects the item.
	utility = function(state, def, _ctx)
		if not def.utilityId then return false end
		for i = 1, Items.BenchSize do
			if state.itemBench[i] == nil then
				state.itemBench[i] = def.utilityId
				return true
			end
		end
		return false
	end,
	-- Drop a random radiant (Masterwork-upgraded) completed item directly
	-- onto the player's bench. The radiant variant has ~1.5× the base
	-- item's stats. See Items.lua → radiant generator.
	radiant_item = function(state, def, _ctx)
		local list = Items.AllRadiant and Items.AllRadiant() or nil
		if not list or #list == 0 then return false end
		def._lastGrantedName = nil
		local any = false
		for _ = 1, (def.count or 1) do
			local id = list[math.random(1, #list)]
			for i = 1, Items.BenchSize do
				if state.itemBench[i] == nil then
					state.itemBench[i] = id
					def._lastGrantedName = (Items.Get(id) and Items.Get(id).name) or id
					any = true; break
				end
			end
		end
		return any
	end,
}

-- ─── Kind popup formatting ───────────────────────────────────────────────

local KIND_POPUPS = {
	gold = function(def) return string.format("+%d GOLD", def.amount) end,
	xp   = function(def) return string.format("+%d XP", def.amount) end,
	component = function(def)
		local n = def.count or 1
		if n == 1 then return "+ COMPONENT" end
		return string.format("+ %d COMPONENTS", n)
	end,
	champion = function(def)
		local n = def.count or 1
		if n == 1 then return string.format("+ %d-COST UNIT", def.cost) end
		return string.format("+ %dx %d-COST UNITS", n, def.cost)
	end,
	completedItem = function(def)
		local n = def.count or 1
		local name = def._lastGrantedName
		if name then return "+" .. name end
		if n == 1 then return "+ ITEM" end
		return string.format("+ %d ITEMS", n)
	end,
	bundle = function(def)
		if def._popupParts and #def._popupParts > 0 then
			return table.concat(def._popupParts, "  ")
		end
		return "+ BUNDLE"
	end,
	item_anvil      = function() return "ITEM ANVIL" end,
	component_anvil = function() return "COMPONENT ANVIL" end,
	utility         = function(def)
		local name = def.utilityId and Items.Get(def.utilityId) and Items.Get(def.utilityId).name or "Utility"
		return "+ " .. string.upper(name)
	end,
	radiant_item = function(def)
		local n = def.count or 1
		local name = def._lastGrantedName
		if name then return "+" .. string.upper(name) end
		if n == 1 then return "+ RADIANT ITEM" end
		return string.format("+ %d RADIANT ITEMS", n)
	end,
}

local KIND_COLORS = {
	gold            = Color3.fromRGB(255, 220, 120),
	xp              = Color3.fromRGB(140, 220, 255),
	component       = Color3.fromRGB(200, 140, 255),
	champion        = Color3.fromRGB(180, 230, 140),
	completedItem   = Color3.fromRGB(255, 180, 100),
	bundle          = Color3.fromRGB(220, 200, 130),
	item_anvil      = Color3.fromRGB(255, 200, 140),
	component_anvil = Color3.fromRGB(220, 160, 240),
	utility         = Color3.fromRGB(120, 200, 230),
	radiant_item    = Color3.fromRGB(255, 230, 160),
}

-- ─── Weighted picker ─────────────────────────────────────────────────────

local function pickWeighted(rows, weightOf)
	local total = 0
	for _, row in ipairs(rows) do total = total + weightOf(row) end
	if total <= 0 then return rows[1] end
	local r = math.random() * total
	local acc = 0
	for _, row in ipairs(rows) do
		acc = acc + weightOf(row)
		if r <= acc then return row end
	end
	return rows[#rows]
end

-- ─── Tier-by-name lookup ─────────────────────────────────────────────────

local tierByName = {}
for _, t in ipairs(LootData.Tiers) do tierByName[t.name] = t end

-- ─── Public ──────────────────────────────────────────────────────────────

-- Resolve an outcome key into a runtime triple. Used by PickupService.
function LootTable.Resolve(outcomeKey)
	local def = LootData.Outcomes[outcomeKey]
	if not def then
		warn("[LootTable] Unknown outcome '" .. tostring(outcomeKey) .. "' — falling back to Gold2")
		def = LootData.Outcomes.Gold2 or { kind = "gold", amount = 2 }
	end
	local grant = KIND_GRANTS[def.kind]
	local popup = KIND_POPUPS[def.kind]
	local color = KIND_COLORS[def.kind] or Color3.fromRGB(255, 255, 255)
	if not grant or not popup then
		warn("[LootTable] No grant/popup registered for kind '" .. tostring(def.kind) .. "'")
		return nil
	end
	return {
		-- grant receives ctx so champion/completedItem kinds can reach the
		-- per-pickup service callbacks (spawnChampion, etc.). State-only
		-- kinds (gold/xp/component) simply ignore ctx.
		grant      = function(state, ctx) return grant(state, def, ctx) end,
		popup      = function() return popup(def) end,
		popupColor = color,
	}
end

-- Pick a tier respecting the per-stage allowlist.
function LootTable.RollTier(stage)
	local weights = LootData.TierWeightsByStage[stage]
		or LootData.TierWeightsByStage.DEFAULT
	local rows = {}
	for tierName, w in pairs(weights) do
		table.insert(rows, { tier = tierName, weight = w })
	end
	local pick = pickWeighted(rows, function(row) return row.weight end)
	return tierByName[pick.tier] or LootData.Tiers[1]
end

-- Pick an outcome key from the band that covers the given stage.
function LootTable.RollOutcomeKey(tier, stage)
	-- Find the band where minStage ≤ stage ≤ (maxStage or +inf).
	local band
	for _, b in ipairs(tier.bands or {}) do
		local minOK = (b.minStage or 1) <= stage
		local maxOK = (b.maxStage == nil) or (stage <= b.maxStage)
		if minOK and maxOK then band = b; break end
	end
	-- Fallback: last band (most likely covers high stages).
	if not band then band = tier.bands and tier.bands[#tier.bands] end
	if not band or not band.contents or #band.contents == 0 then return nil end
	local pick = pickWeighted(band.contents, function(row) return row.weight end)
	return pick.outcome
end

-- Look up a tier def by name. Used by RoundManager → PickupService to share
-- a pre-rolled tier list across all players in the round.
function LootTable.TierByName(name)
	return tierByName[name]
end

-- How many orbs to drop for a single combat win at the given stage.
function LootTable.RollOrbCount(stage)
	local band = LootData.OrbCountByStage[stage] or LootData.OrbCountByStage.DEFAULT
	local lo, hi = band.min or 1, band.max or band.min or 1
	if hi < lo then hi = lo end
	return math.random(lo, hi)
end

return LootTable
