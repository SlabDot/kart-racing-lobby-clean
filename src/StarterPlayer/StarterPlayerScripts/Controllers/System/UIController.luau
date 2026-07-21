--@title: UIController
--[[@description:
	The one driver for the centralized UI (Scripts/UI): flattens the StarterGui Lobby/Training/
	Match/Spectate/Shared folders to PlayerGui at runtime, and maps the local player's zone
	(Scripts/PlayerState) to the lobby-chrome contexts so the chrome auto-hides while karting.
	Anything else (spectate, cutscenes) just calls `UI.setContext("<name>", true/false, "<owner>")`.
]]

local StarterGui = game:GetService("StarterGui")

local Scripts = script.Parent.Parent:WaitForChild("Shared")
local UI = require(Scripts:WaitForChild("UI"))
local PlayerState = require(Scripts:WaitForChild("PlayerState"))
local MenuManager = require(Scripts:WaitForChild("MenuManager"))

local UIController = {}

-- SetCore throws until the CoreGui registers the callback, so retry off the Init thread.
local function disableResetButton()
	task.spawn(function()
		for _ = 1, 60 do
			if pcall(StarterGui.SetCore, StarterGui, "ResetButtonCallback", false) then
				return
			end
			task.wait(0.25)
		end
		warn("[UIController] could not disable the Esc-menu reset button")
	end)
end

function UIController:Init()
	-- UI.init() is called earlier from ClientInit (before the loader) so the flatten beats the
	-- controllers' WaitForChilds; this controller just drives the chrome.
	disableResetButton()
end

function UIController:Start()
	-- Only the three coarse states below gate any HUD, so a Lobby<->Queue<->Garage move can't change
	-- what's visible. Worth short-circuiting: Queue flips every time someone steps on or off a
	-- matchmaking pad, and UI.apply() walks the whole PlayerGui once per managed HUD.
	local wasLobby, wasTraining, wasMatch = nil, nil, nil
	PlayerState.observe(function()
		local lobby, training, match = PlayerState.isLobby(), PlayerState.isTraining(), PlayerState.isMatch()
		if lobby == wasLobby and training == wasTraining and match == wasMatch then
			return
		end
		wasLobby, wasTraining, wasMatch = lobby, training, match

		-- Leaving the lobby side (karting OR spectating) hides the lobby ScreenGui, which does NOT tell
		-- MenuManager its panel closed — it would stay flagged open (suppressing prompts) and still be
		-- there on the way back. Close the group first so the hide lands on an already-shut panel.
		if not lobby then
			MenuManager.closeGroup("panel")
		end
		UI.setContext("training", training, "UIController")
		UI.setContext("match", match, "UIController")
		-- Re-assert all HUD policies, so lobby chrome that was left disabled (e.g. toggled off in
		-- Studio while testing) snaps back on whenever we're in the lobby.
		UI.apply()
	end)
end

return UIController
