local LootTableConfig = {}

--------------------------------------------------------------------------------------------------------------
-- Configs
local RarityConfig = require(game.ReplicatedStorage.Services.Configs.RarityConfig)

-- Constants
local DEFAULT_LUCK_FACTOR = 30
local SUPER_ROLL_LUCK_FACTOR = 50

LootTableConfig.LOOT_CHANCE_DISPLAY_ROUND_DECIMALS = 1       -- Number of decimal places to round the chance to for the loot Model GUI
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Use only for display purposes
LootTableConfig.NormalTable = {
	{ Weight = 132_176_770_000, Amount = 250 },
	{ Weight = 129_247_650_000, Amount = 500 },
	{ Weight = 123_389_410_000, Amount = 1_000 },
	{ Weight = 109_915_460_000, Amount = 2_500 },
	{ Weight = 95_562_750_000, Amount = 5_000 },
	{ Weight = 80_568_430_000, Amount = 10_000 },
	{ Weight = 55_810_380_000,  Amount = 25_000 },
	
	{ Weight = 2_523_500_000,  Amount = 100_000 },
	{ Weight = 1_523_700_000,  Amount = 150_000 },
	{ Weight = 1_012_570_000,  Amount = 200_000 },
	{ Weight = 732_641_000,  Amount = 250_000 },
	
	{ Weight = 23_050_000,   Amount = 1_000_000 },
	{ Weight = 4_050_000,   Amount = 2_500_000 },
	{ Weight = 423_513,   Amount = 5_000_000 },
	
	{ Weight = 5,   Amount = 10_000_000 },
	{ Weight = 1,   Amount = 25_000_000 },
}

LootTableConfig.GoldTable = {
	{ Weight = 123_389_410_000, Amount = 1_000 },
	{ Weight = 109_915_460_000, Amount = 2_500 },
	{ Weight = 95_562_750_000, Amount = 5_000 },
	{ Weight = 80_568_430_000, Amount = 10_000 },
	{ Weight = 55_810_380_000,  Amount = 25_000 },

	{ Weight = 2_523_500_000,  Amount = 100_000 },
	{ Weight = 1_523_700_000,  Amount = 150_000 },
	{ Weight = 1_012_570_000,  Amount = 200_000 },
	{ Weight = 732_641_000,  Amount = 250_000 },

	{ Weight = 23_050_000,   Amount = 1_000_000 },
	{ Weight = 4_050_000,   Amount = 2_500_000 },
	{ Weight = 423_513,   Amount = 5_000_000 },

	{ Weight = 5,   Amount = 10_000_000 },
	{ Weight = 1,   Amount = 25_000_000 },
}

LootTableConfig.LuckyRoll = {
	{ Weight = 95_562_750_000, Amount = 5_000 },
	{ Weight = 80_568_430_000, Amount = 10_000 },
	{ Weight = 55_810_380_000,  Amount = 25_000 },

	{ Weight = 2_523_500_000,  Amount = 100_000 },
	{ Weight = 1_523_700_000,  Amount = 150_000 },
	{ Weight = 1_012_570_000,  Amount = 200_000 },
	{ Weight = 732_641_000,  Amount = 250_000 },

	{ Weight = 23_050_000,   Amount = 1_000_000 },
	{ Weight = 4_050_000,   Amount = 2_500_000 },
	{ Weight = 423_513,   Amount = 5_000_000 },

	{ Weight = 5,   Amount = 10_000_000 },
	{ Weight = 1,   Amount = 25_000_000 },
}

LootTableConfig.SuperRoll = {
	{ Weight = 2_523_500_000,  Amount = 100_000 },
	{ Weight = 1_523_700_000,  Amount = 150_000 },
	{ Weight = 1_012_570_000,  Amount = 200_000 },
	{ Weight = 732_641_000,  Amount = 250_000 },

	{ Weight = 23_050_000,   Amount = 1_000_000 },
	{ Weight = 4_050_000,   Amount = 2_500_000 },
	{ Weight = 423_513,   Amount = 5_000_000 },

	{ Weight = 5,   Amount = 10_000_000 },
	{ Weight = 1,   Amount = 25_000_000 },
}

