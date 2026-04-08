local ChairCollectionTemplate = {}

--------------------------------------------------------------------------------------------------------------
-- Configs
local ChairConfig = require(game.ReplicatedStorage.Services.Configs.ChairConfig)
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Initialize Chair Collection
ChairCollectionTemplate.ChairCollection = {}

-- Initialize all of the Chairs from Chair Config into ChairCollection
for chairName, chairConfig in pairs(ChairConfig) do 
	ChairCollectionTemplate.ChairCollection[chairName] = 0
end
--------------------------------------------------------------------------------------------------------------


return ChairCollectionTemplate