local State = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local LocalPlayer = Players.LocalPlayer
local RunService = game:GetService("RunService")

-- Enums
local Enums = require(game.ReplicatedStorage.Services.Enums)
local GameTableStateEnum = Enums.GameTableStateEnum

-- Configs
local ColorConfig = require(game.ReplicatedStorage.Services.Configs.ColorConfig)
local LootTableConfig = require(game.ReplicatedStorage.Services.Configs.LootTableConfig)
local GameTableConfig = require(game.ReplicatedStorage.Services.Configs.GameTableConfig)

-- GameTable Utils
local GameTableService_Client = require(script.Parent.Parent.GameTableService_Client)

-- Utils
local Utils = require(game.ReplicatedStorage.Services.Utils)

-- Sounds
local UISounds = require(game.ReplicatedStorage.Services.MySoundService.UISounds)

-- Constants
local COUNT_DOWN_CONNECTION_KEY = "Decision_CountDown_Connection"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function OnEnter_UI(GameTable_Client)
	
	-- Show Special Roll if it is a Special Roll Table
	if LootTableConfig.IsSpecialRollTable(GameTable_Client:GetLootTable()) then
		GameTable_Client.LoopingPrizes_Frame.Visible = true
		GameTable_Client.LoopingPrizes_Frame.BonusLuck_TextLabel.Visible = false
	end
	
	-- Cash Multiplier Gui
	local cashMultiplier = GameTable_Client:GetCashMultiplier()
	if cashMultiplier > 1 then
		GameTable_Client.Decision_Frame.Visible = true
		GameTable_Client.Decision_Frame.TextLabel.Text = Utils.RoundToDecimalPlaces(cashMultiplier, 2) .. "x Cash Multiplier"
		GameTable_Client.Decision_Frame.TextLabel.TextColor3 = ColorConfig.CASH_MULTIPLIER_COLOR3
	end
end

local function OnExit_UI(GameTable_Client)
	
	-- Special Roll Gui
	GameTable_Client.LoopingPrizes_Frame.Visible = false
	GameTable_Client.LoopingPrizes_Frame.BonusLuck_TextLabel.Visible = true
	
	-- Cash Multiplier Gui
	GameTable_Client.Decision_Frame.Visible = false
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function ApplyCashMultiplierEffect(GameTable_Client)
	if GameTable_Client:GetCashMultiplier() <= 1 then return end
	
	-- Sound
	if LocalPlayer.UserId == GameTable_Client:GetPlayer1_UserId() or LocalPlayer.UserId == GameTable_Client:GetPlayer2_UserId() then
		local soundPosition = GameTable_Client.Model:GetPivot().Position
		UISounds.PlaySound_ApplyMoneyMultiplier()
	end
	-- UISounds.PlaySound_ApplyMoneyMultiplier_WorldPosition(soundPosition)
	
	
	-- References
	local chosenPrizeAmount = GameTable_Client:GetChosenPrizeAmount()
	local finalCashAmount = GameTable_Client:GetFinalCashAmount()
	
	local chosenPrizeModel = GameTable_Client:_getPrizeModel(chosenPrizeAmount)
	local PrizeAmount_TextLabel = chosenPrizeModel.BillboardGui.Frame.PrizeAmount
	
	local startTime = Utils.Now()
	local duration = GameTableConfig.APPLY_CASH_MULTIPLIER_EFFECT_TIME
	
	-- Animation Connection
	local connection
	connection = RunService.RenderStepped:Connect(function()
		local alpha = (Utils.Now() - startTime) / duration
		alpha = math.clamp(alpha, 0, 1)

		local currentPrizeValue = chosenPrizeAmount + (finalCashAmount - chosenPrizeAmount) * alpha
		currentPrizeValue = math.floor(currentPrizeValue + 0.5)
		PrizeAmount_TextLabel.Text = "$" .. Utils.FormatNumberWithCommas(currentPrizeValue)

		if alpha >= 1 then
			connection:Disconnect()
			connection = nil
		end
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
State.StateEnum = GameTableStateEnum.DECISION

function State.OnInitialize(GameTable_Client)
	-- Initialize UI
	GameTable_Client.LoopingPrizes_Frame = GameTable_Client.Model.BillboardGui.LoopingPrizes_Frame
	GameTable_Client.Decision_Frame = GameTable_Client.Model.BillboardGui.Decision_Frame
	
	-- Initialize Count Down Connection
	GameTable_Client[COUNT_DOWN_CONNECTION_KEY] = nil
end

function State.OnEnter(GameTable_Client)
	-- Show UI
	OnEnter_UI(GameTable_Client)
	
	-- Show Chosen Prize Model
	GameTable_Client:_togglePrizeModelVisible(GameTable_Client:GetChosenPrizeAmount(), true)
	GameTable_Client:UpdatePrizeModelGUI(GameTable_Client:_getPrizeModel(GameTable_Client:GetChosenPrizeAmount()))
	
	-- Apply Cash Multiplier Effect
	ApplyCashMultiplierEffect(GameTable_Client)
	
	-- Count Down Connection
	local onUpdate = function(remainingTime)		
		local displayTime = math.ceil(remainingTime)
		-- GameTable_Client.Decision_Frame.TextLabel.Text = "Decision Phase Ends In: " .. displayTime .. "s"
	end
	GameTableService_Client.StartCountdown(GameTable_Client, COUNT_DOWN_CONNECTION_KEY, GameTableConfig.DECISION_WAIT_TIME, onUpdate)
end

function State.OnExit(GameTable_Client)
	-- Hide UI
	OnExit_UI(GameTable_Client)
	
	-- Hide Chosen Prize Model
	GameTable_Client:_togglePrizeModelVisible(GameTable_Client:GetChosenPrizeAmount(), false)
	
	-- Disconnect Count Down Connection
	GameTable_Client:Disconnect(COUNT_DOWN_CONNECTION_KEY)
end
--------------------------------------------------------------------------------------------------------------


return State
