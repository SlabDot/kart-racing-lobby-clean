--@title: LobbyInfoHud
--[[@description: Fills the authored StarterGui.LobbyInfoHud corner readouts: the player's level
	(bottom-left, live from DataController) and the device they're on — PC / Mobile / Console
	(bottom-right, detected from input capabilities). Layout is authored in Studio; this only
	populates it. ]]

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local GuiService = game:GetService("GuiService")

local Controllers = script:FindFirstAncestor("Controllers")
local DataController = require(Controllers.DataController)
local UI = require(Controllers:WaitForChild("Shared"):WaitForChild("UI"))

local LobbyInfoHud = {}

local player = Players.LocalPlayer
local levelLabel: TextLabel
local deviceLabel: TextLabel

local function deviceName(): string
	if GuiService:IsTenFootInterface() then
		return "Console"
	end
	if UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled then
		return "Mobile"
	end
	return "PC"
end

local function paintLevel()
	if levelLabel then
		levelLabel.Text = "Level " .. (tostring(DataController:Get("Level") or 1))
	end
end

function LobbyInfoHud:Init()
	player:WaitForChild("PlayerGui")
	local screen = UI.wait("LobbyInfoHud", 10) -- a Frame inside the LobbyUI ScreenGui
	if not screen then
		warn("[LobbyInfoHud] LobbyUI.LobbyInfoHud missing")
		return
	end
	levelLabel = screen:FindFirstChild("LevelLabel", true) :: TextLabel
	deviceLabel = screen:FindFirstChild("DeviceLabel", true) :: TextLabel
	if not (levelLabel and deviceLabel) then
		warn("[LobbyInfoHud] LevelLabel/DeviceLabel not found")
		return
	end
	deviceLabel.Text = deviceName()
	paintLevel()
end

function LobbyInfoHud:Start()
	if not levelLabel then
		return
	end
	DataController:OnReady(function()
		paintLevel()
		DataController:OnChange("Level", paintLevel)
	end)
end

return LobbyInfoHud
