--@title: UIController
--[[@description:
	The one driver for the centralized UI (Scripts/UI): flattens the StarterGui Lobby/Training/
	Match/Spectate/Shared folders to PlayerGui at runtime, and maps the local player's zone
	(Scripts/PlayerState) to the lobby-chrome contexts so the chrome auto-hides while karting.
	Anything else (spectate, cutscenes) just calls `UI.setContext("<name>", true/false)`.
]]

local Scripts = script.Parent.Parent:WaitForChild("Shared")
local UI = require(Scripts:WaitForChild("UI"))
local PlayerState = require(Scripts:WaitForChild("PlayerState"))
local MenuManager = require(Scripts:WaitForChild("MenuManager"))

local UIController = {}

function UIController:Init()
	-- UI.init() is called earlier from ClientInit (before the loader) so the flatten beats the
	-- controllers' WaitForChilds; this controller just drives the chrome.
end

function UIController:Start()
	PlayerState.observe(function()
		local karting = PlayerState.isTraining() or PlayerState.isMatch()
		-- Going karting hides the lobby ScreenGui, which does NOT tell MenuManager its panel closed —
		-- it would stay flagged open (suppressing prompts) and still be there on the way back. Close
		-- the group first so the hide lands on an already-shut panel.
		if karting then
			MenuManager.closeGroup("panel")
		end
		UI.setContext("training", PlayerState.isTraining())
		UI.setContext("match", PlayerState.isMatch())
		-- Re-assert all HUD policies on every zone event, so lobby chrome that was left disabled (e.g.
		-- toggled off in Studio while testing) snaps back on whenever we're in the lobby.
		UI.apply()
	end)
end

return UIController
