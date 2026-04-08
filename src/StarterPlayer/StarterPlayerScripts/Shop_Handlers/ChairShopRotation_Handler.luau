local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local CollectionService = game:GetService("CollectionService")

-- Config
local ChairConfig = require(game.ReplicatedStorage.Services.Configs.ChairConfig)
local Chair_LootTableConfig = require(game.ReplicatedStorage.Services.Configs.Chair_LootTableConfig)

-- Sounds
local UISounds = require(game.ReplicatedStorage.Services.MySoundService.UISounds)

-- Utils
local Utils = require(game.ReplicatedStorage.Services.Utils)

-- References
local ChairShopState = game.ReplicatedStorage.ChairShopState

-- Bindable Events
local ServerMessage_BindableEvent = game.ReplicatedStorage.BindableEvents.ServerMessage.ServerMessage

-- Constants
local CHAIR_EQUIP_MODEL_TAG = "ChairEquipModel"
local CHAIR_NAME_ATTRIBUTE = "ChairName"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function GetSeed()
	return ChairShopState:GetAttribute(Chair_LootTableConfig.Attributes.SEED)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Seed changed. Update the shop's available chairs

local function UpdateChairEquipModels()
	for _, model in CollectionService:GetTagged(CHAIR_EQUIP_MODEL_TAG) do
		if not model:IsA("Model") then return end
		
		-- Attributes
		local ChairName = model:GetAttribute(CHAIR_NAME_ATTRIBUTE)

		-- Chair Config
		local currentChairConfig = ChairConfig[ChairName]
		if not currentChairConfig then return end
		
		-- GUI References
		local BillboardGui = model.GuiAttachment.BillboardGui
		local Frame = BillboardGui.Frame
		local LootChance_TextLabel = Frame.LootChance_TextLabel
		
		-- Update Loot Chance Text
		local lootChance = Chair_LootTableConfig.GetLootChance(Chair_LootTableConfig.NormalTable, ChairName)
		local lootChanceText = Utils.RoundDecimal_KeepOneSignificantDecimalDigit(lootChance)
		LootChance_TextLabel.Text = lootChanceText .. "%"

		if lootChance == 0 and currentChairConfig.Unlock_Description then
			LootChance_TextLabel.Text = currentChairConfig.Unlock_Description
		end
	end	
end

local function UpdateSeedChanged()
	local rng = Random.new(GetSeed())

	local availableChairs = table.clone(Chair_LootTableConfig.AvailableChairs)
	local chosenChairs = {}

	for i = 1, Chair_LootTableConfig.Settings.NUM_CHAIRS do

		-- All of the chairs have been picked
		if #availableChairs == 0 then break end

		local randomIndex = rng:NextInteger(1, #availableChairs)
		table.insert(chosenChairs, availableChairs[randomIndex])
		table.remove(availableChairs, randomIndex)
	end

	Chair_LootTableConfig.NormalTable = chosenChairs

	UpdateChairEquipModels()
end

local function SetUpSeedChangedLogic()
	UpdateSeedChanged()
	ChairShopState:GetAttributeChangedSignal(Chair_LootTableConfig.Attributes.SEED):Connect(function()		
		UpdateSeedChanged()
		
		local message = "Chair Shop Reset"
		ServerMessage_BindableEvent:Fire(message)
		
		UISounds.PlaySound_ChairShop_Reset()
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()	
	SetUpSeedChangedLogic()
end
--------------------------------------------------------------------------------------------------------------

return module
