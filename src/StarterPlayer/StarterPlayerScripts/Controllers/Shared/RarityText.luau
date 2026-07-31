--!strict
--@title: RarityText
--[[@description: Paints a label that NAMES a tier with that tier's rim ramp -- the treatment the
	action feed's verb/item text ships (RarityConfig.CardArt.<tier>.rim at the sheet's own angle), so
	the kill feed and the garage card read as one design instead of two hand-picked gradients.
	Sibling of AbilityCard, which does the same job for the card art. ]]

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local RarityConfig = Import("Config/RarityConfig")

local RarityText = {}

local WHITE = Color3.new(1, 1, 1)

local function gradientOf(label: TextLabel): UIGradient
	local existing = label:FindFirstChildOfClass("UIGradient")
	if existing then
		return existing
	end
	local made = Instance.new("UIGradient")
	made.Parent = label
	return made
end

-- Every caller's label is authored, and one that gets renamed or dropped in a re-import should cost a
-- colour, not the screen that was mid-paint -- hence the nil tolerance.
local function apply(label: TextLabel?, seq: ColorSequence, rotation: number)
	if not label then
		return
	end
	-- A UIGradient MULTIPLIES TextColor3, so the ramp only reads true over white. Writing the tier
	-- colour into TextColor3 as well (which is what this replaced) darkened every stop it passed under.
	label.TextColor3 = WHITE
	local gradient = gradientOf(label)
	gradient.Color = seq
	gradient.Rotation = rotation
	gradient.Enabled = true
end

-- `rotation` overrides the sheet's rim angle for a label the angle doesn't suit: the stock shop's
-- tier line is a short word in a tight slot, where a raked ramp crosses it diagonally and reads as a
-- gradient on a slant rather than as the tier. The COLOURS are still the sheet's, so the tier is the
-- same one the garage shows -- only the angle is local to the surface.
function RarityText.paint(label: TextLabel?, rarity: string?, rotation: number?)
	local art = RarityConfig.cardArt(rarity)
	apply(label, art.rim, rotation or art.rimRotation)
end

-- The same rim SHAPE re-hued onto an arbitrary accent, for a label naming something the tier list has
-- no row for: a kart paint (its colour IS the product) or a locked item.
function RarityText.tint(label: TextLabel?, accent: Color3)
	apply(label, RarityConfig.rimGradient(accent), RarityConfig.RIM_ROTATION)
end

return RarityText
