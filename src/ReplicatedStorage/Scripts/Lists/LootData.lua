--[[
	LootData — pure data. NO functions, NO state, NO requires of server
	modules. Everything in here is plain tables.

	Edit this file to:
	  • Add a new outcome (e.g. "+10 gold", "+champion") → Outcomes
	  • Change what a tier drops at a given stage → Tiers[N].bands
	  • Change which tiers appear at which stage → TierWeightsByStage
	  • Change how many orbs drop per win at a given stage → OrbCountByStage

	The runtime (LootTable.lua + PickupService.lua) reads from here and
	never owns any game-design data.

	────────────────────────────────────────────────────────────────────────

	Shape:

	Outcomes[name]              = { kind = "gold|xp|component", ...params }
	  kind drives which grant function the runtime uses (see LootTable.lua
	  KIND_GRANTS). Adding a brand new kind requires both an entry here AND
	  a grant function in LootTable. Adding an outcome of an existing kind
	  is data-only.

	Tiers = ordered list of { name, color, size, bands }
	  bands = ordered list of { minStage, maxStage?, contents }
	  contents = list of { weight, outcome = "<key in Outcomes>" }
	  The runtime picks the first band whose [minStage, maxStage] covers
	  the current stage (omit maxStage for "until forever").

	TierWeightsByStage[stage] = { [tierName] = weight, ... }
	  Stage-keyed dispatch table. Tiers not in the list for a given stage
	  can't be drawn at that stage — that's how we gate Gold to Stage 2+
	  and Prismatic to Stage 3+ (mirrors TFT 14.5+).

	OrbCountByStage[stage] = { min, max }
	  Inclusive range; the runtime rolls a uniform integer in [min, max].
--]]

local LootData = {}

-- ─── Outcomes ────────────────────────────────────────────────────────────

