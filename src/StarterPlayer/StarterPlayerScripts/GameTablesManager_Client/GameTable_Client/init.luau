local GameTable_Client = {}
GameTable_Client.__index = GameTable_Client

--------------------------------------------------------------------------------------------------------------
-- Services
local Players = game:GetService("Players")
local CollectionService = game:GetService("CollectionService")

-- Utils
local Utils = require(game.ReplicatedStorage.Services.Utils)

-- Enums
local Enums = require(game.ReplicatedStorage.Services.Enums)
local GameTableStateEnum = Enums.GameTableStateEnum

-- Config
local GameTableConfig = require(game.ReplicatedStorage.Services.Configs.GameTableConfig)
local LootTableConfig = require(game.ReplicatedStorage.Services.Configs.LootTableConfig)
local ChairConfig = require(game.ReplicatedStorage.Services.Configs.ChairConfig)

-- Chair Services
local ChairEquipService_Client = require(game.ReplicatedStorage.Services.PlayerServices.Chair.ChairEquipService_Client)

-- Model Folders
local PrizeModelsFolder = game.ReplicatedStorage.Services.Configs.LootTableConfig.PrizeModels
local ChairModelsFolder = game.ReplicatedStorage.Models.ChairModels

-- Constants
local DEBUG = false

local STATE_ATTRIBUTE = "State"
local LAST_CHANGED_STATE_ATTRIBUTE = "LastChangedState"
local PLAYER1_USER_ID_ATTRIBUTE = "Player1_UserId"
local PLAYER2_USER_ID_ATTRIBUTE = "Player2_UserId"
local CHOSEN_PRIZE_ATTRIBUTE = "ChosenPrize"
local LUCK_ATTRIBUTE = "Luck"
local CASH_MULTIPLIER_ATTRIBUTE = "CashMultiplier"

local PLAYER1_APPLIED_GUARANTEED_JACKPOT_ATTRIBUTE = "Player1_AppliedGuaranteedJackpot"
local PLAYER2_APPLIED_GUARANTEED_JACKPOT_ATTRIBUTE = "Player2_AppliedGuaranteedJackpot"
local PLAYER1_APPLIED_SUPER_ROLL_ATTRIBUTE = "Player1_AppliedSuperRoll"
local PLAYER2_APPLIED_SUPER_ROLL_ATTRIBUTE = "Player2_AppliedSuperRoll"
local PLAYER1_APPLIED_LUCKY_ROLL_ATTRIBUTE = "Player1_AppliedLuckyRoll"
local PLAYER2_APPLIED_LUCKY_ROLL_ATTRIBUTE = "Player2_AppliedLuckyRoll"

local GOLD_TABLE_TAG = "GoldTable"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function GameTable_Client.new(model)
	assert(model and model:IsA("Model"), "Expected a GameTable model")

	local self = setmetatable({}, GameTable_Client)
	self.Model = model
	self.CurrentState = GameTableStateEnum.EMPTY

	self:_initializeStates()
	self:_initializePrizeModels()
	self:_initializeChairModels()

	self:_connectObserve()
	self:_connectToSeatChanges()

	-- Changed State Onces
	self:_changedState()
	return self
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Initialize States
function GameTable_Client:_initializeStates()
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
-- Prize Models

function GameTable_Client:_disablePrizeModelEffects(prizeModel)
	for _, descendant in ipairs(prizeModel:GetDescendants()) do
		if descendant:IsA("ParticleEmitter") then
			descendant.Enabled = false
			descendant:Clear()
		elseif descendant:IsA("Trail") or descendant:IsA("Beam") or descendant:IsA("Fire") then
			descendant.Enabled = false
		end
	end
end

-- Hide all prize models
function GameTable_Client:_hideAllPrizeModels()
	for _, prizeModel in ipairs(self.PrizeModelFolder:GetChildren()) do
		if not prizeModel:IsA("Model") then continue end
		self:_disablePrizeModelEffects(prizeModel)
		Utils.SetModelVisible(prizeModel, false)
	end
end

-- Get prize model by passing in a prize amount
function GameTable_Client:_getPrizeModel(prizeAmount)
	return self.PrizeModels[tostring(prizeAmount)]
end

