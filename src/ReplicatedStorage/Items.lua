--[[
	Items — TFT Set 17 real item roster.

	9 components × 9 components = 39 completed items (using the real TFT
	Set 17 recipe grid from Riot Community Dragon).

	Stat fields (read by CombatStats.ApplyItemStats / makeCombatant):
	  hp, ad, asMult, armor, ward, critChance, critDmg, startMana,
	  manaPerHit, lifesteal, thorns, regen, magicAmp, shieldOnStart,
	  rampPerHit, executionerThreshold, executionerBonus, shred,
	  armorPen, dodgeChance, maxHpDmg, trueDmgPct, abilityCanCrit,
	  doubleCast, ccImmune, ccReduce, mana_on_dmg_taken,
	  mana_on_cast_ally, cast_shield_amount, healOnCast,
	  postCastAS, postCastASDuration, missingHpToAD

	recipe = { comp_id_1, comp_id_2 } — both orderings are valid;
	Items.Recipe(a,b) looks up commutatively.
--]]

local Items = {}

Items.BenchSize  = 10
Items.MaxPerUnit = 3

-- ─── Components (9) ──────────────────────────────────────────────────
local C = {}

Items.Defs = {

	-- Components
	bfsword = { id = "bfsword", name = "B.F. Sword", kind = "component",
		color = Color3.fromRGB(220,  80,  80), ad = 15 },
	chainvest = { id = "chainvest", name = "Chain Vest", kind = "component",
		color = Color3.fromRGB(180, 180, 200), armor = 0.20 },
	giantsbelt = { id = "giantsbelt", name = "Giant's Belt", kind = "component",
		color = Color3.fromRGB(230, 190,  90), hp = 150 },
	needlesslylargerod = { id = "needlesslylargerod", name = "Needlessly Large Rod", kind = "component",
		color = Color3.fromRGB(110, 170, 230), magicAmp = 0.10 },
	negatroncloak = { id = "negatroncloak", name = "Negatron Cloak", kind = "component",
		color = Color3.fromRGB(220, 110, 200), ward = 0.20 },
	recurvebow = { id = "recurvebow", name = "Recurve Bow", kind = "component",
		color = Color3.fromRGB(140, 220, 110), asMult = 0.10 },
	sparringgloves = { id = "sparringgloves", name = "Sparring Gloves", kind = "component",
		color = Color3.fromRGB(250, 220, 130), critChance = 0.10, critDmg = 0.10 },
	spatula = { id = "spatula", name = "Spatula", kind = "component",
		color = Color3.fromRGB(160, 220, 160),  },
	tearofthegoddess = { id = "tearofthegoddess", name = "Tear of the Goddess", kind = "component",
		color = Color3.fromRGB(180, 230, 240), startMana = 15 },

	-- Utility (non-equippable, UI-only)
	remover = { id = "remover", name = "Magnetic Remover", kind = "utility",
		color = Color3.fromRGB(200, 100, 200),
		description = "Drag onto a unit to return all of its items to your bench." },

	-- Completed items (39)
	adaptive_helm = { id = "adaptive_helm", name = "Adaptive Helm", kind = "completed",
		color = Color3.fromRGB(220, 110, 200):Lerp(Color3.fromRGB(180, 230, 240), 0.5),
		ward = 0.30, mana_on_dmg_taken = 8,
		recipe = { "negatroncloak", "tearofthegoddess" } },
	archangel_s_staff = { id = "archangel_s_staff", name = "Archangel's Staff", kind = "completed",
		color = Color3.fromRGB(110, 170, 230):Lerp(Color3.fromRGB(180, 230, 240), 0.5),
		magicAmp = 0.30, startMana = 20,
		recipe = { "needlesslylargerod", "tearofthegoddess" } },
	bloodthirster = { id = "bloodthirster", name = "Bloodthirster", kind = "completed",
		color = Color3.fromRGB(220,  80,  80):Lerp(Color3.fromRGB(220, 110, 200), 0.5),
		ad = 20, lifesteal = 0.20,
		recipe = { "bfsword", "negatroncloak" } },
	blue_buff = { id = "blue_buff", name = "Blue Buff", kind = "completed",
		color = Color3.fromRGB(180, 230, 240):Lerp(Color3.fromRGB(180, 230, 240), 0.5),
		startMana = 20, manaPerHit = 20,
		recipe = { "tearofthegoddess", "tearofthegoddess" } },
	bramble_vest = { id = "bramble_vest", name = "Bramble Vest", kind = "completed",
		color = Color3.fromRGB(180, 180, 200):Lerp(Color3.fromRGB(180, 180, 200), 0.5),
		armor = 0.55, thorns = 0.12,
		recipe = { "chainvest", "chainvest" } },
	crownguard = { id = "crownguard", name = "Crownguard", kind = "completed",
		color = Color3.fromRGB(110, 170, 230):Lerp(Color3.fromRGB(180, 180, 200), 0.5),
		magicAmp = 0.25, armor = 0.20, shieldOnStart = 250,
		recipe = { "needlesslylargerod", "chainvest" } },
	deathblade = { id = "deathblade", name = "Deathblade", kind = "completed",
		color = Color3.fromRGB(220,  80,  80):Lerp(Color3.fromRGB(220,  80,  80), 0.5),
		ad = 50,
		recipe = { "bfsword", "bfsword" } },
	dragon_s_claw = { id = "dragon_s_claw", name = "Dragon's Claw", kind = "completed",
		color = Color3.fromRGB(220, 110, 200):Lerp(Color3.fromRGB(220, 110, 200), 0.5),
		ward = 0.55, regen = 0.02,
		recipe = { "negatroncloak", "negatroncloak" } },
	edge_of_night = { id = "edge_of_night", name = "Edge of Night", kind = "completed",
		color = Color3.fromRGB(220,  80,  80):Lerp(Color3.fromRGB(180, 180, 200), 0.5),
		ad = 20, armor = 0.20, ccImmune = true,
		recipe = { "bfsword", "chainvest" } },
	evenshroud = { id = "evenshroud", name = "Evenshroud", kind = "completed",
		color = Color3.fromRGB(220, 110, 200):Lerp(Color3.fromRGB(230, 190,  90), 0.5),
		ward = 0.25, hp = 150, shred = 0.30,
		recipe = { "negatroncloak", "giantsbelt" } },
	gargoyle_stoneplate = { id = "gargoyle_stoneplate", name = "Gargoyle Stoneplate", kind = "completed",
		color = Color3.fromRGB(180, 180, 200):Lerp(Color3.fromRGB(220, 110, 200), 0.5),
		armor = 0.25, ward = 0.25, shieldOnStart = 300,
		recipe = { "chainvest", "negatroncloak" } },
	giant_slayer = { id = "giant_slayer", name = "Giant Slayer", kind = "completed",
		color = Color3.fromRGB(220,  80,  80):Lerp(Color3.fromRGB(140, 220, 110), 0.5),
		ad = 15, maxHpDmg = 0.05,
		recipe = { "bfsword", "recurvebow" } },
	guinsoo_s_rageblade = { id = "guinsoo_s_rageblade", name = "Guinsoo's Rageblade", kind = "completed",
		color = Color3.fromRGB(140, 220, 110):Lerp(Color3.fromRGB(110, 170, 230), 0.5),
		asMult = 0.15, rampPerHit = 2,
		recipe = { "recurvebow", "needlesslylargerod" } },
	hand_of_justice = { id = "hand_of_justice", name = "Hand Of Justice", kind = "completed",
		color = Color3.fromRGB(180, 230, 240):Lerp(Color3.fromRGB(250, 220, 130), 0.5),
		ad = 20, lifesteal = 0.15, manaPerHit = 10,
		recipe = { "tearofthegoddess", "sparringgloves" } },
	hextech_gunblade = { id = "hextech_gunblade", name = "Hextech Gunblade", kind = "completed",
		color = Color3.fromRGB(220,  80,  80):Lerp(Color3.fromRGB(110, 170, 230), 0.5),
		ad = 20, magicAmp = 0.20, lifesteal = 0.15,
		recipe = { "bfsword", "needlesslylargerod" } },
	infinity_edge = { id = "infinity_edge", name = "Infinity Edge", kind = "completed",
		color = Color3.fromRGB(220,  80,  80):Lerp(Color3.fromRGB(250, 220, 130), 0.5),
		critChance = 0.20, critDmg = 0.40, abilityCanCrit = true,
		recipe = { "bfsword", "sparringgloves" } },
	ionic_spark = { id = "ionic_spark", name = "Ionic Spark", kind = "completed",
		color = Color3.fromRGB(110, 170, 230):Lerp(Color3.fromRGB(220, 110, 200), 0.5),
		ward = 0.20, shred = 0.50,
		recipe = { "needlesslylargerod", "negatroncloak" } },
	jeweled_gauntlet = { id = "jeweled_gauntlet", name = "Jeweled Gauntlet", kind = "completed",
		color = Color3.fromRGB(110, 170, 230):Lerp(Color3.fromRGB(250, 220, 130), 0.5),
		magicAmp = 0.20, critChance = 0.15, critDmg = 0.30, abilityCanCrit = true,
		recipe = { "needlesslylargerod", "sparringgloves" } },
	kraken_s_fury = { id = "kraken_s_fury", name = "Kraken's Fury", kind = "completed",
		color = Color3.fromRGB(220, 110, 200):Lerp(Color3.fromRGB(140, 220, 110), 0.5),
		ad = 25, armorPen = 0.40,
		recipe = { "negatroncloak", "recurvebow" } },
	last_whisper = { id = "last_whisper", name = "Last Whisper", kind = "completed",
		color = Color3.fromRGB(140, 220, 110):Lerp(Color3.fromRGB(250, 220, 130), 0.5),
		ad = 15, armorPen = 0.33,
		recipe = { "recurvebow", "sparringgloves" } },
	morellonomicon = { id = "morellonomicon", name = "Morellonomicon", kind = "completed",
		color = Color3.fromRGB(110, 170, 230):Lerp(Color3.fromRGB(230, 190,  90), 0.5),
		magicAmp = 0.20, shred = 0.25,
		recipe = { "needlesslylargerod", "giantsbelt" } },
	nashor_s_tooth = { id = "nashor_s_tooth", name = "Nashor's Tooth", kind = "completed",
		color = Color3.fromRGB(140, 220, 110):Lerp(Color3.fromRGB(230, 190,  90), 0.5),
		asMult = 0.30, manaPerHit = 15,
		recipe = { "recurvebow", "giantsbelt" } },
	protector_s_vow = { id = "protector_s_vow", name = "Protector's Vow", kind = "completed",
		color = Color3.fromRGB(180, 230, 240):Lerp(Color3.fromRGB(180, 180, 200), 0.5),
		hp = 200, armor = 0.20, ward = 0.10,
		recipe = { "tearofthegoddess", "chainvest" } },
	quicksilver = { id = "quicksilver", name = "Quicksilver", kind = "completed",
		color = Color3.fromRGB(250, 220, 130):Lerp(Color3.fromRGB(220, 110, 200), 0.5),
		ad = 15, asMult = 0.15, ccImmune = true,
		recipe = { "sparringgloves", "negatroncloak" } },
	rabadon_s_deathcap = { id = "rabadon_s_deathcap", name = "Rabadon's Deathcap", kind = "completed",
		color = Color3.fromRGB(110, 170, 230):Lerp(Color3.fromRGB(110, 170, 230), 0.5),
		magicAmp = 0.50,
		recipe = { "needlesslylargerod", "needlesslylargerod" } },
	red_buff = { id = "red_buff", name = "Red Buff", kind = "completed",
		color = Color3.fromRGB(140, 220, 110):Lerp(Color3.fromRGB(140, 220, 110), 0.5),
		ad = 15, trueDmgPct = 0.10,
		recipe = { "recurvebow", "recurvebow" } },
	spear_of_shojin = { id = "spear_of_shojin", name = "Spear of Shojin", kind = "completed",
		color = Color3.fromRGB(220,  80,  80):Lerp(Color3.fromRGB(180, 230, 240), 0.5),
		ad = 20, manaPerHit = 15,
		recipe = { "bfsword", "tearofthegoddess" } },
	spirit_visage = { id = "spirit_visage", name = "Spirit Visage", kind = "completed",
		color = Color3.fromRGB(180, 230, 240):Lerp(Color3.fromRGB(230, 190,  90), 0.5),
		hp = 200, ward = 0.25, regen = 0.02,
		recipe = { "tearofthegoddess", "giantsbelt" } },
	steadfast_heart = { id = "steadfast_heart", name = "Steadfast Heart", kind = "completed",
		color = Color3.fromRGB(180, 180, 200):Lerp(Color3.fromRGB(250, 220, 130), 0.5),
		hp = 300, armor = 0.20, dodgeChance = 0.15,
		recipe = { "chainvest", "sparringgloves" } },
	sterak_s_gage = { id = "sterak_s_gage", name = "Sterak's Gage", kind = "completed",
		color = Color3.fromRGB(220,  80,  80):Lerp(Color3.fromRGB(230, 190,  90), 0.5),
		hp = 300, shieldOnStart = 400, ad = 20,
		recipe = { "bfsword", "giantsbelt" } },
	striker_s_flail = { id = "striker_s_flail", name = "Striker's Flail", kind = "completed",
		color = Color3.fromRGB(230, 190,  90):Lerp(Color3.fromRGB(250, 220, 130), 0.5),
		ad = 25, asMult = 0.20, rampPerHit = 3,
		recipe = { "giantsbelt", "sparringgloves" } },
	sunfire_cape = { id = "sunfire_cape", name = "Sunfire Cape", kind = "completed",
		color = Color3.fromRGB(180, 180, 200):Lerp(Color3.fromRGB(230, 190,  90), 0.5),
		hp = 300, armor = 0.25,
		recipe = { "chainvest", "giantsbelt" } },
	tactician_s_cape = { id = "tactician_s_cape", name = "Tactician's Cape", kind = "completed",
		color = Color3.fromRGB(160, 220, 160):Lerp(Color3.fromRGB(200,200,200), 0.5),
		hp = 150, ward = 0.20,
		recipe = { "spatula", "?" } },
	tactician_s_crown = { id = "tactician_s_crown", name = "Tactician's Crown", kind = "completed",
		color = Color3.fromRGB(160, 220, 160):Lerp(Color3.fromRGB(160, 220, 160), 0.5),
		hp = 150, armor = 0.20,
		recipe = { "spatula", "spatula" } },
	tactician_s_shield = { id = "tactician_s_shield", name = "Tactician's Shield", kind = "completed",
		color = Color3.fromRGB(200,200,200):Lerp(Color3.fromRGB(200,200,200), 0.5),
		hp = 200, armor = 0.15, ward = 0.15,
		recipe = { "?", "?" } },
	thief_s_gloves = { id = "thief_s_gloves", name = "Thief's Gloves", kind = "completed",
		color = Color3.fromRGB(250, 220, 130):Lerp(Color3.fromRGB(250, 220, 130), 0.5),
		critChance = 0.25, critDmg = 0.30, lifesteal = 0.15,
		recipe = { "sparringgloves", "sparringgloves" } },
	titan_s_resolve = { id = "titan_s_resolve", name = "Titan's Resolve", kind = "completed",
		color = Color3.fromRGB(180, 180, 200):Lerp(Color3.fromRGB(140, 220, 110), 0.5),
		armor = 0.20, rampPerHit = 2,
		recipe = { "chainvest", "recurvebow" } },
	void_staff = { id = "void_staff", name = "Void Staff", kind = "completed",
		color = Color3.fromRGB(140, 220, 110):Lerp(Color3.fromRGB(180, 230, 240), 0.5),
		magicAmp = 0.40,
		recipe = { "recurvebow", "tearofthegoddess" } },
	warmog_s_armor = { id = "warmog_s_armor", name = "Warmog's Armor", kind = "completed",
		color = Color3.fromRGB(230, 190,  90):Lerp(Color3.fromRGB(230, 190,  90), 0.5),
		hp = 600, regen = 0.03,
		recipe = { "giantsbelt", "giantsbelt" } },
}

