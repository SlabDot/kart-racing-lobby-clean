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

-- A countdown, DIGITS ONLY: MM:SS, widening to H:MM:SS past the hour. Every widget that draws one
-- ships its own word beside it ("Restock in:"), so a sentence here says it twice. Zero-padded and
-- fixed-width per band, because those labels are right-aligned and auto-sized -- "9:59" against
-- "10:00" shifts the whole row once a second.
function Format.clock(seconds: number): string
	local left = math.max(0, math.floor(seconds))
	local hours = left // 3600
	local minutes = (left % 3600) // 60
	if hours > 0 then
		return string.format("%d:%02d:%02d", hours, minutes, left % 60)
	end
	return string.format("%02d:%02d", minutes, left % 60)
end

return Format
