--!nonstrict
-- Format: tiny formatting helpers. Number suffixes (K/M/B/T/Qa/Qi/Sx/Sp/Oc/No/Dc),
-- short duration ("3m 42s"), comma-grouped integers, percentages, ordinal "1st/2nd".

local Format = {}

local SUFFIXES = { "", "K", "M", "B", "T", "Qa", "Qi", "Sx", "Sp", "Oc", "No", "Dc" }

function Format.Number(n: number, decimals: number?): string
	if n ~= n or n == math.huge or n == -math.huge then return tostring(n) end
	local d = decimals or 2
	local neg = n < 0
	n = math.abs(n)
	if n < 1000 then
		return (neg and "-" or "") .. tostring(math.floor(n + 0.5))
	end
	local idx = math.min(math.floor(math.log10(n) / 3), #SUFFIXES - 1)
	local scaled = n / (10 ^ (idx * 3))
	local str = string.format("%." .. d .. "f", scaled):gsub("%.?0+$", "")
	return (neg and "-" or "") .. str .. SUFFIXES[idx + 1]
end

function Format.Commas(n: number): string
	local s = tostring(math.floor(n))
	return (s:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", ""))
end

function Format.Duration(seconds: number): string
	seconds = math.max(0, math.floor(seconds))
	local d = math.floor(seconds / 86400)
	local h = math.floor((seconds % 86400) / 3600)
	local m = math.floor((seconds % 3600) / 60)
	local s = seconds % 60
	if d > 0 then return string.format("%dd %dh", d, h) end
	if h > 0 then return string.format("%dh %dm", h, m) end
	if m > 0 then return string.format("%dm %ds", m, s) end
	return string.format("%ds", s)
end

function Format.Clock(seconds: number): string
	seconds = math.max(0, math.floor(seconds))
	local m = math.floor(seconds / 60)
	local s = seconds % 60
	return string.format("%d:%02d", m, s)
end

function Format.Percent(x: number, decimals: number?): string
	local d = decimals or 0
	return string.format("%." .. d .. "f%%", x * 100)
end

function Format.Ordinal(n: number): string
	local mod100 = n % 100
	if mod100 >= 11 and mod100 <= 13 then return n .. "th" end
	local mod10 = n % 10
	if mod10 == 1 then return n .. "st"
	elseif mod10 == 2 then return n .. "nd"
	elseif mod10 == 3 then return n .. "rd"
	end
	return n .. "th"
end

return Format
