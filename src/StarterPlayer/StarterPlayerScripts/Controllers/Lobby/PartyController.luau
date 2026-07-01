--@title: PartyController
--[[@description:
	Drives the party strip beside the PLAY button (PlayerGui.PlayMenu.Dock.PartyStrip): up to 3
	avatar slots (slot 1 is always you) and a (+) invite button. (+) opens Roblox's native friend
	invite carrying LaunchData "party=<leaderId>" so a friend who joins is auto-added to the party
	(PartyService). Incoming in-server invites show an Accept/Decline prompt. Reads PartyState to
	repaint the avatars. Missing GUI disables it.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local SocialService = game:GetService("SocialService")

local Network = require(ReplicatedStorage.Scripts.Network)
local UIAnim = require(script.Parent.Parent:WaitForChild("Scripts"):WaitForChild("UIAnim"))

local PartyController = {}

local player = Players.LocalPlayer

local slots: { ImageLabel } = {}
local inviteButton: GuiButton?
local prompt: Frame?
local promptLabel: TextLabel?
local acceptButton: GuiButton?
local declineButton: GuiButton?

local leaderId = player.UserId -- whose party we're in (defaults to our own)
local pendingFrom: number? = nil
local thumbCache: { [number]: string } = {}

local function thumbFor(slot: ImageLabel, userId: number)
	local cached = thumbCache[userId]
	if cached then
		slot.Image = cached
		return
	end
	task.spawn(function()
		local ok, content = pcall(function()
			return Players:GetUserThumbnailAsync(userId, Enum.ThumbnailType.HeadShot, Enum.ThumbnailSize.Size100x100)
		end)
		if ok and content then
			thumbCache[userId] = content
			slot.Image = content
		end
	end)
end

local function paint(members: { number })
	-- Always show ourselves first.
	local order: { number } = { player.UserId }
	for _, uid in members do
		if uid ~= player.UserId then
			table.insert(order, uid)
		end
	end
	for i, slot in slots do
		local uid = order[i]
		slot.Visible = true
		if uid then
			thumbFor(slot, uid)
		else
			slot.Image = ""
		end
	end
end

local function onPartyState(payload: any)
	if type(payload) ~= "table" then
		return
	end
	leaderId = if typeof(payload.leaderId) == "number" then payload.leaderId else player.UserId
	local members: { number } = {}
	if type(payload.members) == "table" then
		for _, m in payload.members do
			if type(m) == "table" and typeof(m.userId) == "number" then
				table.insert(members, m.userId)
			end
		end
	end
	paint(members)
end

local function hidePrompt()
	pendingFrom = nil
	if prompt then
		prompt.Visible = false
	end
end

local function onInvited(payload: any)
	if type(payload) ~= "table" or typeof(payload.fromUserId) ~= "number" then
		return
	end
	pendingFrom = payload.fromUserId
	if promptLabel then
		promptLabel.Text = `🎉 {payload.fromName or "A player"} invited you to their party`
	end
	if prompt then
		UIAnim.popIn(prompt)
	end
	-- Auto-dismiss a stale prompt.
	local mine = pendingFrom
	task.delay(20, function()
		if pendingFrom == mine then
			hidePrompt()
		end
	end)
end

local function respond(accept: boolean)
	if pendingFrom then
		Network:FireServer("PartyInviteResponse", { fromUserId = pendingFrom, accept = accept })
	end
	hidePrompt()
end

local function invite()
	-- Native friend invite (out-of-server). LaunchData links the joiner to our party leader.
	local ok = pcall(function()
		local options = Instance.new("ExperienceInviteOptions")
		pcall(function()
			options.LaunchData = "party=" .. tostring(leaderId)
		end)
		SocialService:PromptGameInvite(player, options)
	end)
	if not ok then
		pcall(function()
			SocialService:PromptGameInvite(player)
		end)
	end

	-- In-server convenience + the Studio-testable path: directly invite another player present.
	if RunService:IsStudio() then
		for _, other in Players:GetPlayers() do
			if other ~= player then
				Network:FireServer("PartyInviteRequest", { targetUserId = other.UserId })
				break
			end
		end
	end
end

function PartyController:Init()
	local gui = player:WaitForChild("PlayerGui"):WaitForChild("PlayMenu", 10) :: ScreenGui?
	local strip = gui and gui:FindFirstChild("PartyStrip", true)
	if not (gui and strip) then
		warn("[PartyController] PlayMenu.PartyStrip missing; party strip disabled")
		return
	end
	for i = 1, 3 do
		local s = strip:FindFirstChild("Slot" .. i)
		if s and s:IsA("ImageLabel") then
			table.insert(slots, s)
		end
	end
	inviteButton = strip:FindFirstChild("InviteButton") :: GuiButton?

	prompt = gui:FindFirstChild("InvitePrompt", true) :: Frame?
	if prompt then
		promptLabel = prompt:FindFirstChild("Label") :: TextLabel?
		acceptButton = prompt:FindFirstChild("AcceptButton") :: GuiButton?
		declineButton = prompt:FindFirstChild("DeclineButton") :: GuiButton?
		prompt.Visible = false
	end

	paint({ player.UserId })
end

function PartyController:Start()
	if #slots == 0 then
		return
	end
	if inviteButton then
		UIAnim.bindButton(inviteButton)
		inviteButton.Activated:Connect(invite)
	end
	if acceptButton then
		UIAnim.bindButton(acceptButton)
		acceptButton.Activated:Connect(function() respond(true) end)
	end
	if declineButton then
		UIAnim.bindButton(declineButton)
		declineButton.Activated:Connect(function() respond(false) end)
	end

	Network.OnClientEvent("PartyState"):Connect(onPartyState)
	Network.OnClientEvent("PartyInvited"):Connect(onInvited)
end

return PartyController
