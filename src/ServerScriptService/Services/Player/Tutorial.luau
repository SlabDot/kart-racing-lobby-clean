-- Server side of the tutorial. Stores a "has played" flag per user.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local DataStoreService = game:GetService("DataStoreService")
local DataUtil = require(game.ServerScriptService.Lib.DataUtil)

local Tutorial = {}

local TutorialStore = DataStoreService:GetDataStore("PlayerTutorialData_v100")
local DEV_OVERRIDE_USERID = 123456789

local tutorialEvents
local startEvent
local completeEvent

local function onPlayerAdded(player)
	if not (tutorialEvents and startEvent) then return end
	local hasPlayed, ok = DataUtil.safeGet(TutorialStore, player.UserId)
	if not ok then return end

	if player.UserId == DEV_OVERRIDE_USERID then hasPlayed = false end
	if hasPlayed then return end

	task.wait(3)
	if player.Parent then startEvent:FireClient(player) end
end

function Tutorial.Init()
	tutorialEvents = ReplicatedStorage:WaitForChild("TutorialSystem", 10)
	if not tutorialEvents then
		warn("[Tutorial] ReplicatedStorage.TutorialSystem missing — tutorial disabled")
		return
	end
	startEvent = tutorialEvents:WaitForChild("StartTutorial", 10)
	completeEvent = tutorialEvents:WaitForChild("CompleteTutorial", 10)
end

function Tutorial.Start()
	if not completeEvent then return end
	Players.PlayerAdded:Connect(onPlayerAdded)
	for _, p in ipairs(Players:GetPlayers()) do task.spawn(onPlayerAdded, p) end

	completeEvent.OnServerEvent:Connect(function(player)
		DataUtil.safeSet(TutorialStore, player.UserId, true)
	end)
end

return Tutorial
