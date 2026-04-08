local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")

-- Framework Services
local Framework = game.ServerScriptService.Framework
local PlayerStatsService = require(Framework.PlayerStatsService.PlayerStatsService)
local SavedDataManager = require(Framework.SavedData.SavedDataManager)

-- Game Services
local WinsService = require(game.ServerScriptService.Services.PlayerServices.WinsService)
local CashService = require(game.ServerScriptService.Services.PlayerServices.CashService)
local LuckyRollService = require(game.ServerScriptService.Services.PlayerServices.SpecialRoll.LuckyRollService)

-- Constants
local STARTED_INSTANCE_NAME = "StarterQuests_Started"
local STARTED_PATH = "StarterQuests_Started"

local STEAL_INSTANCE_NAME = "StarterQuest_Steal_Completed"
local STEAL_PATH = "StarterQuest_Steal_Completed"

local SPLIT_INSTANCE_NAME = "StarterQuest_Split_Completed"
local SPLIT_PATH = "StarterQuest_Split_Completed"

local NEW_PLAYER_MAX_WINS = 4 -- Max wins to be considered a new player
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- HELPER FUNCTIONS
local function UpdatePlayerStats(player)	
	PlayerStatsService.UpdateStats(player, STARTED_INSTANCE_NAME, module.Get_Started(player))
	PlayerStatsService.UpdateStats(player, STEAL_INSTANCE_NAME, module.Get_Steal_Completed(player))
	PlayerStatsService.UpdateStats(player, SPLIT_INSTANCE_NAME, module.Get_Split_Completed(player))
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- OnPlayerAdded and OnPlayerRemoved FUNCTIONS

function module.OnPlayerAdded(player)
	PlayerStatsService.CreateStats(player, "BoolValue", STARTED_INSTANCE_NAME, false)
	PlayerStatsService.CreateStats(player, "BoolValue", STEAL_INSTANCE_NAME, false)
	PlayerStatsService.CreateStats(player, "BoolValue", SPLIT_INSTANCE_NAME, false)
	UpdatePlayerStats(player)

	module.InitializeStarterQuest(player)
	
	-- Remove Starter Quest
	module.Set_Started(player, true)
	module.Set_Steal_Completed(player, true)
	module.Set_Split_Completed(player, true)
	
	--module.Set_Steal_Completed(player, false)
	--module.Set_Split_Completed(player, false)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- GETTER AND SETTERS

function module.Get_Started(player)
	return SavedDataManager.Get(player, STARTED_PATH)
end

function module.Set_Started(player, newBool)
	SavedDataManager.Set(player, STARTED_PATH, newBool)
end



function module.Get_Steal_Completed(player)
	return SavedDataManager.Get(player, STEAL_PATH)
end

function module.Set_Steal_Completed(player, newBool)
	SavedDataManager.Set(player, STEAL_PATH, newBool)
	UpdatePlayerStats(player)	
end



function module.Get_Split_Completed(player)
	return SavedDataManager.Get(player, SPLIT_PATH)
end

function module.Set_Split_Completed(player, newBool)
	SavedDataManager.Set(player, SPLIT_PATH, newBool)
	UpdatePlayerStats(player)	
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.InitializeStarterQuest(player)
	
	-- Already Started the quest
	if module.Get_Started(player) then
		return 
	end
	
	-- Too many wins to be considered a new player
	if WinsService.GetWins(player) > NEW_PLAYER_MAX_WINS then
		module.Set_Started(player, true)
		module.Set_Steal_Completed(player, true)
		module.Set_Split_Completed(player, true)
	end
	
	-- New player starting starter quest
	module.Set_Started(player, true)
end

function module.HandleSuccessfulSplit(player)
	
	-- Already completed the quest
	if module.Get_Split_Completed(player) then return end
	
	-- Mark as completed
	module.Set_Split_Completed(player, true)
	
	-- Give reward
	LuckyRollService.IncrementLuckyRolls(player, 1)
end

function module.HandleSuccessfulSteal(player)

	-- Already completed the quest
	if module.Get_Steal_Completed(player) then return end

	-- Mark as completed
	module.Set_Steal_Completed(player, true)
	
	-- Give reward
	-- CashService.IncrementCash(player, 100)

end
--------------------------------------------------------------------------------------------------------------

return module
