--!strict
--@title: ItemStatsConfig
--[[@description:
	The per-kart / per-ability stat sheet: which rows the garage's Stats panel shows, in what order,
	and how each number reads. Server writers (ItemStatsService) key off `key`; the client resolves a
	row's value from the profile and formats it by `unit`.

	Adding a stat is one row here plus one writer call — the panel is a rebuild of this list.
]]

local IconConfig = require(script.Parent.IconConfig)

-- Same pair as LeaderboardConfig.Boards: `image` is the uploaded art, `icon` the glyph shown when a
-- row has none. Most rows are glyph-only for now — the shopping list is at the bottom of this file,
-- so landing an upload is one field here rather than a hunt.
export type Row = {
	key: string,
	icon: string,
	image: string?,
	title: string,
	unit: string, -- see format() below
}

local ItemStatsConfig = {}

-- level / xp / winRate / hitRate carry no stored key: the client derives them (GarageStats.values).
ItemStatsConfig.Kart = {
	{ key = "level", icon = "🏅", image = IconConfig.LEVEL, title = "Level", unit = "plain" },
	{ key = "xp", icon = "✨", image = IconConfig.STAR, title = "XP", unit = "plain" },
	{ key = "races", icon = "🏁", image = IconConfig.RACES, title = "Races", unit = "count" },
	{ key = "wins", icon = "🏆", image = IconConfig.TROPHY, title = "Wins", unit = "count" },
	{ key = "winRate", icon = "📈", image = IconConfig.RATE, title = "Win Rate", unit = "percent" },
	{ key = "podiums", icon = "🥉", image = IconConfig.PODIUM, title = "Podiums", unit = "count" },
	{ key = "bestPos", icon = "🥇", title = "Best Finish", unit = "ordinal" },
	{ key = "laps", icon = "🔄", image = IconConfig.LAPS, title = "Laps", unit = "count" },
	{ key = "distance", icon = "🛣️", image = IconConfig.DISTANCE, title = "Distance", unit = "distance" },
	-- NOT IconConfig.LIGHTNING, though it is free: it is a bolt, and so is the Volts mark four rows
	-- down. Two bolts in one list read as the same stat twice.
	{ key = "topSpeed", icon = "💨", image = IconConfig.SPEED, title = "Top Speed", unit = "speed" },
	{ key = "driveTime", icon = "⏱️", image = IconConfig.HOURGLASS, title = "Time Driven", unit = "time" },
	{ key = "driftTime", icon = "🌀", image = IconConfig.DRIFT, title = "Drift Time", unit = "time" },
	{ key = "airTime", icon = "🪂", image = IconConfig.AIR_TIME, title = "Air Time", unit = "time" },
	{ key = "bumps", icon = "💥", image = IconConfig.BUMP, title = "Bumps", unit = "count" },
	{ key = "casts", icon = "❓", title = "Abilities Used", unit = "count" },
	{ key = "hits", icon = "🎯", title = "Hits Landed", unit = "count" },
	{ key = "hitsTaken", icon = "🛡️", image = IconConfig.SHIELD, title = "Hits Taken", unit = "count" },
	{ key = "volts", icon = IconConfig.VOLTS_GLYPH, image = IconConfig.VOLTS, title = "Volts Earned", unit = "count" },
} :: { Row }

ItemStatsConfig.Ability = {
	{ key = "races", icon = "🏁", image = IconConfig.RACES, title = "Races Equipped", unit = "count" },
	{ key = "wins", icon = "🏆", image = IconConfig.TROPHY, title = "Wins With It", unit = "count" },
	{ key = "winRate", icon = "📈", image = IconConfig.RATE, title = "Win Rate", unit = "percent" },
	{ key = "casts", icon = "❓", title = "Times Used", unit = "count" },
	{ key = "hits", icon = "🎯", title = "Racers Hit", unit = "count" },
	-- The same mark as Win Rate above: two rates are one idea, and the sheets never show both rows.
	{ key = "hitRate", icon = "📊", image = IconConfig.RATE, title = "Hit Rate", unit = "percent" },
	{ key = "hitsTaken", icon = "🛡️", image = IconConfig.SHIELD, title = "Times Hit By It", unit = "count" },
} :: { Row }

function ItemStatsConfig.rows(scope: string): { Row }
	return if scope == "ability" then ItemStatsConfig.Ability else ItemStatsConfig.Kart
end

local Format = require(game:GetService("ReplicatedStorage"):WaitForChild("Scripts"):WaitForChild("Format"))

local function thousands(n: number): string
	return Format.comma(n)
end

local ORDINAL_SUFFIX = { "st", "nd", "rd" }

local function ordinal(n: number): string
	local tens = n % 100
	local suffix = if tens >= 11 and tens <= 13 then "th" else (ORDINAL_SUFFIX[n % 10] or "th")
	return tostring(n) .. suffix
end

-- Seconds -> the two biggest units that fit. A stat sheet is read at a glance, so "2h 14m" beats
-- "2h 14m 08s".
local function duration(seconds: number): string
	local s = math.floor(seconds)
	if s < 60 then
		return `{s}s`
	end
	local m = math.floor(s / 60)
	if m < 60 then
		return `{m}m {s % 60}s`
	end
	local h = math.floor(m / 60)
	return `{h}h {m % 60}m`
end

-- One stud is treated as one metre everywhere in this game (see KartHUD's UNIT_TEXT), so studs/s
-- reads straight out as km/h and studs as metres.
function ItemStatsConfig.format(unit: string, value: number): string
	if unit == "time" then
		return duration(value)
	elseif unit == "distance" then
		if value < 1000 then
			return `{math.floor(value)} m`
		end
		return string.format("%.1f km", value / 1000)
	elseif unit == "speed" then
		return `{math.floor(value + 0.5)} km/h`
	elseif unit == "percent" then
		return `{math.floor(value * 100 + 0.5)}%`
	elseif unit == "ordinal" then
		return if value <= 0 then "—" else ordinal(math.floor(value))
	elseif unit == "count" then
		return thousands(value)
	end
	-- Grouped, not tostring: an unlisted unit is still a number a player reads, and this fallback is
	-- what a new stat row gets before anyone gives it a unit.
	return thousands(value)
end

--[[ ART STILL NEEDED — every row above with no `image` is drawing an emoji. A row's glyph is a
	placeholder, not a decision:

	  first-place medal   bestPos          -- the podium mark landed; this is the other half of that pair
	  xp spark            xp
	  ability burst       casts  (both sheets) -- drawing a "?" until then: the ability it counts is unknown
	  crosshair           hits   (both sheets)

	4 marks left. IconConfig.LIGHTNING, .GIFT and .PREMIUM are the glyphs we own that no row here wants.
]]

return ItemStatsConfig
