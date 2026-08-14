--!strict
--@title: StockText
--[[@description:
	The three answers a stock readout can give -- OWNED, In Stock!, No Stock! -- in one place.

	Shared by the garage panel, the lobby kart pedestals and the ability shelf, so the same state can
	never be worded two ways across three surfaces. The WORDS live here; which of the two authored
	gradient states goes with an answer stays with the caller, because the art names differ per
	surface (InStock/OutStock, InStock/NoStock, ON/OFF).
]]

local StockText = {}

StockText.OWNED = "OWNED"
StockText.IN_STOCK = "In Stock!"
StockText.NO_STOCK = "No Stock!"
-- What a dead BUY button says in place of a price it can't charge. Same words as the readout now, but
-- kept separate: a button has a width a readout doesn't, and that is what would shorten first.
StockText.NO_STOCK_SHORT = "No Stock!"

-- `shelved` = buyable right now: on the rotating shelf, or not shelf-gated at all. Owning it outranks
-- the shelf -- something already in your inventory is not an offer, whatever the rotation says, and
-- calling it "in stock" is the thing that reads as a bug.
function StockText.readout(owned: boolean, shelved: boolean): string
	if owned then
		return StockText.OWNED
	end
	return if shelved then StockText.IN_STOCK else StockText.NO_STOCK
end

-- Whether the answer should wear the POSITIVE half of a two-state gradient. Owned counts as positive:
-- it is a good outcome, not the greyed-out one a missed rotation deserves.
function StockText.isPositive(owned: boolean, shelved: boolean): boolean
	return owned or shelved
end

return StockText
