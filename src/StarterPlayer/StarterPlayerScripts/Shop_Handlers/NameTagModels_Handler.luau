local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local LocalPlayer = Players.LocalPlayer
local CollectionService = game:GetService("CollectionService")
local UserService = game:GetService("UserService")
local MarketplaceService = game:GetService("MarketplaceService")

-- Configs
local ColorConfig = require(game.ReplicatedStorage.Services.Configs.ColorConfig)
local RarityConfig = require(game.ReplicatedStorage.Services.Configs.RarityConfig)
local NameTagConfig = require(game.ReplicatedStorage.Services.Configs.NameTagConfig)

-- Utils
local Utils = require(game.ReplicatedStorage.Services.Utils)

-- Game Services
local NameTagService_Client = require(game.ReplicatedStorage.Services.PlayerServices.NameTagService_Client)
local CashService_Client = require(game.ReplicatedStorage.Services.PlayerServices.CashService_Client)

-- Sounds
local UISounds = require(game.ReplicatedStorage.Services.MySoundService.UISounds)

-- Bindable Events
local ServerMessage_BindableEvent = game.ReplicatedStorage.BindableEvents.ServerMessage.ServerMessage

-- Remote Functions
local RequestNameTagUpgrade_RemoteFunction = game.ReplicatedStorage.RemoteEvents.Shop.RequestNameTagUpgrade

-- References
local NameTagModelsFolder = workspace.NameTagModels
local NameTagModel_TemplateFolder = game.ReplicatedStorage.NameTagModelTemplates
local NameTagModels = {}

-- Constants
local NAME_TAG_MODEL_TAG = "NameTagModel"
local ANIMATION_ID = "rbxassetid://82981258978306"
--------------------------------------------------------------------------------------------------------------

local cooldown = false


--------------------------------------------------------------------------------------------------------------
local function UpgradeNameTag()

	-- Reached max level
	if NameTagService_Client.ReachedMaxLevel(LocalPlayer) then 
		ServerMessage_BindableEvent:Fire('<font color="rgb(255,0,0)">Max Level</font>')
		UISounds.PlaySound_FailedPurchase()
		return 
	end 

	---- Current Level References
	--local currentNameTagConfig = NameTagService_Client.GetCurrentNameTagConfig(LocalPlayer)
	--local currentRarity = currentNameTagConfig.Name
	--local currentModel = NameTagModels[currentRarity]
	
	-- Next Level References
	local nextNameTagConfig = NameTagService_Client.GetNextNameTagConfig(LocalPlayer)
	local nextRarity = nextNameTagConfig.Name
	local nextModel = NameTagModels[nextRarity]

	-- Check if player can afford
	local playerCash = CashService_Client.GetCash(LocalPlayer)
	local upgradePrice = nextNameTagConfig.Price
	if playerCash < upgradePrice then 
		local shortfall = upgradePrice - playerCash
		shortfall = Utils.FormatNumberWithCommas(shortfall)

		ServerMessage_BindableEvent:Fire('Need <font color="rgb(255,0,0)">$' .. shortfall .. '</font> More Cash!')
		UISounds.PlaySound_FailedPurchase()
		
		--warn("You need more cash to upgrade",cooldown)
		if not cooldown then
			--warn(cooldown)
			cooldown = true
			task.delay(120, function()
				cooldown = false
			end)
			MarketplaceService:PromptGamePassPurchase(LocalPlayer,1735782821)
		end

		return 
	end

	local success, result = pcall(function()
		return RequestNameTagUpgrade_RemoteFunction:InvokeServer()
	end)

	if success and result then
		local newLevelColor = ColorConfig.Color3ToHex(nextNameTagConfig.Rarity.Color)
	
		-- Sound Effects
		if nextNameTagConfig.GuaranteedJackpots and nextNameTagConfig.GuaranteedJackpots > 0 then
			UISounds.PlaySound_GuaranteedJackpot()
		elseif nextNameTagConfig.SuperRolls and nextNameTagConfig.SuperRolls >= 2 then
			UISounds.PlaySound_2xSuperRoll()
		elseif nextNameTagConfig.SuperRolls and nextNameTagConfig.SuperRolls > 0 then
			UISounds.PlaySound_SuperRoll()
		elseif nextNameTagConfig.LuckyRolls and nextNameTagConfig.LuckyRolls > 0 then
			UISounds.PlaySound_LuckyRoll()
		else
			UISounds.PlaySound_SuccessfulPurchase()
		end
		
		-- Message
		local message = "Unlocked " .. ColorConfig.ColorText(nextNameTagConfig.Name, nextNameTagConfig.Rarity.Color)
		
		local appendedMessage = false
		
		if nextNameTagConfig.GuaranteedJackpots and nextNameTagConfig.GuaranteedJackpots > 0 then
			local additionalMessage = " +" .. nextNameTagConfig.GuaranteedJackpots .. " Ultimate Rolls"
			local coloredAdditionalMessage = ColorConfig.ColorText(additionalMessage, ColorConfig.JACKPOT_COLOR3)
			
			message = message .. coloredAdditionalMessage
			appendedMessage = true
		end
		
		if nextNameTagConfig.SuperRolls and nextNameTagConfig.SuperRolls > 0 then
			local additionalMessage = " +" .. nextNameTagConfig.SuperRolls .. " Super Rolls"
			local coloredAdditionalMessage = ColorConfig.ColorText(additionalMessage, ColorConfig.SUPER_ROLL_COLOR3)
			
			message = message .. coloredAdditionalMessage
			appendedMessage = true
		end
		
		if nextNameTagConfig.LuckyRolls and nextNameTagConfig.LuckyRolls > 0 then
			local additionalMessage = " +" .. nextNameTagConfig.LuckyRolls .. " Lucky Rolls"
			local coloredAdditionalMessage = ColorConfig.ColorText(additionalMessage, ColorConfig.LUCKY_ROLL_COLOR3)
			
			message = message .. coloredAdditionalMessage
			appendedMessage = true
		end
		
		if not appendedMessage then
			message = message .. " Name Tag"
		end
		
		ServerMessage_BindableEvent:Fire(message)

		-- Update Models
		module.Unlocked_CurrentUpgrade()
		module.Prepare_NextUpgrade()
	else
		ServerMessage_BindableEvent:Fire('<font color="rgb(255,0,0)">Failed Upgrade</font>')
		UISounds.PlaySound_FailedPurchase()
	end
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Models

