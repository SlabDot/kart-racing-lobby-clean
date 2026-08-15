--!strict
--@title: RarityText
--[[@description: Paints a label that NAMES a tier with that tier's ramp, so the kill feed, the garage
	line and the crate plate read as one design instead of hand-picked gradients.

	The painting itself is RarityPaint.ramp -- the same call the odds sheet's plate, the backpack ring
	and the kill-feed band make. This stays as the front door for LABELS because that is what most of
	the callers are, and because a label is the one host that has to be given a gradient when the art
	shipped none. ]]

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local RarityPaint = Import("RarityPaint")

local RarityText = {}

-- `rotation` is only for a label whose slot wants its own rake; the ramps all run flat otherwise. The
-- COLOURS stay the sheet's either way, so the tier is the same one the garage shows -- only the angle
-- is local to the surface. The scroll travels along the band, whichever way the band points.
function RarityText.paint(label: TextLabel?, rarity: string?, rotation: number?)
	RarityPaint.ramp(label, rarity or "Common", { rotation = rotation, ensure = true })
end

-- The same rim SHAPE re-hued onto an arbitrary accent, for a label naming something the tier list has
-- no row for: a kart paint (its colour IS the product) or a locked item. Flat, like every tier ramp --
-- this is still text -- and still, because an accent has no ladder to travel along.
function RarityText.tint(label: TextLabel?, accent: Color3)
	RarityPaint.ramp(label, nil, { accent = accent, rotation = 0, ensure = true })
end

return RarityText
