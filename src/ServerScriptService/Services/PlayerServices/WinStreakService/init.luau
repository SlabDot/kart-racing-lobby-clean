local WinStreakService = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")

-- Framework Services
local Framework = game.ServerScriptService.Framework
local PlayerStatsService = require(Framework.PlayerStatsService.PlayerStatsService)
local SavedDataManger = require(Framework.SavedData.SavedDataManager)

-- Constants
local WIN_STREAK_STATS_INSTANCE_NAME = "WinStreak"
local WinStreak_SavedDataPath = "WinStreak"

local LAST_WIN_STREAK_STATS_INSTANCE_NAME = "LastWinStreak"
local LastWinStreak_SavedDataPath = "LastWinStreak"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- HELPER FUNCTIONS

local function UpdatePlayerStats(player)	
	PlayerStatsService.UpdateStats(player, WIN_STREAK_STATS_INSTANCE_NAME, WinStreakService.GetWinStreak(player))
	PlayerStatsService.UpdateStats(player, LAST_WIN_STREAK_STATS_INSTANCE_NAME, WinStreakService.GetLastWinStreak(player))
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- OnPlayerAdded and OnPlayerRemoved FUNCTIONS

function WinStreakService.OnPlayerAdded(player)
	PlayerStatsService.CreateStats(player, "IntValue", WIN_STREAK_STATS_INSTANCE_NAME, 0)
	PlayerStatsService.CreateStats(player, "IntValue", LAST_WIN_STREAK_STATS_INSTANCE_NAME, 0)
	UpdatePlayerStats(player)
end
--------------------------------------------------------------------------------------------------------------


--------------------------------------------------------------------------------------------------------------
-- PUBLIC FUNCTIONS

function WinStreakService.GetWinStreak(player)
	return SavedDataManger.Get(player, WinStreak_SavedDataPath)
end

function WinStreakService.SetWinStreak(player, newAmount)
	SavedDataManger.Set(player, WinStreak_SavedDataPath, newAmount)
	UpdatePlayerStats(player)
end

function WinStreakService.IncrementWinStreak(player, incrementAmount)
	SavedDataManger.Increment(player, WinStreak_SavedDataPath, incrementAmount)
	UpdatePlayerStats(player)
end

function WinStreakService.GetLastWinStreak(player)
	return SavedDataManger.Get(player, LastWinStreak_SavedDataPath)
end

function WinStreakService.ResetWinStreak(player)
	-- Update Last Win Streak To Current Win Streak
	SavedDataManger.Set(player, LastWinStreak_SavedDataPath, WinStreakService.GetWinStreak(player))
	
	-- Reset Win Streak
	WinStreakService.SetWinStreak(player, 0)
end

--[[
	Restore Last Win Streak to Win Streak if it is greater
]]
function WinStreakService.RestoreLastWinStreak(player)
	if WinStreakService.GetLastWinStreak(player) > WinStreakService.GetWinStreak(player) then
		WinStreakService.SetWinStreak(player, WinStreakService.GetLastWinStreak(player))
	end
end
--------------------------------------------------------------------------------------------------------------

return WinStreakService
