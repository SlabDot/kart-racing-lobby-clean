--@title: UIController
--[[@description:
	The one driver for the centralized UI (Scripts/UI): flattens the StarterGui Lobby/Training/
	Match/Spectate/Shared folders to PlayerGui at runtime, and auto-hides the lobby chrome while
	the local player is karting — in the training area (InTraining) or an instanced match (MatchId).
	Anything else (spectate, cutscenes) just calls `UI.setContext("<name>", true/false)`.
]]

local Players = game:GetService("Players")

local UI = require(script.Parent.Parent:WaitForChild("Scripts"):WaitForChild("UI"))

local UIController = {}

local player = Players.LocalPlayer

local function sync()
	UI.setContext("training", player:GetAttribute("InTraining") == true)
	local m = player:GetAttribute("MatchId")
	UI.setContext("match", typeof(m) == "string" and m ~= "")
end

function UIController:Init()
	-- UI.init() is called earlier from ClientInit (before the loader) so the flatten beats the
	-- controllers' WaitForChilds; this controller just drives the chrome.
end

function UIController:Start()
	player:GetAttributeChangedSignal("InTraining"):Connect(sync)
	player:GetAttributeChangedSignal("MatchId"):Connect(sync)
	sync()
end

return UIController
