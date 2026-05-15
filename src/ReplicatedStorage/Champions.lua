--[[
	Champion definitions.

	Each champion is a single declarative entry — to add a new troop, drop a
	row in Champions.List with the same shape and it's automatically in the
	shop pool + combat sim. No engine code changes required.

	Schema:
	  id, name, cost
	  hp, ad, as, range       -- base combat stats at 1-star (see CombatStats)
	  color                   -- placeholder body color until real models exist
	  traits                  -- list of trait tags (read by Traits later)
	  ability                 -- declarative spell, see below
	    .name, .description
	    .manaCost              max mana; gained from attacks + damage
	    .targeting             "self" | "current_target" | "nearest_enemy"
	                           | "lowest_hp_enemy" | "highest_hp_enemy"
	                           | "lowest_hp_ally"
	    .effects               list of { type, ...params } applied in order
	                           each effect may override `targeting`.

	Effect types (see CombatSim for impl):
	  damage, aoe_damage, chain_damage, execute, dash,
	  heal, buff, shield, stun, aoe_stun, dot

	Per-star scaling: any numeric param can be a 3-element table indexed by
	star: { v1, v2, v3 }. Otherwise the value is used directly.

	Optional win/lose anims (post-combat):
	  winAnim, loseAnim   -- string key into UnitAnim.WinAnims / .LoseAnims.
	                         Omit for the default (a small jump + spin on win,
	                         a slumped tilt on loss). Register new named anims
	                         in UnitAnim to make them selectable here.
--]]

local Champions = {}