LootData.Outcomes = {
	-- Gold (flat). TFT orb gold riders run 1–25g depending on tier.
	Gold1  = { kind = "gold", amount = 1 },
	Gold2  = { kind = "gold", amount = 2 },
	Gold3  = { kind = "gold", amount = 3 },
	Gold5  = { kind = "gold", amount = 5 },
	Gold8  = { kind = "gold", amount = 8 },
	Gold12 = { kind = "gold", amount = 12 },
	Gold15 = { kind = "gold", amount = 15 },
	Gold18 = { kind = "gold", amount = 18 },
	Gold24 = { kind = "gold", amount = 24 },

	-- XP
	XP2 = { kind = "xp", amount = 2 },
	XP4 = { kind = "xp", amount = 4 },
	XP8 = { kind = "xp", amount = 8 },

	-- Item components
	Component   = { kind = "component", count = 1 },
	Components2 = { kind = "component", count = 2 },
	Components3 = { kind = "component", count = 3 },

	-- Champions: { kind, cost (1-5), count }. Matches TFT's "N× X-cost units"
	-- loot lines, the dominant outcome in TFT's early Silver/Blue orbs.
	Champ1cost1   = { kind = "champion", cost = 1, count = 1 },
	Champ1cost2   = { kind = "champion", cost = 1, count = 2 },
	Champ2cost1   = { kind = "champion", cost = 2, count = 1 },
	Champ2cost3   = { kind = "champion", cost = 2, count = 3 },
	Champ3cost1   = { kind = "champion", cost = 3, count = 1 },
	Champ3cost2   = { kind = "champion", cost = 3, count = 2 },
	Champ3cost4   = { kind = "champion", cost = 3, count = 4 },
	Champ4cost1   = { kind = "champion", cost = 4, count = 1 },
	Champ4cost2   = { kind = "champion", cost = 4, count = 2 },
	Champ5cost1   = { kind = "champion", cost = 5, count = 1 },
	Champ5cost2   = { kind = "champion", cost = 5, count = 2 },

	-- Completed items (TFT's "Item Anvil" analogue — drops a finished item).
	CompletedItem  = { kind = "completedItem", count = 1 },
	CompletedItem2 = { kind = "completedItem", count = 2 },

	-- Bundles — composite drops to mirror TFT's "champion + gold rider" orbs.
	-- See docs/balance/carousel-values.md for the per-tier match-up.
	Champ2cost1_Gold1 = { kind = "bundle", parts = {
		{ kind = "champion", cost = 2, count = 1 }, { kind = "gold", amount = 1 } } },
	Champ3cost1_Gold3 = { kind = "bundle", parts = {
		{ kind = "champion", cost = 3, count = 1 }, { kind = "gold", amount = 3 } } },
	Champ3cost2_Gold2 = { kind = "bundle", parts = {
		{ kind = "champion", cost = 3, count = 2 }, { kind = "gold", amount = 2 } } },
	Champ4cost1_Gold4 = { kind = "bundle", parts = {
		{ kind = "champion", cost = 4, count = 1 }, { kind = "gold", amount = 4 } } },
	Champ4cost2_Gold6 = { kind = "bundle", parts = {
		{ kind = "champion", cost = 4, count = 2 }, { kind = "gold", amount = 6 } } },
	Champ4cost2_Gold10 = { kind = "bundle", parts = {
		{ kind = "champion", cost = 4, count = 2 }, { kind = "gold", amount = 10 } } },
	Champ5cost1_Gold13 = { kind = "bundle", parts = {
		{ kind = "champion", cost = 5, count = 1 }, { kind = "gold", amount = 13 } } },
	Champ5cost2_Gold7 = { kind = "bundle", parts = {
		{ kind = "champion", cost = 5, count = 2 }, { kind = "gold", amount = 7 } } },
	CompletedItem_Gold2 = { kind = "bundle", parts = {
		{ kind = "completedItem", count = 1 }, { kind = "gold", amount = 2 } } },
	CompletedItem_Gold5 = { kind = "bundle", parts = {
		{ kind = "completedItem", count = 1 }, { kind = "gold", amount = 5 } } },
	CompletedItem_Gold8 = { kind = "bundle", parts = {
		{ kind = "completedItem", count = 1 }, { kind = "gold", amount = 8 } } },
	CompletedItem2_Gold8 = { kind = "bundle", parts = {
		{ kind = "completedItem", count = 2 }, { kind = "gold", amount = 8 } } },
	Components2_Gold2 = { kind = "bundle", parts = {
		{ kind = "component", count = 2 }, { kind = "gold", amount = 4 } } },
	Components2_Gold4 = { kind = "bundle", parts = {
		{ kind = "component", count = 2 }, { kind = "gold", amount = 4 } } },
	Components3_Gold4 = { kind = "bundle", parts = {
		{ kind = "component", count = 3 }, { kind = "gold", amount = 4 } } },

	-- Item / Component Anvils — player picks one of N choices via the
	-- AnvilPicker UI. Maps to TFT's "Completed Item Anvil" and
	-- "Component Anvil" drops on Gold / Prismatic orbs.
	ItemAnvil      = { kind = "item_anvil" },
	ComponentAnvil = { kind = "component_anvil" },

	-- Utility item drops (drag onto a unit for the effect; consumed on use).
	Reforger         = { kind = "utility", utilityId = "reforger" },
	LesserDuplicator = { kind = "utility", utilityId = "lesser_duplicator" },
	-- Bundled variants that TFT bundles with small gold riders.
	Reforger_Gold2  = { kind = "bundle", parts = {
		{ kind = "utility", utilityId = "reforger" }, { kind = "gold", amount = 2 } } },
	Reforger_Gold3  = { kind = "bundle", parts = {
		{ kind = "utility", utilityId = "reforger" }, { kind = "gold", amount = 3 } } },
	Reforger_Gold6  = { kind = "bundle", parts = {
		{ kind = "utility", utilityId = "reforger" }, { kind = "gold", amount = 6 } } },
	LesserDup_Champ2cost2 = { kind = "bundle", parts = {
		{ kind = "utility", utilityId = "lesser_duplicator" },
		{ kind = "champion", cost = 2, count = 2 } } },

	-- Radiant + Masterwork — Prismatic tier rewards. Radiant drops a random
	-- 1.5× completed item directly; Masterwork drops the utility item that
	-- upgrades a unit's existing completed item.
	RadiantItem     = { kind = "radiant_item", count = 1 },
	Masterwork      = { kind = "utility", utilityId = "masterwork" },
	Masterwork_Gold8 = { kind = "bundle", parts = {
		{ kind = "utility", utilityId = "masterwork" }, { kind = "gold", amount = 8 } } },
	-- Bundled variants matching TFT's "X anvil + N gold" Prismatic drops.
	ItemAnvil_Gold5 = { kind = "bundle", parts = {
		{ kind = "item_anvil" }, { kind = "gold", amount = 5 } } },
	ComponentAnvil2_Gold4 = { kind = "bundle", parts = {
		{ kind = "component_anvil" }, { kind = "component_anvil" }, { kind = "gold", amount = 4 } } },
}

-- ─── Tiers (with stage bands) ────────────────────────────────────────────

LootData.Tiers = {
	{
		-- Silver orb — see docs/balance/carousel-values.md for the TFT
		-- Set 14 reference numbers used to set these weights and values.
		name  = "Silver",
		color = Color3.fromRGB(220, 220, 230),
		size  = 1.6,
		bands = {
			-- TFT Silver Stage 1-2: 48% 2× 1-cost, 47% 1× 2-cost, ~5% utility.
			{ minStage = 1, maxStage = 2, contents = {
				{ weight = 48, outcome = "Champ1cost2"     },
				{ weight = 47, outcome = "Champ2cost1"     },
				{ weight = 3,  outcome = "Reforger_Gold2"  },   -- TFT canonical
				{ weight = 1,  outcome = "Gold2"           },   -- Magnetic Remover stand-in
				{ weight = 1,  outcome = "LesserDuplicator"},   -- TFT canonical
			} },
			-- TFT Silver Stage 3+: 49% 1× 3-cost, 46% 1× 2-cost + 1g, ~5% utility.
			{ minStage = 3, contents = {
				{ weight = 49, outcome = "Champ3cost1"      },
				{ weight = 46, outcome = "Champ2cost1_Gold1"},
				{ weight = 3,  outcome = "Reforger_Gold3"   },   -- TFT canonical
				{ weight = 1,  outcome = "Gold3"            },
				{ weight = 1,  outcome = "LesserDuplicator" },   -- TFT canonical
			} },
		},
	},

	{
		-- Blue orb — pre-stage-4 averages ~6g, stage 4+ averages ~8g.
		name  = "Blue",
		color = Color3.fromRGB(120, 170, 255),
		size  = 2.0,
		bands = {
			-- TFT Blue Stage 1-3: 33% 2× 3-cost, 31% 1× 3-cost+3g, 31% 3× 2-cost.
			{ minStage = 1, maxStage = 3, contents = {
				{ weight = 33, outcome = "Champ3cost2"          },
				{ weight = 31, outcome = "Champ3cost1_Gold3"    },
				{ weight = 31, outcome = "Champ2cost3"          },
				{ weight = 2,  outcome = "LesserDup_Champ2cost2"},   -- Lesser Dup + 2× 2-cost
				{ weight = 2,  outcome = "Reforger_Gold6"       },
				{ weight = 1,  outcome = "Champ3cost1"          },   -- Duplicator + 3-cost approx
			} },
			-- TFT Blue Stage 4+: 49% 1× 4-cost+4g, 47% 2× 3-cost+2g.
			{ minStage = 4, contents = {
				{ weight = 49, outcome = "Champ4cost1_Gold4"},
				{ weight = 47, outcome = "Champ3cost2_Gold2"},
				{ weight = 3,  outcome = "Gold8"            },
				{ weight = 1,  outcome = "Component"        },
			} },
		},
	},

	{
		-- Gold orb — pre-stage-4 averages ~11g, stage 4+ averages ~13g.
		name  = "Gold",
		color = Color3.fromRGB(255, 210, 90),
		size  = 2.3,
		bands = {
			-- TFT Gold Stage 2-3: 20% 15g, 18% Item Anvil (player picks 1/5),
			-- 15% Reforger+Spatula+4g, 15% 6g+2× 4-cost, 13% 2g+4× 3-cost,
			-- 10% Thief's Gloves+1g, ~9% rare.
			{ minStage = 2, maxStage = 3, contents = {
				{ weight = 20, outcome = "Gold15"          },
				{ weight = 18, outcome = "ItemAnvil"       },   -- player picks 1 of 5 items
				{ weight = 15, outcome = "Champ4cost2_Gold6"},
				{ weight = 13, outcome = "Components3"     },
				{ weight = 10, outcome = "Components2"     },   -- Thief's Gloves stand-in
				{ weight = 10, outcome = "Gold8"           },
				{ weight = 14, outcome = "Champ3cost2_Gold2"},
			} },
			-- TFT Gold Stage 4+: 20% 13g+1× 5-cost, 20% 2× Component Anvil+2g,
			-- 15% 10g+2× 4-cost, 15% Item Anvil+2g, 10% Thief's Gloves+3g.
			{ minStage = 4, contents = {
				{ weight = 20, outcome = "Champ5cost1_Gold13"    },
				{ weight = 20, outcome = "ComponentAnvil2_Gold4" },   -- 2× Component Anvil + 4g
				{ weight = 15, outcome = "Champ4cost2_Gold10"    },
				{ weight = 15, outcome = "ItemAnvil_Gold5"       },   -- Item Anvil + 5g
				{ weight = 10, outcome = "Components2"           },   -- Thief's Gloves stand-in
				{ weight = 10, outcome = "Gold18"                },
				{ weight = 5,  outcome = "Champ5cost2_Gold7"     },
				{ weight = 5,  outcome = "Components3"           },
			} },
		},
	},

	{
		-- Prismatic orb — TFT Set 14 expected value ~25-30g per drop via
		-- Masterwork upgrades, anvils, and large gold bundles. We don't model
		-- Masterwork/Spatula systems yet, so we substitute with composite
		-- gold + completed items + champion bundles that hit the same band.
		name  = "Prismatic",
		color = Color3.fromRGB(220, 130, 255),
		size  = 2.7,
		bands = {
			-- Target: ~22-28g expected value to match TFT Prismatic average.
			-- Anvil picks land here for the "you pick" feel that TFT Prismatic
			-- delivers most often. Masterwork + Radiant fill the high-end slots
			-- TFT reserves for upgrade mechanics.
			{ minStage = 3, contents = {
				{ weight = 18, outcome = "ItemAnvil_Gold5"       },   -- Item Anvil+5g — TFT canonical
				{ weight = 15, outcome = "Masterwork_Gold8"      },   -- Masterwork Upgrade + 8g
				{ weight = 12, outcome = "RadiantItem"           },   -- random 1.5× completed item
				{ weight = 10, outcome = "Gold24"                },   -- big flat-gold drop
				{ weight = 10, outcome = "CompletedItem2_Gold8"  },   -- 2 items + 8g (~20g)
				{ weight = 10, outcome = "Champ4cost2_Gold10"    },   -- 10g+2× 4-cost (~18g)
				{ weight = 10, outcome = "ComponentAnvil2_Gold4" },   -- 2× Component Anvil+4g
				{ weight = 8,  outcome = "Champ5cost1_Gold13"    },   -- 13g+5-cost (~18g)
				{ weight = 5,  outcome = "Champ5cost2_Gold7"     },   -- 7g+2× 5-cost
				{ weight = 2,  outcome = "Gold18"                },
			} },
		},
	},
}

-- ─── Tier-by-stage gating ────────────────────────────────────────────────
-- Mirrors TFT: no Gold or Prismatic in Stage 1, Prismatic gated to Stage 3+.

LootData.TierWeightsByStage = {
	[1]     = { Silver = 80, Blue = 20 },
	[2]     = { Silver = 55, Blue = 35, Gold = 10 },
	[3]     = { Silver = 40, Blue = 40, Gold = 17, Prismatic = 3 },
	DEFAULT = { Silver = 30, Blue = 40, Gold = 22, Prismatic = 8 },
}

-- ─── Orb count per combat win, by stage ──────────────────────────────────
-- TFT Stage 1 PvE rounds drop 1-2 orbs each ("1 item + 3g" / "2-3 items" /
-- "9 gold" outcome shape; see docs/balance/carousel-values.md and the
-- esportstales reference). Later stages cluster more.

LootData.OrbCountByStage = {
	-- Stage 1 PvE rounds: 1-2 orbs each, mostly Silver tier.
	[1]     = { min = 1, max = 2 },
	-- X-7 creep rounds in later stages drop a small cluster.
	[2]     = { min = 2, max = 3 },
	[3]     = { min = 2, max = 4 },
	DEFAULT = { min = 3, max = 4 },
}

return LootData
