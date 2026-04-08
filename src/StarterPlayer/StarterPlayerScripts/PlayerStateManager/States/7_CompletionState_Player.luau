local State = {}

--------------------------------------------------------------------------------------------------------------
-- Enums
local Enums = require(game.ReplicatedStorage.Services.Enums)
local PlayerStateEnum = Enums.PlayerStateEnum
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
State.StateEnum = PlayerStateEnum.COMPLETION

function State.OnInitialize(PlayerStateManager)

end

function State.OnEnter(PlayerStateManager)

end

function State.OnExit(PlayerStateManager)

end
--------------------------------------------------------------------------------------------------------------


return State
