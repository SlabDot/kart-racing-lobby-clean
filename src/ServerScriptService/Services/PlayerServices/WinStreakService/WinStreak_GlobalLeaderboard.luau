local WinSteak_GlobalLeaderboard = {}

--------------------------------------------------------------------------------------------------------------
-- Server Services
local ServerServices = game.ServerScriptService.Services
local GlobalLeaderboardService = require(ServerServices.GlobalLeaderboardService)

local WinStreakService = require(script.Parent)

-- UI References
local LeaderboardModel = workspace.GlobalLeaderboards.WinStreak_GlobalLeaderboard
local ScrollingFrame = LeaderboardModel.SurfaceGui.ListFrame.ScrollingFrame
local UIItemTemplate = ScrollingFrame.ItemTemplate

-- Constant 
local LEADERBOARD_NAME = "WinStreakLeaderboard" .. GlobalLeaderboardService.GetLeaderboardNameSuffix()
local NUM_TOP_PLAYERS = 50
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- OnPlayerAdded and OnPlayerRemoved FUNCTIONS

local UpdateValueProvider = function(player)
	return WinStreakService.GetWinStreak(player)
end

function WinSteak_GlobalLeaderboard.OnPlayerRemoving(player)
	GlobalLeaderboardService.UpdatePlayerDataAsync(LEADERBOARD_NAME, player, UpdateValueProvider(player))
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function WinSteak_GlobalLeaderboard.Initialize()
	GlobalLeaderboardService.StartContinuousUpdateAsync(LEADERBOARD_NAME, UpdateValueProvider, ScrollingFrame, UIItemTemplate, NUM_TOP_PLAYERS)
end
--------------------------------------------------------------------------------------------------------------

return WinSteak_GlobalLeaderboard
