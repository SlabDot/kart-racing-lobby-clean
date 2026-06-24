--@title: TrainingController
--[[@description: Client-side training HUD. While the server reports the player is in
	the training area (TrainingState), shows a Leave button + hint; pressing M or the
	button fires TrainingLeave to exit. Built in code — no authored ScreenGui. ]]

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)

local InteractionController = require(script.Parent.InteractionController)

local TrainingController = {}

local player = Players.LocalPlayer
local inTraining = false
local gui: ScreenGui? = nil

local LEAVE_KEY = Enum.KeyCode.M

-- Lobby HUD ScreenGuis hidden while in the training area (restored on leave).
local LOBBY_HUDS = { "LobbyHUD", "LobbyInfoHud" }
local function setLobbyHudVisible(visible: boolean)
	local pg = player:FindFirstChild("PlayerGui")
	if not pg then
		return
	end
	for _, name in LOBBY_HUDS do
		local screen = pg:FindFirstChild(name)
		if screen and screen:IsA("ScreenGui") then
			screen.Enabled = visible
		end
	end
end

local function buildGui(): ScreenGui
	local screen = Instance.new("ScreenGui")
	screen.Name = "TrainingHud"
	screen.ResetOnSpawn = false
	screen.IgnoreGuiInset = true
	screen.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	screen.Enabled = false

	local container = Instance.new("Frame")
	container.Name = "LeaveBar"
	container.AnchorPoint = Vector2.new(0.5, 1)
	container.Position = UDim2.new(0.5, 0, 1, -28)
	container.Size = UDim2.fromOffset(280, 64)
	container.BackgroundTransparency = 1
	container.Parent = screen

	local button = Instance.new("TextButton")
	button.Name = "LeaveButton"
	button.AnchorPoint = Vector2.new(0.5, 0)
	button.Position = UDim2.new(0.5, 0, 0, 0)
	button.Size = UDim2.fromOffset(220, 40)
	button.BackgroundColor3 = Color3.fromRGB(225, 64, 64)
	button.AutoButtonColor = true
	button.Text = "Leave Training"
	button.TextColor3 = Color3.fromRGB(255, 255, 255)
	button.TextScaled = true
	button.Font = Enum.Font.GothamBold
	button.Parent = container
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 8)
	corner.Parent = button
	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0, 8)
	pad.PaddingBottom = UDim.new(0, 8)
	pad.Parent = button

	local hint = Instance.new("TextLabel")
	hint.Name = "Hint"
	hint.AnchorPoint = Vector2.new(0.5, 1)
	hint.Position = UDim2.new(0.5, 0, 1, 0)
	hint.Size = UDim2.fromOffset(260, 18)
	hint.BackgroundTransparency = 1
	hint.Text = "[Q] Kart   [T] Ability   [M] Leave"
	hint.TextColor3 = Color3.fromRGB(220, 220, 220)
	hint.TextScaled = true
	hint.Font = Enum.Font.Gotham
	hint.Parent = container

	button.Activated:Connect(function()
		Network:FireServer("TrainingLeave")
	end)

	return screen
end

local function setInTraining(state: boolean)
	inTraining = state
	if gui then
		gui.Enabled = state
	end
	setLobbyHudVisible(not state) -- hide the lobby HUD while training
	-- While training, Q switches kart (handled by KartSwitchPanel + InteractionController).
	InteractionController.setContext("trainKart", if state then "Switch Kart" else nil, "kart-switch")
end

function TrainingController:Init()
	gui = buildGui()
	gui.Parent = player:WaitForChild("PlayerGui")
end

function TrainingController:Start()
	Network.OnClientEvent("TrainingState"):Connect(setInTraining)

	UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed or not inTraining then
			return
		end
		if input.KeyCode == LEAVE_KEY then
			Network:FireServer("TrainingLeave")
		end
	end)
end

return TrainingController
