local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local LocalPlayer = Players.LocalPlayer
local CollectionService = game:GetService("CollectionService")

-- Configs
local ColorConfig = require(game.ReplicatedStorage.Services.Configs.ColorConfig)

-- Chair Services
local KeyService_Client = require(game.ReplicatedStorage.Services.PlayerServices.Chair.KeyService_Client)
local ChairCollectionService_Client = require(game.ReplicatedStorage.Services.PlayerServices.Chair.ChairCollectionService_Client)

-- Constants
local CHAIR_SHOP_MODEL_TAG = "ChairShopModel"
local PREMIUM_CHAIR_SHOP_MODEL_TAG = "PremiumCrate"
local CHAIR_PRICE = ChairCollectionService_Client.GetChairPrice()

-- Variables
local ChairShopModelTarget = nil
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function Initialize_GuiDisplay(model)
	local isPremiumCrate = model:GetAttribute("IsPremium") == true
		isPremiumCrate = isPremiumCrate or CollectionService:HasTag(model, PREMIUM_CHAIR_SHOP_MODEL_TAG)

	-- GUI References
	local BillboardGui = model:FindFirstChild("BillboardGui", true)
	if not BillboardGui then return end

	local Frame = BillboardGui:FindFirstChild("Frame")
	if not Frame then return end

	local Price_TextLabel = Frame.Price_TextLabel
	if not Price_TextLabel then return end

	if isPremiumCrate then
		Price_TextLabel.Text = "Price: Robux Only"
		Price_TextLabel.TextColor3 = ColorConfig.GOOD_COLOR3
		return
	end

	local statsInstance = KeyService_Client.GetStatsInstance_Keys(LocalPlayer)
	if not statsInstance then return end

	local function UpdatePriceText()
		local keysValue = statsInstance.Value
		Price_TextLabel.Text = "Price: " .. keysValue .. "/" .. CHAIR_PRICE .." Keys"

		-- Update Color
		if keysValue >= CHAIR_PRICE then Price_TextLabel.TextColor3 = ColorConfig.GOOD_COLOR3
		else Price_TextLabel.TextColor3 = ColorConfig.BAD_COLOR3 end
	end

	UpdatePriceText()
	local connection = statsInstance:GetPropertyChangedSignal("Value"):Connect(function()
		UpdatePriceText()
	end)
end

local function Initialize_ProximityPrompt(model)
	local isPremiumCrate = model:GetAttribute("IsPremium") == true
	isPremiumCrate = isPremiumCrate or CollectionService:HasTag(model, PREMIUM_CHAIR_SHOP_MODEL_TAG)

	-- Get proximity prompt
	local ProximityPrompt = model:FindFirstChild("ProximityPrompt", true)
	if not ProximityPrompt then return end

	-- Proximity Prompt Text Update
	if isPremiumCrate then
		ProximityPrompt.ObjectText = "Premium Chair Crate"
		ProximityPrompt.ActionText = "Buy"
	else
		ProximityPrompt.ObjectText = "Chair Crate (" .. CHAIR_PRICE .. " Keys)"
		ProximityPrompt.ActionText = "Purchase"
	end

	-- Proximity Prompt Logic
	local triggerConnection = nil
	isPremiumCrate = isPremiumCrate or ProximityPrompt:GetAttribute("IsPremium") == true
	triggerConnection = ProximityPrompt.Triggered:Connect(function(player)
		ChairCollectionService_Client.RequestPurchaseChair_Keys(isPremiumCrate)
	end)
end


local function Initialize_ChairShopModels()
	local initializedModels = {}

	local function InitializeModel(model)
		if not model:IsA("Model") then return end
		if initializedModels[model] then return end
		initializedModels[model] = true

		-- Initialzie Chair Shop Model Variable
		ChairShopModelTarget = model

		-- Initialize Gui Display
		Initialize_GuiDisplay(model)

		-- Initialize Proximity Prompt
		Initialize_ProximityPrompt(model)
	end

	for _, model in CollectionService:GetTagged(CHAIR_SHOP_MODEL_TAG) do
		InitializeModel(model)
	end

	for _, model in CollectionService:GetTagged(PREMIUM_CHAIR_SHOP_MODEL_TAG) do
		InitializeModel(model)
	end
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Public Functions

function module.GetChairShopModelTarget()
	return ChairShopModelTarget
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()
	Initialize_ChairShopModels()
end
--------------------------------------------------------------------------------------------------------------

return module