-- Toggle a prize model's Visible by passing in a prize amount
function GameTable_Client:_togglePrizeModelVisible(prizeAmount, isVisible: boolean)
	local prizeModel = self:_getPrizeModel(prizeAmount)
	if not prizeModel then return end

	if not isVisible then
		self:_disablePrizeModelEffects(prizeModel)
	end

	Utils.SetModelVisible(prizeModel, isVisible)
end

-- Update the GUI's Chance Text and Prize Amount Text
function GameTable_Client:UpdatePrizeModelGUI(prizeModel)
	local prizeAmount = tonumber(prizeModel.Name)

	-- Text Label References
	local Chance_TextLabel = prizeModel.BillboardGui.Frame.Chance
	local PrizeAmount_TextLabel = prizeModel.BillboardGui.Frame.PrizeAmount

	-- Update Prize Amount Text
	PrizeAmount_TextLabel.Text = "$" .. Utils.FormatNumberWithCommas(prizeAmount)

	-- Update the GUI's Chance Text
	local lootTable = self:GetLootTable()

	-- POTENTIALLY_REPLACE: For now, we are not updating the percentage chance display. We are displaying Normal Table's chances always
	lootTable = LootTableConfig.NormalTable

	local prizeChance = LootTableConfig.GetLootChance(lootTable, prizeAmount, self:GetLuck())
	prizeChance = Utils.RoundDecimal_KeepOneSignificantDecimalDigit(prizeChance)
	Chance_TextLabel.Text = prizeChance .. "%"
end

function GameTable_Client:UpdatePrizeModelGUI_FinalCashAmount()

	-- Get Prize Model
	local prizeModel = self:_getPrizeModel(self:GetChosenPrizeAmount())

	-- Text Label References
	local PrizeAmount_TextLabel = prizeModel.BillboardGui.Frame.PrizeAmount

	-- Update Prize Amount Text
	PrizeAmount_TextLabel.Text = "$" .. Utils.FormatNumberWithCommas(self:GetFinalCashAmount())
end

-- Reposition the prize model
function GameTable_Client:_repositionPrizeModel(prizeModel)
	local PrizeModelAnchor = self.Model.PrizeModelAnchor
	local cf, size = prizeModel:GetBoundingBox()
	local offset = CFrame.new(0, size.Y / 2 + 0.24, 0)

	-- POTENTIALLY_REPLACE: Using these to offset the rushed diamond models
	if  prizeModel.Name == "25000000"
		or prizeModel.Name == "10000000"
		or prizeModel.Name == "5000000"
		or prizeModel.Name == "2500000"
		or prizeModel.Name == "1000000"
	then
		offset = CFrame.new(0, size.Y / 4, 0)
	end

	prizeModel:PivotTo(PrizeModelAnchor.WorldCFrame * offset)
end

-- Initialize prize models
function GameTable_Client:_initializePrizeModels()
	self.PrizeModelFolder = PrizeModelsFolder:Clone()

	self.PrizeModels = {}
	for _, prizeModel in ipairs(self.PrizeModelFolder:GetChildren()) do
		if not prizeModel:IsA("Model") then continue end

		-- Record prize model in the table
		self.PrizeModels[prizeModel.Name] = prizeModel

		-- Prize templates ship with active particle emitters. Disable them before parenting
		-- the cloned folder into the live GameTable so they cannot leak particles on spawn.
		self:_disablePrizeModelEffects(prizeModel)

		-- Reposition the prize model
		self:_repositionPrizeModel(prizeModel)

		-- Make the prize model invisible initially
		Utils.SetModelVisible(prizeModel, false)
	end

	self.PrizeModelFolder.Parent = self.Model
end

--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Chair Models

function GameTable_Client:_getOriginalChairPartState(part)
	self.ChairPartPhysicsState = self.ChairPartPhysicsState or {}

	local state = self.ChairPartPhysicsState[part]
	if state then
		return state
	end

	state = {
		CanCollide = part.CanCollide;
		CanTouch = part.CanTouch;
		CanQuery = part.CanQuery;
	}
	self.ChairPartPhysicsState[part] = state
	return state
end

function GameTable_Client:_setChairModelVisible(chairModel, isVisible)
	for _, descendant in ipairs(chairModel:GetDescendants()) do
		if descendant:IsA("BasePart") then
			local state = self:_getOriginalChairPartState(descendant)

			if isVisible then
				descendant.CanCollide = state.CanCollide
				descendant.CanTouch = state.CanTouch
				descendant.CanQuery = state.CanQuery
			else
				descendant.CanCollide = false
				descendant.CanTouch = false
				descendant.CanQuery = false
			end
		end
	end

	Utils.SetModelVisible(chairModel, isVisible)
