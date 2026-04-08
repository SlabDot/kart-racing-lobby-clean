-- Sounds
local UISounds = require(game.ReplicatedStorage.Services.MySoundService.UISounds)

local gameTableModel = game.Workspace.GameTables["GameTable_A"]

local soundPosition = gameTableModel:GetPivot().Position


while true do
	task.wait(2)
	UISounds.PlaySound_Bought2XSuperRoll_WorldPosition(soundPosition)
end