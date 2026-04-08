local GameTable = {}
GameTable.__index = GameTable

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local CollectionService = game:GetService("CollectionService")

-- Utils
local Utils = require(game.ReplicatedStorage.Services.Utils)

-- Enums
local Enums = require(game.ReplicatedStorage.Services.Enums)
local GameTableStateEnum = Enums.GameTableStateEnum

-- Config
local GameTableConfig = require(game.ReplicatedStorage.Services.Configs.GameTableConfig)
local LootTableConfig = require(game.ReplicatedStorage.Services.Configs.LootTableConfig)

-- Game Services
local LuckyRollService = require(game.ServerScriptService.Services.PlayerServices.SpecialRoll.LuckyRollService)
local SuperRollService = require(game.ServerScriptService.Services.PlayerServices.SpecialRoll.SuperRollService)
local GuaranteedJackpotService = require(game.ServerScriptService.Services.PlayerServices.SpecialRoll.GuaranteedJackpotService)

-- Remote Events
local PlayerSeated_RemoteEvent = game.ReplicatedStorage.RemoteEvents.GameTable.Seated.PlayerSeated
local PlayerUnseated_RemoteEvent = game.ReplicatedStorage.RemoteEvents.GameTable.Seated.PlayerUnseated

-- Constants
local DEBUG = false

local STATE_ATTRIBUTE = "State"
local LAST_CHANGED_STATE_ATTRIBUTE = "LastChangedState"
local PLAYER1_USER_ID_ATTRIBUTE = "Player1_UserId"
local PLAYER2_USER_ID_ATTRIBUTE = "Player2_UserId"
local CHOSEN_PRIZE_ATTRIBUTE = "ChosenPrize"
local LUCK_ATTRIBUTE = "Luck"

local GOLD_TABLE_TAG = "GoldTable"

local SEAT_ID_ATTRIBUTE = "SeatId"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- LOCAL HELPER FUNCTIONS

local function GetSeatId(seat) 
	return seat:GetAttribute(SEAT_ID_ATTRIBUTE) 
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function GameTable.new(model)
	assert(model and model:IsA("Model"), "Expected a GameTable model")

	local self = setmetatable({}, GameTable)
	self.Model = model
	
	self.Player1_UserId = 0
	self.Player2_UserId = 0

	self.CurrentState = GameTableStateEnum.EMPTY
	self.LastChangedState = 0
	
	self.ChosenPrize = 0
	self.Luck = 0
	self.CashMultiplier = 0
	
	self:_updateModelAttributes()
	
	self:_initializeStates()

	self:_initializeSeats()
	
	return self
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Initialize States
function GameTable:_initializeStates()
	self.States = {}
	for _, stateModule in script.States:GetChildren() do
		if not stateModule:IsA("ModuleScript") then continue end

		local state = require(stateModule)		
		self.States[state.StateEnum] = state

		state.OnInitialize(self)
	end
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function GameTable:GetPlayer1()
	return Players:GetPlayerByUserId(self.Player1_UserId)
end

function GameTable:GetPlayer2()
	return Players:GetPlayerByUserId(self.Player2_UserId)
end

-- Helper Functions
function GameTable:GetLootTable()
	
	-- Guaranteed Jackpots
	if GuaranteedJackpotService.GetGuaranteedJackpots_UserId(self.Player1_UserId) > 0 then return LootTableConfig.GuaranteedJackpot end
	if GuaranteedJackpotService.GetGuaranteedJackpots_UserId(self.Player2_UserId) > 0 then return LootTableConfig.GuaranteedJackpot end
	
	-- Super Rolls
	local superRolls = 0
	if SuperRollService.GetSuperRolls_UserId(self.Player1_UserId) > 0 then superRolls += 1 end
	if SuperRollService.GetSuperRolls_UserId(self.Player2_UserId) > 0 then superRolls += 1 end
	if superRolls == 1 then return LootTableConfig.SuperRoll end
	if superRolls == 2 then return LootTableConfig.SuperRoll2 end
	
	-- Lucky Rolls
	if LuckyRollService.GetLuckyRolls_UserId(self.Player1_UserId) > 0 then return LootTableConfig.LuckyRoll end
	if LuckyRollService.GetLuckyRolls_UserId(self.Player2_UserId) > 0 then return LootTableConfig.LuckyRoll end
	
	-- Gold Table
	if CollectionService:HasTag(self.Model, GOLD_TABLE_TAG) then return LootTableConfig.GoldTable end
	
	-- Normal Table
	return LootTableConfig.NormalTable
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function GameTable:_firePlayerUnseatedEvent(unseatedPlayer_UserId)
	if not unseatedPlayer_UserId or unseatedPlayer_UserId == 0 then return end

	local unseatedPlayer = Players:GetPlayerByUserId(unseatedPlayer_UserId)
	if not unseatedPlayer then return end

	PlayerUnseated_RemoteEvent:FireClient(unseatedPlayer, self.Model)
end

function GameTable:_firePlayerSeatedEvent(seatedPlayer)
	if not seatedPlayer then return end

	PlayerSeated_RemoteEvent:FireClient(seatedPlayer, self.Model)
