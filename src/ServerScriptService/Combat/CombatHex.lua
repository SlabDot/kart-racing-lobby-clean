--[[
	CombatHex — hex math used by the combat sim. Cube-coord distance and
	neighbour resolution for offset-coord hexes.

	Extracted from CombatSim as part of the 969-line split. Pure module,
	no game-state dependencies.
--]]

local CombatHex = {}

local function offsetToCube(col, row)
	local x = col - math.floor((row - (row % 2)) / 2)
	local z = row
	return x, -x - z, z
end

function CombatHex.Distance(a, b)
	local ax, ay, az = offsetToCube(a.col, a.row)
	local bx, by, bz = offsetToCube(b.col, b.row)
	return math.max(math.abs(ax - bx), math.abs(ay - by), math.abs(az - bz))
end

function CombatHex.Neighbors(col, row)
	if row % 2 == 0 then
		return {
			{col - 1, row}, {col + 1, row},
			{col - 1, row - 1}, {col, row - 1},
			{col - 1, row + 1}, {col, row + 1},
		}
	else
		return {
			{col - 1, row}, {col + 1, row},
			{col, row - 1}, {col + 1, row - 1},
			{col, row + 1}, {col + 1, row + 1},
		}
	end
end

return CombatHex
