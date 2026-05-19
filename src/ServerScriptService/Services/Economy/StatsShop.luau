-- Drill speed (1-50) and Strength buy upgrades. Speed uses a fixed price ladder
-- because the UI hard-codes the same curve; strength uses 200 * 1.07^level.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Remotes = require(ReplicatedStorage.Shared.Remotes)

local StatsShop = {}

local SPEED_PRICES = {
	25000, 75000, 250000, 750000, 2000000, 5000000, 12000000, 25000000, 50000000, 100000000,
	200000000, 350000000, 550000000, 750000000, 1000000000, 1250000000, 1500000000, 1800000000,
	2250000000, 2750000000, 3250000000, 3750000000, 4500000000, 5250000000, 6000000000,
	7000000000, 8000000000, 9000000000, 10000000000, 11500000000, 13000000000, 14500000000,
	16000000000, 18000000000, 20000000000,
}
local SPEED_MIN = 15
local SPEED_MAX = 50
local SPEED_CAP_PRICE = 20000000000

local STRENGTH_BASE = 200
local STRENGTH_GROWTH = 1.07

local buyEvent

local function strengthBuyCost(currentLevel, amountToBuy)
	local total = 0
	for i = 0, amountToBuy - 1 do
		total += math.floor(STRENGTH_BASE * (STRENGTH_GROWTH ^ (currentLevel + i)))
	end
	return total
end

local function handleSpeed(player)
	local leaderstats = player:FindFirstChild("leaderstats")
	local cash = leaderstats and leaderstats:FindFirstChild("Cash")
	local upgrades = player:FindFirstChild("Upgrades")
	local speed = upgrades and upgrades:FindFirstChild("DrillSpeed")
	if not (cash and speed) then return end

	if speed.Value >= SPEED_MAX then return end
	local idx = math.clamp(speed.Value - SPEED_MIN, 0, SPEED_MAX - SPEED_MIN - 1)
	local price = SPEED_PRICES[idx + 1] or SPEED_CAP_PRICE

	if cash.Value >= price then
		cash.Value -= price
		speed.Value += 1
		print(string.format("[StatsShop] %s bought +1 Speed for $%d", player.Name, price))
	end
end

local function handleStrength(player, amount)
	local leaderstats = player:FindFirstChild("leaderstats")
	local cash = leaderstats and leaderstats:FindFirstChild("Cash")
	local upgrades = player:FindFirstChild("Upgrades")
	local strength = upgrades and upgrades:FindFirstChild("StrengthLevel")
	if not (cash and strength) then return end

	local price = strengthBuyCost(strength.Value, amount)
	if cash.Value >= price then
		cash.Value -= price
		strength.Value += amount
		print(string.format("[StatsShop] %s bought +%d Strength for $%d", player.Name, amount, price))
	end
end

function StatsShop.Init()
	buyEvent = Remotes.BuyUpgrade
end

function StatsShop.Start()
	if not buyEvent then return end
	buyEvent.OnServerEvent:Connect(function(player, upgradeType, amount)
		if upgradeType == "Speed" then
			handleSpeed(player)
		elseif upgradeType == "Strength" then
			handleStrength(player, amount or 1)
		end
	end)
end

return StatsShop
