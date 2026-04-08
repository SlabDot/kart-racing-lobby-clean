local State = {}

--------------------------------------------------------------------------------------------------------------
-- Enums
local Enums = require(game.ReplicatedStorage.Services.Enums)
local GameTableStateEnum = Enums.GameTableStateEnum
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
State.StateEnum = GameTableStateEnum.EMPTY

function State.OnInitialize(GameTable)

end

function State.OnEnter(GameTable)

end

function State.OnExit(GameTable)

end
--------------------------------------------------------------------------------------------------------------


return State
