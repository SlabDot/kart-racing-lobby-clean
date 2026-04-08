local Cash_TopDancingModel = {}

--------------------------------------------------------------------------------------------------------------
-- Server Services
local ServerServices = game.ServerScriptService.Services
local TopDancingModelService = require(ServerServices.TopDancingModelService)
local GlobalLeaderboardService = require(ServerServices.GlobalLeaderboardService)

-- References
local TopDancingModel = workspace.TopDancingModels.Cash_TopDancingModel

-- Constant 
local LEADERBOARD_NAME = "CashLeaderboard" .. GlobalLeaderboardService.GetLeaderboardNameSuffix()
local ANIMATION_ID = "rbxassetid://83486258302566"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function Cash_TopDancingModel.Initialize()
	TopDancingModelService.StartContinuousUpdateAsync(LEADERBOARD_NAME, TopDancingModel, ANIMATION_ID)
end
--------------------------------------------------------------------------------------------------------------


return Cash_TopDancingModel
