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
	-- Gold
	Gold2  = { kind = "gold", amount = 2 },
	Gold3  = { kind = "gold", amount = 3 },
	Gold5  = { kind = "gold", amount = 5 },
	Gold8  = { kind = "gold", amount = 8 },
	Gold12 = { kind = "gold", amount = 12 },
	Gold18 = { kind = "gold", amount = 18 },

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
	Champ4cost1   = { kind = "champion", cost = 4, count = 1 },
	Champ4cost2   = { kind = "champion", cost = 4, count = 2 },
	Champ5cost1   = { kind = "champion", cost = 5, count = 1 },

	-- Completed items (TFT's "Item Anvil" analogue — drops a finished item).
	CompletedItem  = { kind = "completedItem", count = 1 },
	CompletedItem2 = { kind = "completedItem", count = 2 },
}

-- ─── Tiers (with stage bands) ────────────────────────────────────────────

LootData.Tiers = {
	{
		name  = "Silver",
		color = Color3.fromRGB(220, 220, 230),
		size  = 1.6,
		bands = {
			-- TFT Silver Stage 1-2: ~48% 2x 1-cost, ~47% 1x 2-cost, small chance of utility.
			-- Our utility ≈ a component or a bit of XP.
			{ minStage = 1, maxStage = 2, contents = {
				{ weight = 48, outcome = "Champ1cost2"  },
				{ weight = 47, outcome = "Champ2cost1"  },
				{ weight = 3,  outcome = "Component"    },
				{ weight = 1,  outcome = "XP2"          },
				{ weight = 1,  outcome = "Gold2"        },
			} },
			-- TFT Silver Stage 3+: ~49% 1x 3-cost, ~46% 1x 2-cost + 1g, small utility.
			{ minStage = 3, contents = {
				{ weight = 49, outcome = "Champ3cost1"  },
				{ weight = 46, outcome = "Champ2cost1"  },
				{ weight = 3,  outcome = "Component"    },
				{ weight = 1,  outcome = "Gold3"        },
				{ weight = 1,  outcome = "XP4"          },
			} },
		},
	},

	{
		name  = "Blue",
		color = Color3.fromRGB(120, 170, 255),
		size  = 2.0,
		bands = {
			-- TFT Blue Stage 1-3: ~33% 2x 3-cost, ~31% 1x 3-cost + 3g, ~31% 3x 2-cost.
			-- We split the "+ 3g" rider as its own outcome since we don't have
			-- compound (champion+gold) yet — close enough at this scale.
			{ minStage = 1, maxStage = 3, contents = {
				{ weight = 33, outcome = "Champ3cost2"  },
				{ weight = 31, outcome = "Champ3cost1"  },
				{ weight = 31, outcome = "Champ2cost3"  },
				{ weight = 5,  outcome = "Component"    },
			} },
			-- TFT Blue Stage 4+: ~49% 1x 4-cost + 4g, ~47% 2x 3-cost + 2g.
			{ minStage = 4, contents = {
				{ weight = 49, outcome = "Champ4cost1"  },
				{ weight = 47, outcome = "Champ3cost2"  },
				{ weight = 4,  outcome = "Gold8"        },
			} },
		},
	},

	{
		name  = "Gold",
		color = Color3.fromRGB(255, 210, 90),
		size  = 2.3,
		bands = {
			-- TFT Gold Stage 2-3: 20% 15g, 18% Item Anvil, 15% 2x 4-cost,
			-- 13% 4x 3-cost, plus utility.
			{ minStage = 2, maxStage = 3, contents = {
				{ weight = 20, outcome = "Gold12"        },
				{ weight = 18, outcome = "CompletedItem" },
				{ weight = 15, outcome = "Champ4cost2"   },
				{ weight = 13, outcome = "Champ3cost2"   },
				{ weight = 24, outcome = "Components2"   },   -- consolidates Reforger/Glove utility lines
				{ weight = 10, outcome = "Gold8"         },
			} },
			-- TFT Gold Stage 4+: 20% 1x 5-cost + 13g, 20% 2x Component Anvils,
			-- 15% 2x 4-cost + 10g, 15% Completed Item + 2g, 10% utility, 7.5%/7.5%/5%.
			{ minStage = 4, contents = {
				{ weight = 20, outcome = "Champ5cost1"   },
				{ weight = 20, outcome = "Components2"   },
				{ weight = 15, outcome = "Champ4cost2"   },
				{ weight = 15, outcome = "CompletedItem" },
				{ weight = 15, outcome = "Gold18"        },
				{ weight = 15, outcome = "Components3"   },
			} },
		},
	},

	{
		name  = "Prismatic",
		color = Color3.fromRGB(220, 130, 255),
		size  = 2.7,
		bands = {
			-- TFT Prismatic Stage 3+ is dominated by item-system rewards we
			-- don't have (Masterwork / Radiant / Spatula / etc). We
			-- consolidate to: big gold lump (24g), 2 completed items, or
			-- 3 components — same value spike feel.
			{ minStage = 3, contents = {
				{ weight = 35, outcome = "CompletedItem2" },
				{ weight = 30, outcome = "Gold18"         },
				{ weight = 25, outcome = "Components3"    },
				{ weight = 10, outcome = "Champ5cost1"    },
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
-- Stage 1 is gentle; stages ramp up. Inclusive integer range.

LootData.OrbCountByStage = {
	-- Stage 1 PvE rounds drop a single orb each (matches TFT 1-1/1-2/1-3).
	[1]     = { min = 1, max = 1 },
	-- X-7 creep rounds in later stages drop a small cluster.
	[2]     = { min = 2, max = 3 },
	[3]     = { min = 2, max = 3 },
	DEFAULT = { min = 2, max = 4 },
}

return LootData
