local State = {}

--------------------------------------------------------------------------------------------------------------
-- Enums
local Enums = require(game.ReplicatedStorage.Services.Enums)
local GameTableStateEnum = Enums.GameTableStateEnum
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
State.StateEnum = GameTableStateEnum.WAITING

function State.OnInitialize(GameTable_Client)
	-- Initialize UI
	GameTable_Client.Waiting_Frame = GameTable_Client.Model.BillboardGui.Waiting_Frame
end

function State.OnEnter(GameTable_Client)
	-- Show UI
	GameTable_Client.Waiting_Frame.Visible = true
end

function State.OnExit(GameTable_Client)
	-- Hide UI
	GameTable_Client.Waiting_Frame.Visible = false
end
--------------------------------------------------------------------------------------------------------------


return State