Champions.List = {
	-------------------------------------------------------------------------
	-- Cost 1
	-------------------------------------------------------------------------
	{
		id = "footman", name = "Footman", cost = 1,
		hp = 500, ad = 45, as = 0.70, range = 1,
		color = Color3.fromRGB(180, 180, 180),
		traits = { "Vanguard", "Order" },
		ability = {
			name = "Rally",
			description = "Buffs own attack damage briefly.",
			manaCost = 80, targeting = "self",
			effects = {
				{ type = "buff", stat = "ad", multiplier = { 1.3, 1.5, 1.8 }, duration = 4 },
			},
		},
	},
	{
		id = "scout", name = "Scout", cost = 1,
		hp = 400, ad = 40, as = 0.85, range = 3,
		color = Color3.fromRGB(140, 200, 140),
		traits = { "Ranger", "Wild" },
		ability = {
			name = "Quickshot",
			description = "Heavy single-target shot at the current target.",
			manaCost = 70, targeting = "current_target",
			effects = {
				{ type = "damage", amount = { 200, 350, 500 } },
			},
		},
	},
	{
		id = "apprentice", name = "Apprentice", cost = 1,
		hp = 450, ad = 30, as = 0.70, range = 3,
		color = Color3.fromRGB(120, 160, 220),
		traits = { "Mage", "Order" },
		ability = {
			name = "Spark",
			description = "Hurls an arcane bolt.",
			manaCost = 70, targeting = "current_target",
			effects = {
				{ type = "damage", amount = { 150, 250, 400 }, color = "spell" },
			},
		},
	},
	{
		id = "cleric", name = "Cleric", cost = 1,
		hp = 500, ad = 30, as = 0.70, range = 2,
		color = Color3.fromRGB(220, 220, 180),
		traits = { "Mage", "Order" },
		ability = {
			name = "Mend",
			description = "Heals the lowest-health ally.",
			manaCost = 70, targeting = "lowest_hp_ally",
			effects = {
				{ type = "heal", amount = { 250, 400, 600 } },
			},
		},
	},

	-------------------------------------------------------------------------
	-- Cost 2
	-------------------------------------------------------------------------
	{
		id = "knight", name = "Knight", cost = 2,
		hp = 750, ad = 55, as = 0.65, range = 1,
		color = Color3.fromRGB(220, 220, 240),
		traits = { "Vanguard", "Noble" },
		ability = {
			name = "Bulwark",
			description = "Shields self against incoming damage.",
			manaCost = 70, targeting = "self",
			effects = {
				{ type = "shield", amount = { 300, 450, 650 }, duration = 6 },
			},
		},
	},
	{
		id = "archer", name = "Archer", cost = 2,
		hp = 550, ad = 60, as = 0.85, range = 3,
		color = Color3.fromRGB(110, 190, 110),
		traits = { "Ranger", "Noble" },
		ability = {
			name = "Pierce",
			description = "Heavy single-target shot.",
			manaCost = 80, targeting = "current_target",
			effects = {
				{ type = "damage", amount = { 250, 400, 600 } },
			},
		},
	},
	{
		id = "pyromancer", name = "Pyromancer", cost = 2,
		hp = 600, ad = 50, as = 0.75, range = 3,
		color = Color3.fromRGB(240, 120, 60),
		traits = { "Mage", "Wild" },
		ability = {
			name = "Fireblast",
			description = "AOE burst centered on the target.",
			manaCost = 70, targeting = "current_target",
			effects = {
				{ type = "aoe_damage", center = "target", radius = 1, amount = { 150, 250, 400 }, color = "fire" },
			},
		},
	},
	{
		id = "berserker", name = "Berserker", cost = 2,
		hp = 700, ad = 50, as = 0.70, range = 1,
		color = Color3.fromRGB(180, 90, 90),
		traits = { "Vanguard", "Wild" },
		ability = {
			name = "Frenzy",
			description = "Buffs own attack speed.",
			manaCost = 80, targeting = "self",
			effects = {
				{ type = "buff", stat = "as", multiplier = { 1.3, 1.5, 1.8 }, duration = 5 },
			},
		},
	},

	-------------------------------------------------------------------------
	-- Cost 3
	-------------------------------------------------------------------------
	{
		id = "paladin", name = "Paladin", cost = 3,
		hp = 950, ad = 65, as = 0.70, range = 1,
		color = Color3.fromRGB(255, 220, 120),
		traits = { "Vanguard", "Noble", "Order" },
		ability = {
			name = "Aegis",
			description = "Shields self and heals the lowest-health ally.",
			manaCost = 80, targeting = "self",
			effects = {
				{ type = "shield", amount = { 250, 400, 600 }, duration = 6 },
				{ type = "heal", targeting = "lowest_hp_ally", amount = { 150, 250, 400 } },
			},
		},
	},
	{
		id = "hunter", name = "Hunter", cost = 3,
		hp = 700, ad = 80, as = 0.90, range = 3,
		color = Color3.fromRGB(80, 170, 80),
		traits = { "Ranger", "Wild" },
		ability = {
			name = "Volley",
			description = "Damages the target and the two nearest enemies.",
			manaCost = 80, targeting = "current_target",
			effects = {
				{ type = "chain_damage", initial = { 200, 350, 500 }, jumps = 2, falloff = 1.0 },
			},
		},
	},
	{
		id = "warlock", name = "Warlock", cost = 3,
		hp = 750, ad = 60, as = 0.80, range = 3,
		color = Color3.fromRGB(170, 80, 200),
		traits = { "Mage", "Wild" },
		ability = {
			name = "Hex",
			description = "Burns the target over time.",
			manaCost = 70, targeting = "current_target",
			effects = {
				{ type = "dot", totalAmount = { 250, 400, 600 }, duration = 4 },
			},
		},
	},
	{
		id = "shaman", name = "Shaman", cost = 3,
		hp = 700, ad = 50, as = 0.75, range = 3,
		color = Color3.fromRGB(90, 200, 230),
		traits = { "Mage", "Noble" },
		ability = {
			name = "Chain Lightning",
			description = "Hits the target and chains to two more nearby enemies.",
			manaCost = 80, targeting = "current_target",
			effects = {
				{ type = "chain_damage", initial = { 150, 250, 400 }, jumps = 2, falloff = 0.7, color = "chain" },
			},
		},
	},

	-------------------------------------------------------------------------
	-- Cost 4
	-------------------------------------------------------------------------
	{
		id = "champion", name = "Champion", cost = 4,
		hp = 1100, ad = 80, as = 0.80, range = 1,
		color = Color3.fromRGB(250, 200, 80),
		traits = { "Vanguard", "Noble" },
		ability = {
			name = "Leap",
			description = "Dashes to the highest-HP enemy, dealing AOE damage and stunning.",
			manaCost = 100, targeting = "highest_hp_enemy",
			effects = {
				{ type = "dash" },
				{ type = "aoe_damage", center = "target", radius = 1, amount = { 300, 500, 700 } },
				{ type = "aoe_stun", center = "target", radius = 1, duration = 1.5 },
			},
		},
	},
	{
		id = "sniper", name = "Sniper", cost = 4,
		hp = 850, ad = 95, as = 0.85, range = 4,
		color = Color3.fromRGB(60, 150, 60),
		traits = { "Ranger", "Order" },
		ability = {
			name = "Headshot",
			description = "Heavy shot; executes targets below 25% HP.",
			manaCost = 80, targeting = "current_target",
			effects = {
				{ type = "execute", amount = { 500, 800, 1200 }, threshold = 0.25 },
			},
		},
	},
	{
		id = "assassin", name = "Assassin", cost = 4,
		hp = 800, ad = 90, as = 0.90, range = 1,
		color = Color3.fromRGB(100, 60, 130),
		traits = { "Ranger", "Order" },
		ability = {
			name = "Cutthroat",
			description = "Dashes onto the lowest-HP enemy and strikes.",
			manaCost = 70, targeting = "lowest_hp_enemy",
			effects = {
				{ type = "dash" },
				{ type = "damage", amount = { 500, 800, 1200 } },
			},
		},
	},

	-------------------------------------------------------------------------
	-- Cost 5
	-------------------------------------------------------------------------
	{
		id = "archmage", name = "Archmage", cost = 5,
		hp = 1300, ad = 90, as = 0.95, range = 3,
		color = Color3.fromRGB(220, 90, 240),
		traits = { "Mage", "Order", "Noble" },
		ability = {
			name = "Meteor",
			description = "Massive AOE around the target.",
			manaCost = 100, targeting = "current_target",
			effects = {
				{ type = "aoe_damage", center = "target", radius = 2, amount = { 700, 1100, 1500 }, color = "fire" },
			},
		},
	},
	{
		id = "warlord", name = "Warlord", cost = 5,
		hp = 1400, ad = 100, as = 0.75, range = 1,
		color = Color3.fromRGB(180, 130, 80),
		traits = { "Vanguard", "Wild", "Noble" },
		ability = {
			name = "Earthshatter",
			description = "AOE damage around self; stuns enemies hit.",
			manaCost = 80, targeting = "self",
			effects = {
				{ type = "aoe_damage", center = "self", radius = 2, amount = { 500, 800, 1200 } },
				{ type = "aoe_stun", center = "self", radius = 2, duration = 2 },
			},
		},
	},
}

Champions.ById = {}
Champions.ByCost = { {}, {}, {}, {}, {} }
for _, c in ipairs(Champions.List) do
	Champions.ById[c.id] = c
	table.insert(Champions.ByCost[c.cost], c)
end

function Champions.Get(id)
	return Champions.ById[id]
end

local STAR_MULT = { [1] = 1.0, [2] = 1.8, [3] = 3.24 }

-- Stats for a champion of `id` at the given star tier. Attack speed and range
-- do not scale with star — only hp + ad do.
function Champions.CombatStats(id, star)
	local def = Champions.Get(id)
	if not def then return nil end
	local m = STAR_MULT[star or 1] or 1.0
	return {
		hp    = math.floor(def.hp * m),
		ad    = math.floor(def.ad * m),
		as    = def.as,
		range = def.range,
	}
end

return Champions
