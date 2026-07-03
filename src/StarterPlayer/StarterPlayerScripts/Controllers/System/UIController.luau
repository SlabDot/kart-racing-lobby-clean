--@title: UIController
--[[@description:
	The one driver for the centralized UI (Scripts/UI): flattens the StarterGui Lobby/Training/
	Match/Spectate/Shared folders to PlayerGui at runtime, and maps the local player's zone
	(Scripts/PlayerState) to the lobby-chrome contexts so the chrome auto-hides while karting.
	Anything else (spectate, cutscenes) just calls `UI.setContext("<name>", true/false)`.
]]

local Scripts = script.Parent.Parent:WaitForChild("Scripts")
local UI = require(Scripts:WaitForChild("UI"))
local PlayerState = require(Scripts:WaitForChild("PlayerState"))

local UIController = {}

function UIController:Init()
	-- UI.init() is called earlier from ClientInit (before the loader) so the flatten beats the
	-- controllers' WaitForChilds; this controller just drives the chrome.
end

function UIController:Start()
	PlayerState.observe(function()
		UI.setContext("training", PlayerState.isTraining())
		UI.setContext("match", PlayerState.isMatch())
	end)
end

return UIController
