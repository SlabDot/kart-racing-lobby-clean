--!strict
--@title: RarityConfig
--[[@description:
	Single source of truth for the rarity tiers -- Common..Mythic, then Admin for personal/dev-only
	items -- their ascending order, display colour and whether they animate (Mythic cycles a
	rainbow), plus the gradients that re-hue an authored card to an accent colour. Used by the
	garage stand LEDs, showcase badge, roster ordering, ability HUD. Two authored palettes live here
	verbatim: CardArt (the ability card) and TierRamp (the scrolling ramp a tier NAME wears).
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
	-- Above Mythic, and NOT for sale: personal/dev-only items (a KartSkin `Owners` allowlist, an
	-- AbilitySkin `AdminOnly`). The garage's own green, taken deeper and fully saturated so it doesn't
	-- read as Common's pale mint. NOT rainbow -- that animation is Mythic's tell, and two animated top
	-- tiers read as the same tier.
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

-- The authored sheet's rim ANGLE: four of its six tiers share this one, so it doubles as the angle
-- for a rim re-hued onto something with no tier of its own (a kart paint, a locked item).
RarityConfig.RIM_ROTATION = 18.5669994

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

local BODY_ROTATION = 48.4182854
local BODY_MID = 0.576923072

local function art(bodyMid: Color3, rimRotation: number, rimMid: number, rimA: Color3, rimB: Color3, rimC: Color3): CardArt
	return {
		body = ColorSequence.new({
			ColorSequenceKeypoint.new(0, BLACK),
			ColorSequenceKeypoint.new(BODY_MID, bodyMid),
			ColorSequenceKeypoint.new(1, BLACK),
		}),
		bodyRotation = BODY_ROTATION,
		rim = ColorSequence.new({
			ColorSequenceKeypoint.new(0, rimA),
			ColorSequenceKeypoint.new(rimMid, rimB),
			ColorSequenceKeypoint.new(1, rimC),
		}),
		rimRotation = rimRotation,
	}
end

-- The ability card art, transcribed tier-for-tier from the authored "NEW ABILITY COLORS" sheet in
-- StarterGui.SharedUI. Hand-drawn, so none of it falls out of `color` above (Rare's body is a dark
-- 0,60,134 against a 80,150,245 tier colour) -- a card reads its palette from here rather than
-- re-hueing one accent. The odd literals are the sheet's own floats: most of these stops were never
-- picked as whole 0-255 values, so rounding them to fromRGB would repaint the design, not copy it.
-- `rim` doubles as the halo -- the sheet gives Main's stroke and the Glow image the same gradient.
RarityConfig.CardArt = {
	Common = art(
		Color3.fromRGB(158, 157, 157), -33, 0.485000014,
		Color3.new(0.902494848, 0.910734713, 0.938536644),
		Color3.new(0.413565278, 0.42209506, 0.412588686),
		Color3.new(0.947707355, 0.943801045, 0.911055148)
	),
	Rare = art(
		Color3.new(0, 0.236907482, 0.526461065), 18.566761, 0.485576928,
		Color3.new(0.0908203125, 0.848469973, 1),
		Color3.new(0, 0.183333337, 1),
		Color3.new(0, 0.966666639, 1)
	),
	Epic = art(
		Color3.fromRGB(143, 0, 158), -17, 0.485000014,
		Color3.new(0.921278715, 0.132494092, 0.886915386),
		Color3.new(0.069443807, 0, 0.928145289),
		Color3.new(0.938063622, 0.11493095, 0.947707355)
	),
	Legendary = art(
		Color3.fromRGB(147, 103, 0), 18.5669994, 0.485000014,
		Color3.new(0.984756231, 0.505073607, 0),
		Color3.new(0.956115067, 0.963530958, 0),
		Color3.new(0.990692019, 0.55373466, 0)
	),
	Mythic = art(
		Color3.fromRGB(158, 0, 15), 18.5669994, 0.485000014,
		Color3.new(0.938536644, 0, 0),
		Color3.new(0.14082551, 0, 0.00912489556),
		Color3.new(0.947707355, 0, 0.0526588857)
	),
	-- The one tier with no entry on the authored sheet: built by rotating Mythic's stops onto the
	-- garage green, so it keeps the bright/near-black/bright rim rhythm the other five share. Clean
	-- values on purpose -- there is no design here to round away.
	Admin = art(
		Color3.fromRGB(0, 120, 45), 18.5669994, 0.485000014,
		Color3.new(0, 0.938536644, 0.352941185),
		Color3.new(0, 0.14082551, 0.0470588244),
		Color3.new(0.145098045, 0.947707355, 0.400000006)
	),
} :: { [string]: CardArt }

function RarityConfig.cardArt(rarity: string?): CardArt
	return (rarity and RarityConfig.CardArt[rarity]) or RarityConfig.CardArt.Common
end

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

-- The TIER RAMP: the treatment a label that NAMES a tier wears, transcribed from the authored sheet at
-- StarterGui.LobbyUI.Gradients (one label per tier, each carrying its own UIGradient). A second
-- verbatim copy like CardArt above, and for the same reason -- these stops were drawn, not derived, so
-- rounding them repaints the design. Note the two top tiers alternate colour/BLACK across five stops
-- and rake at 39 degrees while the lower four are a flat three-stop sweep: that contrast IS how Mythic
-- and Admin read as above the rest, so don't normalise it.
-- `cycle` is the stop COLOURS with their times dropped -- what UIAnim.cycle scrolls, spacing them
-- evenly around a loop. The authored times only describe the ramp at rest.
RarityConfig.TierRamp = {
	Common = ramp(0, {
		{ at = 0, color = Color3.new(0.000534065766, 0.942931235, 0.155672535) },
		{ at = 0.519861817, color = Color3.new(0.930342555, 1, 0) },
		{ at = 1, color = Color3.new(0, 0.933791101, 0.209018081) },
	}),
	Rare = ramp(0, {
		{ at = 0, color = Color3.new(0.137254909, 1, 0.929411769) },
		{ at = 0.493955106, color = Color3.new(0.0694571435, 0.719123542, 0.964279175) },
		{ at = 1, color = Color3.new(0, 0.431372553, 1) },
	}),
	Epic = ramp(0, {
		{ at = 0, color = Color3.new(0.944823384, 0.0949111134, 0.963363111) },
		{ at = 0.519861817, color = Color3.new(0.468332827, 0, 1) },
		{ at = 1, color = Color3.new(0.964919508, 0, 0.952468157) },
	}),
	Legendary = ramp(0, {
		{ at = 0, color = Color3.new(0.993362308, 0.64724195, 0) },
		{ at = 0.523316085, color = Color3.new(0.885770977, 0.973708689, 0) },
		{ at = 1, color = Color3.new(1, 0.615686297, 0) },
	}),
	Mythic = ramp(39, {
		{ at = 0, color = Color3.new(0.882352948, 0, 0) },
		{ at = 0.25, color = BLACK },
		{ at = 0.5, color = Color3.new(0.877822399, 0, 0) },
		{ at = 0.75, color = BLACK },
		{ at = 1, color = Color3.new(1, 0, 0) },
	}),
	Admin = ramp(39, {
		{ at = 0, color = Color3.new(0.000595101854, 0.841107786, 0.0328221545) },
		{ at = 0.25, color = BLACK },
		{ at = 0.5, color = Color3.new(0, 0.838117063, 0.00413519517) },
		{ at = 0.75, color = BLACK },
		{ at = 1, color = Color3.new(0.0839246213, 0.929289699, 0) },
	}),
} :: { [string]: Ramp }

-- The sheet's seventh ramp, which belongs to no tier. Kept because it is the only spectrum on the
-- sheet: reach for it when something has to read as beyond the ladder rather than high on it.
RarityConfig.RAINBOW_RAMP = ramp(0, {
	{ at = 0, color = Color3.fromRGB(255, 56, 99) },
	{ at = 0.25, color = Color3.fromRGB(255, 185, 64) },
	{ at = 0.5, color = Color3.fromRGB(105, 255, 160) },
	{ at = 0.753022432, color = Color3.fromRGB(73, 122, 255) },
	{ at = 1, color = Color3.fromRGB(179, 57, 255) },
})

function RarityConfig.tierRamp(rarity: string?): Ramp
	return (rarity and RarityConfig.TierRamp[rarity]) or RarityConfig.TierRamp.Common
end

return RarityConfig
