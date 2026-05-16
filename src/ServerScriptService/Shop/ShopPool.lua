--[[
	Shared champion pool.

	On init: every champion has PoolSize[cost] copies in the pool. Buying a
	champion removes a copy; selling returns one. Drawing for a shop respects
	the player's level via odds, then picks uniformly from remaining copies of
	the chosen cost tier.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Champions = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Champions"))
local ShopConfig = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Configs"):WaitForChild("ShopConfig"))

local ShopPool = {}

local copies = {}   -- copies[championId] = remaining count

function ShopPool.Init()
	copies = {}
	for _, champ in ipairs(Champions.List) do
		copies[champ.id] = ShopConfig.PoolSize[champ.cost]
	end
end

local function pickTier(level)
	local odds = ShopConfig.OddsByLevel[math.clamp(level, 1, ShopConfig.MaxLevel)]
	local roll = math.random() * 100
	local acc = 0
	for tier, p in ipairs(odds) do
		acc = acc + p
		if roll < acc then return tier end
	end
	return 1
end

local function pickFromTier(tier)
	local pool = {}
	for _, champ in ipairs(Champions.ByCost[tier]) do
		local count = copies[champ.id] or 0
		if count > 0 then
			-- Weight by remaining copies — accurate to TFT's "draw a card from
			-- a stack of all remaining copies of cost N".
			for _ = 1, count do
				table.insert(pool, champ.id)
			end
		end
	end
	if #pool == 0 then return nil end
	return pool[math.random(1, #pool)]
end

function ShopPool.Draw(level)
	for _ = 1, ShopConfig.MaxLevel do
		local tier = pickTier(level)
		local id = pickFromTier(tier)
		if id then return id end
		-- If that tier was empty, retry — odds will reroll.
	end
	-- Final fallback: any champion with stock.
	for id, count in pairs(copies) do
		if count > 0 then return id end
	end
	return nil
end

function ShopPool.Take(championId)
	local n = copies[championId] or 0
	if n <= 0 then return false end
	copies[championId] = n - 1
	return true
end

function ShopPool.Return(championId, amount)
	copies[championId] = (copies[championId] or 0) + (amount or 1)
end

function ShopPool.Remaining(championId)
	return copies[championId] or 0
end

return ShopPool
