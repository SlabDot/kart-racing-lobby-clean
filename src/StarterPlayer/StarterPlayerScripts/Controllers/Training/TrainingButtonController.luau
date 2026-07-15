--@title: TrainingButtonController
--[[@description: The lobby "Go to Training" toggle below the daily tasks (PlayerGui.
	TrainingButton.Action). Reflects TrainingState: out of training it enters (TrainingEnter),
	in training it exits (TrainingLeave). Its own ScreenGui so it stays visible while the lobby
	chrome is hidden during training. Layout authored in Studio; missing GUI disables it. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)
local UIAnim = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("UIAnim"))

local TrainingButtonController = {}

local player = Players.LocalPlayer
local button: TextButton?
local label: TextLabel?
local icon: TextLabel?
local inTraining = false

local ENTER_COLOR = Color3.fromRGB(54, 162, 184)
local EXIT_COLOR = Color3.fromRGB(224, 80, 84)

local function render()
	local b = button
	if not b then return end
	b.BackgroundColor3 = if inTraining then EXIT_COLOR else ENTER_COLOR
	if label then
		label.Text = if inTraining then "Exit Training" else "Go to Training"
	end
	if icon then
		icon.Text = if inTraining then "🚪" else "🏋"
	end
end

local function onClick()
	-- State flips on the server's TrainingState echo, so act on the CURRENT state.
	Network:FireServer(if inTraining then "TrainingLeave" else "TrainingEnter")
end

function TrainingButtonController:Init()
	local pg = player:WaitForChild("PlayerGui")
	local gui = pg:WaitForChild("SharedUI", 10) and pg:FindFirstChild("TrainingButton", true) :: Frame?
	local b = gui and gui:FindFirstChild("Action", true)
	if not (gui and b and b:IsA("TextButton")) then
		warn("[TrainingButtonController] TrainingButton.Action missing; toggle disabled")
		return
	end
	button = b
	label = b:FindFirstChild("Label") :: TextLabel?
	icon = b:FindFirstChild("Icon") :: TextLabel?
	render()
end

function TrainingButtonController:Start()
	if not button then return end
	UIAnim.bindButton(button)
	button.Activated:Connect(onClick)
	Network.OnClientEvent("TrainingState"):Connect(function(state)
		inTraining = state == true
		render()
	end)
end

return TrainingButtonController
