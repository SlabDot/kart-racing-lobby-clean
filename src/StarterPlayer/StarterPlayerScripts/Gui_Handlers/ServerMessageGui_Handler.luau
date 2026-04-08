local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local LocalPlayer = Players.LocalPlayer
local RunService = game:GetService("RunService")
local UserService = game:GetService("UserService")

-- Enums
local Enums = require(game.ReplicatedStorage.Services.Enums)
local PlayerResultsEnum = Enums.PlayerResultsEnum
local RevengeEnum = Enums.RevengeEnum

-- Configs
local GameTableConfig = require(game.ReplicatedStorage.Services.Configs.GameTableConfig)
local ColorConfig = require(game.ReplicatedStorage.Services.Configs.ColorConfig)

-- Utils
local Utils = require(game.ReplicatedStorage.Services.Utils)

-- Sounds
local UISounds = require(game.ReplicatedStorage.Services.MySoundService.UISounds)

-- UI References
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")
local ServerMessageGui = PlayerGui:WaitForChild("ServerMessageGui")

-- Specific UI References
local Frame = ServerMessageGui:WaitForChild("Frame")
local MessageTextLabel = Frame:WaitForChild("MessageTextLabel")

-- Constants
local DEFAULT_DURATION = 5
local SERVER_PURCHASE_DURATION = 10

-- Variables
local displayConnection = nil
--------------------------------------------------------------------------------------------------------------


