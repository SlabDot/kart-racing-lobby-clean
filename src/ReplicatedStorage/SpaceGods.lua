--[[
	SpaceGods — declarative god roster + per-stage offer pools.

	At every X-4 round the server rolls 2 distinct gods from this table and
	rolls ONE offer from each god's stage-X pool. The player picks one of
	the two cards. See `docs/tft/space-gods.md` for the full design.

	Pure data. Client-safe (no Instances, no functions on the offers).
	Appliers live server-side in `SpaceGodService.APPLIERS` and dispatch on
	the offer's `kind`.

	To add a new god:
	  • Append an entry to `SpaceGods.Defs`.
	  • Provide `offers[stage]` entries for stages 1..N — earlier stages
	    smaller, later bigger. Missing stages fall back to the last defined.
	  • If the offer kind is new, also add an applier in SpaceGodService.
--]]

local SpaceGods = {}

SpaceGods.Defs = {
	-- ── Ymir, hoarder of gold ──────────────────────────────────────────
	ymir = {
		id    = "ymir",
		name  = "Ymir",
		title = "Hoarder of Gold",
		color = { 255, 196, 64 },           -- gold; client builds Color3
		icon  = "★",
		offers = {
			[1] = {
				{ kind = "gold", amount = 10, label = "+10 Gold" },
				{ kind = "xp",   amount = 4,  label = "+4 XP"    },
			},
			[2] = {
				{ kind = "gold", amount = 20, label = "+20 Gold" },
				{ kind = "gold", amount = 15, label = "+15 Gold (Safe)" },
				{ kind = "interest_boost", amount = 1, duration = 3, label = "+1 Interest cap (3 rounds)" },
			},
			[3] = {
				{ kind = "gold", amount = 30, label = "+30 Gold" },
				{ kind = "interest_boost", amount = 2, duration = 3, label = "+2 Interest cap (3 rounds)" },
			},
			[4] = {
				{ kind = "gold", amount = 45, label = "+45 Gold" },
				{ kind = "interest_boost", amount = 2, duration = 4, label = "+2 Interest cap (4 rounds)" },
			},
			[5] = {
				{ kind = "gold", amount = 60, label = "+60 Gold" },
			},
		},
	},
	-- ── Garuda, god of war ─────────────────────────────────────────────
	garuda = {
		id    = "garuda",
		name  = "Garuda",
		title = "God of War",
		color = { 220, 80, 80 },
		icon  = "⚔",
		offers = {
			[1] = {
				{ kind = "champion_of_cost", cost = 1, label = "+ 1-cost Champion" },
				{ kind = "champion_of_cost", cost = 2, label = "+ 2-cost Champion" },
			},
			[2] = {
				{ kind = "champion_of_cost", cost = 2, label = "+ 2-cost Champion" },
				{ kind = "champion_of_cost", cost = 3, label = "+ 3-cost Champion" },
			},
			[3] = {
				{ kind = "champion_of_cost", cost = 3, label = "+ 3-cost Champion" },
				{ kind = "level_up", amount = 1, label = "Level Up (+1)" },
			},
			[4] = {
				{ kind = "champion_of_cost", cost = 4, label = "+ 4-cost Champion" },
				{ kind = "level_up", amount = 1, label = "Level Up (+1)" },
			},
			[5] = {
				{ kind = "champion_of_cost", cost = 5, label = "+ 5-cost Champion" },
			},
		},
	},
	-- ── Aurelion, god of magic ─────────────────────────────────────────
	aurelion = {
		id    = "aurelion",
		name  = "Aurelion",
		title = "Stargazer",
		color = { 130, 160, 255 },
		icon  = "✦",
		offers = {
			[1] = {
				{ kind = "component", count = 1, label = "+ 1 Component" },
			},
			[2] = {
				{ kind = "component", count = 1, label = "+ 1 Component" },
				{ kind = "component", count = 2, label = "+ 2 Components" },
			},
			[3] = {
				{ kind = "component", count = 2, label = "+ 2 Components" },
				{ kind = "completed_item", count = 1, label = "+ Completed Item" },
			},
			[4] = {
				{ kind = "completed_item", count = 1, label = "+ Completed Item" },
				{ kind = "component", count = 3, label = "+ 3 Components" },
			},
			[5] = {
				{ kind = "completed_item", count = 2, label = "+ 2 Completed Items" },
			},
		},
	},
	-- ── Selene, goddess of fate ────────────────────────────────────────
	selene = {
		id    = "selene",
		name  = "Selene",
		title = "Weaver of Fate",
		color = { 200, 130, 240 },
		icon  = "✺",
		offers = {
			[1] = {
				{ kind = "heal", amount = 15, label = "Heal +15 HP" },
				{ kind = "xp",   amount = 6,  label = "+6 XP" },
			},
			[2] = {
				{ kind = "heal", amount = 25, label = "Heal +25 HP" },
				{ kind = "mystery_buff", label = "Mystery Boon (+component +15g)" },
			},
			[3] = {
				{ kind = "mystery_buff", label = "Mystery Boon (+component +15g)" },
				{ kind = "heal", amount = 35, label = "Heal +35 HP" },
			},
			[4] = {
				{ kind = "mystery_buff", label = "Mystery Boon (+component +15g)" },
				{ kind = "heal", amount = 50, label = "Heal +50 HP" },
			},
			[5] = {
				{ kind = "heal", amount = 75, label = "Heal +75 HP (Mystery)" },
			},
		},
	},
}

-- Internal: stable list of god ids for random picks.
local _all
local function allIds()
	if _all then return _all end
	_all = {}
	for id in pairs(SpaceGods.Defs) do table.insert(_all, id) end
	table.sort(_all)
	return _all
end

function SpaceGods.Get(id)
	return SpaceGods.Defs[id]
end

-- Pick `n` distinct gods at random. Falls back to fewer than `n` if the
-- roster is smaller. Used by SpaceGodService at round start.
function SpaceGods.RollGods(n, rng)
	rng = rng or math.random
	local ids = allIds()
	-- Fisher-Yates partial shuffle.
	local copy = {}
	for i, id in ipairs(ids) do copy[i] = id end
	local out = {}
	for i = 1, math.min(n, #copy) do
		local j = i + math.floor(rng() * (#copy - i + 1))
		if j > #copy then j = #copy end
		copy[i], copy[j] = copy[j], copy[i]
		out[i] = copy[i]
	end
	return out
end

-- Roll one offer for `god` at `stage`. Falls back to the highest defined
-- stage if `stage` exceeds the pool — so late-game stages don't blank out.
function SpaceGods.RollOffer(godId, stage, rng)
	rng = rng or math.random
	local def = SpaceGods.Defs[godId]
	if not def then return nil end
	local pool = def.offers[stage]
	if not pool then
		-- Use the highest-stage pool we do have.
		local maxStage = 0
		for s in pairs(def.offers) do if s > maxStage then maxStage = s end end
		pool = def.offers[maxStage]
	end
	if not pool or #pool == 0 then return nil end
	local pick = pool[1 + math.floor(rng() * #pool)]
	if not pick then pick = pool[#pool] end
	return pick
end

return SpaceGods
