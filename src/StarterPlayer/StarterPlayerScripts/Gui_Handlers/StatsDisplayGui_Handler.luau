local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local MarketplaceService = game:GetService("MarketplaceService")
local LocalPlayer = Players.LocalPlayer
local RunService = game:GetService("RunService")

-- Utils
local Utils = require(game.ReplicatedStorage.Services.Utils)

-- UI References
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")
local PlayerStateGui = PlayerGui:WaitForChild("StatsDisplayGui")

-- Specific UI References
local Frame = PlayerStateGui:WaitForChild("Frame")
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Cash
local CASH_INSTANT_NAME = "Cash"
local CASH_LERP_DURATION = 1  -- total animation time

local Cash_TextLabel = Frame:WaitForChild("Cash_TextLabel")

local function SetUpCash(textLabel)
	
	-- leaderstats 
	local leaderstats = LocalPlayer:WaitForChild("leaderstats")
	if not leaderstats then return end
	
	-- stats instance
	local statsInstance = leaderstats:WaitForChild(CASH_INSTANT_NAME)
	if not statsInstance then return end
	
	-- local variables
	local currentDisplayCashValue = 0
	local cashAnimationConnection = nil
	
	-- Update Cash Function
	local function UpdateCash(textLabel, cashValue)
		local roundedCashValue = math.floor(cashValue + 0.5)
		currentDisplayCashValue = roundedCashValue

		if roundedCashValue >= 0 then
			textLabel.Text = "$" .. Utils.FormatNumberWithCommas(roundedCashValue)
			textLabel.TextColor3 = Color3.fromRGB(0, 255, 0)
		else
			textLabel.Text = "-$" .. Utils.FormatNumberWithCommas(math.abs(roundedCashValue))
			textLabel.TextColor3 = Color3.fromRGB(255, 0, 0)
		end
	end
	
	-- Update cash animation function
	local function UpdateCashAnimation(startCashValue, endCashValue)
		
		-- Disconnect any existing animation connection
		if cashAnimationConnection then
			cashAnimationConnection:Disconnect()
			cashAnimationConnection = nil
		end

		local startTime = Utils.Now()

		cashAnimationConnection = RunService.RenderStepped:Connect(function()
			
			-- Text label has been destroyed
			if not textLabel or not textLabel:IsDescendantOf(game) then
				cashAnimationConnection:Disconnect()
				cashAnimationConnection = nil
				return
			end

			local alpha = (Utils.Now() - startTime) / CASH_LERP_DURATION
			
			-- Animation completed
			if alpha >= 1 then
				cashAnimationConnection:Disconnect()
				cashAnimationConnection = nil
				UpdateCash(textLabel, endCashValue)
				return
			end
			
			-- Update
			local displayCashValue = (endCashValue - startCashValue) * alpha + startCashValue
			UpdateCash(textLabel, displayCashValue)
		end)
	end
	
	-- Initial Update
	UpdateCash(textLabel, statsInstance.Value)

	-- Connect Update to stats instance changes
	local UpdateCashConnection = statsInstance:GetPropertyChangedSignal("Value"):Connect(function()
		UpdateCashAnimation(currentDisplayCashValue, statsInstance.Value)
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Guaranteed Jackpot Rolls

local GuaranteedJackpotService_Client = require(game.ReplicatedStorage.Services.PlayerServices.SpecialRoll.GuaranteedJackpotService_Client)
local GuaranteedJackpot_TextLabel = Frame:WaitForChild("GuaranteedJackpot_TextLabel")

local function SetUpGuaranteedJackpots()
	local statsInstance = GuaranteedJackpotService_Client.GetStatsInstance_GuaranteedJackpots(LocalPlayer)
	if not statsInstance then return end
	
	local function UpdateGuaranteedJackpots(newValue)
		GuaranteedJackpot_TextLabel.Text = "Ultimate Rolls: " .. newValue
		GuaranteedJackpot_TextLabel.Visible = (newValue ~= 0)
	end
	
	UpdateGuaranteedJackpots(statsInstance.Value)
	local UpdateGuaranteedJackpotRollsConnection = statsInstance:GetPropertyChangedSignal("Value"):Connect(function()
		UpdateGuaranteedJackpots(statsInstance.Value)
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Super Rolls

local SuperRollService_Client = require(game.ReplicatedStorage.Services.PlayerServices.SpecialRoll.SuperRollService_Client)
local SuperRolls_TextLabel = Frame:WaitForChild("SuperRolls_TextLabel")

local function SetUpSuperRolls()
	local statsInstance = SuperRollService_Client.GetStatsInstance_SuperRolls(LocalPlayer)
	if not statsInstance then return end
	
	local function UpdateSuperRolls(newValue)
		SuperRolls_TextLabel.Text = "Super Rolls: " .. newValue
		SuperRolls_TextLabel.Visible = (newValue ~= 0)
	end
	
	UpdateSuperRolls(statsInstance.Value)
	local UpdateSuperRollsConnection = statsInstance:GetPropertyChangedSignal("Value"):Connect(function()
		UpdateSuperRolls(statsInstance.Value)
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Lucky Rolls

local LuckyRollService_Client = require(game.ReplicatedStorage.Services.PlayerServices.SpecialRoll.LuckyRollService_Client)
local LuckyRolls_TextLabel = Frame:WaitForChild("LuckyRolls_TextLabel")

local function SetUpLuckyRolls()
	local statsInstance = LuckyRollService_Client.GetStatsInstance_LuckyRolls(LocalPlayer)
	if not statsInstance then return end
	
	local function UpdateLuckyRolls(newValue)
		LuckyRolls_TextLabel.Text = "Lucky Rolls: " .. newValue
		LuckyRolls_TextLabel.Visible = (newValue ~= 0)
	end
	
	UpdateLuckyRolls(statsInstance.Value)
	local UpdateLuckyRollsConnection = statsInstance:GetPropertyChangedSignal("Value"):Connect(function()
		UpdateLuckyRolls(statsInstance.Value)
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Total Luck

local LuckService_Client = require(game.ReplicatedStorage.Services.PlayerServices.LuckService_Client)
local TotalLuck_TextLabel = Frame:WaitForChild("TotalLuck_TextLabel")

local function SetUpTotalLuck()
	local statsInstance = LuckService_Client.GetStatsInstance_TotalLuck(LocalPlayer)
	if not statsInstance then return end
	
	local function UpdateTotalLuck(newValue)	
		local displayPercentage  = Utils.FormatDecimalAsPercentage(newValue)
		TotalLuck_TextLabel.Text = displayPercentage .. " Bonus Luck"
	end
	
	UpdateTotalLuck(statsInstance.Value)
	local UpdateTotalLuckConnection = statsInstance:GetPropertyChangedSignal("Value"):Connect(function()
		UpdateTotalLuck(statsInstance.Value)
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Name Tag Level Luck Boost

local ColorConfig = require(game.ReplicatedStorage.Services.Configs.ColorConfig)
local NameTagConfig = require(game.ReplicatedStorage.Services.Configs.NameTagConfig)
local NameTagService_Client = require(game.ReplicatedStorage.Services.PlayerServices.NameTagService_Client)
local NameTagLuckBoost_TextLabel = Frame:WaitForChild("NameTagLuckBoost_TextLabel")

local function SetUpNameTagLuckBoost()
	local statsInstance = NameTagService_Client.GetStatsInstance_Level(LocalPlayer)
	if not statsInstance then return end
	
	NameTagLuckBoost_TextLabel.RichText = true
	
	local function UpdateNameTagLuckBoost(newLevel)
		local nameTagConfig = NameTagConfig[newLevel]
		if not nameTagConfig then 
			NameTagLuckBoost_TextLabel.Visible = false
			return 
		end
				
		local luckBoostPercentage = Utils.FormatDecimalAsPercentage(nameTagConfig.LuckBoost)
		
		local rarityName = nameTagConfig.Name
		local rarityColor = nameTagConfig.Rarity.Color
		local coloredRarityName = ColorConfig.ColorText(rarityName, rarityColor)
		
		NameTagLuckBoost_TextLabel.Text = "+" .. luckBoostPercentage .. " (" .. coloredRarityName .. " Name Tag)"
		NameTagLuckBoost_TextLabel.Visible = (newLevel ~= 0)
	end
	
	UpdateNameTagLuckBoost(statsInstance.Value)
	local UpdateNameTagLuckBoostConnection = statsInstance:GetPropertyChangedSignal("Value"):Connect(function()
		UpdateNameTagLuckBoost(statsInstance.Value)
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Joined Group Luck Boost

local LuckService_Client = require(game.ReplicatedStorage.Services.PlayerServices.LuckService_Client)
local GroupLuckBoost_TextLabel = Frame:WaitForChild("GroupLuckBoost_TextLabel")

local function SetUpJoinedGroupLuckBoost()
	local statsInstance = LuckService_Client.GetStatsInstance_TotalLuck_Group(LocalPlayer)
	if not statsInstance then return end
	
	local function UpdateJoinedGroupLuckBoost(newValue)
		local displayPercentage = Utils.FormatDecimalAsPercentage(newValue)
		
		GroupLuckBoost_TextLabel.Text = "+" .. displayPercentage .. " (Group)"
		GroupLuckBoost_TextLabel.Visible = (newValue ~= 0)
	end
	
	UpdateJoinedGroupLuckBoost(statsInstance.Value)
	local UpdateJoinedGroupLuckBoostConnection = statsInstance:GetPropertyChangedSignal("Value"):Connect(function()
		UpdateJoinedGroupLuckBoost(statsInstance.Value)
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Friend Luck Boost

local LuckService_Client = require(game.ReplicatedStorage.Services.PlayerServices.LuckService_Client)
local FriendsTrackerService_Client = require(game.ReplicatedStorage.Services.PlayerServices.FriendsTrackerService_Client)
local FriendLuckBoost_TextLabel = Frame:WaitForChild("FriendLuckBoost_TextLabel")

local function SetUpFriendLuckBoost()
	local luckStatsInstance = LuckService_Client.GetStatsInstance_TotalLuck_Friend(LocalPlayer)
	if not luckStatsInstance then return end
	
	local friendCountStatsInstance = FriendsTrackerService_Client.GetStatsInstance_FriendCount(LocalPlayer)
	if not friendCountStatsInstance then return end
	
	local function UpdateFriendLuckBoost()
		local displayLuckPercentage = Utils.FormatDecimalAsPercentage(luckStatsInstance.Value)
		local friendCount = friendCountStatsInstance.Value
		local friendLabel = (friendCount == 1) and "Friend" or "Friends"

		FriendLuckBoost_TextLabel.Text = string.format("+%s (%d %s)", displayLuckPercentage, friendCount, friendLabel)
		FriendLuckBoost_TextLabel.Visible = (luckStatsInstance.Value ~= 0)
	end
	
	UpdateFriendLuckBoost()
	
	local UpdateFriendLuckBoostConnection = luckStatsInstance:GetPropertyChangedSignal("Value"):Connect(function()
		UpdateFriendLuckBoost()
	end)
	
	local UpdateFriendLuckBoostConnection2 = friendCountStatsInstance:GetPropertyChangedSignal("Value"):Connect(function()
		UpdateFriendLuckBoost()
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Keys
local ColorConfig = require(game.ReplicatedStorage.Services.Configs.ColorConfig)
local KeysService_Client = require(game.ReplicatedStorage.Services.PlayerServices.Chair.KeyService_Client)
local Keys_TextLabel = Frame:WaitForChild("Keys_TextLabel")

local function SetUpKeys()
	local statsInstance = KeysService_Client.GetStatsInstance_Keys(LocalPlayer)
	if not statsInstance then return end
	
	Keys_TextLabel.TextColor3 = ColorConfig.KEY_COLOR3
	
	local function UpdateKeys()
		Keys_TextLabel.Text = "Keys: " .. statsInstance.Value
	end
	
	UpdateKeys()
	local UpdateKeysConnection = statsInstance:GetPropertyChangedSignal("Value"):Connect(function()
		UpdateKeys()
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Equipped Chair

local ChairConfig = require(game.ReplicatedStorage.Services.Configs.ChairConfig)
local ChairEquipService_Client = require(game.ReplicatedStorage.Services.PlayerServices.Chair.ChairEquipService_Client)
local EquippedChair_TextLabel = Frame:WaitForChild("EquippedChair_TextLabel")

local function SetUpEquippedChair()
	local statsInstance = ChairEquipService_Client.GetStatsInstance_EquippedChair(LocalPlayer)
	if not statsInstance then return end
	
	local function UpdateEquippedChair()
		local chairName = statsInstance.Value
		
		local chairConfig = ChairConfig[chairName]
		if not chairConfig then return end  -- Chair Config doesn't exist
		
		EquippedChair_TextLabel.Text = "Chair: " .. chairConfig.DisplayName
	end
	
	UpdateEquippedChair()
	local UpdateEquippedChairConnection = statsInstance:GetPropertyChangedSignal("Value"):Connect(function()
		UpdateEquippedChair()
	end)
end

--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Event Spinner Tickets
local ColorConfig = require(game.ReplicatedStorage.Services.Configs.ColorConfig)
local EventSpinnerTicketService_Client = require(game.ReplicatedStorage.Services.PlayerServices.Event.EventSpinnerTicketService_Client)
local EventSpinnerTickets_TextLabel = Frame:WaitForChild("EventSpinnerTickets_TextLabel")

local function SetUpEventSpinnerTickets()
	local statsInstance = EventSpinnerTicketService_Client.GetStatsInstance_EventSpinnerTickets(LocalPlayer)
	if not statsInstance then return end
	
	EventSpinnerTickets_TextLabel.TextColor3 = ColorConfig.EVENT_SPINNER_TICKET_COLOR3
	
	local function UpdateText()
		EventSpinnerTickets_TextLabel.Text = "Event Tickets: " .. Utils.FormatNumberWithCommas(statsInstance.Value)
		EventSpinnerTickets_TextLabel.Visible = statsInstance.Value ~= 0
	end
	
	UpdateText()
	local UpdateConnection = statsInstance:GetPropertyChangedSignal("Value"):Connect(function()
		UpdateText()
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()
	
	-- Cash
	SetUpCash(Cash_TextLabel)
	
	-- Luck
	SetUpTotalLuck()
	
	NameTagLuckBoost_TextLabel.Visible = false
	GroupLuckBoost_TextLabel.Visible = false
	FriendLuckBoost_TextLabel.Visible = false
	--SetUpNameTagLuckBoost()
	--SetUpJoinedGroupLuckBoost()
	--SetUpFriendLuckBoost()
	
	-- Special Rolls
	SetUpGuaranteedJackpots()
	SetUpSuperRolls()
	SetUpLuckyRolls()
	
	-- Chairs
	SetUpKeys()
	SetUpEquippedChair()
	
	-- Events
	SetUpEventSpinnerTickets()
	
	Frame.Visible = true
end
--------------------------------------------------------------------------------------------------------------


return module
