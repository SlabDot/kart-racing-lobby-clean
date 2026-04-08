local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local LocalPlayer = Players.LocalPlayer
local CollectionService = game:GetService("CollectionService")

-- Configs
local ColorConfig = require(game.ReplicatedStorage.Services.Configs.ColorConfig)
local ChairConfig = require(game.ReplicatedStorage.Services.Configs.ChairConfig)
local Chair_LootTableConfig = require(game.ReplicatedStorage.Services.Configs.Chair_LootTableConfig)

-- Utils
local Utils = require(game.ReplicatedStorage.Services.Utils)

-- Chair Services
local ChairEquipService_Client = require(game.ReplicatedStorage.Services.PlayerServices.Chair.ChairEquipService_Client)
local ChairCollectionService_Client = require(game.ReplicatedStorage.Services.PlayerServices.Chair.ChairCollectionService_Client)

-- Constants
local CHAIR_EQUIP_MODEL_TAG = "ChairEquipModel"
local CHAIR_NAME_ATTRIBUTE = "ChairName"

-- References
local ChairShopState = game.ReplicatedStorage.ChairShopState
local ChairEquipModelsFolder = game.Workspace:WaitForChild("Chair"):WaitForChild("ChairEquipModels")
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function IsChairShowcased(chairName)
	return table.find(Chair_LootTableConfig.NormalTable, chairName) ~= nil
end

local function UpdateChairBlackout(model, isBlackout)
	if isBlackout then
		local highLight : Highlight = model:FindFirstChild("Highlight") or Instance.new("Highlight")
		highLight.FillColor = Color3.fromRGB()
		highLight.FillTransparency = 0
		highLight.DepthMode = Enum.HighlightDepthMode.Occluded
		highLight.Parent = model
	elseif model:FindFirstChild("Highlight") then
		model:FindFirstChild("Highlight"):Destroy()
	end
end

local function Initialize_GuiDisplay(model)

	-- Attributes
	local ChairName = model:GetAttribute(CHAIR_NAME_ATTRIBUTE)

	-- Chair Config
	local currentChairConfig = ChairConfig[ChairName]
	if not currentChairConfig then return end

	-- GUI References
	local BillboardGui = model.GuiAttachment.BillboardGui
	local Frame = BillboardGui.Frame
	local Equipped_TextLabel = Frame.Equipped_TextLabel
	local Locked_TextLabel = Frame.Locked_TextLabel
	local ChairName_TextLabel = Frame.ChairName_TextLabel
	local CashMultiplier_TextLabel = Frame.CashMultiplier_TextLabel
	local LootChance_TextLabel = Frame.LootChance_TextLabel

	BillboardGui.Enabled = true
	Equipped_TextLabel.Visible = false
	ChairName_TextLabel.Text = currentChairConfig.DisplayName
	CashMultiplier_TextLabel.Visible = false

	-- Update Loot Chance Text
	local lootChance = Chair_LootTableConfig.GetLootChance(Chair_LootTableConfig.NormalTable, ChairName)
	local lootChanceText = Utils.RoundDecimal_KeepOneSignificantDecimalDigit(lootChance)
	LootChance_TextLabel.Text = lootChanceText .. "%"

	if lootChance == 0 then
		ChairName_TextLabel.Text = "[LIMITED] " .. currentChairConfig.DisplayName
	end

	if lootChance == 0 and currentChairConfig.Unlock_Description then
		LootChance_TextLabel.Text = currentChairConfig.Unlock_Description
	end


	-- Collection Amount Update
	local collectionAmount_StatsInstance = ChairCollectionService_Client.GetStatsInstance_Chair(LocalPlayer, ChairName)
	if not collectionAmount_StatsInstance then return end

	local function UpdateCollectionAmountGui()
		local collectionAmount = collectionAmount_StatsInstance.Value
		local ownsChair = collectionAmount > 0
		local shouldBlackout = IsChairShowcased(ChairName) and not ownsChair

		Locked_TextLabel.Visible = shouldBlackout

		if ownsChair then

			local totalCashMultiplier = ChairCollectionService_Client.GetTotalCashMultiplier_Chair(LocalPlayer, ChairName)

			CashMultiplier_TextLabel.Visible = true
			CashMultiplier_TextLabel.Text = "(Lvl " .. collectionAmount .. ") " .. totalCashMultiplier .. "x Cash Multiplier"
		end

		if not ownsChair then

			local totalCashMultiplier = ChairCollectionService_Client.GetTotalCashMultiplier_Chair(LocalPlayer, ChairName)
			CashMultiplier_TextLabel.Visible = true
			CashMultiplier_TextLabel.Text = totalCashMultiplier .. "x Cash Multiplier"
		end

		UpdateChairBlackout(model, shouldBlackout)
	end

	UpdateCollectionAmountGui()
	local CollectionAmountConnection = collectionAmount_StatsInstance:GetPropertyChangedSignal("Value"):Connect(function()
		UpdateCollectionAmountGui()
	end)

	ChairShopState:GetAttributeChangedSignal(Chair_LootTableConfig.Attributes.SEED):Connect(function()
		UpdateCollectionAmountGui()
	end)


	-- Equip Connection Update
	local equippedChair_StatsInstance = ChairEquipService_Client.GetStatsInstance_EquippedChair(LocalPlayer)
	if not equippedChair_StatsInstance then return end

	local function UpdateEquipGui()
		local equippedChair = equippedChair_StatsInstance.Value

		if equippedChair == ChairName then
			Equipped_TextLabel.Visible = true
		else
			Equipped_TextLabel.Visible = false
		end
	end

	UpdateEquipGui()
	local EquipConnection = equippedChair_StatsInstance:GetPropertyChangedSignal("Value"):Connect(function()
		UpdateEquipGui()
	end)