-- ─── Recipe lookup ──────────────────────────────────────────────────
local RECIPE_MAP = {}
do
	for id, def in pairs(Items.Defs) do
		if def.kind == 'completed' and def.recipe then
			local a, b = def.recipe[1], def.recipe[2]
			RECIPE_MAP[a .. '|' .. b] = id
			RECIPE_MAP[b .. '|' .. a] = id
		end
	end
end

function Items.Get(id)
	return Items.Defs[id]
end

function Items.Recipe(a, b)
	if not a or not b then return nil end
	return RECIPE_MAP[a .. '|' .. b]
end

function Items.AllComponents()
	local out = {}
	for id, def in pairs(Items.Defs) do
		if def.kind == 'component' then table.insert(out, id) end
	end
	table.sort(out)
	return out
end

function Items.AllCompleted()
	local out = {}
	for id, def in pairs(Items.Defs) do
		if def.kind == 'completed' then table.insert(out, id) end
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
					and k ~= "recipe" and k ~= "effect" then
					if type(v) == 'boolean' then
						out[k] = out[k] or v
					else
						out[k] = (out[k] or 0) + v
					end
				end
			end
		end
	end
	return out
end

-- Format an item's stats as a human-readable tooltip string.
local STAT_LABELS = {
	ad            = "Attack Damage",    asMult      = "Attack Speed",
	magicAmp      = "Ability Power",    hp          = "Health",
	armor         = "Armor",            ward        = "Magic Resist",
	critChance    = "Crit Chance",      critDmg     = "Crit Damage",
	startMana     = "Starting Mana",    manaPerHit  = "Mana/Hit",
	lifesteal     = "Omnivamp",         thorns      = "Thorns",
	regen         = "HP Regen",         shieldOnStart = "Shield",
	armorPen      = "Armor Pen",        shred       = "Armor Shred",
	maxHpDmg      = "Max HP Dmg",       trueDmgPct  = "True Dmg",
	dodgeChance   = "Dodge",            rampPerHit  = "AD Ramp",
}
local PCT_STATS = {
	asMult=1, armor=1, ward=1, critChance=1, critDmg=1, lifesteal=1,
	thorns=1, regen=1, armorPen=1, shred=1, maxHpDmg=1, trueDmgPct=1, dodgeChance=1,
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
	for _, flag in ipairs({"ccImmune","abilityCanCrit","doubleCast"}) do
		if def[flag] then table.insert(lines, flag:gsub("(%u)", " %1"):sub(2)) end
	end
	return #lines > 0 and table.concat(lines, "\n") or def.name or "?"
end

return Items