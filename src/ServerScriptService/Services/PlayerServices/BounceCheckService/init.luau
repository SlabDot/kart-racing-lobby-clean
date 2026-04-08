local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")

-- Framework Services
local Framework = game.ServerScriptService.Framework
local PlayerStatsService = require(Framework.PlayerStatsService.PlayerStatsService)
local SavedDataManger = require(Framework.SavedData.SavedDataManager)

-- Game Services
local WinsService = require(game.ServerScriptService.Services.PlayerServices.WinsService)
local SuperRollService = require(game.ServerScriptService.Services.PlayerServices.SpecialRoll.SuperRollService)
local CashService = require(game.ServerScriptService.Services.PlayerServices.CashService)

-- Constants
local STATS_INSTANCE_NAME = "RecievedBounceCheckReward"
local SAVED_DATA_PATH = "RecievedBounceCheckReward"

local NEW_PLAYER_MAX_WINS = 1 -- Max wins to be considered a new player
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- HELPER FUNCTIONS

local function UpdatePlayerStats(player)	
	PlayerStatsService.UpdateStats(player, STATS_INSTANCE_NAME, module.Get_RecievedBounceCheckReward(player))
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- OnPlayerAdded and OnPlayerRemoved FUNCTIONS

function module.OnPlayerAdded(player)
	PlayerStatsService.CreateStats(player, "BoolValue", STATS_INSTANCE_NAME, false)
	UpdatePlayerStats(player)
	
	module.Update_RecievedBounceCheckReward(player)
	
	-- module.Set_RecievedBounceCheckReward(player, false)
end

--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- PUBLIC FUNCTIONS
function module.Get_RecievedBounceCheckReward(player)
	return SavedDataManger.Get(player, SAVED_DATA_PATH)
end

function module.Set_RecievedBounceCheckReward(player, newBool)
	SavedDataManger.Set(player, SAVED_DATA_PATH, newBool)
	UpdatePlayerStats(player)
end

function module.Update_RecievedBounceCheckReward(player)
	if WinsService.GetWins(player) > NEW_PLAYER_MAX_WINS then
		module.Set_RecievedBounceCheckReward(player, true)
	end
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()
	
	-- Initialize Accept Bounce Check Reward Remote Event
	local AcceptBounceCheckReward_RemoteEvent = game.ReplicatedStorage.RemoteEvents.NewPlayer.AcceptBounceCheckReward
	AcceptBounceCheckReward_RemoteEvent.OnServerEvent:Connect(function(player)

		-- Validate player
		if not player then 
			return 
		end

		-- Validate player hasn't recieved bounce check reward yet
		if module.Get_RecievedBounceCheckReward(player) then
			return
		end

		-- Validate player's win count is not above New Player Max Win Limit
		if WinsService.GetWins(player) > NEW_PLAYER_MAX_WINS then
			module.Set_RecievedBounceCheckReward(player, true)
			return 
		end

		-- Mark Reward as given
		module.Set_RecievedBounceCheckReward(player, true)

		-- Give reward
		SuperRollService.IncrementSuperRolls(player, 1)
		CashService.IncrementCash(player, 250)
	end)
end
--------------------------------------------------------------------------------------------------------------


return module
