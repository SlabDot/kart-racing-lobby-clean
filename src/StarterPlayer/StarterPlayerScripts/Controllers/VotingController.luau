--@title: VotingController
--@author: wharkk
--@date: 04/23/26
--[[@description:
	Client side voting UI. Clones MapButtonTemplate (child of this
	controller) once per candidate and parents each copy under
	StarterGui.VotingUI.Panel.Buttons. Each card's Image, Name, and
	Tally children are filled from the server's OpenVote payload and
	live-updated on VoteUpdated. Clicking a card fires CastVote and
	transfers the vote.

	Expects in StarterGui:
		VotingUI (ScreenGui)
			Panel (Frame)
				Title (TextLabel)
				Timer (TextLabel)
				Buttons (Frame with UIListLayout)

	Expects as a child of this controller:
		MapButtonTemplate (TextButton)
			Image (ImageLabel)
			Name  (TextLabel)
			Tally (TextLabel)
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Shared
local Network = require(Shared.Network)

local SELECTED_COLOR = Color3.fromRGB(80, 160, 120)

local VotingController = {}

local player = Players.LocalPlayer
local screenGui: ScreenGui
local timerLabel: TextLabel
local buttonsFrame: Instance
local template: TextButton
local defaultColor: Color3
-- Set true only when every required GUI part resolved. Guards Start so a missing
-- VotingUI never blocks the client loader or errors at runtime.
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

function VotingController:Init()
	-- All lookups are time-bounded so a missing/half-built VotingUI disables this
	-- controller instead of infinite-yielding and stalling the whole module loader.
	-- The MapButtonTemplate now lives INSIDE the VotingUI ScreenGui (a Rojo-synced
	-- script can't carry child instances), found recursively.
	local playerGui = player:WaitForChild("PlayerGui")
	screenGui = playerGui:WaitForChild("VotingUI", 10) :: ScreenGui
	if not screenGui then
		warn("[VotingController] PlayerGui.VotingUI missing; voting UI disabled")
		return
	end
	local panel = screenGui:WaitForChild("Panel", 5)
	timerLabel = panel and panel:WaitForChild("Timer", 5) :: TextLabel
	buttonsFrame = panel and panel:WaitForChild("Buttons", 5)
	-- Card template lives in the shared ReplicatedStorage.Assets.Templates folder.
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local templates = assets and assets:FindFirstChild("Templates")
	template = templates and templates:FindFirstChild("MapButtonTemplate") :: TextButton
	if not timerLabel or not buttonsFrame or not template then
		warn("[VotingController] missing VotingUI.Panel.Timer/Buttons or ReplicatedStorage.Assets.Templates.MapButtonTemplate; voting UI disabled")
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
