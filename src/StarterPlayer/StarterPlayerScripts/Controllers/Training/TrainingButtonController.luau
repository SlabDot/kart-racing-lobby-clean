--@title: TrainingButtonController
--[[@description: The Go-to / Exit Training toggle — the authored button in the left column, below the
	daily tasks (SharedUI.TrainingButton). PC/console show the full pill (Action); touch shows the
	compact variant (ActionCompact). Out of training it enters (TrainingEnter); in training it exits
	(TrainingLeave). The label flips on the server's TrainingState echo. Container visibility (lobby +
	training, hidden in a match) is owned by the UI.Huds policy, not this controller. ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Network = require(ReplicatedStorage.Scripts.Network)
local SharedUI = script.Parent.Parent:WaitForChild("Shared")
local UI = require(SharedUI:WaitForChild("UI"))
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))

local TrainingButtonController = {}

local inTraining = false
local labels: { TextLabel } = {}

-- Touch layout gets the compact variant; PC/console the full pill. MobileHudForce lets Studio force it.
local function isTouch(): boolean
	local force = Workspace:GetAttribute("MobileHudForce")
	if typeof(force) == "boolean" then
		return force
	end
	return UserInputService.TouchEnabled and not UserInputService.MouseEnabled
end

local function render()
	local text = if inTraining then "🚪 Exit" else "🏋 Train"
	for _, label in labels do
		label.Text = text
	end
end

local function bind(button: TextButton?)
	if not button then
		return
	end
	local label = button:FindFirstChild("Label")
	if label and label:IsA("TextLabel") then
		table.insert(labels, label)
	end
	UIAnim.bindButton(button)
	button.Activated:Connect(function()
		-- State flips on the server's echo, so act on the CURRENT state.
		Network:FireServer(if inTraining then "TrainingLeave" else "TrainingEnter")
	end)
end

function TrainingButtonController:Init()
	local container = UI.wait("TrainingButton", 10)
	if not container then
		warn("[TrainingButtonController] SharedUI.TrainingButton missing — training toggle disabled")
		return
	end
	local full = container:FindFirstChild("Action") :: TextButton?
	local compact = container:FindFirstChild("ActionCompact") :: TextButton?
	local touch = isTouch()
	if full then
		full.Visible = not touch
	end
	if compact then
		compact.Visible = touch
	end
	bind(full)
	bind(compact)
	render()
end

function TrainingButtonController:Start()
	Network.OnClientEvent("TrainingState"):Connect(function(state)
		inTraining = state == true
		render()
	end)
end

return TrainingButtonController
