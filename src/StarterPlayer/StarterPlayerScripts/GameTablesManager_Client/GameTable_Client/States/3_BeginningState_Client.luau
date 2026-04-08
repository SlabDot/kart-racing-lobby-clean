local State = {}

--------------------------------------------------------------------------------------------------------------
-- Enums
local Enums = require(game.ReplicatedStorage.Services.Enums)
local GameTableStateEnum = Enums.GameTableStateEnum

-- GameTable Utils
local GameTableConfig = require(game.ReplicatedStorage.Services.Configs.GameTableConfig)
local GameTableService_Client = require(script.Parent.Parent.GameTableService_Client)

-- Constants
local COUNT_DOWN_CONNECTION_KEY = "Beginning_CountDown_Connection"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
State.StateEnum = GameTableStateEnum.BEGINNING

function State.OnInitialize(GameTable_Client)
	-- Initialize UI
	GameTable_Client.Beginning_Frame = GameTable_Client.Model.BillboardGui.Beginning_Frame
	
	-- Initialize Count Down Connection
	GameTable_Client[COUNT_DOWN_CONNECTION_KEY] = nil
end

function State.OnEnter(GameTable_Client)
	-- Show UI
	GameTable_Client.Beginning_Frame.Visible = true
	
	-- Count Down Connection
	local onUpdate = function(remainingTime)		
		local displayTime = math.ceil(remainingTime)
		GameTable_Client.Beginning_Frame.TextLabel.Text = "Starting In: " .. displayTime .. "s"
	end
	GameTableService_Client.StartCountdown(GameTable_Client, COUNT_DOWN_CONNECTION_KEY, GameTableConfig.BEGINNING_WAIT_TIME, onUpdate)
end

function State.OnExit(GameTable_Client)
	-- Hide UI
	GameTable_Client.Beginning_Frame.Visible = false
	
	-- Disconnect Count Down Connection
	GameTable_Client:Disconnect(COUNT_DOWN_CONNECTION_KEY)
end
--------------------------------------------------------------------------------------------------------------


return State
