--!strict
--@title: RarityConfig
--[[@description:
	Single source of truth for the rarity tiers -- Common..Mythic, then Admin for personal/dev-only
	items -- their ascending order, display colour and whether they animate (Mythic cycles a
	rainbow), plus the gradients that re-hue an authored card to an accent colour. Used by the
	garage stand LEDs, showcase badge, roster ordering, ability HUD. The palettes themselves are
	authored as UIGradients in ReplicatedStorage.Assets: Gradients holds the tier ramp (read into
	TierRamp), DeepGradients the dark card body (read into CardArt).
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local RarityConfig = {}

export type Tier = {
	order: number,
	color: Color3,
	rainbow: boolean?,
}

RarityConfig.Tiers = {
	-- Silver, tracking the ramp below. It has to move with it: this colour is the flat-accent half of the
	-- design (stand LEDs, the garage tile's halo) sitting right next to the ramp's card, and a green glow
	-- around a silver card reads as two different tiers on one tile.
	Common = { order = 1, color = Color3.fromRGB(168, 169, 171) },
	Rare = { order = 2, color = Color3.fromRGB(80, 150, 245) },
	Epic = { order = 3, color = Color3.fromRGB(180, 95, 245) },
	Legendary = { order = 4, color = Color3.fromRGB(245, 200, 60) },
	Mythic = { order = 5, color = Color3.fromRGB(230, 60, 60), rainbow = true },
	-- Above Mythic, and NOT for sale: personal/dev-only items (a KartSkin `Owners` allowlist, an
	-- AbilitySkin `AdminOnly`). The garage's own green, taken deeper and fully saturated. NOT rainbow --
	-- that animation is Mythic's tell, and two animated top tiers read as the same tier.
	Admin = { order = 6, color = Color3.fromRGB(35, 190, 95) },
} :: { [string]: Tier }

local BLACK = Color3.fromRGB(0, 0, 0)

local function tierOf(rarity: string?): Tier
	return (rarity and RarityConfig.Tiers[rarity]) or RarityConfig.Tiers.Common
end

function RarityConfig.rank(rarity: string?): number
	return tierOf(rarity).order
end

function RarityConfig.color(rarity: string?): Color3
	return tierOf(rarity).color
end

function RarityConfig.isRainbow(rarity: string?): boolean
	return tierOf(rarity).rainbow == true
end

-- A point on the rainbow wheel for an animated (Mythic) tier; `t` is seconds.
function RarityConfig.rainbowColor(t: number): Color3
	return Color3.fromHSV((t * 0.35) % 1, 0.85, 1)
end

type Stop = {
	at: number,
	hue: number?,
	sat: number?,
	val: number?,
	fixed: Color3?,
}

local function stopColor(accent: Color3, stop: Stop): Color3
	if stop.fixed then
		return stop.fixed
	end
	if not (stop.hue or stop.sat or stop.val) then
		return accent
	end
	local h, s, v = Color3.toHSV(accent)
	return Color3.fromHSV(
		(h + (stop.hue or 0)) % 1,
		math.clamp(s * (stop.sat or 1), 0, 1),
		math.clamp(v * (stop.val or 1), 0, 1)
	)
end

local function gradient(stops: { Stop }): (Color3) -> ColorSequence
	return function(accent: Color3): ColorSequence
		local keypoints: { ColorSequenceKeypoint } = table.create(#stops)
		for i, stop in stops do
			keypoints[i] = ColorSequenceKeypoint.new(stop.at, stopColor(accent, stop))
		end
		return ColorSequence.new(keypoints)
	end
end

-- Card body: saturated base, lighter mid, a deeper hue-shifted trough, lighter again -- the rhythm
-- the authored orange used (255,153,0 / 255,179,72 / 255,71,42 / 255,179,72).
RarityConfig.cardGradient = gradient({
	{ at = 0 },
	{ at = 0.49, sat = 0.72, val = 1.12 },
	{ at = 0.75, hue = -0.04, val = 0.72 },
	{ at = 1, sat = 0.72, val = 1.12 },
})

-- Rim (InnerStroke): a muted body that flares to a bright highlight at the far end.
RarityConfig.rimGradient = gradient({
	{ at = 0, sat = 0.78, val = 0.72 },
	{ at = 0.76, sat = 0.78, val = 0.72 },
	{ at = 1, hue = 0.02, sat = 0.42, val = 1.28 },
})

-- The rake every rarity gradient on a CARD shares -- body, rim and halo, whatever the tier. One angle
-- rather than the sheet's six, so a rail of mixed tiers reads as one row of cards instead of six
-- gradients pointing different ways. Text is the other case and takes 0 (see TierRamp).
RarityConfig.CARD_ROTATION = 40

-- DARK card body: near-black at both ends with the tier colour showing through the middle. Mirrors
-- the in-race ability card (authored black -> 0,60,134 -> black), where the art has to sit UNDER a
-- readable icon -- cardGradient's saturated fill would drown it. Use this for anything overlaid
-- with content; cardGradient for a card that is mostly colour.
RarityConfig.deepGradient = gradient({
	{ at = 0, fixed = BLACK },
	{ at = 0.58, val = 0.55 },
	{ at = 1, fixed = BLACK },
})

-- Halo (OuterGlow): a pale core falling to the saturated tier colour at the edge.
RarityConfig.glowGradient = gradient({
	{ at = 0, sat = 0.4, val = 1.25 },
	{ at = 0.49, sat = 0.4, val = 1.25 },
	{ at = 0.75, hue = -0.02, val = 0.95 },
	{ at = 1, hue = -0.04, val = 0.82 },
})

export type CardArt = {
	body: ColorSequence,
	bodyRotation: number,
	rim: ColorSequence,
	rimRotation: number,
}

export type Ramp = {
	color: ColorSequence,
	rotation: number,
	cycle: { Color3 },
}

type RampStop = { at: number, color: Color3 }

local function ramp(rotation: number, stops: { RampStop }): Ramp
	local keypoints: { ColorSequenceKeypoint } = table.create(#stops)
	local cycle: { Color3 } = table.create(#stops)
	for i, stop in stops do
		keypoints[i] = ColorSequenceKeypoint.new(stop.at, stop.color)
		cycle[i] = stop.color
	end
	return { color = ColorSequence.new(keypoints), rotation = rotation, cycle = cycle }
end

-- Two authored sheets under ReplicatedStorage.Assets, one UIGradient per tier in each, named for it:
--   Gradients      the tier RAMP -- full brightness, what a word or a rim wears.
--   DeepGradients  the CARD BODY -- the same tier taken down to a dark bloom between two blacks.
-- Editing a palette means dragging its stops in Studio's gradient editor, not retyping float triples
-- here. A missing or unnamed gradient falls through to the derivation below, which stays the fallback
-- so neither sheet is load-bearing for boot.
local ASSETS = ReplicatedStorage:FindFirstChild("Assets")
local SHEET = ASSETS and ASSETS:FindFirstChild("Gradients")
local DEEP_SHEET = ASSETS and ASSETS:FindFirstChild("DeepGradients")

local function authoredGradient(sheet: Instance?, name: string): UIGradient?
	local gradient = sheet and sheet:FindFirstChild(name)
	if gradient and gradient:IsA("UIGradient") then
		return gradient
	end
	return nil
end

local function authored(name: string): Ramp?
	local gradient = authoredGradient(SHEET, name)
	if not gradient then
		return nil
	end
	local keypoints = gradient.Color.Keypoints
	local cycle: { Color3 } = table.create(#keypoints)
	for i, keypoint in keypoints do
		cycle[i] = keypoint.Value
	end
	return { color = gradient.Color, rotation = gradient.Rotation, cycle = cycle }
end

local function sheetRamp(name: string, rotation: number, stops: { RampStop }): Ramp
	return authored(name) or ramp(rotation, stops)
end

-- The TIER RAMP: the palette of a tier, read from the authored sheet, with the stops below as the
-- fallback -- they were drawn, not derived, so rounding them to fromRGB would repaint the design rather
-- than record it. A label naming a tier wears it as-is (RarityText); the ability card is built from it
-- (CardArt, below). Note the two top tiers alternate colour/BLACK across five stops where the lower
-- four are a flat three-stop sweep: that contrast IS how Mythic and Admin read as above the rest, so
-- don't normalise it. Every ramp runs flat -- text is read left to right, and a raked ramp on a short
-- word crosses it diagonally and reads as a slanted gradient rather than as the tier. Cards take the
-- rake instead (CARD_ROTATION).
-- `cycle` is the stop COLOURS with their times dropped -- what UIAnim.cycle scrolls, spacing them
-- evenly around a loop. The authored times only describe the ramp at rest.
RarityConfig.TierRamp = {
	-- Silver, not the green-to-yellow this used to be: green is what Volts, the queue and every "go"
	-- affordance in the game are, and the bottom tier reading as one of them made a starter ability look
	-- like a reward. Common is now the absence of a colour, which is also what the authored ability card
	-- always did (its body was a flat grey while the sheet's other five carried a hue).
	Common = sheetRamp("Common", 0, {
		{ at = 0, color = Color3.new(0.65882355, 0.662745118, 0.670588255) },
		{ at = 0.5, color = Color3.new(0.921568632, 0.925490201, 0.937254906) },
		{ at = 1, color = Color3.new(0.65882355, 0.662745118, 0.670588255) },
	}),
	Rare = sheetRamp("Rare", 0, {
		{ at = 0, color = Color3.new(0.137254909, 1, 0.929411769) },
		{ at = 0.493955106, color = Color3.new(0.0694571435, 0.719123542, 0.964279175) },
		{ at = 1, color = Color3.new(0, 0.431372553, 1) },
	}),
	Epic = sheetRamp("Epic", 0, {
		{ at = 0, color = Color3.new(0.944823384, 0.0949111134, 0.963363111) },
		{ at = 0.519861817, color = Color3.new(0.468332827, 0, 1) },
		{ at = 1, color = Color3.new(0.964919508, 0, 0.952468157) },
	}),
	Legendary = sheetRamp("Legendary", 0, {
		{ at = 0, color = Color3.new(0.993362308, 0.64724195, 0) },
		{ at = 0.523316085, color = Color3.new(0.885770977, 0.973708689, 0) },
		{ at = 1, color = Color3.new(1, 0.615686297, 0) },
	}),
	Mythic = sheetRamp("Mythic", 0, {
		{ at = 0, color = Color3.new(0.882352948, 0, 0) },
		{ at = 0.25, color = BLACK },
		{ at = 0.5, color = Color3.new(0.877822399, 0, 0) },
		{ at = 0.75, color = BLACK },
		{ at = 1, color = Color3.new(1, 0, 0) },
	}),
	Admin = sheetRamp("Admin", 0, {
		{ at = 0, color = Color3.new(0.000595101854, 0.841107786, 0.0328221545) },
		{ at = 0.25, color = BLACK },
		{ at = 0.5, color = Color3.new(0, 0.838117063, 0.00413519517) },
		{ at = 0.75, color = BLACK },
		{ at = 1, color = Color3.new(0.0839246213, 0.929289699, 0) },
	}),
} :: { [string]: Ramp }

-- Belongs to no tier. Kept because it is the only spectrum on the sheet: reach for it when something
-- has to read as beyond the ladder rather than high on it.
RarityConfig.RAINBOW_RAMP = sheetRamp("Rainbow", 0, {
	{ at = 0, color = Color3.fromRGB(255, 56, 99) },
	{ at = 0.25, color = Color3.fromRGB(255, 185, 64) },
	{ at = 0.5, color = Color3.fromRGB(105, 255, 160) },
	{ at = 0.753022432, color = Color3.fromRGB(73, 122, 255) },
	{ at = 1, color = Color3.fromRGB(179, 57, 255) },
})

-- Also tierless: the magenta that the retired Workspace.Gradients rails carried as
-- "ExclusiveGradient", folded in here when those rails went.
RarityConfig.EXCLUSIVE_RAMP = sheetRamp("Exclusive", 0, {
	{ at = 0, color = Color3.new(1, 0.3686274588108063, 0.9372549057006836) },
	{ at = 0.4922279715538025, color = Color3.new(0.785736083984375, 0.18717871606349945, 0.9681397676467896) },
	{ at = 1, color = Color3.new(1, 0, 0.615686297416687) },
})

function RarityConfig.tierRamp(rarity: string?): Ramp
	return (rarity and RarityConfig.TierRamp[rarity]) or RarityConfig.TierRamp.Common
end

local BODY_MID = 0.576923072
-- How far the tier's colour is taken down for the card BODY. A card carries an icon and a name over
-- it, so it shows the tier as a dark bloom between two blacks; at ramp brightness it drowns them.
local BODY_DEPTH = 0.57

-- The ability card. `rim` doubles as the halo -- Main's stroke and the Glow image take the same
-- gradient -- and is always the ramp itself, so a card's edge and the tier word beside it cannot drift.
-- The BODY comes off DeepGradients when that sheet has the tier, and is otherwise derived from the ramp
-- so a tier added to one sheet still renders before it is drawn into the other. The derivation's bloom
-- is the ramp's LAST stop, not its middle: the two top tiers alternate colour/BLACK, so their midpoint
-- is black and would leave a Mythic card with no tier in it at all.
local function fromRamp(rarity: string): CardArt
	local ramp = RarityConfig.tierRamp(rarity)
	local lit = ramp.cycle[#ramp.cycle]
	local deep = authoredGradient(DEEP_SHEET, rarity)
	return {
		body = if deep
			then deep.Color
			else ColorSequence.new({
				ColorSequenceKeypoint.new(0, BLACK),
				ColorSequenceKeypoint.new(BODY_MID, Color3.new(lit.R * BODY_DEPTH, lit.G * BODY_DEPTH, lit.B * BODY_DEPTH)),
				ColorSequenceKeypoint.new(1, BLACK),
			}),
		bodyRotation = if deep then deep.Rotation else RarityConfig.CARD_ROTATION,
		rim = ramp.color,
		rimRotation = RarityConfig.CARD_ROTATION,
	}
end

RarityConfig.CardArt = {} :: { [string]: CardArt }
for rarity in RarityConfig.TierRamp do
	RarityConfig.CardArt[rarity] = fromRamp(rarity)
end

function RarityConfig.cardArt(rarity: string?): CardArt
	return (rarity and RarityConfig.CardArt[rarity]) or RarityConfig.CardArt.Common
end

return RarityConfig