end

-- Hide all chair models
function GameTable_Client:_hideAllChairModels(player_ChairModels)
	for _, chairModel in pairs(player_ChairModels) do
		if not chairModel:IsA("Model") then return end     -- Not a model

		-- Hide
		self:_setChairModelVisible(chairModel, false)
	end
end

function GameTable_Client:_showChairModel(player_ChairModels, chairName)
	local chairModel = player_ChairModels[chairName]
	if not chairModel then return end                   -- No chair model

	self:_setChairModelVisible(chairModel, true)
end

function GameTable_Client:_disableChairModelParticleEmitters(chairModel)
	for _, descendant in ipairs(chairModel:GetDescendants()) do
		if descendant:IsA("ParticleEmitter") then
			descendant.Enabled = false
			descendant:Clear()
		elseif descendant:IsA("Trail") or descendant:IsA("Beam") or descendant:IsA("Fire") or descendant:IsA("Smoke") or descendant:IsA("Sparkles") then
			descendant.Enabled = false
		end
	end
end

function GameTable_Client:_initialize_ChairModelsForPlayer(playerNumber, chairModelAnchor)
	local clonedFolder = ChairModelsFolder:Clone()
	clonedFolder.Parent = chairModelAnchor
	clonedFolder.Name = "Player" .. playerNumber .. "_ChairModels"

	local player_ChairModels = {}

	for _, chairModel in ipairs(clonedFolder:GetChildren()) do
		if not chairModel:IsA("Model") then continue end

		-- Record chair model in the table
		player_ChairModels[chairModel.Name] = chairModel

		local chairConfig = ChairConfig[chairModel.Name]
		local modelOffset = chairConfig and chairConfig.ModelOffset or CFrame.new()

		-- Reposition the Chair Model
		chairModel:PivotTo(chairModelAnchor.WorldCFrame * modelOffset)

		-- Disable chair particles
		self:_disableChairModelParticleEmitters(chairModel)

		-- Make the Chair Model invisible initially
		self:_setChairModelVisible(chairModel, false)
	end

	return player_ChairModels
end

function GameTable_Client:_initializeChairModels()
	self.Player1_ChairModels = self:_initialize_ChairModelsForPlayer(1, self.Model.Player1_ChairModelAnchor)
	self.Player2_ChairModels = self:_initialize_ChairModelsForPlayer(2, self.Model.Player2_ChairModelAnchor)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Seat Changes

function GameTable_Client:UpdateChairModel(player_UserId, player_ChairModels, default_Chair, seat)

	-- Player Unseated
	if player_UserId == 0 then

		-- Hide All Chair
		self:_hideAllChairModels(player_ChairModels)

		-- Show default chair
		self:_setChairModelVisible(default_Chair, true)

		-- Move Seat
		seat.CFrame = default_Chair.SeatAttachment.WorldCFrame
	else

		local equippedChairName = ChairEquipService_Client.Get_EquippedChair_UserId(player_UserId)

		-- Equipped Unique Chair
		if player_ChairModels[equippedChairName] then

			-- Hide All Chair
			self:_hideAllChairModels(player_ChairModels)

			-- Hide Default Chair
			self:_setChairModelVisible(default_Chair, false)

			-- Show Equipped Chair
			self:_showChairModel(player_ChairModels, equippedChairName)

			-- Move Seat
			seat.CFrame = player_ChairModels[equippedChairName].SeatAttachment.WorldCFrame

			-- Equipped Default Chair
		else

			-- Hide All Chair
			self:_hideAllChairModels(player_ChairModels)

			-- Show default chair
			self:_setChairModelVisible(default_Chair, true)

			-- Move Seat
			seat.CFrame = default_Chair.SeatAttachment.WorldCFrame
		end
	end
end

