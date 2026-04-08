local State = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")

-- Enums
local Enums = require(game.ReplicatedStorage.Services.Enums)
local GameTableStateEnum = Enums.GameTableStateEnum

-- Config
local LootTableConfig = require(game.ReplicatedStorage.Services.Configs.LootTableConfig)

-- GameTable Utils
local GameTableConfig = require(game.ReplicatedStorage.Services.Configs.GameTableConfig)
local GameTableService = require(script.Parent.Parent.GameTableService)

-- Game Services
local LuckyRollService = require(game.ServerScriptService.Services.PlayerServices.SpecialRoll.LuckyRollService)
local SuperRollService = require(game.ServerScriptService.Services.PlayerServices.SpecialRoll.SuperRollService)
local GuaranteedJackpotService = require(game.ServerScriptService.Services.PlayerServices.SpecialRoll.GuaranteedJackpotService)

-- Chair Services
local ChairEquipService = require(game.ServerScriptService.Services.PlayerServices.Chair.ChairEquipService)

-- Luck Services
local LuckService = require(game.ServerScriptService.Services.PlayerServices.LuckService)

-- Remote Events
local AppliedSpecialRoll_RemoteEvent = game.ReplicatedStorage.RemoteEvents.ServerMessage.AppliedSpecialRoll

-- Constants
local COUNT_DOWN_CONNECTION_KEY = "LoopingPrizes_CountDown_Connection"

local PLAYER1_APPLIED_GUARANTEED_JACKPOT_ATTRIBUTE = "Player1_AppliedGuaranteedJackpot"
local PLAYER2_APPLIED_GUARANTEED_JACKPOT_ATTRIBUTE = "Player2_AppliedGuaranteedJackpot"
local PLAYER1_APPLIED_SUPER_ROLL_ATTRIBUTE = "Player1_AppliedSuperRoll"
local PLAYER2_APPLIED_SUPER_ROLL_ATTRIBUTE = "Player2_AppliedSuperRoll"
local PLAYER1_APPLIED_LUCKY_ROLL_ATTRIBUTE = "Player1_AppliedLuckyRoll"
local PLAYER2_APPLIED_LUCKY_ROLL_ATTRIBUTE = "Player2_AppliedLuckyRoll"

local CHOSEN_PRIZE_ATTRIBUTE = "ChosenPrize"
local LUCK_ATTRIBUTE = "Luck"
local CASH_MULTIPLIER_ATTRIBUTE = "CashMultiplier"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function CalculateLuck(GameTable)
	local player1_Luck = LuckService.GetTotalLuck_UserId(GameTable.Player1_UserId)
	local player2_Luck = LuckService.GetTotalLuck_UserId(GameTable.Player2_UserId)
	
	-- Use the combined luck value
	GameTable.Luck = player1_Luck + player2_Luck
	
	-- Replicate Luck to Clients
	GameTable.Model:SetAttribute(LUCK_ATTRIBUTE, GameTable.Luck)
end

local function CalculateCashMultiplier(GameTable)
	local player1_BonusCashMultiplier = ChairEquipService.Get_TotalBonusCashMultiplier_EquippedChair_UserId(GameTable.Player1_UserId)
	local player2_BonusCashMultiplier = ChairEquipService.Get_TotalBonusCashMultiplier_EquippedChair_UserId(GameTable.Player2_UserId)
	
	-- Use the combined Cash Multiplier
	GameTable.CashMultiplier = 1 + player1_BonusCashMultiplier + player2_BonusCashMultiplier
	
	-- Safe Guard, make it impossible for Cash Multiplier to be below 1
	GameTable.CashMultiplier = math.max(1, GameTable.CashMultiplier)
	
	-- Replicate Cash Multiplier to Clients
	GameTable.Model:SetAttribute(CASH_MULTIPLIER_ATTRIBUTE, GameTable.CashMultiplier)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function MessagePlayer_SpecialRoll(player_UserId, messageData)
	local player = Players:GetPlayerByUserId(player_UserId)
	if not player then return end
	
	AppliedSpecialRoll_RemoteEvent:FireClient(player, messageData)
end

