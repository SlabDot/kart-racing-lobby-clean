--!strict
--@title: Money
--[[@description:
	How a price is spelled. Robux uses Roblox's own inline icon glyph rather than the text "R$": the
	engine renders \u{E002} as the Robux symbol inside any TextLabel, so a price reads the way it does
	everywhere else on the platform instead of like an abbreviation someone typed.

	One module because the glyph is a MAGIC CODEPOINT. Scattered through six call sites it is six
	things to find and fix if Roblox ever moves it; here it is one line, and every price in the game
	changes with it.
]]

local Format = require(game:GetService("ReplicatedStorage"):WaitForChild("Scripts"):WaitForChild("Format"))

local Money = {}

-- Roblox inline icon glyphs (release 541). \u{E001} is Premium, \u{E002} is Robux. They need no font
-- change -- the engine substitutes them in any TextLabel.
Money.ROBUX_GLYPH = "\u{E002}"
Money.PREMIUM_GLYPH = "\u{E001}"

-- Thousands separators, because a five-figure Volt pack reads as noise without them. Kept as a
-- Money.* name because that is what the price call sites ask for; the one implementation is shared.
function Money.comma(n: number): string
	return Format.comma(n)
end

-- The price on a button. No space after the glyph: it is an icon, and the gap reads as a typo.
function Money.robux(price: number | string): string
	local text = if type(price) == "number" then Money.comma(price) else tostring(price)
	return Money.ROBUX_GLYPH .. text
end

-- The ability stock card, and only it. Its price sits in a small authored slot where the glyph and the
-- first digit touch and read as one smudged character. An exception with a reason, not a second
-- convention: everywhere else the tight form above is the right one.
function Money.robuxSpaced(price: number | string): string
	return Money.ROBUX_GLYPH .. " " .. (if type(price) == "number" then Money.comma(price) else tostring(price))
end

-- Volts are the soft currency and have their own authored icon on nearly every card, so this is just
-- the number -- kept here so callers have one place to ask about money rather than two conventions.
function Money.volts(amount: number): string
	return Money.comma(amount)
end

return Money
