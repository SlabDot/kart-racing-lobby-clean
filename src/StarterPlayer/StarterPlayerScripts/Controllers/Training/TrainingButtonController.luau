--@title: TrainingButtonController
--[[@description: The Exit Training button (SharedUI.TrainingButton). PC/console show the full pill
	(Action); touch shows the compact variant (ActionCompact). Tapping it fires TrainingLeave — the
	entry direction is the TpTraining doorway in the lobby, not a button. Container visibility
	(training only) is owned by the UI.Huds policy, not this controller. ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)
local SharedUI = script.Parent.Parent:WaitForChild("Shared")
local UI = require(SharedUI:WaitForChild("UI"))
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local InputMode = require(SharedUI:WaitForChild("InputMode"))
local PadHint = require(SharedUI:WaitForChild("PadHint"))

local TrainingButtonController = {}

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
	-- Re-picked on every device swap, not just at boot: a player who joins on a phone and pairs a
	-- controller was left with the compact tap variant for the rest of the session.
	InputMode.bind(function()
		local touch = InputMode.isTouch()
		if full then
			full.Visible = not touch
		end
		if compact then
			compact.Visible = touch
		end
	end)
	bind(full)
	bind(compact)
	-- Badge only, no press: TrainingController owns the handler, because it is the one that can see
	-- whether an interaction prompt has claimed the button first — and it owns WHICH button, so the
	-- badge can't advertise one thing while the handler listens for another.
	local TrainingController = require(script.Parent:WaitForChild("TrainingController"))
	for _, btn in { full, compact } do
		if btn then
			PadHint.attach(btn, TrainingController.LEAVE_PAD, { scale = 0.62 })
		end
	end
end

function TrainingButtonController:Start() end

return TrainingButtonController
