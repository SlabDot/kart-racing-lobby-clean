--!strict

-- Original Module can be found at - https://create.roblox.com/store/asset/4710697524/
-- API Documentation can be found at - https://devforum.roblox.com/t/lootplan-random-loot-generation-made-easy/463702
--
-- VENDORED. It lives here rather than in the place so Argon owns it: a ModuleScript sitting loose in
-- Workspace is pruned by the next sync, and the crate roll is not something that may quietly vanish.

-- Classes --

local SingleLootPlan = {}
SingleLootPlan.__index = SingleLootPlan

local MultiLootPlan = {}
MultiLootPlan.__index = MultiLootPlan

-- Types

type SingleProperties = {
	Randomizer: Random;
	Loot: { [string]: number }; -- name -> weight
	-- parallel arrays sorted rarest-first; separate arrays keep the hot roll/chance
	-- lookups on contiguous numbers instead of chasing a table per entry
	LootNames: { string };
	LootWeights: { number };
	-- a tier is a run of weight-tied items. per tier: last index into the loot arrays,
	-- and cumulative weight up to and including the tier — rolls binary search these
	TierEnds: { number };
	TierAggs: { number };
	TierCount: number;
	LootCount: number;
	TotalWeight: number;
	-- mutators are O(1) and just mark the plan dirty; the sort and tier precompute
	-- run lazily on the next roll/chance query, so bulk edits pay for one rebuild
	Dirty: boolean;
}

export type SingleLootPlan = typeof(setmetatable({} :: SingleProperties, SingleLootPlan))

type MultiProperties = {
	Randomizer: Random;
	Loot: { [string]: number }; -- name -> chance
}

export type MultiLootPlan = typeof(setmetatable({} :: MultiProperties, MultiLootPlan))

--> SingleLootPlan <--

function SingleLootPlan.new(seed: number?) : SingleLootPlan
	return setmetatable({
		Loot = {};
		LootNames = {};
		LootWeights = {};
		TierEnds = {};
		TierAggs = {};
		TierCount = 0;
		LootCount = 0;
		TotalWeight = 0;
		Dirty = false;
		Randomizer = Random.new(seed);
	}, SingleLootPlan)
end

-- adds loot at a specific weight. the more weight, the higher the chance in proportion to other loot
function SingleLootPlan.AddLoot(self: SingleLootPlan, name: string, weight: number)
	if self.Loot[name] then
		error(`Error adding loot: Loot "{name}"" already exists.`)
	end

	self.Loot[name] = weight
	self.LootCount += 1
	self.TotalWeight += weight
	self.Dirty = true

	return self
end

-- adds loot from a table
function SingleLootPlan.AddLootFromTable(self: SingleLootPlan, list: { [string]: number })
	for name, chance in list do
		self:AddLoot(name, chance)
	end
	return self
end

-- returns loot weight used for calculating chance
function SingleLootPlan.GetLootWeight(self: SingleLootPlan, name: string)
	local weight = self.Loot[name]
	if weight then
		return weight
	else
		error("Error getting weight: Loot with name '"..tostring(name).."' does not exist")
	end
end

-- returns loot chance as percentage, after adjusting for total weight and luck.
-- under best-of-N luck (see GetRandomLoot), the chance of landing within this item's rarity tier is
-- (1 - P_before)^N - (1 - P_including)^N, where P_before is the cumulative chance of all strictly
-- rarer items and P_including also includes the tier. items tied in weight split the tier evenly.
-- reduces to weight / total at luck 1.
function SingleLootPlan.GetLootChance(self: SingleLootPlan, name: string, luck: number?)
	local weight = self.Loot[name]
	if not weight then
		error("Error getting chance: Loot with name '"..tostring(name).."' does not exist")
	end

	if self.Dirty then
		self:_updateLootList()
	end

	local lootWeights = self.LootWeights
	local tierEnds = self.TierEnds

	-- binary search for this weight's tier; an exact hit is guaranteed since the weight is in the map
	local low = 1
	local high = self.TierCount
	while low < high do
		local mid = (low + high) // 2
		if lootWeights[tierEnds[mid]] < weight then
			low = mid + 1
		else
			high = mid
		end
	end

	local tierAggs = self.TierAggs
	local before = if low == 1 then 0 else tierAggs[low - 1]
	local tierWeight = tierAggs[low] - before

	local n = luck or 1
	local invTotal = 1 / self.TotalWeight
	local tierChance = (1 - before * invTotal) ^ n - (1 - (before + tierWeight) * invTotal) ^ n
	return tierChance * (weight / tierWeight) * 100
end

function SingleLootPlan.RemoveLoot(self: SingleLootPlan, name: string)
	local weight = self.Loot[name]
	if weight then
		self.TotalWeight -= weight
		self.LootCount -= 1
		self.Loot[name] = nil
		self.Dirty = true
	end
	return self
end