--------------------------------------------------------------------------------------------------------------
local function StartNewDisplayConnection(duration)
	
	-- Disconnect Previous Connections
	if displayConnection then
		displayConnection:Disconnect()
		displayConnection = nil
	end

	local startTime = Utils.Now()
	displayConnection = RunService.RenderStepped:Connect(function()
		if Utils.Now() - startTime >= duration then
			Frame.Visible = false

			if displayConnection then
				displayConnection:Disconnect()
				displayConnection = nil
			end
		else
			Frame.Visible = true
		end
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Applied Super Roll Remote Event

-- Remote Events
local AppliedSpecialRoll_RemoteEvent = game.ReplicatedStorage.RemoteEvents.ServerMessage.AppliedSpecialRoll

local function SetUp_AppliedSpecialRoll_RemoteEvent()
	AppliedSpecialRoll_RemoteEvent.OnClientEvent:Connect(function(messageData)
		local player1_UserId = messageData.player1_UserId
		local player2_UserId = messageData.player2_UserId
		
		local player1 = Players:GetPlayerByUserId(player1_UserId)
		local player2 = Players:GetPlayerByUserId(player2_UserId)
		
		local player1Name = player1 and player1.DisplayName or "Player1"
		local player2Name = player2 and player2.DisplayName or "Player2"
		
		local player1_AppliedSuperRoll = messageData.player1_AppliedSuperRoll
		local player2_AppliedSuperRoll = messageData.player2_AppliedSuperRoll

		local player1_AppliedGuaranteedJackpot = messageData.player1_AppliedGuaranteedJackpot
		local player2_AppliedGuaranteedJackpot = messageData.player2_AppliedGuaranteedJackpot
		
		local player1_AppliedLuckyRoll = messageData.player1_AppliedLuckyRoll
		local player2_AppliedLuckyRoll = messageData.player2_AppliedLuckyRoll

		-- Colors		
		local JackpotText = ColorConfig.ColorText("Ultimate Roll", ColorConfig.JACKPOT_COLOR3)
		local SuperRoll2xText = ColorConfig.ColorText("2x Super Roll", ColorConfig.SUPER_ROLL_COLOR3)
		local SuperRollText = ColorConfig.ColorText("Super Roll", ColorConfig.SUPER_ROLL_COLOR3)
		local LuckyRollText = ColorConfig.ColorText("Lucky Roll", ColorConfig.LUCKY_ROLL_COLOR3)
		
		-- Player 1 Applied Guaranteed Jackpot
		if player1_AppliedGuaranteedJackpot then
			MessageTextLabel.Text = player1Name .. " Bought " .. JackpotText
			
		-- Player 2 Applied Guaranteed Jackpot
		elseif player2_AppliedGuaranteedJackpot then
			MessageTextLabel.Text = player2Name .. " Bought " .. JackpotText
			
		-- 2x Super Roll
		elseif player1_AppliedSuperRoll and player2_AppliedSuperRoll then
			MessageTextLabel.Text = SuperRoll2xText
		
		-- Player 1 Applied Super Roll
		elseif player1_AppliedSuperRoll and not player2_AppliedSuperRoll then
			MessageTextLabel.Text = player1Name .. " Bought " .. SuperRollText
		
		-- Player 2 Applied Super Roll
		elseif player2_AppliedSuperRoll and not player1_AppliedSuperRoll then
			MessageTextLabel.Text = player2Name .. " Bought " .. SuperRollText
		
		-- Player 1 Applied Lucky Roll
		elseif player1_AppliedLuckyRoll then
			MessageTextLabel.Text = player1Name .. " Applied " .. LuckyRollText
		
		-- Player 2 Applied Lucky Roll
		elseif player2_AppliedLuckyRoll then
			MessageTextLabel.Text = player2Name .. " Applied " .. LuckyRollText
			
		else
			return
		end
		
		StartNewDisplayConnection(DEFAULT_DURATION)
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Match Result Message

-- Remote Events
local MatchResultMessage_RemoteEvent = game.ReplicatedStorage.RemoteEvents.ServerMessage.MatchResultMessage

local function SetUp_MatchResultMessage_RemoteEvent()
	MatchResultMessage_RemoteEvent.OnClientEvent:Connect(function(player_Result, opponent_UserId, finalCashAmount)

		local playerName = LocalPlayer.DisplayName

		-- Get Opponent Name
		local opponentName = "Opponent"
		
		-- Get Opponent Username
		--local success, result = pcall(function()
		--	return Players:GetNameFromUserIdAsync(opponent_UserId)
		--end)
		--if success and result then
		--	opponentName = result
		--end
		
		-- Get Opponent Display Name
		local successUserInfoTable, userInfoTable = pcall(function()
			return UserService:GetUserInfosByUserIdsAsync({opponent_UserId})
		end)
		if successUserInfoTable and userInfoTable then
			if #userInfoTable > 0 then
				local user = userInfoTable[1]
				opponentName = user.DisplayName
			end
		end

		-- Update Text
		if player_Result == PlayerResultsEnum.SUCCESSFUL_SPLIT then
			finalCashAmount /= 2
		end
		local roundedPrize = math.floor(finalCashAmount + 0.5)
		local formattedPrize = Utils.FormatNumberWithCommas(roundedPrize)
		local greenDisplayPrize = '<font color="#00FF00">$' .. formattedPrize .. '</font>'
		local redDisplayPrize = '<font color="#FF0000">$' .. formattedPrize .. '</font>'

		if player_Result == PlayerResultsEnum.SUCCESSFUL_STEAL then
			MessageTextLabel.Text = "You Stole " .. greenDisplayPrize .. " From " .. opponentName .. "!"

		elseif player_Result == PlayerResultsEnum.SUCCESSFUL_SPLIT then
			MessageTextLabel.Text = "You Won " .. greenDisplayPrize .. " From Splitting With " .. opponentName .. "!"

		elseif player_Result == PlayerResultsEnum.FAILED_STEAL then
			--MessageTextLabel.Text = opponentName .. " Stole " .. redDisplayPrize .. " From You!"
			
			MessageTextLabel.Text = "You Both Stole... No One Wins " .. redDisplayPrize .. "!"
			
		elseif player_Result == PlayerResultsEnum.FAILED_SPLIT then
			MessageTextLabel.Text = opponentName .. " Stole " .. redDisplayPrize .. " From You!"
		end

		StartNewDisplayConnection(GameTableConfig.MATCH_RESULT_MESSAGE_DURATION)
	end)
end
--------------------------------------------------------------------------------------------------------------


--------------------------------------------------------------------------------------------------------------
-- Revenge Message

-- Remote Events
local RevengeMessage_RemoteEvent = game.ReplicatedStorage.RemoteEvents.ServerMessage.RevengeMessage

local function SetUp_RevengeMessage_RemoteEvent()
	RevengeMessage_RemoteEvent.OnClientEvent:Connect(function(revengeEnum, opponent_UserId, prizeAmount)
		
		local playerName = LocalPlayer.DisplayName
		
		-- Get Opponent Name
		local opponentName = "Opponent"

		-- Get Opponent Username
		--local success, result = pcall(function()
		--	return Players:GetNameFromUserIdAsync(opponent_UserId)
		--end)
		--if success and result then
		--	opponentName = result
		--end

		-- Get Opponent Display Name
		local successUserInfoTable, userInfoTable = pcall(function()
			return UserService:GetUserInfosByUserIdsAsync({opponent_UserId})
		end)
		if successUserInfoTable and userInfoTable then
			if #userInfoTable > 0 then
				local user = userInfoTable[1]
				opponentName = user.DisplayName
			end
		end
		
		-- Prize
		local roundedPrize = math.floor(prizeAmount + 0.5)
		local formattedPrize = Utils.FormatNumberWithCommas(roundedPrize)
		local greenDisplayPrize = '<font color="#00FF00">$' .. formattedPrize .. '</font>'
		local redDisplayPrize = '<font color="#FF0000">$' .. formattedPrize .. '</font>'
		
		if revengeEnum == RevengeEnum.STEALER then
			MessageTextLabel.Text = "You Revenge Stole " .. greenDisplayPrize .. " From " .. opponentName .. "!"
			UISounds.PlaySound_RevengeStoled()
			
		elseif revengeEnum == RevengeEnum.VICTIM then
			MessageTextLabel.Text = opponentName .. " Revenge Stole " .. redDisplayPrize .. " From You!"
			UISounds.PlaySound_RevengeStolenFrom()
		end
		
		StartNewDisplayConnection(DEFAULT_DURATION)
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Successfully Bought Chair Crate Message

-- Remote Events
local SuccessfullyBoughtChairCrateMessage_RemoteEvent = game.ReplicatedStorage.RemoteEvents.ServerMessage.SuccessfullyBoughtChairCrateMessage

-- Configs
local ChairConfig = require(game.ReplicatedStorage.Services.Configs.ChairConfig)

-- Chair Services
local ChairCollectionService_Client = require(game.ReplicatedStorage.Services.PlayerServices.Chair.ChairCollectionService_Client)

local function SetUp_SuccessfullyBoughtChairCrateMessage_RemoteEvent()
	-- Disable Server Message From ChairCrate. We have Collection Notification Gui Instead
	if true then return end

	SuccessfullyBoughtChairCrateMessage_RemoteEvent.OnClientEvent:Connect(function(chosenChairName)
		
		local currentChairConfig = ChairConfig[chosenChairName]
		if not currentChairConfig then return end

		-- Success
		local totalCashMultiplier = ChairCollectionService_Client.GetTotalCashMultiplier_Chair(LocalPlayer, chosenChairName)
		local totalCashMultiplierText = " (" .. totalCashMultiplier .. "x Cash Multiplier)"

		local message = ColorConfig.ColorText("+1 " .. currentChairConfig.DisplayName .. totalCashMultiplierText, ColorConfig.GOOD_COLOR3)
		
		MessageTextLabel.Text = message
		UISounds.PlaySound_ChairShop_SuccessfulPurchase()
		
		StartNewDisplayConnection(DEFAULT_DURATION)
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function SetUp_ServerSuperRollsMessage_RemoteEvent()
	game.ReplicatedStorage.RemoteEvents.ServerMessage.ServerSuperRollsMessage.OnClientEvent:Connect(function(buyer_UserId, numberOfRolls)
		
		-- Get Buyer Name
		local buyerName = "Buyer"

		-- Get Buyer Display Name
		local successUserInfoTable, userInfoTable = pcall(function()
			return UserService:GetUserInfosByUserIdsAsync({buyer_UserId})
		end)
		if successUserInfoTable and userInfoTable then
			if #userInfoTable > 0 then
				local user = userInfoTable[1]
				buyerName = user.DisplayName
			end
		end
		
		local buyerNameColored = ColorConfig.ColorText(buyerName, ColorConfig.GOOD_COLOR3)
		local superRollColored = ColorConfig.ColorText("Super Rolls", ColorConfig.SUPER_ROLL_COLOR3)
		local numberOfRollsColored = ColorConfig.ColorText(numberOfRolls, ColorConfig.SUPER_ROLL_COLOR3)

		MessageTextLabel.Text = buyerNameColored .. " Bought " .. superRollColored .. " For Everyone! (" .. numberOfRollsColored .. " Total)"
		
		UISounds.PlaySound_SuperRoll()
		
		StartNewDisplayConnection(SERVER_PURCHASE_DURATION)
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function SetUp_ServerJackpotMessage_RemoteEvent()
	game.ReplicatedStorage.RemoteEvents.ServerMessage.ServerJackpotsMessage.OnClientEvent:Connect(function(buyer_UserId, numberOfRolls)
		
		-- Get Buyer Name
		local buyerName = "Buyer"

		-- Get Buyer Display Name
		local successUserInfoTable, userInfoTable = pcall(function()
			return UserService:GetUserInfosByUserIdsAsync({buyer_UserId})
		end)
		if successUserInfoTable and userInfoTable then
			if #userInfoTable > 0 then
				local user = userInfoTable[1]
				buyerName = user.DisplayName
			end
		end
		
		local buyerNameColored = ColorConfig.ColorText(buyerName, ColorConfig.GOOD_COLOR3)
		local jackpotColored = ColorConfig.ColorText("Ultimate Rolls", ColorConfig.JACKPOT_COLOR3)
		local numberOfRollsColored = ColorConfig.ColorText(numberOfRolls, ColorConfig.JACKPOT_COLOR3)
		
		MessageTextLabel.Text = buyerNameColored .. " Bought " .. jackpotColored .. " For Everyone! (" .. numberOfRollsColored .. " Total)"
		
		UISounds.PlaySound_GuaranteedJackpot()
		
		StartNewDisplayConnection(SERVER_PURCHASE_DURATION)
	end)
end
--------------------------------------------------------------------------------------------------------------


--------------------------------------------------------------------------------------------------------------
local EventServerJackpotRewardMessage_RemoteEvent = game.ReplicatedStorage.RemoteEvents.ServerMessage.EventServerJackpotRewardMessage

local function SetUp_EventServerJackpotRewardMessage_RemoteEvent()
	EventServerJackpotRewardMessage_RemoteEvent.OnClientEvent:Connect(function(numberOfPlayers)
		
		local message = "Hit Server Jackpot Goal: +1 Gaming Chair"
		MessageTextLabel.Text = ColorConfig.ColorText(message, ColorConfig.GOOD_COLOR3)
		
		UISounds.PlaySound_CompletedJackpotEvent()
		
		StartNewDisplayConnection(SERVER_PURCHASE_DURATION)
	end)
end
--------------------------------------------------------------------------------------------------------------


--------------------------------------------------------------------------------------------------------------
-- Server Message

-- Bindable Events
local ServerMessage_BindableEvent = game.ReplicatedStorage.BindableEvents.ServerMessage.ServerMessage

local function SetUp_ServerMessage_BindableEvent()
	ServerMessage_BindableEvent.Event:Connect(function(message)
		MessageTextLabel.Text = message
		StartNewDisplayConnection(DEFAULT_DURATION)
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.Initialize()	
	SetUp_AppliedSpecialRoll_RemoteEvent()
	SetUp_MatchResultMessage_RemoteEvent()
	SetUp_RevengeMessage_RemoteEvent()
	SetUp_SuccessfullyBoughtChairCrateMessage_RemoteEvent()
	
	SetUp_ServerSuperRollsMessage_RemoteEvent()
	SetUp_ServerJackpotMessage_RemoteEvent()
	
	SetUp_EventServerJackpotRewardMessage_RemoteEvent()
	
	SetUp_ServerMessage_BindableEvent()
end
--------------------------------------------------------------------------------------------------------------


return module
