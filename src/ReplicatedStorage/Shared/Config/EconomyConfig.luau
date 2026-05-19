local EconomyConfig = {}

EconomyConfig.RebirthIncomeMultPerRebirth = 0.25  -- 1 + r*0.25
EconomyConfig.VIPMultiplier = 1.5
EconomyConfig.UpgradePriceBase = 15             -- price = base * 15 * 1.4^(level-1)
EconomyConfig.UpgradePriceGrowth = 1.4
EconomyConfig.UpgradeIncomeGrowth = 1.25         -- income = base * 1.25^(level-1)
EconomyConfig.MaxUpgradeLevel = 50
EconomyConfig.IncomeTickInterval = 1             -- seconds

EconomyConfig.DrillBaseCapacity = 1
EconomyConfig.DrillCapacityPerRebirth = 1 / 5    -- +1 per 5 rebirths

EconomyConfig.DrillMultipliers = {
	["DrillVehicle_BasicBit"] = 1,
	["DrillVehicle_GoldBit"] = 1.25,
	["DrillVehicle_DiamondBit"] = 1.5,
	["DrillVehicle_MagmaBit"] = 1.75,
	["DrillVehicle_ObsidianBit"] = 2,
	["DrillVehicle_HeavenlyBit"] = 2.5,
	["DrillVehicle_SolarBit"] = 3.5,
	["DrillVehicle_CrimsonBit"] = 5,
	["DrillVehicle_MythicBit"] = 5,
}

function EconomyConfig.GetIncomeMultiplier(rebirths, isVIP)
	local r = 1 + (rebirths * EconomyConfig.RebirthIncomeMultPerRebirth)
	if isVIP then r = r * EconomyConfig.VIPMultiplier end
	return r
end

function EconomyConfig.GetUpgradePrice(baseIncome, level)
	return math.floor((baseIncome * EconomyConfig.UpgradePriceBase) * (EconomyConfig.UpgradePriceGrowth ^ (level - 1)))
end

function EconomyConfig.GetUpgradedIncome(baseIncome, mutationMultiplier, level)
	return math.floor(baseIncome * mutationMultiplier * (EconomyConfig.UpgradeIncomeGrowth ^ (level - 1)))
end

function EconomyConfig.GetDrillCapacity(rebirths)
	return EconomyConfig.DrillBaseCapacity + math.floor(rebirths * EconomyConfig.DrillCapacityPerRebirth)
end

return EconomyConfig
