-- Sell-this and sell-all NPC handlers. Each brainrot is worth 60s of its idle income,
-- scaled by rebirth (0.5 per rebirth, not the standard 0.25 income multiplier).

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local BrainrotConfig = require(ReplicatedStorage.Shared.Config.BrainrotConfig)
local EconomyConfig = require(ReplicatedStorage.Shared.Config.EconomyConfig)
local Remotes = require(ReplicatedStorage.Shared.Remotes)

local NPCSell = {}

local SELL_REBIRTH_MULT_PER_REBIRTH = 0.5  -- distinct from idle income multiplier
local SECONDS_OF_VALUE = 60

local sellOne
local sellAll
local privateEffect

local function getRebirthSellMultiplier(player)
	local leaderstats = player:FindFirstChild("leaderstats")
	local rebirths = leaderstats and leaderstats:FindFirstChild("Rebirths")
	return 1 + (((rebirths and rebirths.Value) or 0) * SELL_REBIRTH_MULT_PER_REBIRTH)
end

local function toolSellValue(tool, multiplier)
	local baseIncome = tool:GetAttribute("BaseIncome") or 0
	local level = tool:GetAttribute("UpgradeLevel") or 1
	local folder = tool:GetAttribute("SourceFolder") or "Common"
	if baseIncome <= 0 then return 0 end
	local mut = BrainrotConfig.GetMutationMultiplier(folder)
	local trueIncome = EconomyConfig.GetUpgradedIncome(baseIncome, mut, level)
	return math.floor(trueIncome * SECONDS_OF_VALUE * multiplier)
end

local function getCashStat(player)
	local leaderstats = player:FindFirstChild("leaderstats")
	return leaderstats and (leaderstats:FindFirstChild("Cash") or leaderstats:FindFirstChild("Money"))
end

function NPCSell.Init()
	sellOne = Remotes.SellThisBrainRot
	sellAll = Remotes.SellAllBrainRots
	privateEffect = Remotes.PrivateEffectEvent
end

function NPCSell.Start()
	if sellOne then
		sellOne.OnServerEvent:Connect(function(player)
			local char = player.Character
			if not char then return end
			local tool = char:FindFirstChildWhichIsA("Tool")
			if not tool then return end
			local mult = getRebirthSellMultiplier(player)
			local value = toolSellValue(tool, mult)
			if value <= 0 then return end
			local cash = getCashStat(player)
			if not cash then return end
			cash.Value += value
			if privateEffect then privateEffect:FireClient(player, "Cash") end
			tool:Destroy()
		end)
	end

	if sellAll then
		sellAll.OnServerEvent:Connect(function(player)
			local mult = getRebirthSellMultiplier(player)
			local total = 0
			local toDestroy = {}

			local char = player.Character
			if char then
				local tool = char:FindFirstChildWhichIsA("Tool")
				if tool then
					local v = toolSellValue(tool, mult)
					if v > 0 then total += v; table.insert(toDestroy, tool) end
				end
			end
			local backpack = player:FindFirstChild("Backpack")
			if backpack then
				for _, tool in ipairs(backpack:GetChildren()) do
					if tool:IsA("Tool") then
						local v = toolSellValue(tool, mult)
						if v > 0 then total += v; table.insert(toDestroy, tool) end
					end
				end
			end
			if total <= 0 then return end
			local cash = getCashStat(player)
			if not cash then return end
			cash.Value += total
			if privateEffect then privateEffect:FireClient(player, "Cash") end
			for _, item in ipairs(toDestroy) do item:Destroy() end
		end)
	end
end

return NPCSell