end

--------------------------------------------------------------------------------------------------------------


--------------------------------------------------------------------------------------------------------------
-- SEAT INITIALIZATION
function GameTable:_onSeatEmptied(seat)
	local unseatedPlayer_UserId = nil
	
	local seatId = GetSeatId(seat)
	if seatId == 1 then 
		unseatedPlayer_UserId = self.Player1_UserId
		self.Player1_UserId = 0
		
	elseif seatId == 2 then 
		unseatedPlayer_UserId = self.Player2_UserId
		self.Player2_UserId = 0 
	end
	
	self:_firePlayerUnseatedEvent(unseatedPlayer_UserId)

	self:_updateSeatChangeStates()
end

function GameTable:_onPlayerSeated(seat, player)
	local seatId = GetSeatId(seat)
	if seatId == 1 then self.Player1_UserId = player.UserId
	elseif seatId == 2 then self.Player2_UserId = player.UserId end

	self:_firePlayerSeatedEvent(player)

	self:_updateSeatChangeStates()
end

function GameTable:_connectSeat(seat)
	if not seat:IsA("Seat") then return end
	
	local seatConnection = seat:GetPropertyChangedSignal("Occupant"):Connect(function()
		local humanoid = seat.Occupant

		if not humanoid then
			self:_onSeatEmptied(seat)
			return
		end

		local player = Players:GetPlayerFromCharacter(humanoid.Parent)
		if not player then return end

		self:_onPlayerSeated(seat, player)
	end)

	return seatConnection
end

function GameTable:_initializeSeats()
	local seat1 = self.Model.Seat1
	local seat2 = self.Model.Seat2

	self:_connectSeat(seat1)
	self:_connectSeat(seat2)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- GAME TABLE HELPER FUNCTIONS

function GameTable:_debug()
	if not DEBUG then return end
	
	print("[".. self.Model.Name .. "]" 
		.. " [Player1: " .. self.Player1_UserId .. "]" 
		.. " [Player2:" .. self.Player2_UserId .. "]" 
		.. " [GameTableState: " .. self.CurrentState .. "]")
end

function GameTable:_updateModelAttributes()
	self.Model:SetAttribute(STATE_ATTRIBUTE, self.CurrentState)
	self.Model:SetAttribute(PLAYER1_USER_ID_ATTRIBUTE, self.Player1_UserId) 
	self.Model:SetAttribute(PLAYER2_USER_ID_ATTRIBUTE, self.Player2_UserId) 
	self.Model:SetAttribute(LAST_CHANGED_STATE_ATTRIBUTE, self.LastChangedState)
	self.Model:SetAttribute(CHOSEN_PRIZE_ATTRIBUTE, self.ChosenPrize)
end

--[[
	Pass in true to lock players. Pass in false to unlock players.
]]
function GameTable:_toggleSeatLock(lock)
	local player1 = Players:GetPlayerByUserId(self.Player1_UserId)
	local player2 = Players:GetPlayerByUserId(self.Player2_UserId)

	if player1 and player1.Character and player1.Character.HumanoidRootPart then
		player1.Character.HumanoidRootPart.Anchored = lock
	end

	if player2 and player2.Character and player2.Character.HumanoidRootPart then
		player2.Character.HumanoidRootPart.Anchored = lock
	end
end

function GameTable:Disconnect(key)
	if self[key] then
		self[key]:Disconnect()
		self[key] = nil
	end
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function GameTable:_updateSeatChangeStates()
	local playerCount = 0
	if self.Player1_UserId ~= 0 then playerCount += 1 end
	if self.Player2_UserId ~= 0 then playerCount += 1 end

	if playerCount == 0 then
		self:ChangeState(GameTableStateEnum.EMPTY)
		
	elseif playerCount == 1 then
		self:ChangeState(GameTableStateEnum.WAITING)
		
	elseif playerCount == 2 then
		self:ChangeState(GameTableStateEnum.BEGINNING)
	end
end

function GameTable:ChangeState(newState)
	local oldState = self.CurrentState
	
	-- Update last Changed State time
	self.LastChangedState = Utils.Now()
	
	-- Exit and Enter states
	if self.States[oldState] and self.States[oldState].OnExit then 
		self.States[oldState].OnExit(self) 
	end
	if self.States[newState] and self.States[newState].OnEnter then 
		self.States[newState].OnEnter(self) 
	end
	
	-- Update Current State
	self.CurrentState = newState
	
	-- Replicate Information To Client
	self:_updateModelAttributes()
	
	if not DEBUG then return end
	print(self.Model.Name .. " Exit State: " .. oldState)
	print(self.Model.Name .. " Enter State: " .. newState)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Public Helper Functions
function GameTable:PlayerIsAtThisGameTable(player)
	local userId = player.UserId
	return userId == self.Player1_UserId or userId == self.Player2_UserId
end

function GameTable:GetFinalCashAmount()
	return self.ChosenPrize * self.CashMultiplier
end

function GameTable:IsGoldTable()
	return CollectionService:HasTag(self.Model, GOLD_TABLE_TAG)
end
--------------------------------------------------------------------------------------------------------------
return GameTable