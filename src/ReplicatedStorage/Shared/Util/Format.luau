local Format = {}

local SUFFIXES = { "", "k", "M", "B", "T", "Qa", "Qi", "Sx", "Sp", "Oc", "No", "Dc" }

function Format.Number(n)
	if n < 1000 then return tostring(math.floor(n)) end
	local i = math.floor(math.log10(n) / 3)
	local suffix = SUFFIXES[i + 1] or ("e" .. (i * 3))
	local value = n / (10 ^ (i * 3))
	return (string.format("%.1f", value):gsub("%.0$", "")) .. suffix
end

return Format
