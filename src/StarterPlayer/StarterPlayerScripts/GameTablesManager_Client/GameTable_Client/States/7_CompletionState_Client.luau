local State = {}

--------------------------------------------------------------------------------------------------------------
-- Enums
local Enums = require(game.ReplicatedStorage.Services.Enums)
local GameTableStateEnum = Enums.GameTableStateEnum
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
State.StateEnum = GameTableStateEnum.COMPLETION

function State.OnInitialize(GameTable_Client)

end

function State.OnEnter(GameTable_Client)

end

function State.OnExit(GameTable_Client)

end
--------------------------------------------------------------------------------------------------------------


return State
