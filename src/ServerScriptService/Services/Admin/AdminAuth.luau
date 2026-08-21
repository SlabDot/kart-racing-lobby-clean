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
local ServerStorage = game:GetService("ServerStorage")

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

-- By userId, for judging ABSENT players (the /purgescan sweep must not strip staff profiles). No
-- Studio pass: that shortcut is about who is at the keyboard, not who is being judged.
function AdminAuth.isAdminUserId(userId: number): boolean
	if game.CreatorId ~= 0 and userId == game.CreatorId then return true end
	if RoleConfig.rank(RoleConfig.staffRole(userId)) >= RoleConfig.rank(ADMIN_MIN_ROLE) then
		return true
	end
	return table.find(EXTRA_ADMIN_USER_IDS, userId) ~= nil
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

-- THE PANEL IS DELIVERED, NOT SHIPPED. Authored under StarterGui it was 1105 instances copied into
-- every player's PlayerGui for a frame only staff can open — the single biggest thing in the UI that
-- almost nobody is eligible to see. It is staged in ServerStorage (which does not replicate) and
-- cloned in here, so an ordinary client never receives it at all. AdminPanel re-attaches off
-- DebugUI.ChildAdded when it lands.
local STAGING_FOLDER = "UIStaging"
local PANEL_NAME = "Admin"
local SCREEN_NAME = "DebugUI"
-- The screen itself still ships in StarterGui, so it arrives with the character rather than with us.
local SCREEN_WAIT = 30

local function deliverPanel(player: Player)
	local staging = ServerStorage:FindFirstChild(STAGING_FOLDER)
	local panel = staging and staging:FindFirstChild(PANEL_NAME)
	if not panel then
		warn(`[AdminAuth] ServerStorage.{STAGING_FOLDER}.{PANEL_NAME} is missing — no admin panel to deliver`)
		return
	end
	local gui = player:WaitForChild("PlayerGui", SCREEN_WAIT)
	local screen = gui and gui:WaitForChild(SCREEN_NAME, SCREEN_WAIT)
	if not screen then
		warn(`[AdminAuth] {player.Name} never got PlayerGui.{SCREEN_NAME}; admin panel not delivered`)
		return
	end
	if screen:FindFirstChild(PANEL_NAME) then
		return -- a rejoin into the same PlayerGui, or two marks racing
	end
	panel:Clone().Parent = screen
end

local function mark(player: Player)
	local admin = AdminAuth.isAdmin(player)
	player:SetAttribute("IsAdmin", admin)
	if admin then
		task.spawn(deliverPanel, player) -- yields on PlayerGui; mark() is called in a loop below
	end
end

function AdminAuth:Start()
	Players.PlayerAdded:Connect(mark)
	for _, p in Players:GetPlayers() do
		mark(p)
	end
end

return AdminAuth