function GameTable_Client:_connectToSeatChanges()

	-- Player 1 Seat Change
	self:UpdateChairModel(self:GetPlayer1_UserId(), self.Player1_ChairModels, self.Model.Chair1, self.Model.Seat1)
	local connection1 = self.Model:GetAttributeChangedSignal(PLAYER1_USER_ID_ATTRIBUTE):Connect(function()
		self:UpdateChairModel(self:GetPlayer1_UserId(), self.Player1_ChairModels, self.Model.Chair1, self.Model.Seat1)
	end)

	-- Player 2 Seat Change
	self:UpdateChairModel(self:GetPlayer2_UserId(), self.Player2_ChairModels, self.Model.Chair2, self.Model.Seat2)
	local connection2 = self.Model:GetAttributeChangedSignal(PLAYER2_USER_ID_ATTRIBUTE):Connect(function()
		self:UpdateChairModel(self:GetPlayer2_UserId(), self.Player2_ChairModels, self.Model.Chair2, self.Model.Seat2)
	end)
end
--------------------------------------------------------------------------------------------------------------


--------------------------------------------------------------------------------------------------------------
-- HELPER FUNCTIONS
function GameTable_Client:Disconnect(key)
	if self[key] then
		self[key]:Disconnect()
		self[key] = nil
	end
end

local function SafeRunStateHandler(gameTableClient, stateEnum, phaseName, handler)
	local success, err = pcall(function()
		handler(gameTableClient)
	end)
	if success then
		return true
	end

	warn(string.format("[GameTable_Client] %s failed for %s state %s: %s", phaseName, gameTableClient.Model.Name, tostring(stateEnum), tostring(err)))
	return false
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- GETTERS

function GameTable_Client:GetState()
	return self.Model:GetAttribute(STATE_ATTRIBUTE)
end

function GameTable_Client:GetLastChangedState()
	return self.Model:GetAttribute(LAST_CHANGED_STATE_ATTRIBUTE)
end

function GameTable_Client:GetPlayer1_UserId()
	return self.Model:GetAttribute(PLAYER1_USER_ID_ATTRIBUTE)
end

function GameTable_Client:GetPlayer2_UserId()
	return self.Model:GetAttribute(PLAYER2_USER_ID_ATTRIBUTE)
end

function GameTable_Client:GetChosenPrizeAmount()
	return self.Model:GetAttribute(CHOSEN_PRIZE_ATTRIBUTE)
end

function GameTable_Client:GetLuck()
	return self.Model:GetAttribute(LUCK_ATTRIBUTE)
end

function GameTable_Client:GetCashMultiplier()
	return self.Model:GetAttribute(CASH_MULTIPLIER_ATTRIBUTE)
end

function GameTable_Client:GetFinalCashAmount()
	return self:GetChosenPrizeAmount() * self:GetCashMultiplier()
end

function GameTable_Client:GetLootTable()

	-- Guaranteed Jackpot
	if self.Model:GetAttribute(PLAYER1_APPLIED_GUARANTEED_JACKPOT_ATTRIBUTE) then return LootTableConfig.GuaranteedJackpot end
	if self.Model:GetAttribute(PLAYER2_APPLIED_GUARANTEED_JACKPOT_ATTRIBUTE) then return LootTableConfig.GuaranteedJackpot end

	-- Super Rolls
	local superRolls = 0
	if self.Model:GetAttribute(PLAYER1_APPLIED_SUPER_ROLL_ATTRIBUTE) then superRolls += 1 end
	if self.Model:GetAttribute(PLAYER2_APPLIED_SUPER_ROLL_ATTRIBUTE) then superRolls += 1 end
	if superRolls == 1 then return LootTableConfig.SuperRoll end
	if superRolls == 2 then return LootTableConfig.SuperRoll2 end

	-- Lucky Rolls
	if self.Model:GetAttribute(PLAYER1_APPLIED_LUCKY_ROLL_ATTRIBUTE) then return LootTableConfig.LuckyRoll end
	if self.Model:GetAttribute(PLAYER2_APPLIED_LUCKY_ROLL_ATTRIBUTE) then return LootTableConfig.LuckyRoll end

	-- Gold Table
	if CollectionService:HasTag(self.Model, GOLD_TABLE_TAG) then return LootTableConfig.GoldTable end

	-- Normal Table
	return LootTableConfig.NormalTable
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function GameTable_Client:_connectObserve()
	local connection1 = self.Model:GetAttributeChangedSignal(STATE_ATTRIBUTE):Connect(function()
		self:_changedState()
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function GameTable_Client:_changedState()
	local oldState = self.CurrentState
	local newState = self:GetState()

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
	print(self.Model.Name .. " Exit State: " .. oldState)
	print(self.Model.Name .. " Enter State: " .. newState)
end
--------------------------------------------------------------------------------------------------------------


return GameTable_Client
