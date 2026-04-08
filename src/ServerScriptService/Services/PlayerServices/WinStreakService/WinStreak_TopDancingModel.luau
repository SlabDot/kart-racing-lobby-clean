local WinStreak_TopDancingModel = {}

--------------------------------------------------------------------------------------------------------------
-- Server Services
local ServerServices = game.ServerScriptService.Services
local TopDancingModelService = require(ServerServices.TopDancingModelService)
local GlobalLeaderboardService = require(ServerServices.GlobalLeaderboardService)

-- References
local TopDancingModel = workspace.TopDancingModels.WinStreak_TopDancingModel

-- Constant 
local LEADERBOARD_NAME = "WinStreakLeaderboard" .. GlobalLeaderboardService.GetLeaderboardNameSuffix()
local ANIMATION_ID = "rbxassetid://107246941144718"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function WinStreak_TopDancingModel.Initialize()
	TopDancingModelService.StartContinuousUpdateAsync(LEADERBOARD_NAME, TopDancingModel, ANIMATION_ID)
end
--------------------------------------------------------------------------------------------------------------


return WinStreak_TopDancingModel
