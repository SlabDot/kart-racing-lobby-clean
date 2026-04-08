local GameTablesManager_Client = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local CollectionService = game:GetService("CollectionService")
local RunService = game:GetService("RunService")

-- Game Table
local GameTable_Client = require(script.GameTable_Client)

-- Constants
local GAME_TABLE_TAG = "GameTable"
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function GameTablesManager_Client:Initialize()
	for _, currentGameTableModel in ipairs(CollectionService:GetTagged(GAME_TABLE_TAG)) do
		if not currentGameTableModel:IsA("Model") then continue end  -- Not a Model
		
		local gameTableInstance = GameTable_Client.new(currentGameTableModel)
	end
end
--------------------------------------------------------------------------------------------------------------

return GameTablesManager_Client
