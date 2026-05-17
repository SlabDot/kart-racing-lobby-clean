--[[
	Items — TFT Set 17 item roster (hand-authored, not auto-imported).

	9 components × 9 components = 36 completed items + 2 spatula items.

	Stat fields (read by CombatStats.ApplyItemStats / makeCombatant):
	  hp, ad, asMult, armor, ward, critChance, critDmg, startMana,
	  manaPerHit, lifesteal, thorns, regen, magicAmp, shieldOnStart,
	  rampPerHit, executionerThreshold, executionerBonus, shred,
	  armorPen, dodgeChance, maxHpDmg, trueDmgPct, abilityCanCrit,
	  doubleCast, ccImmune, ccReduce, mana_on_dmg_taken,
	  mana_on_cast_ally, cast_shield_amount, healOnCast,
	  postCastAS, postCastASDuration, missingHpToAD

	recipe = { comp_id_1, comp_id_2 } — both orderings valid;
	Items.Recipe(a,b) looks up commutatively.

	Color convention for completed items: lerp between the two component
	colors at 0.5. Same-component items (BF+BF, etc.) just use the
	component color directly.
--]]

local Items = {}

Items.BenchSize  = 10
Items.MaxPerUnit = 3

-- Shorthand component colors (used for completed item color blending).
local CC = {
	bf      = Color3.fromRGB(220,  80,  80),
	chain   = Color3.fromRGB(180, 180, 200),
	belt    = Color3.fromRGB(230, 190,  90),
	nlr     = Color3.fromRGB(110, 170, 230),
	neg     = Color3.fromRGB(220, 110, 200),
	bow     = Color3.fromRGB(140, 220, 110),
	gloves  = Color3.fromRGB(250, 220, 130),
	spatula = Color3.fromRGB(160, 220, 160),
	tear    = Color3.fromRGB(180, 230, 240),
}
local function blend(a, b) return a:Lerp(b, 0.5) end

