--[[
	Items — anime/JRPG-flavored roster.

	8 components → 36 completed items (8 self-pairs + 28 cross-pairs).

	Stat fields (any subset; AggregateStats sums whatever's present):
	  hp                  flat HP
	  ad                  flat attack damage
	  asMult              fractional attack-speed bonus      (0.20 = +20%)
	  armor               fractional phys damage reduction   (0.25 = -25% phys dmg)
	  ward                fractional magic damage reduction
	  critChance          0..1 chance of crit on attack
	  critDmg             extra crit damage multiplier       (0.30 = 30% bonus dmg)
	  startMana           flat mana granted at combat start
	  manaPerHit          extra mana per auto-attack
	  lifesteal           fractional heal on damage dealt
	  thorns              fractional reflect on damage taken
	  regen               fractional max-HP healed per second
	  magicAmp            additive ability-damage multiplier
	  shieldOnStart       flat shield at combat start
	  rampPerHit          flat AD gained per auto-attack (this combat)
	  executionerThreshold, executionerBonus
	                       below threshold HP%, attacks do (1 + bonus) dmg
	  shred               fractional armor reduction applied to target on hit
	  armorPen            fractional armor ignored on attack
	  dodgeChance         fractional chance to fully avoid an auto-attack
	  maxHpDmg            adds % of target's max HP as true damage per hit
	  trueDmgPct          fractional portion of auto damage that becomes true
	  abilityCanCrit      boolean — abilities can crit
	  doubleCast          boolean — ability fires twice
	  ccImmune            boolean — immune to crowd control
	  ccReduce            fractional CC duration reduction
	  mana_on_dmg_taken   flat mana gained when struck
	  mana_on_cast_ally   flat mana given to other allies when this unit casts
	  cast_shield_amount  flat shield gained after each ability cast

	Effect tags (the `effect` field is a string identifier the sim dispatches on).
	Currently the sim consumes the numeric fields directly; the `effect` string
	exists for items that need a custom hook later — adding one is a single
	switch in CombatSim.

	Recipes are commutative. Order in RECIPE_MAP doesn't matter for lookup.

	All names + numbers + effect mixes are original to this project.
--]]

local Items = {}

Items.BenchSize  = 10
Items.MaxPerUnit = 3

-- Component colors used as visual seeds; completed items blend two.
local C = {
	katana   = Color3.fromRGB(220,  80,  80),
	kunai    = Color3.fromRGB(140, 220, 110),
	obi      = Color3.fromRGB(230, 190,  90),
	kabuto   = Color3.fromRGB(180, 180, 200),
	omamori  = Color3.fromRGB(220, 110, 200),
	scroll   = Color3.fromRGB(110, 170, 230),
	prism    = Color3.fromRGB(180, 230, 240),
	bell     = Color3.fromRGB(250, 220, 130),
}

local function blend(a, b) return a:Lerp(b, 0.5) end

Items.Defs = {

	-- ─── Components (8) ──────────────────────────────────────────────────
	katana   = { id = "katana",   name = "Katana",   kind = "component", color = C.katana,
		ad = 12 },
	kunai    = { id = "kunai",    name = "Kunai",    kind = "component", color = C.kunai,
		asMult = 0.20 },
	obi      = { id = "obi",      name = "Obi",      kind = "component", color = C.obi,
		hp = 200 },
	kabuto   = { id = "kabuto",   name = "Kabuto",   kind = "component", color = C.kabuto,
		armor = 0.20 },
	omamori  = { id = "omamori",  name = "Omamori",  kind = "component", color = C.omamori,
		ward = 0.20 },
	scroll   = { id = "scroll",   name = "Scroll",   kind = "component", color = C.scroll,
		magicAmp = 0.15, manaPerHit = 3 },
	prism    = { id = "prism",    name = "Prism",    kind = "component", color = C.prism,
		critChance = 0.20, critDmg = 0.30 },
	bell     = { id = "bell",     name = "Bell",     kind = "component", color = C.bell,
		startMana = 25 },

	-- ─── Self-pair completed (8) ─────────────────────────────────────────
	muramasa = { id = "muramasa", name = "Muramasa", kind = "completed", color = C.katana,
		ad = 35, rampPerHit = 4,
		effect = "muramasa_ramp" },
	twin_fang = { id = "twin_fang", name = "Twin Fang", kind = "completed", color = C.kunai,
		asMult = 0.55, chainEveryN = 3,
		effect = "twin_fang_bounce" },
	ironclad_obi = { id = "ironclad_obi", name = "Ironclad Obi", kind = "completed", color = C.obi,
		hp = 500, lowHpThreshold = 0.50, lowHpDamageReduction = 0.30,
		effect = "ironclad_rage" },
	tetsu_kabuto = { id = "tetsu_kabuto", name = "Tetsu Kabuto", kind = "completed", color = C.kabuto,
		armor = 0.50, thorns = 0.30 },
	ofuda_seal = { id = "ofuda_seal", name = "Ofuda Seal", kind = "completed", color = C.omamori,
		ward = 0.50, shieldOnStart = 400 },
	forbidden_scroll = { id = "forbidden_scroll", name = "Forbidden Scroll", kind = "completed", color = C.scroll,
		magicAmp = 0.40, startMana = 100,
		effect = "instacast" },
	hoshi_prism = { id = "hoshi_prism", name = "Hoshi Prism", kind = "completed", color = C.prism,
		critChance = 1.00, critDmg = 0.50 },
	temple_bell = { id = "temple_bell", name = "Temple Bell", kind = "completed", color = C.bell,
		startMana = 60, doubleCast = true },

	-- ─── katana + X (7) ──────────────────────────────────────────────────
	stormblade        = { id = "stormblade",        name = "Stormblade",        kind = "completed", color = blend(C.katana, C.kunai),
		ad = 25, asMult = 0.25, critChance = 0.15 },
	bloodforge        = { id = "bloodforge",        name = "Bloodforge",        kind = "completed", color = blend(C.katana, C.obi),
		ad = 25, hp = 300, lifesteal = 0.25 },
	soldier_edge      = { id = "soldier_edge",      name = "Soldier's Edge",    kind = "completed", color = blend(C.katana, C.kabuto),
		ad = 20, armor = 0.20, executionerThreshold = 0.30, executionerBonus = 0.80,
		effect = "executioner" },
	yurei_blade       = { id = "yurei_blade",       name = "Yurei Blade",       kind = "completed", color = blend(C.katana, C.omamori),
		ad = 25, ward = 0.20, trueDmgPct = 0.30,
		effect = "ghost_strike" },
	runeblade         = { id = "runeblade",         name = "Runeblade",         kind = "completed", color = blend(C.katana, C.scroll),
		ad = 20, magicAmp = 0.25, manaPerHit = 5, castGainAD = 30,
		effect = "cast_ramp" },
	kissaki           = { id = "kissaki",           name = "Kissaki",           kind = "completed", color = blend(C.katana, C.prism),
		ad = 25, critChance = 0.30, critDmg = 0.50 },
	awakened_blade    = { id = "awakened_blade",    name = "Awakened Blade",    kind = "completed", color = blend(C.katana, C.bell),
		ad = 25, startMana = 30, manaPerHit = 6 },

	-- ─── kunai + X (6 — pair with katana already counted) ────────────────
	sparrow_wrap      = { id = "sparrow_wrap",      name = "Sparrow Wrap",      kind = "completed", color = blend(C.kunai, C.obi),
		asMult = 0.25, hp = 300, dodgeChance = 0.25 },
	steel_sandals     = { id = "steel_sandals",     name = "Steel Sandals",     kind = "completed", color = blend(C.kunai, C.kabuto),
		asMult = 0.25, armor = 0.20, shred = 0.05 },
	whisper_kunai     = { id = "whisper_kunai",     name = "Whisper Kunai",     kind = "completed", color = blend(C.kunai, C.omamori),
		asMult = 0.25, ward = 0.20, maxHpDmg = 0.025,
		effect = "max_hp_strike" },
	mana_kunai        = { id = "mana_kunai",        name = "Mana Kunai",        kind = "completed", color = blend(C.kunai, C.scroll),
		asMult = 0.20, magicAmp = 0.20, manaPerHit = 10 },
	piercing_glaive   = { id = "piercing_glaive",   name = "Piercing Glaive",   kind = "completed", color = blend(C.kunai, C.prism),
		asMult = 0.25, critChance = 0.30, armorPen = 0.30 },
	windchime         = { id = "windchime",         name = "Windchime",         kind = "completed", color = blend(C.kunai, C.bell),
		asMult = 0.25, startMana = 30, postCastAS = 0.50, postCastASDuration = 4,
		effect = "post_cast_as" },

	-- ─── obi + X (5) ─────────────────────────────────────────────────────
	stone_obi         = { id = "stone_obi",         name = "Stone Obi",         kind = "completed", color = blend(C.obi, C.kabuto),
		hp = 300, armor = 0.25, shieldOnStart = 250 },
	ryujin_wrap       = { id = "ryujin_wrap",       name = "Ryūjin Wrap",       kind = "completed", color = blend(C.obi, C.omamori),
		hp = 300, ward = 0.25, regen = 0.04 },
	soulbound_obi     = { id = "soulbound_obi",     name = "Soulbound Obi",     kind = "completed", color = blend(C.obi, C.scroll),
		hp = 300, magicAmp = 0.15, mana_on_dmg_taken = 8 },
	rune_obi          = { id = "rune_obi",          name = "Rune Obi",          kind = "completed", color = blend(C.obi, C.prism),
		hp = 300, critChance = 0.30, missingHpToAD = 0.01,
		effect = "rage_ramp" },
	prayer_obi        = { id = "prayer_obi",        name = "Prayer Obi",        kind = "completed", color = blend(C.obi, C.bell),
		hp = 300, startMana = 30, healOnCast = 200,
		effect = "heal_on_cast" },

	-- ─── kabuto + X (4) ──────────────────────────────────────────────────
	bushido_armor     = { id = "bushido_armor",     name = "Bushidō Armor",     kind = "completed", color = blend(C.kabuto, C.omamori),
		armor = 0.30, ward = 0.30, ccImmune = true },
	astral_helm       = { id = "astral_helm",       name = "Astral Helm",       kind = "completed", color = blend(C.kabuto, C.scroll),
		armor = 0.25, magicAmp = 0.20, cast_shield_amount = 250,
		effect = "cast_shield" },
	mirror_helm       = { id = "mirror_helm",       name = "Mirror Helm",       kind = "completed", color = blend(C.kabuto, C.prism),
		armor = 0.25, critChance = 0.30, dodgeChance = 0.25 },
	clockwork_helm    = { id = "clockwork_helm",    name = "Clockwork Helm",    kind = "completed", color = blend(C.kabuto, C.bell),
		armor = 0.25, startMana = 30, ccReduce = 0.50 },

	-- ─── omamori + X (3) ─────────────────────────────────────────────────
	arcane_omamori    = { id = "arcane_omamori",    name = "Arcane Omamori",    kind = "completed", color = blend(C.omamori, C.scroll),
		ward = 0.25, magicAmp = 0.50, manaPerHit = 5 },
	kaleidoscope      = { id = "kaleidoscope",      name = "Kaleidoscope",      kind = "completed", color = blend(C.omamori, C.prism),
		ward = 0.25, critChance = 0.30, castAOE = 1,
		effect = "cast_aoe" },
	shrine_chime      = { id = "shrine_chime",      name = "Shrine Chime",      kind = "completed", color = blend(C.omamori, C.bell),
		ward = 0.25, startMana = 30, mana_on_cast_ally = 20,
		effect = "share_mana" },

	-- ─── scroll + X (2) ──────────────────────────────────────────────────
	kaiten_tome       = { id = "kaiten_tome",       name = "Kaiten Tome",       kind = "completed", color = blend(C.scroll, C.prism),
		magicAmp = 0.30, critChance = 0.30, abilityCanCrit = true },
	chant_bell        = { id = "chant_bell",        name = "Chant Bell",        kind = "completed", color = blend(C.scroll, C.bell),
		magicAmp = 0.20, startMana = 30, mana_on_cast_ally = 25,
		effect = "share_mana" },

	-- ─── prism + bell (1) ────────────────────────────────────────────────
	starlit_glass     = { id = "starlit_glass",     name = "Starlit Glass",     kind = "completed", color = blend(C.prism, C.bell),
		critChance = 0.30, critDmg = 0.40, startMana = 25, mana_on_crit = 8,
		effect = "mana_on_crit" },

	-- ─── Utility: always-available slot in the inventory (idx 0) ────────
	remover = { id = "remover", name = "Remover", kind = "utility",
		color = Color3.fromRGB(200, 100, 200),
		description = "Drop on a unit to return all of its items to your inventory." },
}

-- Recipes (commutative). Each pair shows up once; Recipe() checks both orders.
local R = {
	-- Self
	["katana+katana"]   = "muramasa",
	["kunai+kunai"]     = "twin_fang",
	["obi+obi"]         = "ironclad_obi",
	["kabuto+kabuto"]   = "tetsu_kabuto",
	["omamori+omamori"] = "ofuda_seal",
	["scroll+scroll"]   = "forbidden_scroll",
	["prism+prism"]     = "hoshi_prism",
	["bell+bell"]       = "temple_bell",
	-- Katana
	["katana+kunai"]    = "stormblade",
	["katana+obi"]      = "bloodforge",
	["katana+kabuto"]   = "soldier_edge",
	["katana+omamori"]  = "yurei_blade",
	["katana+scroll"]   = "runeblade",
	["katana+prism"]    = "kissaki",
	["katana+bell"]     = "awakened_blade",
	-- Kunai
	["kunai+obi"]       = "sparrow_wrap",
	["kunai+kabuto"]    = "steel_sandals",
	["kunai+omamori"]   = "whisper_kunai",
	["kunai+scroll"]    = "mana_kunai",
	["kunai+prism"]     = "piercing_glaive",
	["kunai+bell"]      = "windchime",
	-- Obi
	["obi+kabuto"]      = "stone_obi",
	["obi+omamori"]     = "ryujin_wrap",
	["obi+scroll"]      = "soulbound_obi",
	["obi+prism"]       = "rune_obi",
	["obi+bell"]        = "prayer_obi",
	-- Kabuto
	["kabuto+omamori"]  = "bushido_armor",
	["kabuto+scroll"]   = "astral_helm",
	["kabuto+prism"]    = "mirror_helm",
	["kabuto+bell"]     = "clockwork_helm",
	-- Omamori
	["omamori+scroll"]  = "arcane_omamori",
	["omamori+prism"]   = "kaleidoscope",
	["omamori+bell"]    = "shrine_chime",
	-- Scroll
	["scroll+prism"]    = "kaiten_tome",
	["scroll+bell"]     = "chant_bell",
	-- Prism
	["prism+bell"]      = "starlit_glass",
}

function Items.Get(id)
	return Items.Defs[id]
end

function Items.IsComponent(id)
	local def = Items.Defs[id]
	return def ~= nil and def.kind == "component"
end

function Items.Recipe(a, b)
	return R[a .. "+" .. b] or R[b .. "+" .. a]
end

local _components
function Items.AllComponents()
	if not _components then
		_components = {}
		for id, def in pairs(Items.Defs) do
			if def.kind == "component" then table.insert(_components, id) end
		end
	end
	return _components
end

local _completed
function Items.AllCompleted()
	if not _completed then
		_completed = {}
		for id, def in pairs(Items.Defs) do
			if def.kind == "completed" then table.insert(_completed, id) end
		end
	end
	return _completed
end

-- Aggregate every numeric stat across a list of item ids. Booleans are OR'd,
-- numerics are summed. Caller decides how to consume each field.
local NUMERIC_FIELDS = {
	"hp", "ad", "asMult",
	"armor", "ward",
	"critChance", "critDmg",
	"startMana", "manaPerHit",
	"lifesteal", "thorns",
	"regen", "magicAmp", "shieldOnStart",
	"rampPerHit", "shred", "armorPen",
	"dodgeChance", "maxHpDmg", "trueDmgPct",
	"mana_on_dmg_taken", "mana_on_cast_ally",
	"cast_shield_amount", "castAOE", "castGainAD",
	"postCastAS", "postCastASDuration",
	"missingHpToAD", "healOnCast", "mana_on_crit",
	"executionerThreshold", "executionerBonus",
	"chainEveryN", "lowHpThreshold", "lowHpDamageReduction",
}
local BOOL_FIELDS = {
	"abilityCanCrit", "doubleCast", "ccImmune",
}

-- Build a multi-line human-readable summary of an item's effects. Shared
-- between the inventory UI tooltip and the drag-controller hover preview.
local STAT_LINES = {
	{ key = "hp",            fmt = "+%d HP" },
	{ key = "ad",            fmt = "+%d AD" },
	{ key = "asMult",        fmt = "+%d%% AS",         pct = true },
	{ key = "armor",         fmt = "+%d%% Armor",      pct = true },
	{ key = "ward",          fmt = "+%d%% Ward",       pct = true },
	{ key = "critChance",    fmt = "+%d%% Crit",       pct = true },
	{ key = "critDmg",       fmt = "+%d%% Crit Dmg",   pct = true },
	{ key = "lifesteal",     fmt = "+%d%% Lifesteal",  pct = true },
	{ key = "thorns",        fmt = "Reflect %d%%",     pct = true },
	{ key = "regen",         fmt = "+%d%% HP/s",       pct = true },
	{ key = "magicAmp",      fmt = "+%d%% Spell Dmg",  pct = true },
	{ key = "startMana",     fmt = "+%d Start Mana" },
	{ key = "manaPerHit",    fmt = "+%d Mana/hit" },
	{ key = "shieldOnStart", fmt = "+%d Shield" },
	{ key = "rampPerHit",    fmt = "+%d AD/hit" },
	{ key = "armorPen",      fmt = "%d%% Armor Pen",   pct = true },
	{ key = "shred",         fmt = "Shred %d%%/hit",   pct = true },
	{ key = "dodgeChance",   fmt = "%d%% Dodge",       pct = true },
	{ key = "maxHpDmg",      fmt = "+%d%% Max-HP True",pct = true },
	{ key = "trueDmgPct",    fmt = "+%d%% True Dmg",   pct = true },
}

function Items.FormatStats(def)
	if not def then return "" end
	local lines = { def.name }
	if def.kind == "completed" then
		table.insert(lines, "— Completed —")
	elseif def.kind == "component" then
		table.insert(lines, "— Component —")
	elseif def.kind == "utility" then
		table.insert(lines, "— Utility —")
	end
	if def.description then
		table.insert(lines, def.description)
	end
	for _, entry in ipairs(STAT_LINES) do
		local v = def[entry.key]
		if v and v ~= 0 then
			local n = entry.pct and math.floor(v * 100 + 0.5) or v
			table.insert(lines, entry.fmt:format(n))
		end
	end
	if def.abilityCanCrit then table.insert(lines, "Abilities can crit") end
	if def.doubleCast      then table.insert(lines, "Ability fires twice") end
	if def.ccImmune        then table.insert(lines, "CC Immune") end
	if def.executionerThreshold then
		table.insert(lines, ("Executes <%d%% HP"):format(math.floor(def.executionerThreshold * 100 + 0.5)))
	end
	return table.concat(lines, "\n")
end

function Items.AggregateStats(items)
	local agg = {}
	for _, f in ipairs(NUMERIC_FIELDS) do agg[f] = 0 end
	for _, f in ipairs(BOOL_FIELDS)    do agg[f] = false end
	-- Special: take the MAX for percentages that don't stack additively well
	-- (executioner threshold / ramp threshold / chain N). For now sum them;
	-- callers can clamp where needed.

	if not items then return agg end
	for _, id in ipairs(items) do
		local def = Items.Defs[id]
		if def then
			for _, f in ipairs(NUMERIC_FIELDS) do
				if def[f] then agg[f] = agg[f] + def[f] end
			end
			for _, f in ipairs(BOOL_FIELDS) do
				if def[f] then agg[f] = true end
			end
		end
	end
	-- ccReduce uses multiplicative stacking instead of additive (max one
	-- source applies). Keep as sum for now; CombatSim clamps to <= 0.9.
	return agg
end

return Items
