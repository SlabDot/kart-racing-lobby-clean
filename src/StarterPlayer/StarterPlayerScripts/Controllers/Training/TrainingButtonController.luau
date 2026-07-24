--@title: TrainingButtonController
--[[@description: The Exit Training button (SharedUI.TrainingButton). PC/console show the full pill
	(Action); touch shows the compact variant (ActionCompact). Tapping it fires TrainingLeave — the
	entry direction is the TpTraining doorway in the lobby, not a button. Container visibility
	(training only) is owned by the UI.Huds policy, not this controller. ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Network = require(ReplicatedStorage.Scripts.Network)
local SharedUI = script.Parent.Parent:WaitForChild("Shared")
local UI = require(SharedUI:WaitForChild("UI"))
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))

local TrainingButtonController = {}

-- Touch layout gets the compact variant; PC/console the full pill. MobileHudForce lets Studio force it.
local function isTouch(): boolean
	local force = Workspace:GetAttribute("MobileHudForce")
	if typeof(force) == "boolean" then
		return force
	end
	return UserInputService.TouchEnabled and not UserInputService.MouseEnabled
end

local function bind(button: TextButton?)
	if not button then
		return
	end
	local label = button:FindFirstChild("Label")
	if label and label:IsA("TextLabel") then
		label.Text = "🚪 Exit"
	end
	UIAnim.bindButton(button)
	button.Activated:Connect(function()
		Network:FireServer("TrainingLeave")
	end)
end

function TrainingButtonController:Init()
	local container = UI.wait("TrainingButton", 10)
	if not container then
		warn("[TrainingButtonController] SharedUI.TrainingButton missing — exit button disabled")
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
end

function TrainingButtonController:Start() end

return TrainingButtonController
