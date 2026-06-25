--@title: UIController
--[[@description:
	The one driver for the centralized UI (Scripts/UI): flattens the StarterGui Lobby/Training/
	Match/Spectate/Shared folders to PlayerGui at runtime, and auto-hides the lobby chrome while
	the local player is karting — in the training area (InTraining) or an instanced match (MatchId).
	Anything else (spectate, cutscenes) just calls `UI.setHidden("<source>", true/false)`.
]]

local Players = game:GetService("Players")

local UI = require(script.Parent:WaitForChild("Scripts"):WaitForChild("UI"))

local UIController = {}

local player = Players.LocalPlayer

local function sync()
	UI.setHidden("training", player:GetAttribute("InTraining") == true)
	local m = player:GetAttribute("MatchId")
	UI.setHidden("match", typeof(m) == "string" and m ~= "")
end

function UIController:Init()
	UI.init() -- flatten before the panels' Start-phase lookups
end

function UIController:Start()
	player:GetAttributeChangedSignal("InTraining"):Connect(sync)
	player:GetAttributeChangedSignal("MatchId"):Connect(sync)
	sync()
end

return UIController
