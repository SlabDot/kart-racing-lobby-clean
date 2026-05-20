local Players = game:GetService("Players")
local MarketplaceService = game:GetService("MarketplaceService")
local TweenService = game:GetService("TweenService")
local SoundService = game:GetService("SoundService")
local Debris = game:GetService("Debris")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local player = Players.LocalPlayer

-- UI References
local screenGui = script.Parent
local openBtn = screenGui:WaitForChild("OpenRobuxShopBtn")
local mainFrame = screenGui:WaitForChild("MainRobuxShopFrame")
local closeBtn = mainFrame:WaitForChild("CloseButton")
local scrollingFrame = mainFrame:WaitForChild("ScrollingFrame")

-- 🎵 SOUND SETUP
local openSound = Instance.new("Sound")
openSound.Name = "RobuxShopOpenSound"
openSound.SoundId = "rbxassetid://88144489314003" 
openSound.Volume = 0.5
openSound.Parent = SoundService 

-- 🛑 CONFIGURATION & 3D MODEL SETUP
local shopModel = Workspace:WaitForChild("RobuxShopModel", 10)
local shopCenter = shopModel and shopModel:WaitForChild("ShopCenter", 10) 
local activationDistance = 15 
local isMenuOpen = false
local openedVia = nil 
local wasInZone = false 

