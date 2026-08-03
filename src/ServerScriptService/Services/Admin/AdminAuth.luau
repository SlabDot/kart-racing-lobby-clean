--!strict
--@title: AdminAuth
--[[@description:
	Single source of truth for "is this player an admin?". Passes if Studio, game owner, on the
	permanent staff list at RoleConfig.Staff (at ADMIN_MIN_ROLE or above), or in EXTRA_ADMIN_USER_IDS.
	The replicated IsAdmin attribute is advisory UI sugar; every privileged remote re-checks
	server-side.

	Staff is read from RoleConfig rather than copied here: this file used to hold its own list of the
	same six ids, so adding someone meant two edits and forgetting one was silent. Only the
	code-level Staff table counts — a runtime /tag grant lives on the profile and is cosmetic
	(docs/roles-and-tags.md); it must never hand out the chaos panel.

	NOTE: group-owned places set game.CreatorId to the GROUP id, not the owner's UserId, so the
	CreatorId check won't match — staff comes from RoleConfig.Staff there.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local RoleConfig = require(ReplicatedStorage.Config.RoleConfig)

-- Lowest staff rank that also gets admin powers. A Tester belongs on the staff list for the tag
-- without being handed the abuse panel, so the bar sits above them.
local ADMIN_MIN_ROLE = "Manager"

-- Admins who are NOT staff (no tag, no RoleConfig row). Normally empty.
local EXTRA_ADMIN_USER_IDS: { number } = {}

-- Kick and ban reach past this server and a ban is not undoable from the panel, so they sit above
-- the chaos gate rather than on it.
local MODERATE_MIN_ROLE = "LeadDeveloper"

local AdminAuth = {}

function AdminAuth.isAdmin(player: Player): boolean
	if RunService:IsStudio() then return true end
	if game.CreatorId ~= 0 and player.UserId == game.CreatorId then return true end
	if RoleConfig.rank(RoleConfig.staffRole(player.UserId)) >= RoleConfig.rank(ADMIN_MIN_ROLE) then
		return true
	end
	for _, id in EXTRA_ADMIN_USER_IDS do
		if id == player.UserId then return true end
	end
	return false
end

function AdminAuth.canModerate(player: Player): boolean
	if RunService:IsStudio() then return true end
	if game.CreatorId ~= 0 and player.UserId == game.CreatorId then return true end
	return RoleConfig.rank(RoleConfig.staffRole(player.UserId)) >= RoleConfig.rank(MODERATE_MIN_ROLE)
end

-- Strictly above, never equal: two Lead Devs must not be able to ban each other, and nobody
-- moderates the place owner.
function AdminAuth.outranks(actor: Player, victimId: number): boolean
	if victimId == actor.UserId then return false end
	if game.CreatorId ~= 0 and victimId == game.CreatorId then return false end
	if game.CreatorId ~= 0 and actor.UserId == game.CreatorId then return true end
	return RoleConfig.rank(RoleConfig.staffRole(actor.UserId))
		> RoleConfig.rank(RoleConfig.staffRole(victimId))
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
