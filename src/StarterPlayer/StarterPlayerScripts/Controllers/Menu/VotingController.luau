--@title: VotingController
--@author: wharkk
--@date: 04/23/26
--[[@description: Client voting UI. Clones MapButtonTemplate per candidate from the OpenVote payload, live-updates tallies, fires CastVote on click. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)

local SELECTED_COLOR = Color3.fromRGB(20, 75, 100) -- cyan-tinted "your vote" highlight

local VotingController = {}

local player = Players.LocalPlayer
local screenGui: ScreenGui
local timerLabel: TextLabel
local buttonsFrame: Instance
local template: TextButton
local defaultColor: Color3
-- True only when every required GUI part resolved; guards Start against a missing VotingUI.
local enabled = false

local buttons: { [string]: { button: TextButton, tally: TextLabel } } = {}
local currentVote: string? = nil
local voteEndsAt: number? = nil

local function refreshSelection()
	for name, entry in buttons do
		entry.button.BackgroundColor3 = if name == currentVote then SELECTED_COLOR else defaultColor
	end
end

local function clearButtons()
	for _, child in buttonsFrame:GetChildren() do
		if child:IsA("GuiObject") then
			child:Destroy()
		end
	end
	buttons = {}
end

local function addCard(name: string, displayName: string, imageId: string)
	local card = template:Clone()
	card.Name = name
	card.Visible = true

	local nameLabel = card:FindFirstChild("Name") :: TextLabel
	local image = card:FindFirstChild("Image") :: ImageLabel
	local tally = card:FindFirstChild("Tally") :: TextLabel

	nameLabel.Text = displayName
	image.Image = imageId or ""
	tally.Text = "0 votes"

	card.Activated:Connect(function()
		currentVote = name
		Network:FireServer("CastVote", name)
		refreshSelection()
	end)

	card.Parent = buttonsFrame

	buttons[name] = { button = card, tally = tally }
end

local function onOpenVote(payload: any)
	clearButtons()
	currentVote = nil
	voteEndsAt = os.clock() + (payload.duration or 0)

	for _, cand in payload.candidates do
		addCard(cand.name, cand.displayName, cand.imageId or "")
	end

	refreshSelection()
	screenGui.Enabled = true
end

local function onVoteUpdated(tallies: any)
	for name, entry in buttons do
		local count = tallies[name] or 0
		entry.tally.Text = if count == 1 then "1 vote" else `{count} votes`
	end
end

local function onVoteResolved(_winner: string)
	screenGui.Enabled = false
	voteEndsAt = nil
	currentVote = nil
end

-- Procedural vote card used when ReplicatedStorage.Assets.Templates.
-- MapButtonTemplate is absent — an authored template is an upgrade, not a
-- requirement. Same child contract as addCard reads: Name / Image / Tally.
local function buildDefaultTemplate(): TextButton
	local card = Instance.new("TextButton")
	card.Name = "MapButtonTemplate"
	card.Size = UDim2.new(1, -8, 0, 64)
	card.BackgroundColor3 = Color3.fromRGB(18, 21, 28)
	card.BorderSizePixel = 0
	card.Text = ""
	card.AutoButtonColor = true
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 8)
	corner.Parent = card

	local image = Instance.new("ImageLabel")
	image.Name = "Image"
	image.Position = UDim2.new(0, 6, 0.5, -26)
	image.Size = UDim2.new(0, 52, 0, 52)
	image.BackgroundColor3 = Color3.fromRGB(20, 22, 30)
	image.BorderSizePixel = 0
	image.Parent = card
	local ic = Instance.new("UICorner")
	ic.CornerRadius = UDim.new(0, 6)
	ic.Parent = image

	local nameLabel = Instance.new("TextLabel")
	nameLabel.Name = "Name"
	nameLabel.BackgroundTransparency = 1
	nameLabel.Position = UDim2.new(0, 66, 0, 10)
	nameLabel.Size = UDim2.new(1, -74, 0, 22)
	nameLabel.Font = Enum.Font.GothamBold
	nameLabel.TextSize = 17
	nameLabel.TextColor3 = Color3.fromRGB(235, 238, 248)
	nameLabel.TextXAlignment = Enum.TextXAlignment.Left
	nameLabel.Parent = card

	local tally = Instance.new("TextLabel")
	tally.Name = "Tally"
	tally.BackgroundTransparency = 1
	tally.Position = UDim2.new(0, 66, 0, 34)
	tally.Size = UDim2.new(1, -74, 0, 18)
	tally.Font = Enum.Font.GothamMedium
	tally.TextSize = 13
	tally.TextColor3 = Color3.fromRGB(170, 175, 195)
	tally.TextXAlignment = Enum.TextXAlignment.Left
	tally.Parent = card

	return card
end

function VotingController:Init()
	-- Time-bounded lookups so a missing VotingUI disables this controller, not stalls the loader.
	local playerGui = player:WaitForChild("PlayerGui")
	screenGui = playerGui:WaitForChild("VotingUI", 10) :: ScreenGui
	if not screenGui then
		warn("[VotingController] PlayerGui.VotingUI missing; voting UI disabled")
		return
	end
	local panel = screenGui:WaitForChild("Panel", 5)
	timerLabel = panel and panel:WaitForChild("Timer", 5) :: TextLabel
	buttonsFrame = panel and panel:WaitForChild("Buttons", 5)
	-- Authored card template (optional) lives in ReplicatedStorage.Assets.Templates.
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local templates = assets and assets:FindFirstChild("Templates")
	template = templates and templates:FindFirstChild("MapButtonTemplate") :: TextButton
	if not template then
		template = buildDefaultTemplate()
	end
	if not timerLabel or not buttonsFrame then
		warn("[VotingController] missing VotingUI.Panel.Timer/Buttons; voting UI disabled")
		return
	end
	template.Visible = false
	defaultColor = template.BackgroundColor3
	enabled = true

	screenGui.Enabled = false
	timerLabel.Text = ""
end

function VotingController:Start()
	if not enabled then return end
	Network.OnClientEvent("OpenVote"):Connect(onOpenVote)
	Network.OnClientEvent("VoteUpdated"):Connect(onVoteUpdated)
	Network.OnClientEvent("VoteResolved"):Connect(onVoteResolved)

	task.spawn(function()
		while true do
			task.wait(0.25)
			if voteEndsAt and screenGui.Enabled then
				local remaining = math.max(0, math.floor(voteEndsAt - os.clock() + 0.5))
				timerLabel.Text = `{remaining}s`
			end
		end
	end)
end

return VotingController
