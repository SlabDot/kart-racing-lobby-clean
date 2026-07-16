--@title: PartyController
--[[@description:
	Drives the party strip beside the PLAY button (LobbyHUD.Dock.PartyStrip): the
	PlayerViewer circle is always you, then one avatar circle per other party member, then a single
	(+) invite while the party has room. (+) opens Roblox's native friend invite carrying LaunchData
	"party=<leaderId>" so a friend who joins is auto-added (PartyService). Incoming in-server invites
	show an Accept/Decline prompt. Reads PartyState to repaint. Missing GUI disables it.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local SocialService = game:GetService("SocialService")

local Network = require(ReplicatedStorage.Scripts.Network)
local Controllers = script:FindFirstAncestor("Controllers")
local UIAnim = require(Controllers:WaitForChild("Shared"):WaitForChild("UIAnim"))
local UI = require(Controllers:WaitForChild("Shared"):WaitForChild("UI"))

local PartyController = {}

local player = Players.LocalPlayer

local DEFAULT_MAX = 5 -- until the first PartyState lands (mirrors PartyService.MAX_PARTY)

local youViewer: GuiObject? -- PlayerViewer frame; your headshot fills its MainCircle
local addSlots: { ImageButton } = {}
local slotEmpty: { [ImageButton]: boolean } = {}
local currentMax = DEFAULT_MAX

local prompt: Frame?
local promptLabel: TextLabel?
local acceptButton: GuiButton?
local declineButton: GuiButton?

local leaderId = player.UserId -- whose party we're in (defaults to our own)
local pendingFrom: number? = nil

local function headshotUrl(userId: number): string
	return `rbxthumb://type=AvatarHeadShot&id={userId}&w=150&h=150`
end

-- The player's headshot lives INSIDE the styled MainCircle (a CanvasGroup that clips + rounds it)
-- when the host has one, else directly on the host with its own round corner (the (+) member slots).
local function ensureHeadshot(host: GuiObject, sizeScale: number): ImageLabel
	local circle = host:FindFirstChild("MainCircle")
	local target = if circle and circle:IsA("GuiObject") then circle else host
	-- The authored MainCircle is a CanvasGroup with a black-multiply UIGradient meant for an empty
	-- disc; on a CanvasGroup that gradient tints the whole group, so it would crush the avatar to
	-- black. The avatar is the content now, so drop the decorative overlay.
	if target ~= host then
		local grad = target:FindFirstChildWhichIsA("UIGradient")
		if grad then
			grad.Enabled = false
		end
	end
	local img = target:FindFirstChild("Headshot") :: ImageLabel?
	if not img then
		img = Instance.new("ImageLabel")
		img.Name = "Headshot"
		img.BackgroundTransparency = 1
		img.AnchorPoint = Vector2.new(0.5, 0.5)
		img.Position = UDim2.fromScale(0.5, 0.5)
		img.Size = UDim2.fromScale(sizeScale, sizeScale)
		img.ScaleType = Enum.ScaleType.Crop
		img.ZIndex = 5
		-- The MainCircle CanvasGroup already masks children round; only round ourselves when we don't have it.
		if target == host then
			local corner = Instance.new("UICorner")
			corner.CornerRadius = UDim.new(1, 0)
			corner.Parent = img
		end
		img.Parent = target
	end
	return img
end

local function fillSlot(slot: ImageButton, userId: number)
	local img = ensureHeadshot(slot, 1)
	img.Image = headshotUrl(userId)
	img.Visible = true
	local icon = slot:FindFirstChild("AddIcon")
	if icon and icon:IsA("GuiObject") then
		icon.Visible = false
	end
	slotEmpty[slot] = false
end

-- The lone (+) invite slot: no headshot, the authored AddIcon shows through.
local function inviteSlot(slot: ImageButton)
	local img = slot:FindFirstChild("Headshot")
	if img and img:IsA("GuiObject") then
		img.Visible = false
	end
	local icon = slot:FindFirstChild("AddIcon")
	if icon and icon:IsA("GuiObject") then
		icon.Visible = true
	end
	slotEmpty[slot] = true
end

local function paint(members: { number })
	if youViewer then
		-- Fill the circle like the member slots (fillSlot uses 1) so your headshot matches theirs.
		ensureHeadshot(youViewer, 1).Image = headshotUrl(player.UserId)
	end

	local others: { number } = {}
	for _, uid in members do
		if uid ~= player.UserId then
			table.insert(others, uid)
		end
	end

	-- You + one avatar circle per other member + a single (+) while there's room — never more
	-- than currentMax circles total (you count as one), so a full party is all avatars, no (+).
	local memberCap = math.min(currentMax - 1, #addSlots) -- add slots left after your circle
	local used = 0
	for _, uid in others do
		if used >= memberCap then
			break
		end
		used += 1
		local slot = addSlots[used]
		slot.Visible = true
		fillSlot(slot, uid)
	end
	if used < memberCap and 1 + #others < currentMax then
		used += 1
		local slot = addSlots[used]
		slot.Visible = true
		inviteSlot(slot)
	end
	for i = used + 1, #addSlots do
		addSlots[i].Visible = false
	end
end

local function onPartyState(payload: any)
	if type(payload) ~= "table" then
		return
	end
	leaderId = if typeof(payload.leaderId) == "number" then payload.leaderId else player.UserId
	if typeof(payload.max) == "number" then
		currentMax = payload.max
	end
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
	player:WaitForChild("PlayerGui")
	local gui = UI.wait("LobbyHUD", 10) -- the party dock is merged into LobbyHUD now
	local strip = gui and gui:FindFirstChild("PartyStrip", true)
	if not (gui and strip) then
		warn("[PartyController] LobbyHUD.PartyStrip missing; party strip disabled")
		return
	end

	youViewer = strip:FindFirstChild("PlayerViewer") :: GuiObject?

	for i = 1, 8 do
		local s = strip:FindFirstChild("Add" .. i)
		if s and s:IsA("ImageButton") then
			table.insert(addSlots, s)
		end
	end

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
	if #addSlots == 0 and not youViewer then
		return
	end
	for _, slot in addSlots do
		UIAnim.bindButton(slot)
		slot.Activated:Connect(function()
			if slotEmpty[slot] then
				invite()
			end
		end)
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
