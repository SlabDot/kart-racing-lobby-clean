--!strict
--@title: IconConfig
--[[@description:
	Uploaded UI art that isn't owned by any one product: the currency mark, and the glyphs shared by
	panels. Item / kart / skin icons stay on their own config rows — this is only for art that would
	otherwise be pasted as a raw id in two places and drift.
]]

local IconConfig = {}

IconConfig.LIGHTNING = "rbxassetid://137193378703612"
IconConfig.TROPHY = "rbxassetid://97432506055931"
IconConfig.GIFT = "rbxassetid://132570460183604"
IconConfig.HOURGLASS = "rbxassetid://133775724317614"
IconConfig.PREMIUM = "rbxassetid://76608437699798"

-- Volts. Named for the CURRENCY, not the art, so a re-skin is one line here rather than a hunt for
-- every place a bolt happens to be drawn. NOT the LIGHTNING glyph above: this is the bolt the stock
-- shop's price cards were authored with, and painting the other one over them was the drift.
IconConfig.VOLTS = "rbxassetid://117315004368121"

-- The glyph to fall back to when a slot can only render text (IconBadge.apply's third argument).
IconConfig.VOLTS_GLYPH = "⚡"

return IconConfig
