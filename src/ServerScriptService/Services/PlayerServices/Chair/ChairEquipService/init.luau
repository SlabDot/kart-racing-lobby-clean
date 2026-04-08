local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local MarketplaceService = game:GetService("MarketplaceService")

-- Framework Services
local Framework = game.ServerScriptService.Framework
local PlayerStatsService = require(Framework.PlayerStatsService.PlayerStatsService)
local SavedDataManger = require(Framework.SavedData.SavedDataManager)

-- Configs
local ChairUtils = require(game.ReplicatedStorage.Services.PlayerServices.Chair.ChairUtils)
local ChairConfig = require(game.ReplicatedStorage.Services.Configs.ChairConfig)

-- Chair Services
local ChairCollectionService = require(game.ServerScriptService.Services.PlayerServices.Chair.ChairCollectionService)

-- Remote Events
local RequestEquipChair_RemoteEvent = game.ReplicatedStorage.RemoteEvents.Chair.RequestEquipChair

-- Bindable Events
local GainedChair_BindableEvent = game.ServerScriptService.Services.PlayerServices.Chair.ChairCollectionService.GainedChair

-- Constants
local STATS_INSTANCE_NAME = "Equipped_Chair"
local SavedDataPath = "Equipped_Chair"

local DEFAULT_CHAIR = ""      -- No chair equipped
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- HELPER FUNCTIONS

local function UpdatePlayerStats(player)
	PlayerStatsService.UpdateStats(player, STATS_INSTANCE_NAME, module.GetEquippedChair(player))
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- OnPlayerAdded and OnPlayerRemoved FUNCTIONS

function module.OnPlayerAdded(player)
	PlayerStatsService.CreateStats(player, "StringValue", STATS_INSTANCE_NAME, DEFAULT_CHAIR)
	UpdatePlayerStats(player)

	-- SavedDataManger.Set(player, SavedDataPath, DEFAULT_CHAIR)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- PUBLIC FUNCTIONS
function module.GetEquippedChair(player)
	local equippedChairName = SavedDataManger.Get(player, SavedDataPath)
	if not ChairConfig[equippedChairName] then return DEFAULT_CHAIR end   -- Chair does not exist
	return equippedChairName
end

function module.SetEquippedChair(player, newChairName)
	if not ChairConfig[newChairName] then return end                                -- Chair does not exist
	if not ChairCollectionService.OwnsChair(player, newChairName) then
		if newChairName == "VIPChair" then
			if not MarketplaceService:UserOwnsGamePassAsync(player.UserId, game.ReplicatedStorage.IDs.VIPassID.Value) then
				return
			end
		else
			return
		end
		--[[]]
	end   -- Player does not own chair

	SavedDataManger.Set(player, SavedDataPath, newChairName)
	UpdatePlayerStats(player)
end

function module.Get_TotalBonusCashMultiplier_EquippedChair(player)
	local equippedChairName = module.GetEquippedChair(player)

	if not ChairConfig[equippedChairName] then return 0 end                                -- Chair does not exist
	if not ChairCollectionService.OwnsChair(player, equippedChairName) then return 0 end   -- Player does not own chair

	local collectionAmount = ChairCollectionService.GetCollectionAmount(player, equippedChairName)
	return ChairUtils.GetTotalBonusCashMultiplier_Chair(player, equippedChairName, collectionAmount)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- PUBLIC FUNCTIONS With Player UserId
function module.GetEquippedChair_UserId(player_UserId)
	local player = Players:GetPlayerByUserId(player_UserId)
	if not player then return DEFAULT_CHAIR end

	return module.GetEquippedChair(player)
end

function module.SetEquippedChair_UserId(player_UserId, newChairName)
	local player = Players:GetPlayerByUserId(player_UserId)
	if not player then return end

	module.SetEquippedChair(player, newChairName)
end

function module.Get_TotalBonusCashMultiplier_EquippedChair_UserId(player_UserId)
	local player = Players:GetPlayerByUserId(player_UserId)
	if not player then return 0 end

	return module.Get_TotalBonusCashMultiplier_EquippedChair(player)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.EquipChair(player, ChairName)
	if not player then return end		                                         -- Player does not exist
	if not ChairConfig[ChairName] then return end -- Chair does not exist
	if module.GetEquippedChair(player, ChairName) == ChairName then return end   -- Already Equipped
	if not ChairCollectionService.OwnsChair(player, ChairName) then
		if not MarketplaceService:UserOwnsGamePassAsync(player.UserId, game.ReplicatedStorage.IDs.VIPassID.Value) then
			return
		end
	end  -- Player does not own chair

	module.SetEquippedChair(player, ChairName)
end


local function SetUpRequestEquipChair_RemoteEvent()
	RequestEquipChair_RemoteEvent.OnServerEvent:Connect(function(player, ChairName)

		module.EquipChair(player, ChairName)
	end)
end

-- Auto equip new chair if the player gains a chair and has no chair equipped
local function SetUpGainedChair_BindableEvent()
	GainedChair_BindableEvent.Event:Connect(function(player, ChairName)

		if module.GetEquippedChair(player) ~= DEFAULT_CHAIR then return end

		module.EquipChair(player, ChairName)
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()

	SetUpRequestEquipChair_RemoteEvent()

	SetUpGainedChair_BindableEvent()
end
--------------------------------------------------------------------------------------------------------------

return module