local function InitializeModel(model)	
	-- Apply Description
	local successDesc, description = pcall(function()
		return Players:GetHumanoidDescriptionFromUserIdAsync(LocalPlayer.UserId)
	end)
	if successDesc then
		model.Humanoid:ApplyDescription(description)
	end
end

local function UnlockedModel(model, animationId)	
		
	-- Animate
	local animator = model.Humanoid.Animator

	local animation = Instance.new("Animation")
	animation.Parent = animator
	animation.AnimationId = animationId

	local animationTrack = animator:LoadAnimation(animation)
	animationTrack:Play()
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Model Podiums

local function InitializeModelPodium(model)

	-- Initialize Podium
	local PodiumTopPart = model.Podium.TopPart
	PodiumTopPart.Color = Color3.fromRGB(70, 70, 70)
	PodiumTopPart.Material = Enum.Material.SmoothPlastic
end

local function UnlockedModelPodium(model)
	-- Get rarity
	local rarity = model:GetAttribute("Rarity")

	-- Color
	local rarityColor = RarityConfig[rarity].Color

	-- Initialize Podium
	local PodiumTopPart = model.Podium.TopPart
	PodiumTopPart.Color = rarityColor
	PodiumTopPart.Material = Enum.Material.Neon
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function InitializeGuiDisplay(NameTagModel)

	-- UI References
	local BillboardGui = NameTagModel.BillboardGui
	local PriceTextLabel = BillboardGui.PriceTextLabel
	local UltimateRollTextLabel = BillboardGui.UltimateRollTextLabel
	local SuperRollTextLabel = BillboardGui.SuperRollTextLabel
	local LuckyRollTextLabel = BillboardGui.LuckyRollTextLabel
	local BonusLuckTextLabel = BillboardGui.BonusLuckTextLabel
	local PlayerNameTextLabel = BillboardGui.PlayerNameTextLabel

	-- Initialize Size
	PriceTextLabel.Size = UDim2.new(0.5, 0, 0.1, 0)
	UltimateRollTextLabel.Size = UDim2.new(0.5, 0, 0.05, 0)
	SuperRollTextLabel.Size = UDim2.new(0.5, 0, 0.05, 0)
	LuckyRollTextLabel.Size = UDim2.new(0.5, 0, 0.05, 0)
	BonusLuckTextLabel.Size = UDim2.new(0.5, 0, 0.06, 0)
	PlayerNameTextLabel.Size = UDim2.new(0.5, 0, 0.075, 0)

	-- References
	local rarity = NameTagModel:GetAttribute("Rarity")
	local currentRarityConfig = RarityConfig[rarity]
	local currentNameTagConfig = NameTagConfig[currentRarityConfig.IndexValue]
	
	--warn(NameTagModel,rarity,currentRarityConfig,currentNameTagConfig,currentRarityConfig.IndexValue)

	-- Initialize Special Rolls
	if currentNameTagConfig.GuaranteedJackpots then
		UltimateRollTextLabel.Text = "+" .. currentNameTagConfig.GuaranteedJackpots .. " Ultimate Rolls"
	else
		UltimateRollTextLabel.Visible = false
	end

	if currentNameTagConfig.SuperRolls then
		SuperRollTextLabel.Text = "+" .. currentNameTagConfig.SuperRolls .. " Super Rolls"
	else
		SuperRollTextLabel.Visible = false
	end

	if currentNameTagConfig.LuckyRolls then
		LuckyRollTextLabel.Text = "+" .. currentNameTagConfig.LuckyRolls .. " Lucky Rolls"
	else
		LuckyRollTextLabel.Visible = false
	end
	
	-- Initialize Text
	PriceTextLabel.Text = "Price: $" .. Utils.FormatNumberWithCommas(currentNameTagConfig.Price)
	BonusLuckTextLabel.Text = "+" .. 	Utils.FormatDecimalAsPercentage(currentNameTagConfig.LuckBoost) .. " Bonus Luck"
	PlayerNameTextLabel.Text = LocalPlayer.DisplayName

	-- Name Effects
	currentNameTagConfig.Rarity.GuiEffects(PlayerNameTextLabel)

	-- Disable Price
	PriceTextLabel.Visible = false
