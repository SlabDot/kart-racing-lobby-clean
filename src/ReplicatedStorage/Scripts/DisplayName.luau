--!strict
--@title: DisplayName
--[[@description: Clips player names to what the art can hold. Roblox allows 20-character usernames
	and 20-character display names, which overflow the leaderboard slots and the profile card. ]]

local DisplayName = {}

-- Chosen against the narrowest label that shows a name (the leaderboard slot's Displayname). The
-- ellipsis is part of the budget, so a clipped name is never wider than an unclipped 12-char one.
DisplayName.LIMIT = 12

function DisplayName.clip(name: string?, limit: number?): string
	local text = name or ""
	local max = limit or DisplayName.LIMIT
	if #text <= max then
		return text
	end
	return string.sub(text, 1, max - 1) .. "…"
end

-- "@name" for a username, clipped as one unit so the @ can't push it over.
function DisplayName.clipUser(username: string?, limit: number?): string
	return "@" .. DisplayName.clip(username, (limit or DisplayName.LIMIT) - 1)
end

return DisplayName