LootTableConfig.SuperRoll2 = {
	{ Weight = 1_012_570_000,  Amount = 200_000 },
	{ Weight = 732_641_000,  Amount = 250_000 },

	{ Weight = 23_050_000,   Amount = 1_000_000 },
	{ Weight = 4_050_000,   Amount = 2_500_000 },
	{ Weight = 423_513,   Amount = 5_000_000 },

	{ Weight = 5,   Amount = 10_000_000 },
	{ Weight = 1,   Amount = 25_000_000 },
}

LootTableConfig.GuaranteedJackpot = {
	{ Weight = 5,   Amount = 10_000_000 },
	{ Weight = 1,   Amount = 25_000_000 },
}
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Event
local EventConfig = require(game.ReplicatedStorage.Services.Configs.EventConfig)
local EventState = game.ReplicatedStorage.EventState

local function IsEventActive()
	return EventState:GetAttribute(EventConfig.Attributes.IS_EVENT_ACTIVE)
end

-- If it is the jackpot event and this is the jackpot prize, then the jackpot weight is increased
local function GetEventJackpotWeight(originalWeight)
	
	-- POTENTIALLY REPLACE: 
	if IsEventActive() and originalWeight == 1 then
		originalWeight = EventConfig.JACKPOT_EVENT_WEIGHT
	end
	
	return originalWeight
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------

function LootTableConfig.IsSpecialRollTable(LootTable)
	return LootTable == LootTableConfig.LuckyRoll 
		or LootTable == LootTableConfig.SuperRoll 
		or LootTable == LootTableConfig.SuperRoll2 
		or LootTable == LootTableConfig.GuaranteedJackpot
end

function LootTableConfig.CalculateAdjustedWeight(LootTable, originalWeight, luck)
	
	-- Super rolls uses a different luck factor
	local factor = DEFAULT_LUCK_FACTOR
	if LootTable == LootTableConfig.SuperRoll or LootTable == LootTableConfig.SuperRoll2 then
		factor = SUPER_ROLL_LUCK_FACTOR
	end
	
	-- POTENTIALLY REPLACE: Jackpot Event affects the jackpot weight
	-- originalWeight = GetEventJackpotWeight(originalWeight)
	
	local adjustedWeight = originalWeight^(1 / (1 + luck / factor))
	return adjustedWeight
end

--[[
	Given a Loot Table and a Loot Amount, return the chance for that loot amount.
]]
function LootTableConfig.GetLootChance(LootTable, lootAmount, luck)
	local totalWeight = 0
	local matchingWeight = 0

	for _, lootEntry in ipairs(LootTable) do
		
		-- Apply adjusted weight based on player luck
		local adjustedWeight = LootTableConfig.CalculateAdjustedWeight(LootTable, lootEntry.Weight, luck)
		
		totalWeight += adjustedWeight
		
		if lootEntry.Amount == lootAmount then
			matchingWeight = adjustedWeight
		end
	end

	if totalWeight == 0 or matchingWeight == 0 then
		return 0 -- either empty table or invalid amount
	end

	return matchingWeight / totalWeight * 100 -- as a percentage (e.g., 0.25 = 25%)
end

-- Utility function to pick a random prize from the passed in LootTable
function LootTableConfig.GetRandomPrizeAmount(LootTable, luck)
	
	local totalAdjustedWeight = 0
	for _, lootEntry in ipairs(LootTable) do
		totalAdjustedWeight += LootTableConfig.CalculateAdjustedWeight(LootTable, lootEntry.Weight, luck)
	end

	local roll = math.random() * totalAdjustedWeight
	local cumulative = 0

	for _, lootEntry in ipairs(LootTable) do
		cumulative += LootTableConfig.CalculateAdjustedWeight(LootTable, lootEntry.Weight, luck)
		if roll <= cumulative then
			return lootEntry.Amount
		end
	end
end
--------------------------------------------------------------------------------------------------------------


return LootTableConfig