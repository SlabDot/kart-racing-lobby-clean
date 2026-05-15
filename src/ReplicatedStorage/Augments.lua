--[[
	Augments — TFT-carousel-style cards a player picks during a "carousel"
	round. Defs are visible to the client (for the pick UI); the apply logic
	lives server-side in CarouselService.

	A def shape:
	  id          stable identifier
	  name        big card title
	  description short body line (1–2 phrases, no period at end)
	  rarity      "silver" | "gold" | "prismatic"   (cosmetic tier)
	  color       Color3 used as the card accent
	  icon        single emoji-ish glyph the card prints front-and-center

	The actual effect is keyed by `id` in CarouselService.APPLIERS — that's
	where mutation happens. Keeping the data table free of functions means
	this module is safe to require from the client.
--]]

local Augments = {}

local C = {
	gold     = Color3.fromRGB(255, 196, 64),
	xp       = Color3.fromRGB(120, 200, 255),
	item     = Color3.fromRGB(220, 130, 240),
	health   = Color3.fromRGB(120, 220, 130),
	champion = Color3.fromRGB(255, 140, 100),
	level    = Color3.fromRGB(255, 240, 160),
}

Augments.Defs = {
	gold_rush = {
		id = "gold_rush", name = "Gold Rush",
		description = "Gain 30 gold instantly",
		rarity = "silver", color = C.gold, icon = "$",
	},
	xp_boost = {
		id = "xp_boost", name = "Bookworm",
		description = "Gain 12 XP",
		rarity = "silver", color = C.xp, icon = "✦",
	},
	component_box = {
		id = "component_box", name = "Component Box",
		description = "3 random item components",
		rarity = "gold", color = C.item, icon = "◈",
	},
	masterwork = {
		id = "masterwork", name = "Masterwork",
		description = "1 random completed item",
		rarity = "prismatic", color = C.item, icon = "★",
	},
	second_wind = {
		id = "second_wind", name = "Second Wind",
		description = "Restore 30 HP",
		rarity = "silver", color = C.health, icon = "✚",
	},
	prismatic_gift = {
		id = "prismatic_gift", name = "Prismatic Gift",
		description = "+2 components and +15 gold",
		rarity = "prismatic", color = C.item, icon = "❖",
	},
	emergency_levelup = {
		id = "emergency_levelup", name = "Field Promotion",
		description = "Instantly level up",
		rarity = "gold", color = C.level, icon = "▲",
	},
	champion_call = {
		id = "champion_call", name = "Champion Call",
		description = "A free 3-cost champion",
		rarity = "gold", color = C.champion, icon = "♦",
	},
	mercenary = {
		id = "mercenary", name = "Mercenary",
		description = "Gain 20 gold and 4 XP",
		rarity = "silver", color = C.gold, icon = "₿",
	},
	heroic_stand = {
		id = "heroic_stand", name = "Heroic Stand",
		description = "Heal to full HP (cap 100)",
		rarity = "prismatic", color = C.health, icon = "♥",
	},
}

-- Stable ordered list for the server roller. We don't want pairs() ordering
-- (it's hash-bucket order in Lua 5.1) leaking into selection variance.
local _all
function Augments.All()
	if _all then return _all end
	_all = {}
	for id in pairs(Augments.Defs) do table.insert(_all, id) end
	table.sort(_all)
	return _all
end

function Augments.Get(id)
	return Augments.Defs[id]
end

-- Pick `n` distinct augments at random for offer to one player. Pure: caller
-- supplies the RNG (so server tests can seed it).
function Augments.RollChoices(n, rng)
	rng = rng or math.random
	local all = Augments.All()
	-- Fisher-Yates over a copy, take first n.
	local pool = table.create(#all)
	for i, id in ipairs(all) do pool[i] = id end
	for i = #pool, 2, -1 do
		local j = rng(1, i)
		pool[i], pool[j] = pool[j], pool[i]
	end
	local out = table.create(n)
	for i = 1, math.min(n, #pool) do out[i] = pool[i] end
	return out
end

return Augments
