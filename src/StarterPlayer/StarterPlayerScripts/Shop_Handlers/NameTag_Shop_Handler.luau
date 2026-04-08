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
local ShopFolder = workspace.Shop
local NameTagShopTemplate = game.ReplicatedStorage.Shop.NameTagShop
local NameTagShop = nil

-- Constants
local NAME_TAG_SHOP_TAG = "NameTagShop"
local ANIMATION_ID = "rbxassetid://82981258978306"
--------------------------------------------------------------------------------------------------------------

--------------------------------------------------------------------------------------------------------------
-- PROXIMITY PROMPT SETUP

local function UpgradeNameTag()
	-- Client Validation
	local levelStatsInstance = NameTagService_Client.GetStatsInstance_Level(LocalPlayer)
	if not levelStatsInstance then return end

	local currentLevel = levelStatsInstance.Value
	
	-- Reached max level
	if NameTagService_Client.ReachedMaxLevel(LocalPlayer) then 
		ServerMessage_BindableEvent:Fire('<font color="rgb(255,0,0)">Max Level</font>')
		UISounds.PlaySound_FailedPurchase()
		return 
	end 

	local NextNameTagConfig = NameTagService_Client.GetNextNameTagConfig(LocalPlayer)
	local upgradePrice = NextNameTagConfig.Price
	local playerCash = CashService_Client.GetCash(LocalPlayer)
	if playerCash < upgradePrice then 
		local shortfall = upgradePrice - playerCash
		shortfall = Utils.FormatNumberWithCommas(shortfall)
		
		ServerMessage_BindableEvent:Fire('Need <font color="rgb(255,0,0)">$' .. shortfall .. '</font> More Cash!')
		UISounds.PlaySound_FailedPurchase()
		return 
	end

	local success, result = pcall(function()
		return RequestNameTagUpgrade_RemoteFunction:InvokeServer()
	end)

	if success and result then
		local newLevelColor = ColorConfig.Color3ToHex(NextNameTagConfig.Rarity.Color)
		
		if NextNameTagConfig.Name == "Legendary" then
			ServerMessage_BindableEvent:Fire("Unlocked " 
				.. '<font color="' .. newLevelColor .. '">' .. NextNameTagConfig.Name .. '</font>' 
				.. ", Enjoy A Free " .. ColorConfig.ColorText("Super Roll", ColorConfig.SUPER_ROLL_COLOR3)
			)
			UISounds.PlaySound_SuperRoll()
			
		else
			ServerMessage_BindableEvent:Fire("Unlocked " 
				.. '<font color="' .. newLevelColor .. '">' .. NextNameTagConfig.Name .. '</font>' 
				.. " Name Tag"
			)
			UISounds.PlaySound_SuccessfulPurchase()
		end
	else
		ServerMessage_BindableEvent:Fire('<font color="rgb(255,0,0)">Failed Upgrade</font>')
		UISounds.PlaySound_FailedPurchase()
	end
end

local function SetUpProximityPromptText(ProximityPrompt)
	local levelStatsInstance = NameTagService_Client.GetStatsInstance_Level(LocalPlayer)
	if not levelStatsInstance then return end
	
	ProximityPrompt.ActionText = "Upgrade"
	
	local function UpdateText()
		local currentLevel = levelStatsInstance.Value
		
		-- Reached Max Level
		if NameTagService_Client.ReachedMaxLevel(LocalPlayer) then
			ProximityPrompt.ObjectText = "Max Level"
			ProximityPrompt.ActionText = "Maxxed"
			return 
		end
		
		-- Missing next name tag config
		local NextNameTagConfig = NameTagService_Client.GetNextNameTagConfig(LocalPlayer)
		if not NextNameTagConfig then
			ProximityPrompt.ObjectText = "Max Level"
			ProximityPrompt.ActionText = "Maxxed"
			return 
		end
		
		ProximityPrompt.ObjectText = NextNameTagConfig.Name .. " Name Tag"
		ProximityPrompt.ActionText = "$" .. Utils.FormatNumberWithCommas(NextNameTagConfig.Price)
	end
	
	UpdateText()
	local connection = levelStatsInstance:GetPropertyChangedSignal("Value"):Connect(function()
		UpdateText()
	end)
end