end	

local function UnlockedGuiDisplay(model)
	
	-- UI References
	local BillboardGui = model.BillboardGui
	local PriceTextLabel = BillboardGui.PriceTextLabel
	local UltimateRollTextLabel = BillboardGui.UltimateRollTextLabel
	local SuperRollTextLabel = BillboardGui.SuperRollTextLabel
	local LuckyRollTextLabel = BillboardGui.LuckyRollTextLabel
	local BonusLuckTextLabel = BillboardGui.BonusLuckTextLabel
	local PlayerNameTextLabel = BillboardGui.PlayerNameTextLabel
	
	PriceTextLabel.Visible = false
	UltimateRollTextLabel.Visible = false
	SuperRollTextLabel.Visible = false
	LuckyRollTextLabel.Visible = false
	BonusLuckTextLabel.Visible = false
end

local function NextLockedGuiDisplay(model)
	
	-- UI References
	local BillboardGui = model.BillboardGui
	local PriceTextLabel = BillboardGui.PriceTextLabel
	local UltimateRollTextLabel = BillboardGui.UltimateRollTextLabel
	local SuperRollTextLabel = BillboardGui.SuperRollTextLabel
	local LuckyRollTextLabel = BillboardGui.LuckyRollTextLabel
	local BonusLuckTextLabel = BillboardGui.BonusLuckTextLabel
	local PlayerNameTextLabel = BillboardGui.PlayerNameTextLabel

	PriceTextLabel.Visible = true
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Prompt

local function InitializePrompt(model)
	-- Get proximity prompt
	local ProximityPrompt = model:FindFirstChild("ProximityPrompt", true)
	if not ProximityPrompt then return end
	
	-- References
	local rarity = model:GetAttribute("Rarity")
	local currentRarityConfig = RarityConfig[rarity]
	local currentNameTagConfig = NameTagConfig[currentRarityConfig.IndexValue]

	-- Proximity Prompt Text Update
	ProximityPrompt.ObjectText = currentNameTagConfig.Name .. " Name Tag"
	ProximityPrompt.ActionText = "$" .. Utils.FormatNumberWithCommas(currentNameTagConfig.Price)
	
	-- Disable Proximity Prompt
	ProximityPrompt.Enabled = false
	
	-- Proximity Prompt Logic
	local triggerConnection = nil
	triggerConnection = ProximityPrompt.Triggered:Connect(function(player)		
		UpgradeNameTag()
	end)
