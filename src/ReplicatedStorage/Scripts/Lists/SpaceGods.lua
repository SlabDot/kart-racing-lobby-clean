--[[
	SpaceGods — declarative god roster + per-stage offer pools.

	At every X-4 round the server rolls 2 distinct gods from this table and
	rolls ONE offer from each god's stage-X pool. The player picks one of
	the two cards. See `docs/tft/space-gods.md` for the full design.

	Roster: the 9 Space Gods of TFT Set 17 (each with their canonical
	boon theme):
	  • Ahri          — God of Opulence    (scaling gold/XP for fast leveling)
	  • Aurelion Sol  — God of Wonders     (quests for high-tier rewards)
	  • Ekko          — God of Time        (delayed/scaling resources)
	  • Evelynn       — God of Temptation  (high-value, lose-streak themed)
	  • Kayle         — God of Order       (item components, structured)
	  • Soraka        — God of Stars       (health + gold for greedy/loss play)
	  • Thresh        — God of Pacts       (high-RNG random rewards)
	  • Varus         — God of Love        (board upgrades, duplicates)
	  • Yasuo         — God of the Abyss   (game-warping late-game upgrades)

	Pure data. Client-safe (no Instances, no functions on the offers).
	Appliers live server-side in `SpaceGodService.APPLIERS` and dispatch on
	the offer's `kind`. Only existing kinds are used here:
	  gold, xp, level_up, heal, champion_of_cost, component,
	  completed_item, mystery_buff, interest_boost.

	To add a new god:
	  • Append an entry to `SpaceGods.Defs`.
	  • Provide `offers[stage]` entries for stages 1..N — earlier stages
	    smaller, later bigger. Missing stages fall back to the last defined.
	  • If the offer kind is new, also add an applier in SpaceGodService.
--]]

local SpaceGods = {}

