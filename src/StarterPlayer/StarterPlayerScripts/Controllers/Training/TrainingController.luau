--@title: TrainingController
--[[@description: Client-side training HUD. While the server reports the player is in the
	training area (TrainingState), shows the key-hint bar ([M] Kart / [T] Ability / [L]
	Leave); pressing L fires TrainingLeave and M/Switch-Kart context is set. The on-screen
	exit button is the lobby toggle (TrainingButtonController), not this bar. ]]

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)

local InteractionController = require(script.Parent.Parent.InteractionController)

local TrainingController = {}

local player = Players.LocalPlayer
local inTraining = false
local gui: ScreenGui? = nil

local LEAVE_KEY = Enum.KeyCode.L

-- Lobby chrome (hotbar/tasks/etc.) is hidden centrally by the UI module, keyed off the
-- InTraining attribute — see Controllers/UIController + Scripts/UI.

local function buildGui(): ScreenGui
	local screen = Instance.new("ScreenGui")
	screen.Name = "TrainingHud"
	screen.ResetOnSpawn = false
	screen.IgnoreGuiInset = true
	screen.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	screen.Enabled = false

	local hint = Instance.new("TextLabel")
	hint.Name = "Hint"
	hint.AnchorPoint = Vector2.new(0.5, 1)
	hint.Position = UDim2.new(0.5, 0, 1, -28)
	hint.Size = UDim2.fromOffset(260, 18)
	hint.BackgroundTransparency = 1
	hint.Text = "[M] Kart   [T] Ability   [L] Leave"
	hint.TextColor3 = Color3.fromRGB(220, 220, 220)
	hint.TextScaled = true
	hint.Font = Enum.Font.Gotham
	hint.Parent = screen

	return screen
end

local function setInTraining(state: boolean)
	inTraining = state
	if gui then
		gui.Enabled = state
	end
	-- While training, M switches kart (handled by KartSwitchPanel + InteractionController).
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
