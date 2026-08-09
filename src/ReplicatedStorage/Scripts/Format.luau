--!strict
--@title: Format
--[[@description:
	How a number is SPELLED on screen. One implementation, in ReplicatedStorage so both the client UI
	and shared config can reach it -- there were three copies of the same reverse-gsub before this
	(Money.comma, CurrencyHudController.withCommas, ItemStatsConfig.thousands), and the reason it
	mattered is that only some of them were ever called: the same 12000 read as "12,000" on a shop card
	and "12000" in the win screen.

	Display only. Never parse a formatted string back into a number.
]]

local Format = {}

-- Thousands separators. The fraction is dropped on purpose -- nothing on screen deals in half a Volt
-- -- and the sign is put back after grouping, so -1000 is "-1,000" rather than "-,1000".
function Format.comma(n: number): string
	local whole = tostring(math.floor(math.abs(n)))
	local grouped = whole:reverse():gsub("(%d%d%d)", "%1,"):reverse()
	grouped = (grouped:gsub("^,", ""))
	return if n < 0 then "-" .. grouped else grouped
end

return Format
