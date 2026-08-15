--!strict
--@title: RoleService
--[[@description:
	Owns who holds which staff role and publishes it as the replicated player `Role` attribute —
	the single thing the overhead plate (NameTagController) and the chat tag (ChatTagController)
	read. Effective role = the higher of the RoleConfig.Staff row and the profile grant, so a
	runtime grant can promote a player but never demote staff.

	Grants are the tag manager's write path (admin panel Roles tab, /tag). They persist on the
	profile and are re-checked here, never trusted from the caller.

	A player can also hide their tag (`RoleHidden`): the rank and its powers stay, but `Role` goes
	nil, so plate and chat prefix both vanish without either of them knowing about hiding.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Import = require(script:FindFirstAncestor("Services").Import)
local RoleConfig = Import("Config/RoleConfig")
local AdminAuth = require(script.Parent.AdminAuth)

local RoleService = {}

local ATTR = "Role"
local PATH = "Role"
local HIDE_ATTR = "RoleHidden"
local HIDE_PATH = "RoleHidden"

local function grantedRole(player: Player): string?
	local DataService = Import("DataService")
	local stored = DataService:Get(player, PATH)
	return if type(stored) == "string" and #stored > 0 then RoleConfig.resolve(stored) else nil
end

-- The one role nobody assigns: it is OWNERSHIP, read live off the pass. Asked rather than granted so
-- it can never drift -- there is no moment where a refund or a mis-fired grant leaves someone wearing
-- a tag they no longer paid for, and nothing has to remember to hand it out on join.
--
-- The VIP Bundle `replaces` VIP, so HasGamepass("VIP") answers true for bundle owners too and this
-- needs to know about one name.
local function ownsVip(player: Player): string?
	local ok, owns = pcall(function()
		return Import("MonetizationService"):HasGamepass(player, "VIP")
	end)
	return if ok and owns then "VIP" else nil
end

local function effectiveRole(player: Player): string?
	local staff = RoleConfig.staffRole(player.UserId)
	local granted = grantedRole(player)
	local best = if RoleConfig.rank(granted) > RoleConfig.rank(staff) then granted else staff
	-- VIP sits under every staff rank, so this can only ever fill an EMPTY tag: a Tester who buys VIP
	-- keeps reading TESTER rather than being demoted by a purchase.
	local vip = ownsVip(player)
	if RoleConfig.rank(vip) > RoleConfig.rank(best) then
		return vip
	end
	return best
end

local function storedHidden(player: Player): boolean
	local DataService = Import("DataService")
	return DataService:Get(player, HIDE_PATH) == true
end

-- Stamp what we can know right now. Called on join (staff list only — no profile yet) and again
-- once the profile lands, so a staff plate shows immediately instead of after the data round-trip.
local function refresh(player: Player)
	local hidden = storedHidden(player)
	player:SetAttribute(HIDE_ATTR, hidden or nil)
	player:SetAttribute(ATTR, if hidden then nil else effectiveRole(player))
end

-- Re-stamp one player. Public because ownership can move mid-session (a VIP pass bought, gifted, or
-- picked up by the join-time sync) and the tag is read live rather than stored.
function RoleService.refreshFor(player: Player)
	refresh(player)
end

function RoleService.roleOf(player: Player): string?
	local role = player:GetAttribute(ATTR)
	return if type(role) == "string" then role else nil
end

function RoleService.isHidden(player: Player): boolean
	return player:GetAttribute(HIDE_ATTR) == true
end

-- The rank a player would show if they weren't hiding — the tag manager's label, and the only way
-- to tell "hidden staff" from "nobody".
function RoleService.trueRoleOf(player: Player): string?
	return effectiveRole(player)
end

-- An assigner may only mint a role BELOW their own. Owner rank (and Studio, where every session is
-- already an admin) bypasses that — otherwise nobody could grant the first Owner.
-- Rank comes from the true role, not the attribute: hiding your tag must not cost you the powers
-- that go with it.
local function mayAssign(actor: Player, roleId: string?): boolean
	if not AdminAuth.isAdmin(actor) then return false end
	local bypass = RunService:IsStudio()
		or actor.UserId == game.CreatorId
		or RoleConfig.rank(effectiveRole(actor)) >= RoleConfig.rank("Owner")
		or RoleConfig.staffRole(actor.UserId) == "Owner"
	return RoleConfig.canAssign(effectiveRole(actor), roleId, bypass)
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

	local now = effectiveRole(target)
	local veil = if RoleService.isHidden(target) then " — hidden, so nothing shows" else ""
	if resolved and now ~= resolved then
		-- Staff outranks the grant; say so rather than reporting a change that didn't show.
		return true, string.format("granted %s to %s (still shows %s — staff rank is higher)%s",
			resolved, target.DisplayName, tostring(now), veil)
	end
	if resolved then
		return true, string.format("%s is now %s%s", target.DisplayName, resolved, veil)
	end
	return true, string.format("cleared %s's tag%s", target.DisplayName,
		if now then " (staff rank " .. now .. " remains)" else "")
end

-- Hiding is cosmetic and self-service: anyone may hide their own tag. Hiding someone ELSE's is a
-- moderation act, so it takes the same rank test as granting them their role.
function RoleService.setHidden(actor: Player, target: Player, hidden: boolean): (boolean, string)
	if actor ~= target and not mayAssign(actor, effectiveRole(target)) then
		return false, "you can't hide the tag of someone at or above your own rank"
	end

	local DataService = Import("DataService")
	if not DataService:GetProfile(target) then
		return false, string.format("%s's data isn't loaded yet", target.DisplayName)
	end
	DataService:Set(target, HIDE_PATH, hidden)
	refresh(target)

	local who = if actor == target then "your" else target.DisplayName .. "'s"
	if hidden then
		return true, string.format("%s tag is hidden", who)
	end
	local now = RoleService.roleOf(target)
	return true, string.format("%s tag is visible again%s", who,
		if now then " (" .. now .. ")" else " — but there's no rank to show")
end

function RoleService.toggleHidden(actor: Player, target: Player): (boolean, string)
	return RoleService.setHidden(actor, target, not RoleService.isHidden(target))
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
