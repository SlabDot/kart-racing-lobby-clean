local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local MarketplaceService = game:GetService("MarketplaceService")
local LocalPlayer = Players.LocalPlayer

-- Configs
local ColorConfig = require(game.ReplicatedStorage.Services.Configs.ColorConfig)
local ChairConfig = require(game.ReplicatedStorage.Services.Configs.ChairConfig)

-- Sounds
local UISounds = require(game.ReplicatedStorage.Services.MySoundService.UISounds)

-- Chair Services
local ChairCollectionService_Client = require(game.ReplicatedStorage.Services.PlayerServices.Chair.ChairCollectionService_Client)

-- Bindable Events
local ServerMessage_BindableEvent = game.ReplicatedStorage.BindableEvents.ServerMessage.ServerMessage

-- Remote Events
local RequestEquipChair_RemoteEvent = game.ReplicatedStorage.RemoteEvents.Chair.RequestEquipChair

-- Constants
local PLAYERSTATS_FOLDER_NAME = "playerstats"
local EQUIPPED_CHAIR_STATS_INSTANCE_NAME = "Equipped_Chair"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- PUBLIC FUNCTIONS

local function GetStatsInstance(player, StatsInstanceName)
	if not player then return end                                -- No player

	local playerstats = player:WaitForChild(PLAYERSTATS_FOLDER_NAME)
	if not playerstats then return end                           -- No playerstats

	local statsInstance = playerstats:WaitForChild(StatsInstanceName)
	return statsInstance 
end

function module.GetStatsInstance_EquippedChair(player)
	return GetStatsInstance(player, EQUIPPED_CHAIR_STATS_INSTANCE_NAME)
end

function module.Get_EquippedChair(player)
	local statsInstance = module.GetStatsInstance_EquippedChair(player)
	if not statsInstance then return end            -- No statsInstance	
	
	return statsInstance.Value
end

function module.Get_EquippedChair_UserId(player_UserId)
	local player = Players:GetPlayerByUserId(player_UserId)
	if not player then return end
	
	return module.Get_EquippedChair(player)
end

function module.HasEquippedChair(player)
	local chairName = module.Get_EquippedChair(player)
	if not chairName then return false end
	
	local currentChairConfig = ChairConfig[chairName]
	if not currentChairConfig then return false end
	
	return true
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.RequestEquipChair(ChairName)
	-- Chair does not exist
	local chairConfig = ChairConfig[ChairName]
	if not chairConfig then return end         
	
	-- Does not own chair
	if not ChairCollectionService_Client.OwnsChair(LocalPlayer, ChairName) then
		if ChairName == "VIPChair" and MarketplaceService:UserOwnsGamePassAsync(LocalPlayer.UserId, game.ReplicatedStorage.IDs.VIPassID.Value) then
			
		else
			local message = "Have Not Unlocked "
			message = message .. ColorConfig.ColorText(chairConfig.DisplayName, ColorConfig.BAD_COLOR3)
			ServerMessage_BindableEvent:Fire(message)
			UISounds.PlaySound_FailedEquipChair()
			return 
		end
	end
	
	-- Tell Server only if the chair is not already equipped
	if module.Get_EquippedChair(LocalPlayer) ~= ChairName then
		
		-- Tell Server
		RequestEquipChair_RemoteEvent:FireServer(ChairName)
	end
	
	-- Local Message
	-- local message = "Equipped "
	-- message = message .. ColorConfig.ColorText(chairConfig.DisplayName, ColorConfig.GOOD_COLOR3)
	-- ServerMessage_BindableEvent:Fire(message)
	
	UISounds.PlaySound_EquipChair()
end
--------------------------------------------------------------------------------------------------------------

return module
