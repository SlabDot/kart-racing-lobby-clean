--[[
	Shop odds + XP table, modeled on TFT.

	OddsByLevel[level] = { cost1%, cost2%, cost3%, cost4%, cost5% }
	XpToNext[level]    = XP needed to reach (level + 1)
	PoolSize[cost]     = total copies of each champion of that cost in the lobby pool
--]]

local ShopConfig = {}

ShopConfig.MaxLevel = 11

ShopConfig.OddsByLevel = {
	[1]  = { 100,   0,   0,   0,  0 },
	[2]  = { 100,   0,   0,   0,  0 },
	[3]  = {  75,  25,   0,   0,  0 },
	[4]  = {  55,  30,  15,   0,  0 },
	[5]  = {  45,  33,  20,   2,  0 },
	[6]  = {  30,  40,  25,   5,  0 },
	[7]  = {  19,  30,  35,  15,  1 },
	[8]  = {  18,  25,  32,  22,  3 },
	[9]  = {  10,  20,  25,  35, 10 },
	[10] = {   5,  10,  20,  40, 25 },
	[11] = {   1,   2,  12,  50, 35 },
}

ShopConfig.XpToNext = {
	[1] = 2, [2] = 2, [3] = 6, [4] = 10, [5] = 20,
	[6] = 36, [7] = 56, [8] = 80, [9] = 100, [10] = 100,
}

ShopConfig.PoolSize = { 30, 25, 18, 10, 9 }

return ShopConfig