Items.Defs = {

	-- ── Components (9) ────────────────────────────────────────────────────────
	-- Armor / ward are TFT-flat (combined with champion base in CombatSim).
	bfsword = {
		id = "bfsword", name = "B.F. Sword", kind = "component",
		color = CC.bf, ad = 10,
	},
	chainvest = {
		id = "chainvest", name = "Chain Vest", kind = "component",
		color = CC.chain, armor = 20,
	},
	giantsbelt = {
		id = "giantsbelt", name = "Giant's Belt", kind = "component",
		color = CC.belt, hp = 150,
	},
	needlesslylargerod = {
		id = "needlesslylargerod", name = "Needlessly Large Rod", kind = "component",
		color = CC.nlr, magicAmp = 0.10,
	},
	negatroncloak = {
		id = "negatroncloak", name = "Negatron Cloak", kind = "component",
		color = CC.neg, ward = 20,
	},
	recurvebow = {
		id = "recurvebow", name = "Recurve Bow", kind = "component",
		color = CC.bow, asMult = 0.10,
	},
	sparringgloves = {
		id = "sparringgloves", name = "Sparring Gloves", kind = "component",
		color = CC.gloves, critChance = 0.10,
	},
	spatula = {
		id = "spatula", name = "Spatula", kind = "component",
		color = CC.spatula,
	},
	tearofthegoddess = {
		id = "tearofthegoddess", name = "Tear of the Goddess", kind = "component",
		color = CC.tear, startMana = 15,
	},

	-- ── Utility (non-equippable) ──────────────────────────────────────────────
	-- All utility items consume themselves on use. ItemService dispatches
	-- by id when an item with kind = "utility" is equipped on a unit.
	remover = {
		id = "remover", name = "Magnetic Remover", kind = "utility",
		color = Color3.fromRGB(200, 100, 200),
		description = "Drag onto a unit to return all of its items to your bench.",
	},
	reforger = {
		id = "reforger", name = "Reforger", kind = "utility",
		color = Color3.fromRGB(120, 200, 230),
		description = "Drag onto a unit to reroll all of its completed items into different completed items.",
	},
	lesser_duplicator = {
		id = "lesser_duplicator", name = "Lesser Champion Duplicator", kind = "utility",
		color = Color3.fromRGB(180, 230, 140),
		description = "Drag onto a unit to copy it (3-cost or less). The copy lands on your bench.",
	},

	-- ── Completed items (36 standard + 2 spatula) ─────────────────────────────

	-- BF Sword combinations
	deathblade = {
		id = "deathblade", name = "Deathblade", kind = "completed",
		color = CC.bf,
		ad = 55,
		recipe = { "bfsword", "bfsword" },
		description = "+55 Attack Damage.",
	},
	edge_of_night = {
		id = "edge_of_night", name = "Edge of Night", kind = "completed",
		color = blend(CC.bf, CC.chain),
		ad = 20, armor = 20, ccImmune = true,
		recipe = { "bfsword", "chainvest" },
		description = "+20 AD, +20 Armor. Wearer is CC Immune.",
	},
	infinity_edge = {
		id = "infinity_edge", name = "Infinity Edge", kind = "completed",
		color = blend(CC.bf, CC.gloves),
		ad = 25, critChance = 0.35, abilityCanCrit = true,
		recipe = { "bfsword", "sparringgloves" },
		description = "+25 AD, +35% Crit Chance. Abilities can Crit.",
	},
	hextech_gunblade = {
		id = "hextech_gunblade", name = "Hextech Gunblade", kind = "completed",
		color = blend(CC.bf, CC.nlr),
		ad = 20, magicAmp = 0.20, lifesteal = 0.15,
		recipe = { "bfsword", "needlesslylargerod" },
		description = "+20 AD, +20% AP, +15% Omnivamp.",
	},
	giant_slayer = {
		id = "giant_slayer", name = "Giant Slayer", kind = "completed",
		color = blend(CC.bf, CC.bow),
		ad = 15, asMult = 0.15, maxHpDmg = 0.05,
		recipe = { "bfsword", "recurvebow" },
		description = "+15 AD, +15% Attack Speed. Attacks and abilities deal bonus true damage equal to 5% of the target's max HP.",
	},
	sterak_s_gage = {
		id = "sterak_s_gage", name = "Sterak's Gage", kind = "completed",
		color = blend(CC.bf, CC.belt),
		hp = 300, ad = 20,
		recipe = { "bfsword", "giantsbelt" },
		description = "+20 AD, +300 HP. Below 60% HP, gain a Shield equal to 40% max HP (handled by sim).",
	},
	spear_of_shojin = {
		id = "spear_of_shojin", name = "Spear of Shojin", kind = "completed",
		color = blend(CC.bf, CC.tear),
		ad = 15, manaPerHit = 5,
		recipe = { "bfsword", "tearofthegoddess" },
		description = "+15 AD. Attacks grant +5 Mana.",
	},
	bloodthirster = {
		id = "bloodthirster", name = "Bloodthirster", kind = "completed",
		color = blend(CC.bf, CC.neg),
		ad = 15, ward = 20, lifesteal = 0.20,
		recipe = { "bfsword", "negatroncloak" },
		description = "+15 AD, +20 Magic Resist, +20% Omnivamp.",
	},

	-- Chain Vest combinations (BF already covered)
	bramble_vest = {
		id = "bramble_vest", name = "Bramble Vest", kind = "completed",
		color = CC.chain,
		armor = 50, thorns = 0.12,
		recipe = { "chainvest", "chainvest" },
		description = "+50 Armor. Reflects 12% of physical damage taken back to the attacker.",
	},
	steadfast_heart = {
		id = "steadfast_heart", name = "Steadfast Heart", kind = "completed",
		color = blend(CC.chain, CC.gloves),
		hp = 250, armor = 20, dodgeChance = 0.15,
		recipe = { "chainvest", "sparringgloves" },
		description = "+250 HP, +20 Armor, 15% chance to Dodge attacks.",
	},
	crownguard = {
		id = "crownguard", name = "Crownguard", kind = "completed",
		color = blend(CC.chain, CC.nlr),
		hp = 100, magicAmp = 0.20, armor = 20, shieldOnStart = 250,
		recipe = { "chainvest", "needlesslylargerod" },
		description = "+100 HP, +20% AP, +20 Armor. Grants a 250 HP shield at combat start.",
	},
	titan_s_resolve = {
		id = "titan_s_resolve", name = "Titan's Resolve", kind = "completed",
		color = blend(CC.chain, CC.bow),
		armor = 20, asMult = 0.10, rampPerHit = 2,
		recipe = { "chainvest", "recurvebow" },
		description = "+20 Armor, +10% Attack Speed. Gain +2 Attack Damage permanently each time you deal or take damage.",
	},
	sunfire_cape = {
		id = "sunfire_cape", name = "Sunfire Cape", kind = "completed",
		color = blend(CC.chain, CC.belt),
		hp = 150, armor = 30,
		recipe = { "chainvest", "giantsbelt" },
		description = "+150 HP, +30 Armor.",
	},
	protector_s_vow = {
		id = "protector_s_vow", name = "Protector's Vow", kind = "completed",
		color = blend(CC.chain, CC.tear),
		armor = 25, ward = 25, startMana = 20,
		recipe = { "chainvest", "tearofthegoddess" },
		description = "+25 Armor, +25 Magic Resist, +20 Starting Mana.",
	},
	gargoyle_stoneplate = {
		id = "gargoyle_stoneplate", name = "Gargoyle Stoneplate", kind = "completed",
		color = blend(CC.chain, CC.neg),
		hp = 100, armor = 25, ward = 25,
		recipe = { "chainvest", "negatroncloak" },
		description = "+100 HP, +25 Armor, +25 Magic Resist.",
	},

	-- Sparring Gloves combinations (BF, Chain covered)
	thief_s_gloves = {
		id = "thief_s_gloves", name = "Thief's Gloves", kind = "completed",
		color = CC.gloves,
		hp = 150, critChance = 0.20, lifesteal = 0.15,
		recipe = { "sparringgloves", "sparringgloves" },
		description = "+150 HP, +20% Crit Chance, +15% Omnivamp. (Random items per round once sim wires up.)",
	},
	jeweled_gauntlet = {
		id = "jeweled_gauntlet", name = "Jeweled Gauntlet", kind = "completed",
		color = blend(CC.gloves, CC.nlr),
		magicAmp = 0.35, critChance = 0.35, abilityCanCrit = true,
		recipe = { "sparringgloves", "needlesslylargerod" },
		description = "+35% AP, +35% Crit Chance. Abilities can Crit.",
	},
	last_whisper = {
		id = "last_whisper", name = "Last Whisper", kind = "completed",
		color = blend(CC.gloves, CC.bow),
		ad = 15, asMult = 0.20, armorPen = 0.30, critChance = 0.20,
		recipe = { "sparringgloves", "recurvebow" },
		description = "+15 AD, +20% Attack Speed, +20% Crit Chance. Attacks ignore 30% of the target's Armor.",
	},
	striker_s_flail = {
		id = "striker_s_flail", name = "Striker's Flail", kind = "completed",
		color = blend(CC.gloves, CC.belt),
		hp = 150, ad = 10, asMult = 0.10, critChance = 0.20, rampPerHit = 2,
		recipe = { "sparringgloves", "giantsbelt" },
		description = "+150 HP, +10 AD, +10% Attack Speed, +20% Crit Chance. Crits grant +5% Damage Amp.",
	},
	hand_of_justice = {
		id = "hand_of_justice", name = "Hand of Justice", kind = "completed",
		color = blend(CC.gloves, CC.tear),
		ad = 15, magicAmp = 0.15, lifesteal = 0.15, critChance = 0.20,
		recipe = { "sparringgloves", "tearofthegoddess" },
		description = "+15 AD, +15% AP, +20% Crit Chance, +15% Omnivamp.",
	},
	quicksilver = {
		id = "quicksilver", name = "Quicksilver", kind = "completed",
		color = blend(CC.gloves, CC.neg),
		ward = 20, asMult = 0.15, critChance = 0.20, ccImmune = true,
		recipe = { "sparringgloves", "negatroncloak" },
		description = "+20 Magic Resist, +15% Attack Speed, +20% Crit Chance. Wearer is CC Immune.",
	},

	-- Needlessly Large Rod combinations (BF, Chain, Gloves covered)
	rabadon_s_deathcap = {
		id = "rabadon_s_deathcap", name = "Rabadon's Deathcap", kind = "completed",
		color = CC.nlr,
		magicAmp = 0.55,
		recipe = { "needlesslylargerod", "needlesslylargerod" },
		description = "+55% Ability Power.",
	},
	guinsoo_s_rageblade = {
		id = "guinsoo_s_rageblade", name = "Guinsoo's Rageblade", kind = "completed",
		color = blend(CC.nlr, CC.bow),
		magicAmp = 0.10, asMult = 0.10, rampPerHit = 2,
		recipe = { "needlesslylargerod", "recurvebow" },
		description = "+10% AP, +10% Attack Speed. Gain +2 Attack Damage permanently on each hit (TFT: ramping AS).",
	},
	morellonomicon = {
		id = "morellonomicon", name = "Morellonomicon", kind = "completed",
		color = blend(CC.nlr, CC.belt),
		hp = 150, magicAmp = 0.20, shred = 25,
		recipe = { "needlesslylargerod", "giantsbelt" },
		description = "+150 HP, +20% AP. Abilities reduce the target's Magic Resist by 25 (flat).",
	},
	archangel_s_staff = {
		id = "archangel_s_staff", name = "Archangel's Staff", kind = "completed",
		color = blend(CC.nlr, CC.tear),
		magicAmp = 0.30, startMana = 20,
		recipe = { "needlesslylargerod", "tearofthegoddess" },
		description = "+30% AP, +20 Starting Mana. (TFT: stacks more AP every 5s of combat.)",
	},
	ionic_spark = {
		id = "ionic_spark", name = "Ionic Spark", kind = "completed",
		color = blend(CC.nlr, CC.neg),
		hp = 250, magicAmp = 0.15, ward = 35, shred = 30,
		recipe = { "needlesslylargerod", "negatroncloak" },
		description = "+250 HP, +15% AP, +35 Magic Resist. Reduces enemies' Magic Resist by 30 (flat).",
	},

	-- Recurve Bow combinations (BF, Chain, Gloves, NLR covered)
	red_buff = {
		id = "red_buff", name = "Red Buff", kind = "completed",
		color = CC.bow,
		asMult = 0.45, trueDmgPct = 0.06,
		recipe = { "recurvebow", "recurvebow" },
		description = "+45% Attack Speed. Attacks deal a small portion as true damage (Burn/Wound flavor).",
	},
	nashor_s_tooth = {
		id = "nashor_s_tooth", name = "Nashor's Tooth", kind = "completed",
		color = blend(CC.bow, CC.belt),
		hp = 150, magicAmp = 0.15, asMult = 0.10, manaPerHit = 5,
		recipe = { "recurvebow", "giantsbelt" },
		description = "+150 HP, +15% AP, +10% Attack Speed. Attacks grant +5 Mana.",
	},
	void_staff = {
		id = "void_staff", name = "Void Staff", kind = "completed",
		color = blend(CC.bow, CC.tear),
		magicAmp = 0.35, asMult = 0.15, shred = 30,
		recipe = { "recurvebow", "tearofthegoddess" },
		description = "+35% AP, +15% Attack Speed. Abilities reduce target's Magic Resist by 30 (flat).",
	},
	kraken_s_fury = {
		id = "kraken_s_fury", name = "Kraken's Fury", kind = "completed",
		color = blend(CC.bow, CC.neg),
		ad = 15, ward = 20, asMult = 0.10, rampPerHit = 3,
		recipe = { "recurvebow", "negatroncloak" },
		description = "+15 AD, +20 Magic Resist, +10% Attack Speed. Attacks grant stacking AD.",
	},

	-- Giant's Belt combinations (BF, Chain, Gloves, NLR, Bow covered)
	warmog_s_armor = {
		id = "warmog_s_armor", name = "Warmog's Armor", kind = "completed",
		color = CC.belt,
		hp = 500, regen = 0.02,
		recipe = { "giantsbelt", "giantsbelt" },
		description = "+500 HP. Regenerate 2% max HP per second.",
	},
	spirit_visage = {
		id = "spirit_visage", name = "Spirit Visage", kind = "completed",
		color = blend(CC.belt, CC.tear),
		hp = 300, regen = 0.02,
		recipe = { "giantsbelt", "tearofthegoddess" },
		description = "+300 HP. Regenerate 2% missing HP per second.",
	},
	evenshroud = {
		id = "evenshroud", name = "Evenshroud", kind = "completed",
		color = blend(CC.belt, CC.neg),
		hp = 250, ward = 20, shred = 30,
		recipe = { "giantsbelt", "negatroncloak" },
		description = "+250 HP, +20 Magic Resist. Reduces nearby enemies' Armor by 30 (flat).",
	},

	-- Tear of the Goddess combinations (BF, Chain, Gloves, NLR, Bow, Belt covered)
	blue_buff = {
		id = "blue_buff", name = "Blue Buff", kind = "completed",
		color = CC.tear,
		ad = 10, magicAmp = 0.10, startMana = 20, manaPerHit = 5,
		recipe = { "tearofthegoddess", "tearofthegoddess" },
		description = "+10 AD, +10% AP, +20 Starting Mana. Attacks grant +5 Mana.",
	},
	adaptive_helm = {
		id = "adaptive_helm", name = "Adaptive Helm", kind = "completed",
		color = blend(CC.tear, CC.neg),
		ward = 20, magicAmp = 0.10, mana_on_dmg_taken = 8,
		recipe = { "tearofthegoddess", "negatroncloak" },
		description = "+20 Magic Resist, +10% AP. Taking damage grants +8 Mana.",
	},

	-- Negatron Cloak combinations (BF, Chain, Gloves, NLR, Bow, Belt, Tear covered)
	dragon_s_claw = {
		id = "dragon_s_claw", name = "Dragon's Claw", kind = "completed",
		color = CC.neg,
		ward = 60, regen = 0.03,
		recipe = { "negatroncloak", "negatroncloak" },
		description = "+60 Magic Resist. Regenerate 3% max HP per second.",
	},

	-- ── Spatula items ─────────────────────────────────────────────────────────
	tactician_s_crown = {
		id = "tactician_s_crown", name = "Tactician's Crown", kind = "completed",
		color = CC.spatula,
		hp = 150, armor = 20,
		recipe = { "spatula", "spatula" },
		description = "+150 HP, +20 Armor. Grants +1 team size.",
	},
	tactician_s_cape = {
		id = "tactician_s_cape", name = "Tactician's Cape", kind = "completed",
		color = blend(CC.spatula, CC.belt),
		hp = 200, ward = 20,
		recipe = { "spatula", "giantsbelt" },
		description = "+200 HP, +20 Magic Resist. Equipped unit counts as two for one of your traits.",
	},
}

