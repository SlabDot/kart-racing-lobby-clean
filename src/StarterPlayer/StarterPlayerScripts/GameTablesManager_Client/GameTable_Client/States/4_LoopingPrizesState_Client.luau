local State = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Player = game:GetService("Players")
local LocalPlayer = Player.LocalPlayer

-- Services
local TweenService = game:GetService("TweenService")

-- Enums
local Enums = require(game.ReplicatedStorage.Services.Enums)
local GameTableStateEnum = Enums.GameTableStateEnum

-- Utils
local Utils = require(game.ReplicatedStorage.Services.Utils)

-- GameTable Utils
local GameTableConfig = require(game.ReplicatedStorage.Services.Configs.GameTableConfig)
local GameTableService_Client = require(script.Parent.Parent.GameTableService_Client)

-- Sounds
local UISounds = require(game.ReplicatedStorage.Services.MySoundService.UISounds)

-- Configs
local LootTableConfig = require(game.ReplicatedStorage.Services.Configs.LootTableConfig)
local ColorConfig = require(game.ReplicatedStorage.Services.Configs.ColorConfig)

-- Constants
local COUNT_DOWN_CONNECTION_KEY = "LoopingPrizes_CountDown_Connection"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Looping Prizes Animation

-- Only play sound if local player is at the game table
local function PlaySound_PrizeTick(GameTable_Client, i, totalIteration)
	local currentLootTable = GameTable_Client:GetLootTable()
	local soundPosition = GameTable_Client.Model:GetPivot().Position
	
	-- Looping Prizes
	if i ~= totalIteration then
		UISounds.PlaySound_LoopingAnimation_LoopingTick_WorldPosition(soundPosition)
	end

	-- Final Prize
	if i == totalIteration then
		UISounds.PlaySound_LoopingAnimation_FinalPrizeTick_WorldPosition(soundPosition, GameTable_Client:GetChosenPrizeAmount())
	end
end

local function LoopingPrizesAnimation(GameTable_Client)	
	local totalIteration = 10

	-- Tween Config
	local tweenDuration = 0.5
	local startModelScale = 0.3
	local endModelScale = 1

	-- Wait Duration
	local minWaitDuration = 0.1
	local maxWaitDuration = 1.5

	-- Variables
	local prevPrizeAmount = nil

	for i = 1, totalIteration do
		local currentLootTable = GameTable_Client:GetLootTable()
				
		local currentPrizeAmount = LootTableConfig.GetRandomPrizeAmount(currentLootTable, GameTable_Client:GetLuck())

		-- POTENTIALLY_REPLACE: The iteration before the final iteration: Show an amazing prize. If it is jackpot, skip
		if i == totalIteration - 1 and currentLootTable ~= LootTableConfig.GuaranteedJackpot then
			currentPrizeAmount = LootTableConfig.GetRandomPrizeAmount(LootTableConfig.SuperRoll2, GameTable_Client:GetLuck())
		end

		-- Final Iteration, show chosen prize
		if i == totalIteration then
			currentPrizeAmount = GameTable_Client:GetChosenPrizeAmount()
		end

		-- Hide Previous Prize Model
		if prevPrizeAmount then
			local prevPrizeModel = GameTable_Client:_getPrizeModel(prevPrizeAmount)
			if prevPrizeModel then
				Utils.SetModelVisible(prevPrizeModel, false)
			end
		end
		prevPrizeAmount = currentPrizeAmount

		-- Show current Prize Model
		local currentPrizeModel = GameTable_Client:_getPrizeModel(currentPrizeAmount)
		Utils.SetModelVisible(currentPrizeModel, true)
		GameTable_Client:UpdatePrizeModelGUI(currentPrizeModel)

		-- Set Up Scale Tween
		local scaleValue = Instance.new("NumberValue")
		local scaleValueConnection = scaleValue:GetPropertyChangedSignal("Value"):Connect(function()
			currentPrizeModel:ScaleTo(scaleValue.Value)
			GameTable_Client:_repositionPrizeModel(currentPrizeModel)
		end)
		scaleValue.Value = startModelScale

		-- Play Scale Tween
		local tweenInfo = TweenInfo.new(tweenDuration, Enum.EasingStyle.Back, Enum.EasingDirection.In)
		local tweenGoal = { Value = endModelScale }
		local tween = TweenService:Create(scaleValue, tweenInfo, tweenGoal)
		tween:Play()
		tween.Completed:Wait()
		
		PlaySound_PrizeTick(GameTable_Client, i, totalIteration)

		-- Smoothly interpolate the wait duration from fast to slow
		local t = i / totalIteration
		local waitDuration = minWaitDuration + (maxWaitDuration - minWaitDuration) * (t ^ 3) -- ease-out
		task.wait(waitDuration)

		-- Clean Up
		scaleValueConnection:Disconnect()
		scaleValue:Destroy()

		-- Check state. Stop animation if not in Looping_Prizes
		local currentState = GameTable_Client:GetState()
		if currentState ~= GameTableStateEnum.LOOPING_PRIZES then
			return
		end
	end
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function Initialize_SpecialRoll_TextLabel(GameTable_Client)
	GameTable_Client.LastLootTable = LootTableConfig.NormalTable 
	GameTable_Client.LoopingPrizes_Frame.SpecialRoll_TextLabel.Visible = false
