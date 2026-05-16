--[[
	Creep definitions for PvE rounds.

	Creeps share the same shape as Champions: combat stats + traits + ability.
	The combat sim treats them identically (see CombatSim.makeCombatant) — the
	only thing that differs is which table they're looked up in.

	Schema (mirrors Champions):
	  id, name, tier              -- tier is the difficulty bucket for waves
	  hp, ad, as, range, color
	  traits (optional)           -- creeps don't count toward player synergies,
	                                 but their own trait tags drive flavor +
	                                 future PvE-side bonuses
	  role = "melee" | "ranged"   -- drives placement (front vs back enemy row)
	  ability (optional)          -- same shape as Champions; nil = auto-only
	  hpScalePerStage (optional, default 0.15)  -- linear HP scaling per stage
	  adScalePerStage (optional, default 0.10)
--]]

local Creeps = {}

Creeps.List = {
	-- ── Tier 0: Stage 1 "Lesser" PvE — TFT canonical opening waves ────────
	-- Lesser creeps die in 2-4 hits to a 1-cost ★ frontline. Stage 1 deals
	-- no HP damage on loss; these waves exist to drop early loot.
	{
		id = "lesser_krug", name = "Lesser Krug", tier = 0, role = "melee",
		hp = 150, ad = 20, as = 0.55, range = 1,
		color = Color3.fromRGB(120, 130, 150),
		traits = { "Wild" },
		-- Tiny rock creeps. The 1-2 wave in TFT.
	},
	{
		id = "lesser_wolf", name = "Lesser Wolf", tier = 0, role = "melee",
		hp = 175, ad = 25, as = 0.60, range = 1,
		color = Color3.fromRGB(140, 110,  80),
		traits = { "Wild" },
		-- 1-3 wave: slightly tankier than krugs, still pack-fodder.
	},
	{
		id = "lesser_raptor", name = "Lesser Raptor", tier = 0, role = "ranged",
		hp = 130, ad = 30, as = 0.75, range = 2,
		color = Color3.fromRGB(150, 180, 110),
		traits = { "Wild" },
		-- 1-4 wave: fast ranged scouts. Glass cannons — die in 1-2 hits.
	},

	-- ── Tier 1: Late Stage 1 / early Stage 2 PvE ──────────────────────────
	{
		id = "wolf", name = "Wolf", tier = 1, role = "melee",
		hp = 250, ad = 30, as = 0.60, range = 1,
		color = Color3.fromRGB(140, 110,  80),
		traits = { "Wild" },
		-- No ability — wolves are auto-only fodder. They die in 2 hits to
		-- any front-row 1-cost.
	},
	{
		id = "boar", name = "Boar", tier = 1, role = "melee",
		hp = 350, ad = 35, as = 0.70, range = 1,
		color = Color3.fromRGB(160, 130, 100),
		traits = { "Wild" },
		ability = {
			name = "Charge",
			description = "Buffs own attack speed briefly.",
			manaCost = 60, targeting = "self",
			effects = {
				{ type = "buff", stat = "as", multiplier = 1.4, duration = 4 },
			},
		},
	},

	-- ── Tier 2: Stage 2 PvE / X-7 creep rounds ─────────────────────────────
	{
		id = "bear", name = "Bear", tier = 2, role = "melee",
		hp = 550, ad = 50, as = 0.65, range = 1,
		color = Color3.fromRGB(120,  80,  60),
		traits = { "Wild", "Vanguard" },
		ability = {
			name = "Maul",
			description = "Heavy single-target swipe.",
			manaCost = 70, targeting = "current_target",
			effects = {
				{ type = "damage", amount = 250 },
			},
		},
	},
	{
		id = "raptor", name = "Raptor", tier = 2, role = "ranged",
		hp = 400, ad = 55, as = 0.80, range = 2,
		color = Color3.fromRGB(120, 150,  90),
		traits = { "Wild", "Ranger" },
		ability = {
			name = "Pounce",
			description = "Leaps onto the lowest-HP enemy.",
			manaCost = 80, targeting = "lowest_hp_enemy",
			effects = {
				{ type = "dash" },
				{ type = "damage", amount = 300 },
			},
		},
	},
	{
		id = "krug", name = "Krug", tier = 2, role = "melee",
		hp = 700, ad = 45, as = 0.55, range = 1,
		color = Color3.fromRGB(110, 110, 130),
		traits = { "Vanguard" },
		ability = {
			name = "Stoneskin",
			description = "Shields self against incoming damage.",
			manaCost = 80, targeting = "self",
			effects = {
				{ type = "shield", amount = 350, duration = 5 },
			},
		},
	},

	-- ── Tier 3: Stage 3-4 PvE ──────────────────────────────────────────────
	{
		id = "ogre", name = "Ogre", tier = 3, role = "melee",
		hp = 850, ad = 75, as = 0.50, range = 1,
		color = Color3.fromRGB( 90, 120,  90),
		traits = { "Wild", "Vanguard" },
		ability = {
			name = "Earthbreaker",
			description = "AOE slam around the ogre; stuns enemies hit.",
			manaCost = 90, targeting = "self",
			effects = {
				{ type = "aoe_damage", center = "self", radius = 1, amount = 400 },
				{ type = "aoe_stun", center = "self", radius = 1, duration = 1.0 },
			},
		},
	},
	{
		id = "harpy", name = "Harpy", tier = 3, role = "ranged",
		hp = 600, ad = 70, as = 0.90, range = 3,
		color = Color3.fromRGB(180, 150, 220),
		traits = { "Ranger" },
		ability = {
			name = "Screech",
			description = "Chain damage to nearby enemies.",
			manaCost = 70, targeting = "current_target",
			effects = {
				{ type = "chain_damage", initial = 280, jumps = 2, falloff = 0.7 },
			},
		},
	},
	{
		id = "wight", name = "Wight", tier = 3, role = "ranged",
		hp = 650, ad = 50, as = 0.75, range = 3,
		color = Color3.fromRGB(160, 120, 200),
		traits = { "Mage" },
		ability = {
			name = "Curse",
			description = "Burns the target over time.",
			manaCost = 70, targeting = "current_target",
			effects = {
				{ type = "dot", totalAmount = 350, duration = 4 },
			},
		},
	},

	-- ── Tier 4: Stage 5+ / boss rounds ────────────────────────────────────
	{
		id = "boss", name = "Boss", tier = 4, role = "melee",
		hp = 1500, ad = 110, as = 0.60, range = 1,
		color = Color3.fromRGB(200,  60,  60),
		traits = { "Vanguard", "Wild" },
		hpScalePerStage = 0.25,
		adScalePerStage = 0.15,
		ability = {
			name = "Annihilate",
			description = "Massive AOE around the boss; stuns longer.",
			manaCost = 100, targeting = "self",
			effects = {
				{ type = "aoe_damage", center = "self", radius = 2, amount = 700 },
				{ type = "aoe_stun", center = "self", radius = 2, duration = 1.5 },
			},
		},
	},
	{
		id = "drake", name = "Drake", tier = 4, role = "ranged",
		hp = 1200, ad = 90, as = 0.70, range = 3,
		color = Color3.fromRGB(220, 140,  60),
		traits = { "Mage", "Wild" },
		hpScalePerStage = 0.20,
		adScalePerStage = 0.12,
		ability = {
			name = "Firebreath",
			description = "Cone of fire centered on the target.",
			manaCost = 90, targeting = "current_target",
			effects = {
				{ type = "aoe_damage", center = "target", radius = 2, amount = 550, color = "fire" },
			},
		},
	},
}