function SingleLootPlan.ChangeLootWeight(self: SingleLootPlan, name: string, weight: number)
	local oldWeight = self.Loot[name]
	if oldWeight then
		self.TotalWeight += weight - oldWeight
		self.Loot[name] = weight
		self.Dirty = true
	else
		error("Error changing weight: Loot with name '"..tostring(name).."' does not exist")
	end
	return self
end

-- a roll with luck N is distributed identically to the rarest item received across N rolls at luck 1.
-- since the loot arrays are sorted rarest-first, the chance that the best of N rolls lands within the i rarest
-- items is 1 - (1 - P_i)^N, where P_i is the cumulative chance of those items. inverting that CDF maps
-- a single uniform roll onto the best-of-N distribution: result = 1 - u^(1/N). fractional luck (0 < N < 1)
-- extends the same curve continuously, biasing towards common items instead.
-- the warped roll is only uniform across rarity tiers, not within them, so items tied in weight are
-- grouped into one tier and the winner is picked uniformly — matching best-of-N's symmetric tie-break.
function SingleLootPlan.GetRandomLoot(self: SingleLootPlan, luck: number?) : string
	if self.Dirty then
		self:_updateLootList()
	end

	local u = self.Randomizer:NextNumber()
	if luck and luck ~= 1 then
		u ^= 1 / luck
	end

	-- binary search for the first tier whose cumulative weight exceeds the target.
	-- comparing against target * TotalWeight avoids dividing each cumulative weight
	local target = (1 - u) * self.TotalWeight
	local tierAggs = self.TierAggs
	local low = 1
	local high = self.TierCount
	while low < high do
		local mid = (low + high) // 2
		if target < tierAggs[mid] then
			high = mid
		else
			low = mid + 1
		end
	end

	local tierEnds = self.TierEnds
	local tierStart = if low == 1 then 1 else tierEnds[low - 1] + 1
	local tierEnd = tierEnds[low]
	if tierStart == tierEnd then
		return self.LootNames[tierStart]
	end
	return self.LootNames[self.Randomizer:NextInteger(tierStart, tierEnd)]
end

function SingleLootPlan._updateLootList(self: SingleLootPlan)
	local loot = self.Loot
	local lootNames = {}
	local lootWeights = {}
	local tierEnds = {}
	local tierAggs = {}

	for name in loot do
		table.insert(lootNames, name)
	end

	table.sort(lootNames, function(a, b)
		return loot[a] < loot[b]
	end)

	for i, name in lootNames do
		lootWeights[i] = loot[name]
	end

	local count = #lootNames
	local tierCount = 0
	local aggregate = 0

	for i = 1, count do
		local weight = lootWeights[i]
		aggregate += weight
		if i == count or lootWeights[i + 1] ~= weight then
			tierCount += 1
			tierEnds[tierCount] = i
			tierAggs[tierCount] = aggregate
		end
	end

	self.LootNames = lootNames
	self.LootWeights = lootWeights
	self.TierEnds = tierEnds
	self.TierAggs = tierAggs
	self.TierCount = tierCount
	-- refresh from the exact sum so float drift from incremental updates can't accumulate
	self.TotalWeight = aggregate
	self.Dirty = false

	return self
end

--> MultiLootPlan <--

function MultiLootPlan.new(seed: number?): MultiLootPlan
	return setmetatable({
		Loot = {};
		Randomizer = Random.new(seed);
	}, MultiLootPlan)
end

function MultiLootPlan.AddLoot(self: MultiLootPlan, name: string, chance: number): MultiLootPlan
	self.Loot[name] = chance
	return self
end

function MultiLootPlan.AddLootFromTable(self: MultiLootPlan, list: { [string] : number }): MultiLootPlan
	for name, chance in list do
		self:AddLoot(name, chance)
	end
	return self
end

function MultiLootPlan.GetLootChance(self: MultiLootPlan, name: string, luck: number?): number
	local chance = self.Loot[name]
	if chance then
		return math.clamp(chance * (luck or 1), 0, 100)
	else
		error("Error getting chance: Loot with name '"..tostring(name).."' does not exist")
	end
end

function MultiLootPlan.RemoveLoot(self: MultiLootPlan, name: string): MultiLootPlan
	self.Loot[name] = nil
	return self
end

function MultiLootPlan.ChangeLootChance(self: MultiLootPlan, name: string, newChance: number): MultiLootPlan
	if self.Loot[name] then
		self.Loot[name] = newChance
	else
		error("Error changing chance: Loot with name '"..tostring(name).."' does not exist")
	end
	return self
end

function MultiLootPlan.GetRandomLoot(self: MultiLootPlan, luck: number?, iterations: number?)
	local lootTable = {} :: { [string]: number }

	for i = 1, iterations or 1 do
		for name, chance in self.Loot do
			local result = self.Randomizer:NextNumber()
			if result < (chance / 100) * (luck or 1) then
				lootTable[name] = (lootTable[name] or 0) + 1
			end
		end
	end

	return lootTable
end

return {
	newSingle = SingleLootPlan.new;
	newMulti = MultiLootPlan.new;
}