-- ── Radiant variants ──────────────────────────────────────────────────────────
-- For every completed item we auto-generate a `radiant_<id>` variant with
-- 1.5× numeric stats. Boolean flags (ccImmune, abilityCanCrit) are preserved
-- as-is. The name gets a "Radiant " prefix and the color is brightened.
-- This is the substitute for TFT's "Masterwork Upgrade" reward — a single
-- Prismatic Anvil drop or the Masterwork utility item produces one of these.

local NUMERIC_STAT_KEYS = {
	"hp", "ad", "asMult", "armor", "ward", "critChance", "critDmg",
	"startMana", "manaPerHit", "lifesteal", "thorns", "regen",
	"magicAmp", "shieldOnStart", "rampPerHit", "executionerThreshold",
	"executionerBonus", "shred", "armorPen", "dodgeChance", "maxHpDmg",
	"trueDmgPct", "ccReduce", "mana_on_dmg_taken", "mana_on_cast_ally",
	"cast_shield_amount", "healOnCast", "postCastAS", "postCastASDuration",
	"missingHpToAD",
}

local function brightenColor(c)
	if not c then return Color3.fromRGB(255, 230, 160) end
	return Color3.new(
		math.min(1, c.R + 0.25),
		math.min(1, c.G + 0.25),
		math.min(1, c.B + 0.15)
	)