local function MessagePlayers_SpecialRoll(GameTable)

	-- No one applied special Roll
	if not GameTable.Player1_AppliedGuaranteedJackpot 
		and not GameTable.Player2_AppliedGuaranteedJackpot
		and not GameTable.Player1_AppliedSuperRoll 
		and not GameTable.Player2_AppliedSuperRoll 
		and not GameTable.Player1_AppliedLuckyRoll
		and not GameTable.Player2_AppliedLuckyRoll then
		return 
	end
	
	local messageData = {
		player1_UserId = GameTable.Player1_UserId,
		player2_UserId = GameTable.Player2_UserId,
		
		player1_AppliedGuaranteedJackpot = GameTable.Player1_AppliedGuaranteedJackpot,
		player2_AppliedGuaranteedJackpot = GameTable.Player2_AppliedGuaranteedJackpot,

		player1_AppliedSuperRoll = GameTable.Player1_AppliedSuperRoll,
		player2_AppliedSuperRoll = GameTable.Player2_AppliedSuperRoll,
		
		player1_AppliedLuckyRoll = GameTable.Player1_AppliedLuckyRoll,
		player2_AppliedLuckyRoll = GameTable.Player2_AppliedLuckyRoll,
	}

	MessagePlayer_SpecialRoll(GameTable.Player1_UserId, messageData)
	MessagePlayer_SpecialRoll(GameTable.Player2_UserId, messageData)
end

-- Handle applying left over Super Rolls immediately upon entering LoopingPrizesState
local function PickPrize(GameTable)
	
	-- Player 1 Applied Guaranteed Jackpot
	if GuaranteedJackpotService.GetGuaranteedJackpots_UserId(GameTable.Player1_UserId) > 0 then
		GameTable.Player1_AppliedGuaranteedJackpot = true
	
	-- Player 2 Applied Guaranteed Jackpot
	elseif GuaranteedJackpotService.GetGuaranteedJackpots_UserId(GameTable.Player2_UserId) > 0 then
		GameTable.Player2_AppliedGuaranteedJackpot = true
		
	else
	
		-- Super Rolls
	
		-- Player 1 Applied Super Roll
		if SuperRollService.GetSuperRolls_UserId(GameTable.Player1_UserId) > 0 then
			GameTable.Player1_AppliedSuperRoll = true
		end

		-- Player 2 Applied Super Roll
		if SuperRollService.GetSuperRolls_UserId(GameTable.Player2_UserId) > 0 then
			GameTable.Player2_AppliedSuperRoll = true
		end
		
		-- Lucky Rolls
		if not GameTable.Player1_AppliedSuperRoll and not GameTable.Player2_AppliedSuperRoll then

			-- Player 1 Applied Lucky Roll
			if LuckyRollService.GetLuckyRolls_UserId(GameTable.Player1_UserId) > 0 then
				GameTable.Player1_AppliedLuckyRoll = true
			
			
			-- Player 2 Applied Lucky Roll
			elseif LuckyRollService.GetLuckyRolls_UserId(GameTable.Player2_UserId) > 0 then
				GameTable.Player2_AppliedLuckyRoll = true
			end
		end
	end

	-- Message Players if someone bought Super Roll
	MessagePlayers_SpecialRoll(GameTable)
		
	-- Pick Prize
	GameTable.ChosenPrize = LootTableConfig.GetRandomPrizeAmount(GameTable:GetLootTable(), GameTable.Luck)
	
	-- Replicate Applied Super Roll To Clients
	GameTable.Model:SetAttribute(PLAYER1_APPLIED_GUARANTEED_JACKPOT_ATTRIBUTE, GameTable.Player1_AppliedGuaranteedJackpot)
	GameTable.Model:SetAttribute(PLAYER2_APPLIED_GUARANTEED_JACKPOT_ATTRIBUTE, GameTable.Player2_AppliedGuaranteedJackpot) 
	GameTable.Model:SetAttribute(PLAYER1_APPLIED_SUPER_ROLL_ATTRIBUTE, GameTable.Player1_AppliedSuperRoll)
	GameTable.Model:SetAttribute(PLAYER2_APPLIED_SUPER_ROLL_ATTRIBUTE, GameTable.Player2_AppliedSuperRoll) 
	GameTable.Model:SetAttribute(PLAYER1_APPLIED_LUCKY_ROLL_ATTRIBUTE, GameTable.Player1_AppliedLuckyRoll)
	GameTable.Model:SetAttribute(PLAYER2_APPLIED_LUCKY_ROLL_ATTRIBUTE, GameTable.Player2_AppliedLuckyRoll) 
	GameTable.Model:SetAttribute(CHOSEN_PRIZE_ATTRIBUTE, GameTable.ChosenPrize)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
