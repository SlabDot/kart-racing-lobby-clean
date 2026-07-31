--!strict
--@title: RoleService
--[[@description:
	Owns who holds which staff role and publishes it as the replicated player `Role` attribute —
	the single thing the overhead plate (NameTagController) and the chat tag (ChatTagController)
	read. Effective role = the higher of the RoleConfig.Staff row and the profile grant, so a
	runtime grant can promote a player but never demote staff.

	Grants are the tag manager's write path (admin panel Roles tab, /tag). They persist on the
	profile and are re-checked here, never trusted from the caller.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Import = require(script:FindFirstAncestor("Services").Import)
local RoleConfig = Import("Config/RoleConfig")
local AdminAuth = require(script.Parent.AdminAuth)

local RoleService = {}

local ATTR = "Role"
local PATH = "Role"

local function grantedRole(player: Player): string?
	local DataService = Import("DataService")
	local stored = DataService:Get(player, PATH)
	return if type(stored) == "string" and #stored > 0 then RoleConfig.resolve(stored) else nil
end

local function effectiveRole(player: Player): string?
	local staff = RoleConfig.staffRole(player.UserId)
	local granted = grantedRole(player)
	if RoleConfig.rank(granted) > RoleConfig.rank(staff) then return granted end
	return staff
end

-- Stamp what we can know right now. Called on join (staff list only — no profile yet) and again
-- once the profile lands, so a staff plate shows immediately instead of after the data round-trip.
local function refresh(player: Player)
	player:SetAttribute(ATTR, effectiveRole(player))
end

function RoleService.roleOf(player: Player): string?
	local role = player:GetAttribute(ATTR)
	return if type(role) == "string" then role else nil
end

-- An assigner may only mint a role BELOW their own. Owner rank (and Studio, where every session is
-- already an admin) bypasses that — otherwise nobody could grant the first Owner.
local function mayAssign(actor: Player, roleId: string?): boolean
	if not AdminAuth.isAdmin(actor) then return false end
	local bypass = RunService:IsStudio()
		or actor.UserId == game.CreatorId
		or RoleConfig.rank(RoleService.roleOf(actor)) >= RoleConfig.rank("Owner")
		or RoleConfig.staffRole(actor.UserId) == "Owner"
	return RoleConfig.canAssign(RoleService.roleOf(actor), roleId, bypass)
end

-- roleId nil clears the grant. Returns ok + a one-line summary for the caller's status line.
function RoleService.assign(actor: Player, target: Player, roleId: string?): (boolean, string)
	local resolved = if roleId then RoleConfig.resolve(roleId) else nil
	if roleId and not resolved then
		return false, string.format("unknown role %q", tostring(roleId))
	end
	if not mayAssign(actor, resolved) then
		return false, "you can't grant a role at or above your own"
	end

	local DataService = Import("DataService")
	if not DataService:GetProfile(target) then
		return false, string.format("%s's data isn't loaded yet", target.DisplayName)
	end
	DataService:Set(target, PATH, resolved or "")
	refresh(target)

	local now = RoleService.roleOf(target)
	if resolved and now ~= resolved then
		-- Staff outranks the grant; say so rather than reporting a change that didn't show.
		return true, string.format("granted %s to %s (still shows %s — staff rank is higher)",
			resolved, target.DisplayName, tostring(now))
	end
	if resolved then
		return true, string.format("%s is now %s", target.DisplayName, resolved)
	end
	return true, string.format("cleared %s's tag%s", target.DisplayName,
		if now then " (staff rank " .. now .. " remains)" else "")
end

function RoleService:Init() end

function RoleService:Start()
	local DataService = Import("DataService")

	Players.PlayerAdded:Connect(refresh)
	for _, p in Players:GetPlayers() do
		refresh(p)
	end
	DataService.ProfileLoaded:Connect(refresh)
end

return RoleService