end

do
	local toAdd = {}
	for id, def in pairs(Items.Defs) do
		if def.kind == "completed" then
			local rad = {
				id          = "radiant_" .. id,
				name        = "Radiant " .. (def.name or "Item"),
				kind        = "radiant",
				color       = brightenColor(def.color),
				baseItem    = id,
				description = "Radiant: 1.5× the base item's stats. " .. (def.description or ""),
			}
			for _, k in ipairs(NUMERIC_STAT_KEYS) do
				local v = def[k]
				if type(v) == "number" then rad[k] = v * 1.5 end
			end
			for _, k in ipairs({ "ccImmune", "abilityCanCrit", "doubleCast" }) do
				if def[k] then rad[k] = def[k] end
			end
			toAdd[rad.id] = rad
		end
	end
	for id, def in pairs(toAdd) do Items.Defs[id] = def end
end

-- ── Masterwork Upgrade utility ────────────────────────────────────────────────
Items.Defs.masterwork = {
	id = "masterwork", name = "Masterwork Upgrade", kind = "utility",
	color = Color3.fromRGB(255, 230, 160),
	description = "Drag onto a unit to upgrade one of its completed items to Radiant (1.5× stats).",
}

-- ── Recipe lookup ─────────────────────────────────────────────────────────────
local RECIPE_MAP = {}
do
	for id, def in pairs(Items.Defs) do
		if def.kind == "completed" and def.recipe then
			local a, b = def.recipe[1], def.recipe[2]
			if a and b and a ~= "?" and b ~= "?" then
				RECIPE_MAP[a .. "|" .. b] = id
				RECIPE_MAP[b .. "|" .. a] = id
			end
		end
	end