end

local function Update_SpecialRoll_TextLabel(GameTable_Client)	
	local currentLootTable = GameTable_Client:GetLootTable()
	local soundPosition = GameTable_Client.Model:GetPivot().Position
	
	-- Loot Table Didn't Change
	if GameTable_Client.LastLootTable == currentLootTable then
		return 
	end
	
	-- Lucky Roll
	if currentLootTable == LootTableConfig.LuckyRoll then
		GameTable_Client.LoopingPrizes_Frame.SpecialRoll_TextLabel.Visible = true
		GameTable_Client.LoopingPrizes_Frame.SpecialRoll_TextLabel.Text = "Lucky Roll"
		GameTable_Client.LoopingPrizes_Frame.SpecialRoll_TextLabel.TextColor3 = ColorConfig.LUCKY_ROLL_COLOR3
		UISounds.PlaySound_BoughtLuckyRoll_WorldPosition(soundPosition)
	
	-- Super Roll
	elseif currentLootTable == LootTableConfig.SuperRoll then
		GameTable_Client.LoopingPrizes_Frame.SpecialRoll_TextLabel.Visible = true
		GameTable_Client.LoopingPrizes_Frame.SpecialRoll_TextLabel.Text = "Super Roll"
		GameTable_Client.LoopingPrizes_Frame.SpecialRoll_TextLabel.TextColor3 = ColorConfig.SUPER_ROLL_COLOR3
		UISounds.PlaySound_BoughtSuperRoll_WorldPosition(soundPosition)
			
	-- 2x Super Roll
	elseif currentLootTable == LootTableConfig.SuperRoll2 then
		GameTable_Client.LoopingPrizes_Frame.SpecialRoll_TextLabel.Visible = true
		GameTable_Client.LoopingPrizes_Frame.SpecialRoll_TextLabel.Text = "2x Super Roll"
		GameTable_Client.LoopingPrizes_Frame.SpecialRoll_TextLabel.TextColor3 = ColorConfig.SUPER_ROLL_COLOR3
		UISounds.PlaySound_Bought2XSuperRoll_WorldPosition(soundPosition)
	
	-- Guaranteed Jackpot
	elseif currentLootTable == LootTableConfig.GuaranteedJackpot then
		GameTable_Client.LoopingPrizes_Frame.SpecialRoll_TextLabel.Visible = true
		GameTable_Client.LoopingPrizes_Frame.SpecialRoll_TextLabel.Text = "Ultimate Roll"
		GameTable_Client.LoopingPrizes_Frame.SpecialRoll_TextLabel.TextColor3 = ColorConfig.JACKPOT_COLOR3
		UISounds.PlaySound_BoughtGuaranteedJackpot_WorldPosition(soundPosition)
	end
	
	GameTable_Client.LastLootTable = currentLootTable
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
State.StateEnum = GameTableStateEnum.LOOPING_PRIZES

function State.OnInitialize(GameTable_Client)
	
	-- Initialize UI
	GameTable_Client.LoopingPrizes_Frame = GameTable_Client.Model.BillboardGui.LoopingPrizes_Frame
	
	-- Initialize Count Down Connection
	GameTable_Client[COUNT_DOWN_CONNECTION_KEY] = nil
end

function State.OnEnter(GameTable_Client)

	-- Show UI
	GameTable_Client.LoopingPrizes_Frame.Visible = true
	
	-- Looping Prizes Animation
	task.spawn(function()		
		LoopingPrizesAnimation(GameTable_Client)	
	end)
	
	-- Update UI
	local displayLuckPercentage = Utils.FormatDecimalAsPercentage(GameTable_Client:GetLuck())
	GameTable_Client.LoopingPrizes_Frame.BonusLuck_TextLabel.Text = displayLuckPercentage .. " Bonus Luck"
	GameTable_Client.LoopingPrizes_Frame.BonusLuck_TextLabel.TextColor3 = ColorConfig.LUCK_COLOR3
	
	Initialize_SpecialRoll_TextLabel(GameTable_Client)
	
	-- Count Down Connection
	local onUpdate = function(remainingTime)
		local displayTime = math.ceil(remainingTime)
		Update_SpecialRoll_TextLabel(GameTable_Client)
	end
	GameTableService_Client.StartCountdown(GameTable_Client, COUNT_DOWN_CONNECTION_KEY, GameTableConfig.LOOPING_PRIZES_ANIMATION_TIME, onUpdate)
end

function State.OnExit(GameTable_Client)
	-- Hide UI
	GameTable_Client.LoopingPrizes_Frame.Visible = false
	
	-- Disconnect Count Down Connection
	GameTable_Client:Disconnect(COUNT_DOWN_CONNECTION_KEY)
	
	-- Hide All Prize Models
	GameTable_Client:_hideAllPrizeModels()
end
--------------------------------------------------------------------------------------------------------------


return State
