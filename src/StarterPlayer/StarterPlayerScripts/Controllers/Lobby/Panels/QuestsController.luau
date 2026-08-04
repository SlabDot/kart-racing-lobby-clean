--@title: QuestsController
--[[@description: Quest-completion toast. The daily-task viewer lives in the authored lobby UI
	(LobbyUIController drives SharedUI.TasksFrame); this controller only announces a finished quest
	when QuestService fires QuestCompleted. ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)

local Controllers = script:FindFirstAncestor("Controllers")
local Notice = require(Controllers:WaitForChild("Shared"):WaitForChild("Notice"))

local QuestsController = {}

function QuestsController:Init() end

function QuestsController:Start()
	Network.OnClientEvent("QuestCompleted"):Connect(function(data)
		local title = if type(data) == "table" and type(data.title) == "string" then data.title else "Quest"
		local reward = if type(data) == "table" then tonumber(data.reward) or 0 else 0
		Notice.ok(`{title} complete!`, `+{reward} Volts`)
	end)
end

return QuestsController
