--[[
	AiOpponent — generates a "ghost" enemy team for PvP rounds when no real
	human opponent is available (solo play, or odd living count).

	The output shape matches CombatService.snapshotOpponentBoard so the same
	mirror-and-place pipeline handles AI teams without any special-casing.
	Each snapshot entry sits in *player-row* coordinates; CombatService
	mirrors them to the local player's enemy half.

	Stage profiles roughly mirror what a real player would have on board at
	each stage (unit count, star distribution, cost mix). Add new stages by
	extending PROFILES; stages past the table reuse the last profile.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Champions = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Champions"))
local Config    = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Configs"):WaitForChild("Config"))

local AiOpponent = {}

-- Per-stage profile: how many units, what star distribution, what cost mix.
-- `costs` is sampled in order (index i → unit i), so put the rare cards at
-- the end so they only appear on bigger teams.
local PROFILES = {
	[1] = { units = 3, stars = { 1, 1, 1 },                   costs = { 1, 1, 2 } },
	[2] = { units = 5, stars = { 1, 1, 1, 1, 2 },             costs = { 1, 1, 2, 2, 3 } },
	[3] = { units = 6, stars = { 1, 1, 2, 2, 2, 2 },          costs = { 1, 2, 2, 3, 3, 3 } },
	[4] = { units = 7, stars = { 1, 2, 2, 2, 2, 2, 3 },       costs = { 1, 2, 2, 3, 3, 4, 4 } },
	[5] = { units = 8, stars = { 2, 2, 2, 2, 2, 2, 3, 3 },    costs = { 2, 2, 3, 3, 4, 4, 4, 5 } },
	[6] = { units = 9, stars = { 2, 2, 2, 3, 3, 3, 3, 3, 3 }, costs = { 2, 3, 3, 4, 4, 4, 5, 5, 5 } },
}

local function profileFor(stage)
	return PROFILES[stage] or PROFILES[#PROFILES]
end

-- Center-out column ordering: returns `count` cols starting from the middle
-- of the board and alternating outward. e.g. cols=7,count=5 → 3,2,4,1,5.
local function centerOutCols(count, cols)
	local mid = math.floor(cols / 2)
	local out = { mid }
	for i = 1, cols do
		local left  = mid - i
		local right = mid + i
		if left  >= 0   then table.insert(out, left)  end
		if right <  cols then table.insert(out, right) end
		if #out >= count then break end
	end
	return out
end

-- Pick a random champion definition at the given cost, or fall back to a
-- lower cost if the bucket is empty.
local function pickChamp(cost)
	for c = cost, 1, -1 do
		local pool = Champions.ByCost[c]
		if pool and #pool > 0 then
			return pool[math.random(#pool)]
		end
	end
	return nil
end

-- Build a snapshot in player-row coords. Front row gets melee, back row
-- gets ranged — same heuristic a real player uses when placing.
function AiOpponent.SnapshotFor(stage, _round)
	local p = profileFor(stage)
	local picks = {}
	for i = 1, p.units do
		local cost = p.costs[i] or p.costs[#p.costs] or 1
		local def  = pickChamp(cost)
		if def then
			picks[#picks + 1] = { def = def, star = p.stars[i] or 1 }
		end
	end

	-- Split into front (melee, range 1) and back (ranged, range > 1).
	local front, back = {}, {}
	for _, pick in ipairs(picks) do
		if (pick.def.range or 1) <= 1 then
			table.insert(front, pick)
		else
			table.insert(back, pick)
		end
	end

	local snapshot = {}
	local cols     = Config.Board.Cols
	local rowFront = Config.Board.PlayerRowStart        -- closest to enemy line
	local rowBack  = Config.Board.PlayerRowStart + 1

	local frontCols = centerOutCols(#front, cols)
	for i, pick in ipairs(front) do
		snapshot[#snapshot + 1] = {
			id = pick.def.id, star = pick.star,
			col = frontCols[i], row = rowFront,
		}
	end

	local backCols = centerOutCols(#back, cols)
	for i, pick in ipairs(back) do
		snapshot[#snapshot + 1] = {
			id = pick.def.id, star = pick.star,
			col = backCols[i], row = rowBack,
		}
	end

	return snapshot
end

return AiOpponent
