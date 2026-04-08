local Wins_TopDancingModel = {}

--------------------------------------------------------------------------------------------------------------
-- Server Services
local ServerServices = game.ServerScriptService.Services
local TopDancingModelService = require(ServerServices.TopDancingModelService)
local GlobalLeaderboardService = require(ServerServices.GlobalLeaderboardService)

-- References
local TopDancingModel = workspace.TopDancingModels.Wins_TopDancingModel

-- Constant 
local LEADERBOARD_NAME = "WinsLeaderboard" .. GlobalLeaderboardService.GetLeaderboardNameSuffix()
local ANIMATION_ID = "rbxassetid://119144611842439"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function Wins_TopDancingModel.Initialize()
	TopDancingModelService.StartContinuousUpdateAsync(LEADERBOARD_NAME, TopDancingModel, ANIMATION_ID)
end
--------------------------------------------------------------------------------------------------------------


return Wins_TopDancingModel
