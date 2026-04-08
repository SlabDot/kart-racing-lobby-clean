local module = {}

--------------------------------------------------------------------------------------------------------------
-- Configs
local ChairConfig = require(game.ReplicatedStorage.Services.Configs.ChairConfig)
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Variables
module.Settings = {
	RESET_FREQUENCY = 60 * 60 * 1, -- Every hour
	NUM_CHAIRS = 6
}

--module.Settings = {
--	RESET_FREQUENCY = 3 * 1 * 1, -- Every 15 seconds
--	NUM_CHAIRS = 6
--}

-- Attributes
module.Attributes = {
	SEED = "Seed",
}
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------

module.AvailableChairs = {
	"Avocado",
	"BeanBag",
	"MetalFolding",
	"School",
	"Throne",
	"WebbedLawn",
	"Toilet",
	"Trunk",
	"TuftedArm",
}

module.NormalTable = {
	"Avocado",
	"BeanBag",
	"MetalFolding",
	"School",
	"Throne",
	"WebbedLawn",
	"Toilet",
	"Trunk",
	"TuftedArm",
}

module.PremiumTable = {
	"Avocado",
	"BeanBag",
	"MetalFolding",
	"School",
	"School",
	"School",
	"Throne",
	"Throne",
	"Throne",
	"WebbedLawn",
	"WebbedLawn",
	"Toilet",
	"Toilet",
	"Trunk",
	"Toilet",
	"TuftedArm",
	"TuftedArm",
}
--------------------------------------------------------------------------------------------------------------


local function shuffle(t)
	for i = #t, 2, -1 do
		local j = math.random(i)
		t[i], t[j] = t[j], t[i]
	end
	return t
end

module.PremiumTable = shuffle(module.PremiumTable)


--------------------------------------------------------------------------------------------------------------
function module.GetLootChance(LootTable, TargetChairName)
	
	-- Get Target Chair Config
	local targetChairConfig = ChairConfig[TargetChairName]
	if not targetChairConfig then return 0 end          -- No Chair Config
	
	-- Target Chair does not exist in lootTable
	if not table.find(LootTable, TargetChairName) then return 0 end
	
	-- Get Target Chair Weight
	local targetChairWeight = targetChairConfig.Weight
	if not targetChairWeight then return 0 end          -- No Chair Weight
	
	-- Calculate Total Weight
	local totalWeight = 0
	for _, currentChairName in ipairs(LootTable) do
		local currentChairConfig = ChairConfig[currentChairName]
		if not currentChairConfig then continue end
		if not currentChairConfig.Weight then continue end

		totalWeight += currentChairConfig.Weight
	end
	if totalWeight == 0 then return 0 end               -- Empty Loot Table
	
	return targetChairWeight / totalWeight * 100        -- as a percentage (e.g., 0.25 = 25%)
end

function module.GetRandomLoot(LootTable)
	
	-- Calculate Total Weight
	local totalWeight = 0
	for _, currentChairName in ipairs(LootTable) do
		local currentChairConfig = ChairConfig[currentChairName]
		if not currentChairConfig then continue end
		if not currentChairConfig.Weight then continue end
		
		totalWeight += currentChairConfig.Weight
	end
	
	-- Roll
	local roll = math.random() * totalWeight
	local cumulative = 0
	
	-- Find Loot
	for _, currentChairName in ipairs(LootTable) do
		local currentChairConfig = ChairConfig[currentChairName]
		if not currentChairConfig then continue end
		if not currentChairConfig.Weight then continue end
		
		cumulative += currentChairConfig.Weight
		if roll <= cumulative then
			return currentChairName
		end
	end
end
--------------------------------------------------------------------------------------------------------------

return module
