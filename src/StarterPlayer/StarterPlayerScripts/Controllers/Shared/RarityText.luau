--!strict
--@title: RarityText
--[[@description: Paints a label that NAMES a tier with that tier's ramp -- RarityConfig.TierRamp, the
	authored per-tier sheet, scrolling through the text -- so the kill feed, the garage line and the
	crate plate read as one design instead of hand-picked gradients.
	Sibling of AbilityCard, which does the same job for the card art off its own sheet. ]]

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local RarityConfig = Import("Config/RarityConfig")
local UIAnim = Import("UIAnim")

local RarityText = {}

local WHITE = Color3.new(1, 1, 1)

-- Weak keys: a label destroyed mid-scroll (an action feed line ageing out) has to drop its entry
-- without the caller telling us, and UIAnim.cycle prunes its own rail the same way.
local scrolling: { [TextLabel]: () -> () } = setmetatable({}, { __mode = "k" }) :: any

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
local function apply(label: TextLabel?, seq: ColorSequence, rotation: number, cycle: { Color3 }?)
	if not label then
		return
	end
	-- Stop first: a repaint has to hand the gradient back its resting ramp before the new one is
	-- written, or the "base" the next scroll captures is whatever frame the last one died on.
	local previous = scrolling[label]
	if previous then
		previous()
		scrolling[label] = nil
	end
	-- A UIGradient MULTIPLIES TextColor3, so the ramp only reads true over white. Writing the tier
	-- colour into TextColor3 as well (which is what this replaced) darkened every stop it passed under.
	label.TextColor3 = WHITE
	local gradient = gradientOf(label)
	gradient.Color = seq
	gradient.Rotation = rotation
	gradient.Enabled = true
	if cycle then
		scrolling[label] = UIAnim.cycle(gradient, cycle)
	end
end

-- `rotation` overrides the sheet's angle for a label the angle doesn't suit: the stock shop's tier
-- line is a short word in a tight slot, where a raked ramp crosses it diagonally and reads as a
-- gradient on a slant rather than as the tier. The COLOURS are still the sheet's, so the tier is the
-- same one the garage shows -- only the angle is local to the surface. The scroll runs either way:
-- it travels along the band, whichever way the band points.
function RarityText.paint(label: TextLabel?, rarity: string?, rotation: number?)
	local ramp = RarityConfig.tierRamp(rarity)
	apply(label, ramp.color, rotation or ramp.rotation, ramp.cycle)
end

-- The same rim SHAPE re-hued onto an arbitrary accent, for a label naming something the tier list has
-- no row for: a kart paint (its colour IS the product) or a locked item.
function RarityText.tint(label: TextLabel?, accent: Color3)
	apply(label, RarityConfig.rimGradient(accent), RarityConfig.RIM_ROTATION)
end

return RarityText
