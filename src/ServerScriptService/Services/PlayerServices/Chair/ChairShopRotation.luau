local module = {}

--------------------------------------------------------------------------------------------------------------
-- Config
local ChairConfig = require(game.ReplicatedStorage.Services.Configs.ChairConfig)
local Chair_LootTableConfig = require(game.ReplicatedStorage.Services.Configs.Chair_LootTableConfig)

-- Utils
local Utils = require(game.ReplicatedStorage.Services.Utils)

-- Constants
local CHECK_INTERVAL = 1

-- References
local ChairShopState = game.ReplicatedStorage.ChairShopState
--------------------------------------------------------------------------------------------------------------

local OVERRIDE_SEED_ATTRIBUTE = "OverrideSeed"


--------------------------------------------------------------------------------------------------------------
local function GetSeed()
	return ChairShopState:GetAttribute(OVERRIDE_SEED_ATTRIBUTE)
		or ChairShopState:GetAttribute(Chair_LootTableConfig.Attributes.SEED)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Chair Equip Models

-- Services
local CollectionService = game:GetService("CollectionService")

-- Constants
local CHAIR_EQUIP_MODEL_TAG = "ChairEquipModel"
local CHAIR_NAME_ATTRIBUTE = "ChairName"

local STARTING_X = -50
local STARTING_Z = -50
local INCREMENT_Z = -6

-- Variables
local ChairEquipModels = {}

-- References
local ChairEquipModelsFolder_Hidden = game.ReplicatedStorage.Models.ChairEquipModels
local ChairEquipModelsFolder_Shown = game.Workspace.Chair.ChairEquipModels

local function DisableChairParticleEmitters(model)
	for _, descendant in model:GetDescendants() do
		if descendant:IsA("ParticleEmitter") then
			descendant.Enabled = false
		end
	end
end

local function TrackChairEquipModels()
	for _, model in CollectionService:GetTagged(CHAIR_EQUIP_MODEL_TAG) do
		if not model:IsA("Model") then return end
		
		-- Attributes
		local chairName = model:GetAttribute(CHAIR_NAME_ATTRIBUTE)

		-- Chair Config
		local currentChairConfig = ChairConfig[chairName]
		if not currentChairConfig then return end
		
		-- Track 
		ChairEquipModels[chairName] = model
		DisableChairParticleEmitters(model)
	end
end

local function UpdateChairEquipModels()
	
	local sortedChairs = table.clone(Chair_LootTableConfig.NormalTable)
	
	table.sort(sortedChairs, function(a, b)
		local weightA = ChairConfig[a].Weight
		local weightB = ChairConfig[b].Weight

		return weightA > weightB -- descending
	end)
	
	for chairName, chairModel in ChairEquipModels do
		
		-- Not a chair that is available for shop rotations 
		if table.find(Chair_LootTableConfig.AvailableChairs, chairName) == nil then
			continue
		end
		
		-- Index in the chosen chairs list
		local index = table.find(sortedChairs, chairName)
		
		-- Chair is currently unavailable
		if index == nil then			
			chairModel.Parent = ChairEquipModelsFolder_Hidden
			DisableChairParticleEmitters(chairModel)

		else
			chairModel.Parent = ChairEquipModelsFolder_Shown
			local currentPivot = chairModel:GetPivot()
			local rotationOnly = currentPivot - currentPivot.Position
			local newPosition = Vector3.new(STARTING_X, 0, STARTING_Z + (index - 1) * INCREMENT_Z)
			chairModel:PivotTo(CFrame.new(newPosition) * rotationOnly)
			DisableChairParticleEmitters(chairModel)
		end
	end
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Seed changed. Update the shop's available chairs

local function SetUpSeedChangedLogic()
	
	local function GetNextResetTime()
		local currentTime = Utils.Now()
		local frequency = Chair_LootTableConfig.Settings.RESET_FREQUENCY

		return currentTime - (currentTime % frequency) + frequency
	end
	
	local function update()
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
	
	ChairShopState:GetAttributeChangedSignal(Chair_LootTableConfig.Attributes.SEED):Connect(update)
	ChairShopState:GetAttributeChangedSignal(OVERRIDE_SEED_ATTRIBUTE):Connect(function()
		update()

		local overrideSeed = ChairShopState:GetAttribute(OVERRIDE_SEED_ATTRIBUTE)
		if not overrideSeed then return end -- only run when override is set

		local currentTime = Utils.Now()
		local nextResetTime = GetNextResetTime()

		local delayTime = nextResetTime - currentTime
		delayTime+=5 -- add 5 seconds to the delay time
		task.delay(delayTime, function()
			-- make sure override still exists before removing
			if ChairShopState:GetAttribute(OVERRIDE_SEED_ATTRIBUTE) == overrideSeed then
				ChairShopState:SetAttribute(OVERRIDE_SEED_ATTRIBUTE, nil)
			end
		end)
	end)
	
	--ChairShopState:GetAttributeChangedSignal(Chair_LootTableConfig.Attributes.SEED):Connect(function()		
	--	local rng = Random.new(GetSeed())
		
	--	local availableChairs = table.clone(Chair_LootTableConfig.AvailableChairs)
	--	local chosenChairs = {}
		
	--	for i = 1, Chair_LootTableConfig.Settings.NUM_CHAIRS do
			
	--		-- All of the chairs have been picked
	--		if #availableChairs == 0 then break end
			
	--		local randomIndex = rng:NextInteger(1, #availableChairs)
	--		table.insert(chosenChairs, availableChairs[randomIndex])
	--		table.remove(availableChairs, randomIndex)
	--	end
		
	--	Chair_LootTableConfig.NormalTable = chosenChairs
		
	--	UpdateChairEquipModels()
	--end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Timer logic to change the seed depending on the reset frequency

local function SetUpRotationTimerLogic()
	task.spawn(function()
		while true do

			-- Calculate Timer Values	
			local currentTime = Utils.Now()
			local lastRotationReset = currentTime - (currentTime % Chair_LootTableConfig.Settings.RESET_FREQUENCY)

			-- Generate Seed
			local seed = lastRotationReset

			-- Update Chair Shop State Attributes
			if ChairShopState:GetAttribute(OVERRIDE_SEED_ATTRIBUTE) == nil then
				ChairShopState:SetAttribute(Chair_LootTableConfig.Attributes.SEED, seed)
			end

			-- Wait until next check
			task.wait(CHECK_INTERVAL)
		end
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()
	
	TrackChairEquipModels()
	SetUpSeedChangedLogic()
	SetUpRotationTimerLogic()
end
--------------------------------------------------------------------------------------------------------------

return module