end

function Items.Get(id)        return Items.Defs[id] end
function Items.Recipe(a, b)
	if not a or not b then return nil end
	return RECIPE_MAP[a .. "|" .. b]
end

function Items.AllComponents()
	local out = {}
	for id, def in pairs(Items.Defs) do
		if def.kind == "component" then table.insert(out, id) end
	end
	table.sort(out)
	return out
end

function Items.AllCompleted()
	local out = {}
	for id, def in pairs(Items.Defs) do
		if def.kind == "completed" then table.insert(out, id) end
	end
	table.sort(out)
	return out
end

-- Sum stat fields across a list of item ids.
function Items.AggregateStats(itemIds)
	local out = {}
	if not itemIds then return out end
	for _, id in pairs(itemIds) do
		local def = Items.Defs[id]
		if def then
			for k, v in pairs(def) do
				if k ~= "id" and k ~= "name" and k ~= "kind" and k ~= "color"
					and k ~= "recipe" and k ~= "description" and k ~= "baseItem" then
					if type(v) == "boolean" then
						out[k] = out[k] or v
					elseif type(v) == "number" then
						out[k] = (out[k] or 0) + v
					end
				end
			end
		end
	end
	return out
end

-- All radiant items as a flat list (used by the radiant_item loot kind).
function Items.AllRadiant()
	local out = {}
	for id, def in pairs(Items.Defs) do
		if def.kind == "radiant" then table.insert(out, id) end
	end
	table.sort(out)
	return out
