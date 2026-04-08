local State = {}

--------------------------------------------------------------------------------------------------------------
-- Enums
local Enums = require(game.ReplicatedStorage.Services.Enums)
local GameTableStateEnum = Enums.GameTableStateEnum

-- GameTable Utils
local GameTableConfig = require(game.ReplicatedStorage.Services.Configs.GameTableConfig)
local GameTableService = require(script.Parent.Parent.GameTableService)

-- Constants
local COUNT_DOWN_CONNECTION_KEY = "Beginning_CountDown_Connection"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
State.StateEnum = GameTableStateEnum.BEGINNING

function State.OnInitialize(GameTable)
	
	-- Initialize Count Down Connection
	GameTable[COUNT_DOWN_CONNECTION_KEY] = nil
end

function State.OnEnter(GameTable)
	
	-- Count Down Connection
	local onComplete = function()
		GameTable:ChangeState(GameTableStateEnum.LOOPING_PRIZES)
	end
	GameTableService.StartCountdown(GameTable, COUNT_DOWN_CONNECTION_KEY, GameTableConfig.BEGINNING_WAIT_TIME, nil, onComplete)
end

function State.OnExit(GameTable)
	
	-- Disconnect Count Down Connection
	GameTable:Disconnect(COUNT_DOWN_CONNECTION_KEY)
end
--------------------------------------------------------------------------------------------------------------


return State
