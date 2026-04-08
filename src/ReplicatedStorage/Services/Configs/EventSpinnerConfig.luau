local module = {}

--------------------------------------------------------------------------------------------------------------
-- Configs
local ColorConfig = require(game.ReplicatedStorage.Services.Configs.ColorConfig)

--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
module.SPIN_COST = 10 --Event Spinner Tickets
module.SPIN_DURATION = 3 --Seconds
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
module.Rewards = {
	[6] = {
		Name = "Exclusive Easter Chair",
		NameColor = Color3.fromRGB(255, 255, 255),
		Weight = 1,
		IconId = "rbxassetid://108725684010703",
	},
	
	--[4] = {
	--	Name = "+1 Ultimate Roll",
	--	NameColor = ColorConfig.JACKPOT_COLOR3,
	--	Weight = 5,
	--	IconId = "rbxassetid://139015424875074",
	--},
	
	[4] = {
		Name = "+$100k",
		NameColor = ColorConfig.CASH_COLOR3,
		Weight = 5,
		IconId = "rbxassetid://77319404533832",
	},
	
	[1] = {
		Name = "+1 Super Roll",
		NameColor = ColorConfig.SUPER_ROLL_COLOR3,
		Weight = 14,
		IconId = "rbxassetid://113118867269143",
	},
	
	[3] = {
		Name = "+1 Lucky Roll",
		NameColor = ColorConfig.LUCKY_ROLL_COLOR3,
		Weight = 30,
		IconId = "rbxassetid://92780958513439",
	},

	[2] = {
		Name = "+$10,000",
		NameColor = ColorConfig.CASH_COLOR3,
		Weight = 25,
		IconId = "rbxassetid://77319404533832",
	},

	[5] = {
		Name = "+$1,000",
		NameColor = ColorConfig.CASH_COLOR3,
		Weight = 25,
		IconId = "rbxassetid://77319404533832",
	},
}
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module.GetTotalWeight()
	local totalWeight = 0
	for _, reward in pairs(module.Rewards) do
		totalWeight += reward.Weight
	end
	return totalWeight
end

function module.GetRandomRewardIndex()
	local totalWeight = module.GetTotalWeight()
	
	local roll = math.random() * totalWeight
	local cumulative = 0
	
	for index, reward in pairs(module.Rewards) do
		cumulative += reward.Weight
		if roll <= cumulative then
			return index
		end
	end 
end
--------------------------------------------------------------------------------------------------------------


return module
