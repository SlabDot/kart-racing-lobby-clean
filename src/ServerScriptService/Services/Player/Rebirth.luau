local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Remotes = require(ReplicatedStorage.Shared.Remotes)

local Rebirth = {}

local function actualStrength(level)
	return math.floor(25 * (1.0424 ^ level))
end

local function rebirthCost(rebirths)
	return math.min(math.floor(100 * (1.75 ^ rebirths)), 250000)
end

function Rebirth.Start()
	local event = Remotes.RebirthEvent

	event.OnServerEvent:Connect(function(player)
		local stats = player:FindFirstChild("leaderstats")
		local upgrades = player:FindFirstChild("Upgrades")
		if not (stats and upgrades) then return end

		local rebirths = stats:FindFirstChild("Rebirths")
		local cash = stats:FindFirstChild("Cash")
		local strength = upgrades:FindFirstChild("StrengthLevel")
		if not (rebirths and cash and strength) then return end

		if actualStrength(strength.Value) < rebirthCost(rebirths.Value) then
			warn("[Rebirth] " .. player.Name .. " tried to rebirth without the required strength")
			return
		end

		rebirths.Value += 1
		cash.Value = 0
		strength.Value = 1
		print(string.format("[Rebirth] %s → rebirths=%d", player.Name, rebirths.Value))
	end)
end

return Rebirth