end

-- Return a human-readable tooltip string for an item.
local STAT_LABELS = {
	ad            = "Attack Damage",   asMult        = "Attack Speed",
	magicAmp      = "Ability Power",   hp            = "Health",
	armor         = "Armor",           ward          = "Magic Resist",
	critChance    = "Crit Chance",     critDmg       = "Crit Damage",
	startMana     = "Starting Mana",   manaPerHit    = "Mana/Hit",
	lifesteal     = "Omnivamp",        thorns        = "Thorns",
	regen         = "HP Regen",        shieldOnStart = "Shield",
	armorPen      = "Armor Pen",       shred         = "Armor Shred",
	maxHpDmg      = "Max HP Dmg",      trueDmgPct    = "True Dmg %",
	dodgeChance   = "Dodge",           rampPerHit    = "AD Ramp/Hit",
	mana_on_dmg_taken = "Mana on Hit Taken",
}
local PCT_STATS = {
	-- Stats stored as 0–1 fractions; rendered as percentages. Armor / ward /
	-- shred are TFT-flat integers and render as raw "+N Armor".
	asMult=1, critChance=1, critDmg=1, lifesteal=1,
	thorns=1, regen=1, armorPen=1, maxHpDmg=1, trueDmgPct=1,
	dodgeChance=1, magicAmp=1,
}

function Items.FormatStats(def)
	if not def then return "Drag onto a unit to\nreturn all its items." end
	if def.description then return def.description end
	local lines = {}
	for stat, label in pairs(STAT_LABELS) do
		local v = def[stat]
		if v and v ~= 0 then
			if PCT_STATS[stat] then
				table.insert(lines, string.format("+%d%% %s", math.round(v * 100), label))
			else
				table.insert(lines, string.format("+%d %s", math.round(v), label))
			end
		end
	end
	for _, flag in ipairs({ "ccImmune", "abilityCanCrit", "doubleCast" }) do
		if def[flag] then
			table.insert(lines, ({ ccImmune="CC Immune", abilityCanCrit="Abilities Can Crit", doubleCast="Double Cast" })[flag])
		end
	end
	return #lines > 0 and table.concat(lines, "\n") or def.name or "?"
end

return Items
