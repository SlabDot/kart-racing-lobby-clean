--@title: PrivateFreecam
--@description: Gives every player on an owner's private server the Freecam ScreenGui (Shift+P).

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage = game:GetService("ServerStorage")

local MatchmakingConfig = require(ReplicatedStorage.Config.MatchmakingConfig)

local PrivateFreecam = {}

local GUI_NAME = "Freecam"

local function give(template: ScreenGui, player: Player)
	local playerGui = player:WaitForChild("PlayerGui", 30)
	-- Roblox injects its own "Freecam" for place editors; one is enough.
	if playerGui and not playerGui:FindFirstChild(GUI_NAME) then
		template:Clone().Parent = playerGui
	end
end

function PrivateFreecam:Init() end

function PrivateFreecam:Start()
	if not MatchmakingConfig.IsPrivateServer() then
		return
	end
	local template = ServerStorage:FindFirstChild(GUI_NAME)
	if not (template and template:IsA("ScreenGui")) then
		warn("[PrivateFreecam] ServerStorage.Freecam is missing")
		return
	end
	Players.PlayerAdded:Connect(function(player)
		give(template, player)
	end)
	for _, player in Players:GetPlayers() do
		task.spawn(give, template, player)
	end
end

return PrivateFreecam