end

local function Initialize_ProximityPrompt(model)

	-- Attributes
	local ChairName = model:GetAttribute(CHAIR_NAME_ATTRIBUTE)

	-- Chair Config
	local currentChairConfig = ChairConfig[ChairName]
	if not currentChairConfig then return end

	-- Get proximity prompt
	local ProximityPrompt = model:FindFirstChild("ProximityPrompt", true)
	if not ProximityPrompt then return end

	-- Proximity Prompt Text Update
	ProximityPrompt.ObjectText = currentChairConfig.DisplayName
	ProximityPrompt.ActionText = "Equip"

	-- Proximity Prompt Logic
	local triggerConnection = nil
	triggerConnection = ProximityPrompt.Triggered:Connect(function(player)
		ChairEquipService_Client.RequestEquipChair(ChairName)
	end)
end

local function DisableParticleEmitters(model)
	local function DisableParticleEmitter(emitter)
		if not emitter:IsA("ParticleEmitter") then return end
		emitter.Enabled = false
		emitter:GetPropertyChangedSignal("Enabled"):Connect(function()
			if emitter.Enabled then
				emitter.Enabled = false
			end
		end)
	end

	for _, descendant in model:GetDescendants() do
		DisableParticleEmitter(descendant)
	end

	model.DescendantAdded:Connect(function(descendant)
		DisableParticleEmitter(descendant)
	end)
end

local function DisableChairEquipFolderParticleEmitters()
	local function DisableEmitter(descendant)
		if not descendant:IsA("ParticleEmitter") then return end
		descendant.Enabled = false
		descendant:GetPropertyChangedSignal("Enabled"):Connect(function()
			if descendant.Enabled then
				descendant.Enabled = false
			end
		end)
	end

	for _, descendant in ChairEquipModelsFolder:GetDescendants() do
		DisableEmitter(descendant)
	end

	ChairEquipModelsFolder.DescendantAdded:Connect(function(descendant)
		DisableEmitter(descendant)
	end)
end

local function Initialize_ChairEquipModels()
	DisableChairEquipFolderParticleEmitters()

	for _, model in CollectionService:GetTagged(CHAIR_EQUIP_MODEL_TAG) do
		if not model:IsA("Model") then return end

		DisableParticleEmitters(model)

		-- Initialize Gui Display
		Initialize_GuiDisplay(model)

		-- Initialize Proximity Prompt
		Initialize_ProximityPrompt(model)
	end
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()
	Initialize_ChairEquipModels()
end
--------------------------------------------------------------------------------------------------------------

return module
