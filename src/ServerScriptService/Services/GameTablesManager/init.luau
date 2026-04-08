local GameTablesManager = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local CollectionService = game:GetService("CollectionService")

-- Enums
local Enums = require(game.ReplicatedStorage.Services.Enums)
local GameTableStateEnum = Enums.GameTableStateEnum
local PlayerDecisionEnum = Enums.PlayerDecisionEnum

-- Game Table
local GameTable = require(script.GameTable)

-- Constants
local GAME_TABLE_TAG = "GameTable"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Variables
local GameTables = {}    -- [Model] = GameTableInstance
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- SET UP GAME-TABLES

local function SetUp_GameTables()
	for _, currentGameTableModel in pairs(CollectionService:GetTagged(GAME_TABLE_TAG)) do
		if not currentGameTableModel:IsA("Model") then return end  -- Not a Model	
		
		GameTables[currentGameTableModel] = GameTable.new(currentGameTableModel)
	end
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- PLAYER-BOUGHT-SPECIAL-ROLL BINDALBE EVENT

-- Bindable Events
local PlayerBoughtSpecialRoll_BindableEvent = game.ReplicatedStorage.BindableEvents.GameTable.PlayerBoughtSpecialRoll

local function SetUp_PlayerBoughtSpecialRoll_BindableEvents()
	PlayerBoughtSpecialRoll_BindableEvent.Event:Connect(function(player)
		
		-- Validate player
		if not player then return end                          -- No Player
		
		-- Find the Game Table Player is at
		local GameTableInstance = nil
		for _, currentGameTableInstance in pairs(GameTables) do
			if currentGameTableInstance:PlayerIsAtThisGameTable(player) then
				GameTableInstance = currentGameTableInstance
			end
		end
		if GameTableInstance == nil then return end             -- Player is not at any Game Table
		
		-- Validate Game Table State
		if GameTableInstance.CurrentState ~= GameTableStateEnum.LOOPING_PRIZES then
			return                                              -- Game Table is not in Looping Prizes State
		end
		
		-- Handle player bought a special roll
		GameTableInstance:HandlePlayerBoughtSpecialRoll(player)
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- PLAYER-DECISION REMOTE EVENT

-- Remote Events
local PlayerDecision_RemoteEvent = game.ReplicatedStorage.RemoteEvents.GameTable.PlayerDecision.PlayerDecision

local function SetUp_PlayerDecision_RemoteEvents()
	PlayerDecision_RemoteEvent.OnServerEvent:Connect(function(player, gameTableModel, decision)
		
		-- Validate player
		if not player then return end
		
		-- Validate Game Table Model
		if not gameTableModel or not gameTableModel:IsA("Model") or not CollectionService:HasTag(gameTableModel, GAME_TABLE_TAG) then
			warn("[PlayerDecision_RemoteEvent] " .. player.Name .. " gave an invalid GameTableModel")
			return
		end
		
		-- Validate GameTableInstance
		local GameTableInstance = GameTables[gameTableModel]
		if not GameTableInstance then
			warn("[PlayerDecision_RemoteEvent] " .. player.Name .. " tried to make a decision while GameTable: " 
				.. gameTableModel.Name .. " was not initialized")
			return
		end
		
		-- Validate Player is at this Game Table
		if not GameTableInstance:PlayerIsAtThisGameTable(player) then
			warn("[PlayerDecision_RemoteEvent] " .. player.Name .. " is not at GameTable: " .. gameTableModel.Name)
			return
		end
		
		-- Validate Game Table Is In Decision State
		if GameTableInstance.CurrentState ~= GameTableStateEnum.DECISION then
			warn("[PlayerDecision_RemoteEvent] " .. player.Name .. " tried to make a decision while GameTable: " 
				.. gameTableModel.Name .. " was in state: " .. GameTableInstance.CurrentState)             
			return
		end
		
		if decision == PlayerDecisionEnum.SPLIT then
			GameTableInstance:HandlePlayerDecision(player, decision)
		elseif decision == PlayerDecisionEnum.STEAL then
			GameTableInstance:HandlePlayerDecision(player, decision)
		elseif decision == PlayerDecisionEnum.CONFIRM then
			GameTableInstance:ConfirmPlayerDecision(player)
		else
			warn("[PlayerDecision_RemoteEvent] Invalid decision received from", player.Name)
			return
		end
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function GameTablesManager:Initialize()
	SetUp_GameTables()
	SetUp_PlayerBoughtSpecialRoll_BindableEvents()
	SetUp_PlayerDecision_RemoteEvents()
end
--------------------------------------------------------------------------------------------------------------


return GameTablesManager
