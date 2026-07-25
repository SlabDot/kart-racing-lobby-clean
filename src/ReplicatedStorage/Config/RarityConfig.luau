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

-- GRADIENTS ------------------------------------------------------------------
-- The garage's authored tile ships ONE hard-coded orange palette for every item, so a Mythic kart
-- looked exactly like a Common one. These rebuild that same authored gradient SHAPE (its stop count
-- and light/dark rhythm) around any accent colour, so re-hueing a card keeps the art's design instead
-- of flattening it to a two-stop wash.
-- They take a Color3 rather than a tier name because most garage strips are not rarity-coloured at all
-- (ability tiles use their targeting-shape colour, paint tiles use the paint) — those get a matching
-- treatment for free.

local function shift(c: Color3, dh: number, sMul: number, vMul: number): Color3
	local h, s, v = Color3.toHSV(c)
	return Color3.fromHSV((h + dh) % 1, math.clamp(s * sMul, 0, 1), math.clamp(v * vMul, 0, 1))
end

-- Card body: saturated base, lighter mid, a deeper hue-shifted trough, lighter again — the rhythm the
-- authored orange used (255,153,0 / 255,179,72 / 255,71,42 / 255,179,72).
function RarityConfig.cardGradient(color: Color3): ColorSequence
	local light = shift(color, 0, 0.72, 1.12)
	return ColorSequence.new({
		ColorSequenceKeypoint.new(0, color),
		ColorSequenceKeypoint.new(0.49, light),
		ColorSequenceKeypoint.new(0.75, shift(color, -0.04, 1, 0.72)),
		ColorSequenceKeypoint.new(1, light),
	})
end

-- Rim (InnerStroke): a muted body that flares to a bright highlight at the far end.
function RarityConfig.rimGradient(color: Color3): ColorSequence
	local body = shift(color, 0, 0.78, 0.72)
	return ColorSequence.new({
		ColorSequenceKeypoint.new(0, body),
		ColorSequenceKeypoint.new(0.76, body),
		ColorSequenceKeypoint.new(1, shift(color, 0.02, 0.42, 1.28)),
	})
end

-- DARK card body: near-black at both ends with the tier colour showing through the middle. Mirrors the
-- in-race ability card (authored black -> 0,60,134 -> black), where the art has to sit UNDER a readable
-- icon — cardGradient's saturated fill would drown it. Use this for anything overlaid with content;
-- cardGradient for a card that is mostly colour.
function RarityConfig.deepGradient(color: Color3): ColorSequence
	local mid = shift(color, 0, 1, 0.55)
	return ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(0, 0, 0)),
		ColorSequenceKeypoint.new(0.58, mid),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(0, 0, 0)),
	})
end

-- Halo (OuterGlow): a pale core falling to the saturated tier colour at the edge.
function RarityConfig.glowGradient(color: Color3): ColorSequence
	local pale = shift(color, 0, 0.4, 1.25)
	return ColorSequence.new({
		ColorSequenceKeypoint.new(0, pale),
		ColorSequenceKeypoint.new(0.49, pale),
		ColorSequenceKeypoint.new(0.75, shift(color, -0.02, 1, 0.95)),
		ColorSequenceKeypoint.new(1, shift(color, -0.04, 1, 0.82)),
	})
end

return RarityConfig
