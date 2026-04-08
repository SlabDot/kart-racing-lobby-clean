local PlayerStateManager = {}
PlayerStateManager.__index = PlayerStateManager

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local LocalPlayer = Players.LocalPlayer

-- Enums
local Enums = require(game.ReplicatedStorage.Services.Enums)
local PlayerStateEnum = Enums.PlayerStateEnum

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
local CASH_MULTIPLIER_ATTRIBUTE = "CashMultiplier"

local PLAYER1_APPLIED_SUPER_ROLL_ATTRIBUTE = "Player1_AppliedSuperRoll"
local PLAYER2_APPLIED_SUPER_ROLL_ATTRIBUTE = "Player2_AppliedSuperRoll"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function PlayerStateManager.new()

	local self = setmetatable({}, PlayerStateManager)
	self.CurrentGameTableModel = nil
	self.CurrentState = PlayerStateEnum.IDLE

	self:_initializeStates()
	self:_connectSeatedEvents()

	self:ChangeState(self.CurrentState)

	return self
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Initialize Player States
local function StateCheck(stateModule, state)
	if not state then return false end

	local result = true

	if not state.StateEnum then
		warn("[PlayerStateManager] " .. stateModule.Name .. " is missing StateEnum")
		result = false
	end

	if not state.OnInitialize then
		warn("[PlayerStateManager] " .. stateModule.Name .. " is missing OnInitialize")
		result = false
	end

	if not state.OnEnter then
		warn("[PlayerStateManager] " .. stateModule.Name .. " is missing OnEnter")
		result = false
	end

	if not state.OnExit then
		warn("[PlayerStateManager] " .. stateModule.Name .. " is missing OnEnter")
		result = false
	end

	return result
end


function PlayerStateManager:_initializeStates()
	self.States = {}
	for _, stateModule in script.States:GetChildren() do
		if not stateModule:IsA("ModuleScript") then continue end

		local state = require(stateModule)
		if not StateCheck(stateModule, state) then continue end -- Failed state check

		self.States[state.StateEnum] = state

		state.OnInitialize(self)
	end
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Observe Table State

function PlayerStateManager:_connectObserveTableState()
	self.ObserveTableStateConnection = self.CurrentGameTableModel:GetAttributeChangedSignal(STATE_ATTRIBUTE):Connect(function()
		self:ChangeState(self:GetGameTableState())
	end)
end

function PlayerStateManager:_disconnectObserveTableState()
	self:Disconnect("ObserveTableStateConnection")
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function PlayerStateManager:_connectSeatedEvents()

	-- Handle player seated event
	PlayerSeated_RemoteEvent.OnClientEvent:Connect(function(gameTableModel)

		-- Update Current Game Table Model
		self.CurrentGameTableModel = gameTableModel

		-- Connect Player State Update To Game Table State
		self:_connectObserveTableState()

		-- Update Player State To Game Table State Once
		self:ChangeState(self:GetGameTableState())
	end)

	-- Handle player unseated event
	PlayerUnseated_RemoteEvent.OnClientEvent:Connect(function(gameTableModel)

		-- Update Current Game Table Model
		self.CurrentGameTableModel = nil

		-- Disconnect Player State Update To Previous Game Table
		self:_disconnectObserveTableState()

		-- Update Player State To Idle
		self:ChangeState(PlayerStateEnum.IDLE)
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Getting Game Table Attributes

function PlayerStateManager:GetGameTableState()
	if not self.CurrentGameTableModel then return nil end
	return self.CurrentGameTableModel:GetAttribute(STATE_ATTRIBUTE)
end

function PlayerStateManager:GetLastChangedGameTableState()
	if not self.CurrentGameTableModel then return nil end
	return self.CurrentGameTableModel:GetAttribute(LAST_CHANGED_STATE_ATTRIBUTE)
end

function PlayerStateManager:GetPlayer1_UserId()
	if not self.CurrentGameTableModel then return nil end
	return self.CurrentGameTableModel:GetAttribute(PLAYER1_USER_ID_ATTRIBUTE)
end

function PlayerStateManager:GetPlayer2_UserId()
	if not self.CurrentGameTableModel then return nil end
	return self.CurrentGameTableModel:GetAttribute(PLAYER2_USER_ID_ATTRIBUTE)
end

function PlayerStateManager:GetChosenPrizeAmount()
	if not self.CurrentGameTableModel then return nil end
	return self.CurrentGameTableModel:GetAttribute(CHOSEN_PRIZE_ATTRIBUTE)
end

function PlayerStateManager:GetCashMultiplier()
	if not self.CurrentGameTableModel then return nil end
	return self.CurrentGameTableModel:GetAttribute(CASH_MULTIPLIER_ATTRIBUTE)
end

function PlayerStateManager:GetFinalCashAmount()
	if not self.CurrentGameTableModel then return nil end
	return self:GetChosenPrizeAmount() * self:GetCashMultiplier()
end

function PlayerStateManager:GetPlayer1_AppliedSuperRoll()
	if not self.CurrentGameTableModel then return nil end
	return self.CurrentGameTableModel:GetAttribute(PLAYER1_APPLIED_SUPER_ROLL_ATTRIBUTE)
end

function PlayerStateManager:GetPlayer2_AppliedSuperRoll()
	if not self.CurrentGameTableModel then return nil end
	return self.CurrentGameTableModel:GetAttribute(PLAYER2_APPLIED_SUPER_ROLL_ATTRIBUTE)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- HELPER FUNCTIONS
function PlayerStateManager:Disconnect(key)
	if self[key] then
		self[key]:Disconnect()
		self[key] = nil
	end
end

local function SafeRunStateHandler(stateManager, stateEnum, phaseName, handler)
	local success, err = pcall(function()
		handler(stateManager)
	end)
	if success then
		return true
	end

	warn(string.format("[PlayerStateManager] %s failed for state %s: %s", phaseName, tostring(stateEnum), tostring(err)))
	return false
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function PlayerStateManager:ChangeState(newState)
	local oldState = self.CurrentState

	-- Exit and Enter states
	if self.States[oldState] and self.States[oldState].OnExit then 
		SafeRunStateHandler(self, oldState, "OnExit", self.States[oldState].OnExit)
	end
	if self.States[newState] and self.States[newState].OnEnter then 
		SafeRunStateHandler(self, newState, "OnEnter", self.States[newState].OnEnter)
	end

	-- Update current states
	self.CurrentState = newState

	if not DEBUG then return end
	print(LocalPlayer.Name .. " Exit State: " .. oldState)
	print(LocalPlayer.Name .. " Enter State: " .. newState)
end
--------------------------------------------------------------------------------------------------------------

return PlayerStateManager
