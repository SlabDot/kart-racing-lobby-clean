local module = {}

--------------------------------------------------------------------------------------------------------------
-- Configs
local ChairConfig = require(game.ReplicatedStorage.Services.Configs.ChairConfig)

-- Utils
local Utils = require(game.ReplicatedStorage.Services.Utils)

-- Constants
local CASH_MULTIPLIER_ROUND = 2   -- How many decimal places to round Cash Multiplier
--------------------------------------------------------------------------------------------------------------


--------------------------------------------------------------------------------------------------------------
function module.GetTotalCashMultiplier_Chair(player, TargetChairName, collectionAmount)
	local BASE_MULTIPLIER = 1
	
	local targetChairConfig = ChairConfig[TargetChairName]
	if not targetChairConfig then return BASE_MULTIPLIER end
	
	-- local duplicates = math.clamp(collectionAmount - 1, 0, targetChairConfig.Duplicate_Cap or math.huge)
	local duplicates = math.max(collectionAmount - 1, 0)
		
	local moneyMultiplier = 0
	moneyMultiplier += targetChairConfig.CashMultiplier
	moneyMultiplier += targetChairConfig.Duplicate_CashMultiplier * duplicates
	moneyMultiplier = math.min(moneyMultiplier, targetChairConfig.CashMultiplier_Cap or math.huge)  -- Cap the bonus multiplier
	
	moneyMultiplier += BASE_MULTIPLIER
	moneyMultiplier = Utils.RoundToDecimalPlaces(moneyMultiplier, CASH_MULTIPLIER_ROUND)
	return moneyMultiplier
end

function module.GetTotalBonusCashMultiplier_Chair(player, TargetChairName, collectionAmount)
	local BASE_MULTIPLIER = 0

	local targetChairConfig = ChairConfig[TargetChairName]
	if not targetChairConfig then return BASE_MULTIPLIER end

	-- local duplicates = math.clamp(collectionAmount - 1, 0, targetChairConfig.Duplicate_Cap or math.huge)
	local duplicates = math.max(collectionAmount - 1, 0)

	local moneyMultiplier = 0
	moneyMultiplier += targetChairConfig.CashMultiplier
	moneyMultiplier += targetChairConfig.Duplicate_CashMultiplier * duplicates
	moneyMultiplier = math.min(moneyMultiplier, targetChairConfig.CashMultiplier_Cap or math.huge)  -- Cap the bonus multiplier

	moneyMultiplier += BASE_MULTIPLIER
	moneyMultiplier = Utils.RoundToDecimalPlaces(moneyMultiplier, CASH_MULTIPLIER_ROUND)
	return moneyMultiplier
end
--------------------------------------------------------------------------------------------------------------


return module
