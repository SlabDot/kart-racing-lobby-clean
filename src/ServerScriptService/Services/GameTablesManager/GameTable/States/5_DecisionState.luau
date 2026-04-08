local State = {}

--------------------------------------------------------------------------------------------------------------
-- Enums
local Enums = require(game.ReplicatedStorage.Services.Enums)
local GameTableStateEnum = Enums.GameTableStateEnum
local PlayerDecisionEnum = Enums.PlayerDecisionEnum

-- GameTable Utils
local GameTableConfig = require(game.ReplicatedStorage.Services.Configs.GameTableConfig)
local GameTableService = require(script.Parent.Parent.GameTableService)

-- Game Services
local LuckyRollService = require(game.ServerScriptService.Services.PlayerServices.SpecialRoll.LuckyRollService)
local SuperRollService = require(game.ServerScriptService.Services.PlayerServices.SpecialRoll.SuperRollService)
local GuaranteedJackpotService = require(game.ServerScriptService.Services.PlayerServices.SpecialRoll.GuaranteedJackpotService)

-- Constants
local COUNT_DOWN_CONNECTION_KEY = "Decision_CountDown_Connection"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function Inject(GameTable)

	-- Handles SPLIT / STEAL selection
	function GameTable:HandlePlayerDecision(player, decision)
		if decision ~= PlayerDecisionEnum.SPLIT and decision ~= PlayerDecisionEnum.STEAL then
			warn("Invalid decision:", decision)
			return
		end

		if player.UserId == self.Player1_UserId then
			self.Player1_Decision = decision
			self.Player1_Confirmed = false

		elseif player.UserId == self.Player2_UserId then
			self.Player2_Decision = decision
			self.Player2_Confirmed = false

		else
			warn(player.Name, "is not part of this GameTable")
			return
		end
	end

	-- Handles CONFIRM
	function GameTable:ConfirmPlayerDecision(player)
		if player.UserId == self.Player1_UserId then
			self.Player1_Confirmed = true

		elseif player.UserId == self.Player2_UserId then
			self.Player2_Confirmed = true

		else
			warn(player.Name, "is not part of this GameTable")
			return
		end
		
		-- Both Player Confirmed
		if self.Player1_Confirmed and self.Player2_Confirmed then
			self:ChangeState(GameTableStateEnum.RESULTS)
		end
	end
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function DeductSpecialRolls(GameTable)
	
	-- Jackpots
	if GameTable.Player1_AppliedGuaranteedJackpot then
		GuaranteedJackpotService.IncrementGuaranteedJackpots_UserId(GameTable.Player1_UserId, -1)
		return
	end
	
	if GameTable.Player2_AppliedGuaranteedJackpot then
		GuaranteedJackpotService.IncrementGuaranteedJackpots_UserId(GameTable.Player2_UserId, -1)
		return
	end
	

	-- Super Rolls
	if GameTable.Player1_AppliedSuperRoll then
		SuperRollService.IncrementSuperRolls_UserId(GameTable.Player1_UserId, -1)
	end
	
	if GameTable.Player2_AppliedSuperRoll then
		SuperRollService.IncrementSuperRolls_UserId(GameTable.Player2_UserId, -1)
	end
	
	if GameTable.Player1_AppliedSuperRoll or GameTable.Player2_AppliedSuperRoll then
		return 
	end
	
	
	-- Lucky Rolls
	if GameTable.Player1_AppliedLuckyRoll then
		LuckyRollService.IncrementLuckyRolls_UserId(GameTable.Player1_UserId, -1)
		return
	end
	
	if GameTable.Player2_AppliedLuckyRoll then
		LuckyRollService.IncrementLuckyRolls_UserId(GameTable.Player2_UserId, -1)
		return
	end
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Prize Chosen Bindable Event
local PrizeChosen_BindableEvent = game.ReplicatedStorage.BindableEvents.GameTable.PrizeChosen

local function Fire_PrizeChosen_BindableEvent(GameTable)	
	PrizeChosen_BindableEvent:Fire(GameTable)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
State.StateEnum = GameTableStateEnum.DECISION

function State.OnInitialize(GameTable)
	
	-- Player Decisions
	GameTable.Player1_Decision = nil
	GameTable.Player1_Confirmed = nil
	
	GameTable.Player2_Decision = nil
	GameTable.Player2_Confirmed = nil
	
	-- Inject Decision State Functions To GameTable
	Inject(GameTable)
	
	-- Initialize Count Down Connection
	GameTable[COUNT_DOWN_CONNECTION_KEY] = nil
end

function State.OnEnter(GameTable)
	
	-- Deduct Special Rolls
	DeductSpecialRolls(GameTable)
	
	-- Prize Chosen Bindable Event
	Fire_PrizeChosen_BindableEvent(GameTable)
	
	-- Lock Seats
	GameTable:_toggleSeatLock(true)
	
	-- Player Decisions
	GameTable.Player1_Decision = PlayerDecisionEnum.STEAL
	GameTable.Player1_Confirmed = false

	GameTable.Player2_Decision = PlayerDecisionEnum.STEAL
	GameTable.Player2_Confirmed = false
	
	-- Count Down Connection
	local onComplete = function()
		GameTable:ChangeState(GameTableStateEnum.RESULTS)
	end
	GameTableService.StartCountdown(GameTable, COUNT_DOWN_CONNECTION_KEY, GameTableConfig.DECISION_WAIT_TIME, nil, onComplete)
end

function State.OnExit(GameTable)
	
	-- Unlock Seats
	GameTable:_toggleSeatLock(false)
	
	-- Disconnect Count Down Connection
	GameTable:Disconnect(COUNT_DOWN_CONNECTION_KEY)
end
--------------------------------------------------------------------------------------------------------------


return State
