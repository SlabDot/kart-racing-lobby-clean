local Cash_GlobalLeaderboard = {}

--------------------------------------------------------------------------------------------------------------
-- Server Services
local ServerServices = game.ServerScriptService.Services
local GlobalLeaderboardService = require(ServerServices.GlobalLeaderboardService)

local CashService = require(script.Parent)

-- UI References
local LeaderboardModel = workspace.GlobalLeaderboards.Cash_GlobalLeaderboard
local ScrollingFrame = LeaderboardModel.SurfaceGui.ListFrame.ScrollingFrame
local UIItemTemplate = ScrollingFrame.ItemTemplate

-- Constant 
local LEADERBOARD_NAME = "CashLeaderboard" .. GlobalLeaderboardService.GetLeaderboardNameSuffix()
local NUM_TOP_PLAYERS = 50
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- OnPlayerAdded and OnPlayerRemoved FUNCTIONS

local UpdateValueProvider = function(player)
	return CashService.GetCash(player)
end

function Cash_GlobalLeaderboard.OnPlayerRemoving(player)
	GlobalLeaderboardService.UpdatePlayerDataAsync(LEADERBOARD_NAME, player, UpdateValueProvider(player))
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function Cash_GlobalLeaderboard.Initialize()
	GlobalLeaderboardService.StartContinuousUpdateAsync(LEADERBOARD_NAME, UpdateValueProvider, ScrollingFrame, UIItemTemplate, NUM_TOP_PLAYERS)
end
--------------------------------------------------------------------------------------------------------------

return Cash_GlobalLeaderboard