Creeps.ById = {}
for _, c in ipairs(Creeps.List) do Creeps.ById[c.id] = c end

function Creeps.Get(id) return Creeps.ById[id] end

-- Combat stats scale linearly with stage so a Stage-5 X-7 wolf isn't a
-- pushover. Champions scale via the star tier; creeps scale via stage.
function Creeps.CombatStats(id, stage)
	local def = Creeps.Get(id)
	if not def then return nil end
	local s = math.max(1, stage or 1) - 1
	local hpMul = 1 + (def.hpScalePerStage or 0.15) * s
	local adMul = 1 + (def.adScalePerStage or 0.10) * s
	return {
		hp    = math.floor(def.hp * hpMul),
		ad    = math.floor(def.ad * adMul),
		as    = def.as,
		range = def.range,
	}
end

-- Default wave for a stage. RoundFormat usually declares enemies explicitly
-- per round; this is the fallback for ad-hoc PvE or generated stages.
function Creeps.ArmyForStage(stage)
	if stage <= 1 then return { "wolf", "wolf", "wolf" } end
	if stage == 2 then return { "boar", "boar", "boar", "boar" } end
	if stage == 3 then return { "krug", "krug", "raptor", "raptor" } end
	if stage == 4 then return { "ogre", "harpy", "harpy", "wight" } end
	if stage == 5 then return { "ogre", "ogre", "drake" } end
	return { "boss", "drake", "drake" }
end

return Creeps
