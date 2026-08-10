--!strict
--@title: DisplayName
--[[@description: Clips player names to what the art can hold. Roblox allows 20-character usernames
	and 20-character display names, which overflow the leaderboard slots and the profile card.

	Also owns `forKart` — the ONE place that answers "whose kart is this". An AI racer has no Player
	behind its (negative) owner id and wears a rolled name instead; every surface that shows a racer
	must go through here, or bots show up as "Racer" on it. See docs/bots.md. ]]

local Players = game:GetService("Players")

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

-- (display, username) for a kart: the owning Player's, else the AI racer's rolled BotLabel / BotUser.
-- Unclipped -- the caller decides which budget applies. Both nil = a kart nobody has claimed yet
-- (OwnerUserId is stamped just after the model parents, so this is a real state for a frame or two).
function DisplayName.forKart(kart: Instance?): (string?, string?)
	if not kart then
		return nil, nil
	end
	local owner = kart:GetAttribute("OwnerUserId")
	if typeof(owner) == "number" then
		local player = Players:GetPlayerByUserId(owner)
		if player then
			return player.DisplayName, player.Name
		end
	end
	local label = kart:GetAttribute("BotLabel")
	local user = kart:GetAttribute("BotUser")
	return (if typeof(label) == "string" and #label > 0 then label else nil),
		(if typeof(user) == "string" and #user > 0 then user else nil)
end

-- The userId an AVATAR IMAGE for this kart is drawn from — the owner's, or for an AI racer wearing a
-- real account, that account's. 0 = nothing to draw (a generated name): callers must blank the image
-- rather than ask the thumbnail service for a negative id, which renders as a broken tile.
function DisplayName.avatarIdFor(kart: Instance?): number
	if not kart then
		return 0
	end
	local owner = kart:GetAttribute("OwnerUserId")
	if typeof(owner) == "number" and owner > 0 then
		return owner
	end
	local botId = kart:GetAttribute("BotUserId")
	return if typeof(botId) == "number" and botId > 0 then botId else 0
end

return DisplayName
