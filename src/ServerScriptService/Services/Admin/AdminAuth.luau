--!strict
--@title: AdminAuth
--[[@description:
	Single source of truth for "is this player an admin?". Passes if Studio,
	game owner, or in ADMIN_USER_IDS. The replicated IsAdmin attribute is
	advisory UI sugar; every privileged remote re-checks server-side.

	NOTE: group-owned places set game.CreatorId to the GROUP id, not the
	owner's UserId, so the CreatorId check won't match — add your UserId to
	ADMIN_USER_IDS for a published group game.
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
	7425117907, -- Slabz91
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