local function Inject(GameTable)

	-- Handle buying super roll during the middle of looping prizes animation
	function GameTable:HandlePlayerBoughtSpecialRoll(player)
		
		-- Someone already applied Guaranteed Jackpot
		if self.Player1_AppliedGuaranteedJackpot then return end
		if self.Player2_AppliedGuaranteedJackpot then return end
		
		-- Player is Player1
		if player.UserId == self.Player1_UserId then
			
			-- Bought Jackpot
			if not self.Player1_AppliedGuaranteedJackpot and GuaranteedJackpotService.GetGuaranteedJackpots_UserId(self.Player1_UserId) > 0 then
				self.Player1_AppliedGuaranteedJackpot = true
				
			-- Bought Super Roll
			elseif not self.Player1_AppliedSuperRoll and SuperRollService.GetSuperRolls_UserId(self.Player1_UserId) > 0 then
				self.Player1_AppliedSuperRoll = true
			
			-- Already applied Super Roll or Has no Special rolls to apply
			else
				return 
			end
				
		-- Player is Player2 
		elseif player.UserId == self.Player2_UserId then
			
			-- Bought Jackpot
			if not self.Player2_AppliedGuaranteedJackpot and GuaranteedJackpotService.GetGuaranteedJackpots_UserId(self.Player2_UserId) > 0 then
				self.Player2_AppliedGuaranteedJackpot = true
				
			-- Bought Super Roll
			elseif not self.Player2_AppliedSuperRoll and SuperRollService.GetSuperRolls_UserId(self.Player2_UserId) > 0 then
				self.Player2_AppliedSuperRoll = true
			
			-- Already applied Super Roll or Has no Special rolls to apply
			else 
				return
			end
		end

		-- Message Players if someone bought Super Roll
		MessagePlayers_SpecialRoll(self)

		-- Pick Prize
		self.ChosenPrize = LootTableConfig.GetRandomPrizeAmount(self:GetLootTable(), self.Luck)
		
		-- Replicate Applied Super Roll To Clients
		self.Model:SetAttribute(PLAYER1_APPLIED_GUARANTEED_JACKPOT_ATTRIBUTE, self.Player1_AppliedGuaranteedJackpot)
		self.Model:SetAttribute(PLAYER2_APPLIED_GUARANTEED_JACKPOT_ATTRIBUTE, self.Player2_AppliedGuaranteedJackpot) 
		self.Model:SetAttribute(PLAYER1_APPLIED_SUPER_ROLL_ATTRIBUTE, self.Player1_AppliedSuperRoll)
		self.Model:SetAttribute(PLAYER2_APPLIED_SUPER_ROLL_ATTRIBUTE, self.Player2_AppliedSuperRoll) 
		self.Model:SetAttribute(PLAYER1_APPLIED_LUCKY_ROLL_ATTRIBUTE, self.Player1_AppliedLuckyRoll)
		self.Model:SetAttribute(PLAYER2_APPLIED_LUCKY_ROLL_ATTRIBUTE, self.Player2_AppliedLuckyRoll) 
		self.Model:SetAttribute(CHOSEN_PRIZE_ATTRIBUTE, self.ChosenPrize)
	end
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
State.StateEnum = GameTableStateEnum.LOOPING_PRIZES

function State.OnInitialize(GameTable)
	
	-- Initialize Variable
	GameTable.Player1_AppliedGuaranteedJackpot = false
	GameTable.Player2_AppliedGuaranteedJackpot = false
	GameTable.Player1_AppliedSuperRoll = false
	GameTable.Player2_AppliedSuperRoll = false
	GameTable.Player1_AppliedLuckyRoll = false
	GameTable.Player2_AppliedLuckyRoll = false
	
	-- Inject Looping Prizes State Functions To GameTable
	Inject(GameTable)
	
	-- Initialize Count Down Connection
	GameTable[COUNT_DOWN_CONNECTION_KEY] = nil
end

function State.OnEnter(GameTable)
	
	-- Initalize Variable
	GameTable.Player1_AppliedGuaranteedJackpot = false
	GameTable.Player2_AppliedGuaranteedJackpot = false
	GameTable.Player1_AppliedSuperRoll = false
	GameTable.Player2_AppliedSuperRoll = false
	GameTable.Player1_AppliedLuckyRoll = false
	GameTable.Player2_AppliedLuckyRoll = false

	-- Calculate Luck
	CalculateLuck(GameTable)
	
	-- Calculate Cash Multiplier
	CalculateCashMultiplier(GameTable)

	-- Pick Prize
	PickPrize(GameTable)
	
	-- Lock Seats
	GameTable:_toggleSeatLock(true)
	
	-- Count Down Connection
	local onComplete = function()
		GameTable:ChangeState(GameTableStateEnum.DECISION)
	end
	GameTableService.StartCountdown(GameTable, COUNT_DOWN_CONNECTION_KEY, GameTableConfig.LOOPING_PRIZES_ANIMATION_TIME, nil, onComplete)
end

function State.OnExit(GameTable)
	
	-- Unlock Seats
	GameTable:_toggleSeatLock(false)
	
	-- Disconnect Count Down Connection
	GameTable:Disconnect(COUNT_DOWN_CONNECTION_KEY)
end
--------------------------------------------------------------------------------------------------------------


return State