SpaceGods.Defs = {
	-- ── Ahri — God of Opulence ─────────────────────────────────────────
	-- Scaling gold/XP themed for fast-leveling compositions.
	ahri = {
		id    = "ahri",
		name  = "Ahri",
		title = "God of Opulence",
		color = { 255, 130, 200 },
		icon  = "✿",
		boon  = { kind = "xp_per_round", amount = 2,
		          desc = "+2 XP every round." },
		-- TFT carousel value targets (researched): 4 / 7 / 7 / 10 / 10g per stage.
		-- Ahri's offers are gold/XP-shaped alternatives; XP is 1:1 with gold.
		offers = {
			[1] = {
				{ kind = "xp",   amount = 4, label = "+4 XP" },
				{ kind = "gold", amount = 4, label = "+4 Gold" },
			},
			[2] = {
				{ kind = "xp",   amount = 6, label = "+6 XP" },
				{ kind = "gold", amount = 7, label = "+7 Gold" },
			},
			[3] = {
				{ kind = "xp",       amount = 7, label = "+7 XP" },
				{ kind = "level_up", amount = 1, label = "Level Up (+1)" },
			},
			[4] = {
				{ kind = "level_up", amount = 1,  label = "Level Up (+1)" },
				{ kind = "xp",       amount = 10, label = "+10 XP" },
			},
			[5] = {
				{ kind = "level_up", amount = 1, label = "Level Up (+1)" },
			},
		},
	},

	-- ── Aurelion Sol — God of Wonders ──────────────────────────────────
	-- Trades small openers for stage-appropriate "wonder" rewards
	-- (completed items, big champions).
	aurelion = {
		id    = "aurelion",
		name  = "Aurelion Sol",
		title = "God of Wonders",
		color = { 130, 160, 255 },
		icon  = "✷",
		boon  = { kind = "component_every_rounds", every = 2,
		          desc = "+1 Component every 2 rounds." },
		offers = {
			[1] = {
				{ kind = "component", count = 1, label = "+ 1 Component" },
				{ kind = "champion_of_cost", cost = 1, label = "+ Wonder (1-cost Champion)" },
			},
			[2] = {
				{ kind = "component", count = 2, label = "+ 2 Components" },
				{ kind = "champion_of_cost", cost = 2, label = "+ Wonder (2-cost Champion)" },
			},
			[3] = {
				{ kind = "completed_item", count = 1, label = "+ Completed Item" },
				{ kind = "champion_of_cost", cost = 3, label = "+ Wonder (3-cost Champion)" },
			},
			[4] = {
				{ kind = "completed_item", count = 1, label = "+ Completed Item" },
				{ kind = "champion_of_cost", cost = 4, label = "+ Wonder (4-cost Champion)" },
			},
			[5] = {
				{ kind = "completed_item", count = 2, label = "+ 2 Completed Items" },
			},
		},
	},

	-- ── Ekko — God of Time ─────────────────────────────────────────────
	-- Delayed value: interest cap boosts + XP "for later".
	ekko = {
		id    = "ekko",
		name  = "Ekko",
		title = "God of Time",
		color = { 100, 220, 200 },
		icon  = "⌛",
		boon  = { kind = "interest_cap_perm", amount = 2,
		          desc = "+2 permanent Interest cap." },
		offers = {
			[1] = {
				{ kind = "interest_boost", amount = 1, duration = 3, label = "+1 Interest cap (3 rounds)" },
				{ kind = "xp",             amount = 4, label = "+4 XP (Saved)" },
			},
			[2] = {
				{ kind = "interest_boost", amount = 1, duration = 4, label = "+1 Interest cap (4 rounds)" },
				{ kind = "xp",             amount = 6, label = "+6 XP (Saved)" },
			},
			[3] = {
				{ kind = "interest_boost", amount = 2, duration = 3, label = "+2 Interest cap (3 rounds)" },
				{ kind = "xp",             amount = 8, label = "+8 XP (Saved)" },
			},
			[4] = {
				{ kind = "interest_boost", amount = 2, duration = 4, label = "+2 Interest cap (4 rounds)" },
				{ kind = "level_up",       amount = 1, label = "Level Up (+1)" },
			},
			[5] = {
				{ kind = "interest_boost", amount = 3, duration = 3, label = "+3 Interest cap (3 rounds)" },
			},
		},
	},

	-- ── Evelynn — God of Temptation ────────────────────────────────────
	-- High-value upgrades — flavor implies an HP cost. We have no HP-cost
	-- applier, so we lean on big champions + completed items as the bait.
	evelynn = {
		id    = "evelynn",
		name  = "Evelynn",
		title = "God of Temptation",
		color = { 160, 80, 200 },
		icon  = "✦",
		boon  = { kind = "gold_on_loss", amount = 3,
		          desc = "+3 Gold every round you lose." },
		-- TFT carousel: 1-1=1-cost+component (4g). Evelynn matches that with
		-- 1-cost champion or a gold pick of equal value. Stage 2+ ramps with
		-- the carousel curve.
		offers = {
			[1] = {
				{ kind = "champion_of_cost", cost = 1, label = "+ Tempted (1-cost Champion)" },
				{ kind = "gold",             amount = 4, label = "+4 Gold (Tempted)" },
			},
			[2] = {
				{ kind = "champion_of_cost", cost = 1, label = "+ Tempted (1-cost Champion)" },
				{ kind = "completed_item",   count = 1, label = "+ Forbidden Item" },
			},
			[3] = {
				{ kind = "champion_of_cost", cost = 2, label = "+ Tempted (2-cost Champion)" },
				{ kind = "completed_item",   count = 1, label = "+ Forbidden Item" },
			},
			[4] = {
				{ kind = "champion_of_cost", cost = 4, label = "+ Tempted (4-cost Champion)" },
				{ kind = "completed_item",   count = 1, label = "+ Forbidden Item" },
			},
			[5] = {
				{ kind = "champion_of_cost", cost = 4, label = "+ Tempted (4-cost Champion)" },
				{ kind = "completed_item",   count = 1, label = "+ Forbidden Item" },
			},
		},
	},

	-- ── Kayle — God of Order ───────────────────────────────────────────
	-- Structured, predictable item-component rewards.
	kayle = {
		id    = "kayle",
		name  = "Kayle",
		title = "God of Order",
		color = { 255, 220, 100 },
		icon  = "⚖",
		boon  = { kind = "component_every_rounds", every = 3,
		          desc = "+1 Component every 3 rounds." },
		offers = {
			[1] = {
				{ kind = "component", count = 1, label = "+ 1 Component" },
				{ kind = "component", count = 1, label = "+ 1 Component (Order)" },
			},
			[2] = {
				{ kind = "component", count = 2, label = "+ 2 Components" },
				{ kind = "component", count = 1, label = "+ 1 Component" },
			},
			[3] = {
				{ kind = "component",      count = 2, label = "+ 2 Components" },
				{ kind = "completed_item", count = 1, label = "+ Completed Item" },
			},
			[4] = {
				{ kind = "component",      count = 3, label = "+ 3 Components" },
				{ kind = "completed_item", count = 1, label = "+ Completed Item" },
			},
			[5] = {
				{ kind = "completed_item", count = 2, label = "+ 2 Completed Items" },
			},
		},
	},

	-- ── Soraka — God of Stars ──────────────────────────────────────────
	-- Heal + gold; rewards greedy / loss-streak play.
	soraka = {
		id    = "soraka",
		name  = "Soraka",
		title = "God of Stars",
		color = { 220, 230, 255 },
		icon  = "☾",
		boon  = { kind = "heal_and_gold_per_round", heal = 3, gold = 1,
		          desc = "+3 HP and +1 Gold every round." },
		-- TFT carousel band 4/7/7/10/10g. Soraka's gold offers sit at the
		-- carousel ceiling. Heal values are non-econ (HP only) so they
		-- stay generous and don't count against the band.
		offers = {
			[1] = {
				{ kind = "heal", amount = 15, label = "Heal +15 HP" },
				{ kind = "gold", amount = 4,  label = "+4 Gold" },
			},
			[2] = {
				{ kind = "heal", amount = 25, label = "Heal +25 HP" },
				{ kind = "gold", amount = 6,  label = "+6 Gold" },
			},
			[3] = {
				{ kind = "heal", amount = 35, label = "Heal +35 HP" },
				{ kind = "gold", amount = 7,  label = "+7 Gold" },
			},
			[4] = {
				{ kind = "heal", amount = 50, label = "Heal +50 HP" },
				{ kind = "gold", amount = 10, label = "+10 Gold" },
			},
			[5] = {
				{ kind = "heal", amount = 75, label = "Heal +75 HP" },
			},
		},
	},

	-- ── Thresh — God of Pacts ──────────────────────────────────────────
	-- All offerings are random; rely on mystery_buff for the high-RNG vibe.
	thresh = {
		id    = "thresh",
		name  = "Thresh",
		title = "God of Pacts",
		color = { 80, 180, 120 },
		icon  = "⚰",
		boon  = { kind = "mystery_per_round", chance = 0.4,
		          desc = "40% chance each round of a Mystery Boon." },
		offers = {
			[1] = {
				{ kind = "mystery_buff", label = "Pact (Mystery Boon)" },
				{ kind = "mystery_buff", label = "Sealed Pact (Mystery)" },
			},
			[2] = {
				{ kind = "mystery_buff", label = "Pact (Mystery Boon)" },
				{ kind = "mystery_buff", label = "Sealed Pact (Mystery)" },
			},
			[3] = {
				{ kind = "mystery_buff", label = "Greater Pact (Mystery)" },
				{ kind = "mystery_buff", label = "Sealed Pact (Mystery)" },
			},
			[4] = {
				{ kind = "mystery_buff", label = "Greater Pact (Mystery)" },
				{ kind = "mystery_buff", label = "Forbidden Pact (Mystery)" },
			},
			[5] = {
				{ kind = "mystery_buff", label = "Forbidden Pact (Mystery)" },
			},
		},
	},

	-- ── Varus — God of Love ────────────────────────────────────────────
	-- Board upgrades / champion duplicates for mid-game stabilising.
	varus = {
		id    = "varus",
		name  = "Varus",
		title = "God of Love",
		color = { 220, 80, 80 },
		icon  = "❤",
		boon  = { kind = "gold_per_round", amount = 2,
		          desc = "+2 Gold every round (board upkeep)." },
		-- All champion offers — TFT-carousel-equivalent on every stage.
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
				{ kind = "champion_of_cost", cost = 3, label = "+ 3-cost Duplicate" },
			},
			[4] = {
				{ kind = "champion_of_cost", cost = 4, label = "+ 4-cost Champion" },
				{ kind = "champion_of_cost", cost = 3, label = "+ 3-cost Duplicate" },
			},
			[5] = {
				{ kind = "champion_of_cost", cost = 4, label = "+ 4-cost Champion" },
			},
		},
	},

	-- ── Yasuo — God of the Abyss ───────────────────────────────────────
	-- Game-warping late-game: level ups + big champions + power items.
	yasuo = {
		id    = "yasuo",
		name  = "Yasuo",
		title = "God of the Abyss",
		color = { 80, 140, 220 },
		icon  = "〜",
		boon  = { kind = "late_game_burst", stage = 5, levels = 1,
		          desc = "Awakens with +1 free level." },
		-- TFT carousel band: 4/7/7/10/10g. Yasuo offers slightly lean "tempo"
		-- (level-ups, big champions) which fits the God of the Abyss theme.
		-- 5-cost moved to stage 4 carousel slot (matches TFT 4-4 ramp).
		offers = {
			[1] = {
				{ kind = "gold",             amount = 4, label = "+4 Gold (Abyss)" },
				{ kind = "champion_of_cost", cost = 1, label = "+ 1-cost Champion" },
			},
			[2] = {
				{ kind = "champion_of_cost", cost = 2, label = "+ 2-cost Champion" },
				{ kind = "level_up",         amount = 1, label = "Level Up (+1)" },
			},
			[3] = {
				{ kind = "level_up",         amount = 1, label = "Level Up (+1)" },
				{ kind = "completed_item",   count = 1, label = "+ Abyssal Item" },
			},
			[4] = {
				{ kind = "champion_of_cost", cost = 4, label = "+ 4-cost Champion" },
				{ kind = "level_up",         amount = 1, label = "Level Up (+1)" },
			},
			[5] = {
				{ kind = "champion_of_cost", cost = 5, label = "+ 5-cost Champion" },
				{ kind = "completed_item",   count = 1, label = "+ Abyssal Item" },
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

-- True iff the god has at least one champion_of_cost offer at this stage.
local function godHasChampionOffer(godId, stage)
	local def = SpaceGods.Defs[godId]
	if not def then return false end
	local pool = def.offers[stage]
	if not pool then return false end
	for _, offer in ipairs(pool) do
		if offer.kind == "champion_of_cost" then return true end
	end
	return false
end

-- Pick `n` distinct gods at random. Falls back to fewer than `n` if the
-- roster is smaller. Used by SpaceGodService at round start.
-- `opts.stage` + `opts.requireChampion = true` filters to gods that offer
-- a champion at the given stage — used at 1-1 (TFT-identical carousel:
-- every option must grant a champion).
function SpaceGods.RollGods(n, rng, opts)
	rng = rng or math.random
	opts = opts or {}
	local ids = allIds()
	if opts.requireChampion and opts.stage then
		local filtered = {}
		for _, id in ipairs(ids) do
			if godHasChampionOffer(id, opts.stage) then
				table.insert(filtered, id)
			end
		end
		if #filtered >= n then ids = filtered end  -- fall back to full roster if too few
	end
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
-- `opts.preferChampion = true` picks a champion_of_cost offer when the
-- god has one (used at 1-1 to mimic a TFT carousel).
function SpaceGods.RollOffer(godId, stage, rng, opts)
	rng = rng or math.random
	opts = opts or {}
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
	if opts.preferChampion then
		local champs = {}
		for _, offer in ipairs(pool) do
			if offer.kind == "champion_of_cost" then table.insert(champs, offer) end
		end
		if #champs > 0 then
			return champs[1 + math.floor(rng() * #champs)]
		end
	end
	local pick = pool[1 + math.floor(rng() * #pool)]
	if not pick then pick = pool[#pool] end
	return pick
end

return SpaceGods