local function SetUpProximityPrompt(model)
	-- Get proximity prompt
	local ProximityPrompt = model:FindFirstChild("ProximityPrompt", true)
	if not ProximityPrompt then return end

	-- Proximity Prompt Logic
	local triggerConnection = nil
	triggerConnection = ProximityPrompt.Triggered:Connect(function(player)		
		UpgradeNameTag()
	end)
	
	-- Proximity Prompt Text Update
	SetUpProximityPromptText(ProximityPrompt)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function SetUpBillboardGui(model)
	-- Get BillboardGui
	local BillboardGui = model:FindFirstChild("BillboardGui", true)
	if not BillboardGui then return end
	
	-- Set Up Title
	local TitleTextLabel = BillboardGui:FindFirstChild("TitleTextLabel")
	if not TitleTextLabel then return end
	NameTagConfig[#NameTagConfig].Rarity.GuiEffects(TitleTextLabel)
	
	
	local PlayerNameTextLabel = BillboardGui:FindFirstChild("PlayerNameTextLabel")
	local BonusLuckTextLabel = BillboardGui:FindFirstChild("BonusLuckTextLabel")
	local PriceTextLabel = BillboardGui:FindFirstChild("PriceTextLabel")
	
	PlayerNameTextLabel.Text = LocalPlayer.DisplayName
	
	local levelStatsInstance = NameTagService_Client.GetStatsInstance_Level(LocalPlayer)
	if not levelStatsInstance then return end
	
	local NameGuiEffects = nil
	
	local function UpdateNameGuiEffects(level)
		if NameGuiEffects then
			NameGuiEffects:Destroy()
			NameGuiEffects = nil
		end
		
		local currentNameTagConfig = NameTagConfig[level]
		if not currentNameTagConfig then return end
		
		NameGuiEffects = currentNameTagConfig.Rarity.GuiEffects(PlayerNameTextLabel)
	end
	
	local function UpdateBillboardGui()
		local currentLevel = levelStatsInstance.Value

		-- Reached Max Level
		if NameTagService_Client.ReachedMaxLevel(LocalPlayer) then
			UpdateNameGuiEffects(#NameTagConfig)
			BonusLuckTextLabel.Visible = false
			PriceTextLabel.Visible = false
			return 
		end

		-- Missing next name tag config
		local NextNameTagConfig = NameTagService_Client.GetNextNameTagConfig(LocalPlayer)
		if not NextNameTagConfig then
			UpdateNameGuiEffects(#NameTagConfig)
			BonusLuckTextLabel.Visible = false
			PriceTextLabel.Visible = false
			return 
		end
		
		PlayerNameTextLabel.TextColor3 = NextNameTagConfig.Rarity.Color
		BonusLuckTextLabel.Visible = true
		PriceTextLabel.Visible = true
		
		UpdateNameGuiEffects(currentLevel + 1)
		BonusLuckTextLabel.Text = "Gives +" .. NextNameTagConfig.LuckBoost * 100 .. "% Bonus Luck"
		PriceTextLabel.Text = "Price: $" .. Utils.FormatNumberWithCommas(NextNameTagConfig.Price)
	end
	
	UpdateBillboardGui()
	local connection = levelStatsInstance:GetPropertyChangedSignal("Value"):Connect(function()
		UpdateBillboardGui()
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function HandleAnimation(topDancingModel, animationId)
	local animator = topDancingModel.Humanoid.Animator

	local animation = Instance.new("Animation")
	animation.Parent = animator
	animation.AnimationId = animationId

	local animationTrack = animator:LoadAnimation(animation)
	animationTrack:Play()
end

local function SetUpModel(model)
	-- Apply Description
	local successDesc, description = pcall(function()
		return Players:GetHumanoidDescriptionFromUserIdAsync(LocalPlayer.UserId)
	end)
	if successDesc then
		model.Humanoid:ApplyDescription(description)
	end

	-- Handle Animation
	HandleAnimation(model, ANIMATION_ID)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function SetUp(model)
	SetUpProximityPrompt(model)
	SetUpBillboardGui(model)
	SetUpModel(model)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Public Functions

function module.GetNameTagShop()
	return NameTagShop
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()
	NameTagShop = NameTagShopTemplate:Clone()
	NameTagShop.Parent = ShopFolder
	SetUp(NameTagShop)
end
--------------------------------------------------------------------------------------------------------------


return module