end

local function UnlockedPrompt(model)
	-- Get proximity prompt
	local ProximityPrompt = model:FindFirstChild("ProximityPrompt", true)
	if not ProximityPrompt then return end

	-- Enable Proximity Prompt
	ProximityPrompt.Enabled = false
end

local function NextLockedPrompt(model)
	-- Get proximity prompt
	local ProximityPrompt = model:FindFirstChild("ProximityPrompt", true)
	if not ProximityPrompt then return end
	
	-- Enable Proximity Prompt
	ProximityPrompt.Enabled = true
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Set Up Name Tag Models


local function Initialize_NameTagModels()
	for _, nameTagModel in NameTagModel_TemplateFolder:GetChildren() do
		local currentModel = nameTagModel:Clone()
		currentModel.Parent = NameTagModelsFolder
		
		-- Get rarity
		local currentRarity = currentModel:GetAttribute("Rarity")
				
		-- Track current Model
		NameTagModels[currentRarity] = currentModel
		
		-- Initialize Model
		InitializeModel(currentModel)
		
		-- Initialize Podium
		InitializeModelPodium(currentModel)
		
		-- Initialize Gui Display
		InitializeGuiDisplay(currentModel)
		
		-- Initailzie Prompt
		InitializePrompt(currentModel)
	end
end

local function Unlocked_Model(currentModel)
	-- Unlocked Model
	UnlockedModel(currentModel, ANIMATION_ID)

	-- Unlocked Model Podium
	UnlockedModelPodium(currentModel)

	-- Unlocked Gui Display
	UnlockedGuiDisplay(currentModel)
	
	-- Unlocked Prompt
	UnlockedPrompt(currentModel)
end

local function Initialize_UnlockedModels()
	local nameTagLevel = NameTagService_Client.GetLevel(LocalPlayer)

	for i = 1, nameTagLevel do

		-- References
		local currentNameTagConfig = NameTagConfig[i]
		local currentRarity = currentNameTagConfig.Name
		local currentModel = NameTagModels[currentRarity]

		Unlocked_Model(currentModel)
	end
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Unlocked_CurrentUpgrade()
	local nameTagLevel = NameTagService_Client.GetLevel(LocalPlayer)
	if nameTagLevel == 0 then return end
	
	-- References
	local currentNameTagConfig = NameTagConfig[nameTagLevel]
	local currentRarity = currentNameTagConfig.Name
	local currentModel = NameTagModels[currentRarity]
	
	Unlocked_Model(currentModel)
end

function module.Prepare_NextUpgrade()
	if NameTagService_Client.ReachedMaxLevel(LocalPlayer) then return end

	local nameTagLevel = NameTagService_Client.GetLevel(LocalPlayer)
	local nextNameTagLevel = nameTagLevel + 1

	-- References
	local nextNameTagConfig = NameTagConfig[nextNameTagLevel]
	local nextRarity = nextNameTagConfig.Name
	local nextModel = NameTagModels[nextRarity]

	-- Next Locked Gui Display
	NextLockedGuiDisplay(nextModel)

	-- Next Locked Model
	NextLockedPrompt(nextModel)
end

function module.GetNextUpgradeTarget()
	if NameTagService_Client.ReachedMaxLevel(LocalPlayer) then return end

	local nameTagLevel = NameTagService_Client.GetLevel(LocalPlayer)
	local nextNameTagLevel = nameTagLevel + 1

	-- References
	local nextNameTagConfig = NameTagConfig[nextNameTagLevel]
	local nextRarity = nextNameTagConfig.Name
	local nextModel = NameTagModels[nextRarity]
	
	return nextModel
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()
	Initialize_NameTagModels()
	Initialize_UnlockedModels()
	module.Prepare_NextUpgrade()
end
--------------------------------------------------------------------------------------------------------------

return module
