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

-- UI.observe, not UI.wait: the loader runs every controller's Init synchronously in one chain, so a
-- blocking wait here costs its full timeout to every controller after it whenever the GUI is absent —
-- and this one currently IS absent (UI.Huds parks TrainingButton behind an empty `show` until the
-- authored exit UI lands). Observing also means the button re-binds if the screen is ever re-copied,
-- instead of leaving this controller holding a destroyed frame.
function TrainingButtonController:Init()
	UI.observe("TrainingButton", function(container)
		local full = container:FindFirstChild("Action") :: TextButton?
		local compact = container:FindFirstChild("ActionCompact") :: TextButton?
		-- Re-picked on every device swap, not just at boot: a player who joins on a phone and pairs a
		-- controller was left with the compact tap variant for the rest of the session.
		local unbindDevice = InputMode.bind(function()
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
		-- Returned to the observer, run if this screen is ever replaced: the device listener outlives the
		-- frames it paints, so re-binding without this would stack a dead listener per re-copy.
		return unbindDevice
	end)
end

function TrainingButtonController:Start() end

return TrainingButtonController
