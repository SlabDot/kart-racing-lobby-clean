local Wins_GlobalLeaderboard = {}

--------------------------------------------------------------------------------------------------------------
-- Server Services
local ServerServices = game.ServerScriptService.Services
local GlobalLeaderboardService = require(ServerServices.GlobalLeaderboardService)

local WinsService = require(script.Parent)

-- UI References
local LeaderboardModel = workspace.GlobalLeaderboards.Wins_GlobalLeaderboard
local ScrollingFrame = LeaderboardModel.SurfaceGui.ListFrame.ScrollingFrame
local UIItemTemplate = ScrollingFrame.ItemTemplate

-- Constant 
local LEADERBOARD_NAME = "WinsLeaderboard" .. GlobalLeaderboardService.GetLeaderboardNameSuffix()
local NUM_TOP_PLAYERS = 50
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- OnPlayerAdded and OnPlayerRemoved FUNCTIONS

local UpdateValueProvider = function(player)
	return WinsService.GetWins(player)
end

function Wins_GlobalLeaderboard.OnPlayerRemoving(player)
	GlobalLeaderboardService.UpdatePlayerDataAsync(LEADERBOARD_NAME, player, UpdateValueProvider(player))
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function Wins_GlobalLeaderboard.Initialize()
	GlobalLeaderboardService.StartContinuousUpdateAsync(LEADERBOARD_NAME, UpdateValueProvider, ScrollingFrame, UIItemTemplate, NUM_TOP_PLAYERS)
end
--------------------------------------------------------------------------------------------------------------

return Wins_GlobalLeaderboard