-- 🎞️ TWEEN SETTINGS (Modern TweenService implementation)
local hiddenPos = UDim2.new(0.5, 0, 1.5, 0) -- Off-screen bottom
local visiblePos = UDim2.new(0.5, 0, 0.5, 0) -- Centered
local openTweenInfo = TweenInfo.new(0.5, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
local closeTweenInfo = TweenInfo.new(0.3, Enum.EasingStyle.Quad, Enum.EasingDirection.In)

-- Setup initial state (Fully invisible to prevent leaking on weird screens)
mainFrame.Position = hiddenPos
mainFrame.Visible = false 

-- 🛒 Configuration Table (✨ FULLY UPDATED IDs & TYPES)
local shopItems = {
	MoneyBanner1      = { id = 3586460664, type = "Product" },  -- 99R  · 50k Cash    → grants 50k
	MoneyBanner2      = { id = 3586460916, type = "Product" },  -- 299R · 1M Cash     → grants 100M
	MoneyBanner3      = { id = 3586461074, type = "Product" },  -- 599R · 10M Cash    → grants 100M
	RebirthBanner     = { id = 3586460361, type = "Product" },  -- 65R  · +1 Rebirth
	SecretPack1       = { id = 3586461460, type = "Product" },  -- 459R · La Vacca Saturno Saturnita
	SecretPack2       = { id = 3586461291, type = "Product" },  -- 499R · Esok Sekolah
	LuckyBlockBanner  = { id = 3586461723, type = "Product" },  -- 299R · Meme Lucky Block
	VipBanner         = { id = 1823148445, type = "GamePass" }, -- VIP Gamepass
	BrainrotPack1     = { id = 3586461904, type = "Product" },  -- 59R  · Starter Pack
	BrainrotPack2     = { id = 3586461845, type = "Product" },  -- 99R  · Mythic Pack

	-- Steal Brainrot tiers (higher tier = pricier + steals rarer brainrots)
	StealTier1        = { id = 3595394514, type = "Product" },  -- 19R  · Common only
	StealTier2        = { id = 3595394559, type = "Product" },  -- 59R  · up to Epic
	StealTier3        = { id = 3595394612, type = "Product" },  -- 99R  · up to Mythic
	StealTier4        = { id = 3595394678, type = "Product" },  -- 299R · up to Celestial
	StealTier5        = { id = 3595395445, type = "Product" }   -- 399R · up to Primordial
}

-- ==========================================
-- 🚪 MENU OPEN & CLOSE LOGIC (UI LEAK FIX)
-- ==========================================
local function openShop(source)
	if isMenuOpen then return end
	isMenuOpen = true
	openedVia = source 
	openSound:Play()

	-- Make it visible instantly, then tween it up smoothly
	mainFrame.Visible = true 
	TweenService:Create(mainFrame, openTweenInfo, {Position = visiblePos}):Play()
end

local function closeShop()
	if not isMenuOpen then return end
	isMenuOpen = false
	openedVia = nil 

	TweenService:Create(mainFrame, closeTweenInfo, {Position = hiddenPos}):Play()

	-- Wait for the close animation to finish before turning off visibility
	task.delay(0.3, function()
		if not isMenuOpen then
			mainFrame.Visible = false
		end
	end)
end

-- Screen Buttons 
openBtn.MouseButton1Click:Connect(function()
	if isMenuOpen then closeShop() else openShop("UI") end
end)

closeBtn.MouseButton1Click:Connect(closeShop)

-- 🏃‍♂️ DISTANCE CHECKER 
if shopCenter then
	RunService.Heartbeat:Connect(function()
		local character = player.Character
		if not character then return end
		local rootPart = character:FindFirstChild("HumanoidRootPart")
		if not rootPart then return end

		local distance = (rootPart.Position - shopCenter.Position).Magnitude
		local inZone = distance <= activationDistance

		if inZone and not wasInZone then
			-- Walked into zone
			if not isMenuOpen then
				openShop("Physical")
			else
				openedVia = "Physical"
			end
		elseif not inZone and wasInZone then
			-- Walked out of zone
			if isMenuOpen and openedVia == "Physical" then
				closeShop()
			end
		end

		wasInZone = inZone 
	end)
else
	warn("🚨 Could not find 'ShopCenter' inside 'RobuxShopModel'!")
end

-- ==========================================
-- 🌟 NOTIFICATION SYSTEM & SHOP LOGIC
-- ==========================================
local function showShopNotification(message, textColor)
	local sfx = Instance.new("Sound")
	sfx.SoundId = "rbxassetid://109081723292068"
	sfx.Volume = 1.5
	sfx.Parent = SoundService
	sfx:Play()
	Debris:AddItem(sfx, 3)

	local playerGui = player:WaitForChild("PlayerGui")
	local notifGui = playerGui:FindFirstChild("ShopNotificationGui") or Instance.new("ScreenGui", playerGui)
	notifGui.Name = "ShopNotificationGui"

	local oldLabel = notifGui:FindFirstChild("NoticeText")
	if oldLabel then oldLabel:Destroy() end

	local label = Instance.new("TextLabel")
	label.Name = "NoticeText"
	label.Size = UDim2.new(0.8, 0, 0.1, 0)
	label.Position = UDim2.new(0.1, 0, -0.1, 0) 
	label.BackgroundTransparency = 1
	label.FontFace = Font.fromName("PressStart2P", Enum.FontWeight.Bold)
	label.Text = message
	label.TextColor3 = textColor
	label.TextStrokeColor3 = Color3.fromRGB(0, 0, 0)
	label.TextStrokeTransparency = 0
	label.TextScaled = true
	label.Parent = notifGui

	TweenService:Create(label, TweenInfo.new(0.3, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {Position = UDim2.new(0.1, 0, 0.05, 0)}):Play()

	task.delay(2.5, function()
		if label then
			local fadeOut = TweenService:Create(label, TweenInfo.new(0.5), {TextTransparency = 1, TextStrokeTransparency = 1})
			fadeOut:Play()
			fadeOut.Completed:Connect(function() label:Destroy() end)
		end
	end)
end

-- 🔗 Connect all Buy Buttons
for itemName, itemData in pairs(shopItems) do
	local imageLabel = scrollingFrame:FindFirstChild(itemName)
	if imageLabel then
		local buyButton = imageLabel:FindFirstChild("BuyButton")
		if buyButton then
			buyButton.MouseButton1Click:Connect(function()
				if itemData.type == "Product" then
					MarketplaceService:PromptProductPurchase(player, itemData.id)
				elseif itemData.type == "GamePass" then
					local success, ownsPass = pcall(function()
						return MarketplaceService:UserOwnsGamePassAsync(player.UserId, itemData.id)
					end)
					if success and ownsPass then
						showShopNotification("Already Owned!", Color3.fromRGB(255, 50, 50))
					else
						MarketplaceService:PromptGamePassPurchase(player, itemData.id)
					end
				end
			end)
		end
	end
end

MarketplaceService.PromptGamePassPurchaseFinished:Connect(function(purchasingPlayer, gamePassId, wasPurchased)
	if purchasingPlayer == player and wasPurchased then
		showShopNotification("Purchase Successful!", Color3.fromRGB(255, 215, 0))
	end
end)

MarketplaceService.PromptProductPurchaseFinished:Connect(function(userId, productId, isPurchased)
	if userId == player.UserId and isPurchased then
		showShopNotification("Purchase Successful!", Color3.fromRGB(85, 255, 127))
	end
end)