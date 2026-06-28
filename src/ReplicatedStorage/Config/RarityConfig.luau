--!strict
--@title: RarityConfig
--[[@description:
	Single source of truth for the kart/loot rarity tiers: their ascending order, their
	display colour, and whether they animate (Mythic cycles a rainbow). Used by the garage
	stand LEDs, the showcase rarity badge, and roster ordering. Colours: Common green,
	Rare blue, Epic purple, Legendary yellow, Mythic red (rainbow).
]]

local RarityConfig = {}

export type Tier = {
	order: number,
	color: Color3,
	rainbow: boolean?,
}

RarityConfig.Tiers = {
	Common = { order = 1, color = Color3.fromRGB(95, 210, 120) },
	Rare = { order = 2, color = Color3.fromRGB(80, 150, 245) },
	Epic = { order = 3, color = Color3.fromRGB(180, 95, 245) },
	Legendary = { order = 4, color = Color3.fromRGB(245, 200, 60) },
	Mythic = { order = 5, color = Color3.fromRGB(230, 60, 60), rainbow = true },
} :: { [string]: Tier }

local FALLBACK = RarityConfig.Tiers.Common

function RarityConfig.rank(rarity: string?): number
	local t = rarity and RarityConfig.Tiers[rarity]
	return if t then t.order else FALLBACK.order
end

function RarityConfig.color(rarity: string?): Color3
	local t = rarity and RarityConfig.Tiers[rarity]
	return if t then t.color else FALLBACK.color
end

function RarityConfig.isRainbow(rarity: string?): boolean
	local t = rarity and RarityConfig.Tiers[rarity]
	return (t and t.rainbow) == true
end

-- A point on the rainbow wheel for an animated (Mythic) tier; `t` is seconds.
function RarityConfig.rainbowColor(t: number): Color3
	return Color3.fromHSV((t * 0.35) % 1, 0.85, 1)
end

return RarityConfig
