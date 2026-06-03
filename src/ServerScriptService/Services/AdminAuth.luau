--!strict
--@title: AdminAuth
--[[@description:
	Single source of truth for "is this player an admin?". Both the chat
	command interface (KartService/AdminCommands) and the chaos panel
	(AdminActions.AdminActionRequest) gate on this so there's exactly one
	allowlist to maintain instead of divergent copies.

	Access (any one passes):
	  * RunService:IsStudio() — Studio test sessions are always permitted.
	  * game.CreatorId == player.UserId — the game owner (user-owned places).
	  * ADMIN_USER_IDS — hardcoded allowlist below.

	NOTE: group-owned places set game.CreatorId to the GROUP id, not the
	owner's UserId, so the CreatorId check won't match there — add your
	UserId to ADMIN_USER_IDS for a published group game.

	On Start we stamp `player.IsAdmin` (a replicated attribute) so the
	client can decide whether to even build the abuse panel. The attribute
	is advisory UI sugar only; every privileged remote re-checks isAdmin
	server-side, so spoofing the attribute client-side buys nothing.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

-- Fill with your UserId(s) to allow admin use in a published place.
local ADMIN_USER_IDS: { number } = {
	4859807019, -- Armin (eu)
	240209010, -- denis
	5662903226, -- sunder
	593445707, -- Ghosti
	158174020, -- Catalinz9
}

local AdminAuth = {}

function AdminAuth.isAdmin(player: Player): boolean
	if RunService:IsStudio() then return true end
	if game.CreatorId ~= 0 and player.UserId == game.CreatorId then return true end
	for _, id in ADMIN_USER_IDS do
		if id == player.UserId then return true end
	end
	return false
end

local function mark(player: Player)
	player:SetAttribute("IsAdmin", AdminAuth.isAdmin(player))
end

function AdminAuth:Start()
	Players.PlayerAdded:Connect(mark)
	for _, p in Players:GetPlayers() do
		mark(p)
	end
end

return AdminAuth
