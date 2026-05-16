--[[
	Hex grid math. Pointy-top hexes, odd-row offset coordinates.

	    .---.
	   /     \
	  (       )    width  (flat-to-flat) = sqrt(3) * size
	   \     /     height (point-to-point) = 2 * size
	    `---'

	  Row 0:  ( )( )( )( )( )( )( )
	  Row 1:    ( )( )( )( )( )( )( )   <- shifted +0.5 hex
	  Row 2:  ( )( )( )( )( )( )( )
	  Row 3:    ( )( )( )( )( )( )( )

	The grid is centered at (0, 0) in local board space (board CFrame origin).
	GridToLocal returns a Vector3 with Y = 0; callers add SurfaceY.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Config = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Configs"):WaitForChild("Config"))

local Hex = {}

local SQRT3 = math.sqrt(3)

local function dims()
	local s = Config.Board.HexSize
	return s, SQRT3 * s, 2 * s     -- size, width, height
end

function Hex.TileWidth()
	local _, w = dims()
	return w
end

function Hex.TileHeight()
	local _, _, h = dims()
	return h
end

function Hex.GridToLocal(col, row)
	local _, w, h = dims()
	local rowOffset = (row % 2) * (w / 2)
	local x = col * w + rowOffset
	local z = row * (0.75 * h)
	local cols, rows = Config.Board.Cols, Config.Board.Rows
	local extentX = (cols - 1) * w + (w / 2)
	local extentZ = (rows - 1) * (0.75 * h)
	return Vector3.new(x - extentX / 2, 0, z - extentZ / 2)
end

function Hex.InBounds(col, row)
	return col >= 0 and col < Config.Board.Cols
		and row >= 0 and row < Config.Board.Rows
end

-- Player-placeable rows are the back half of the grid (closer to camera).
-- Rows below PlayerRowStart belong to the enemy zone — only CombatService
-- spawns there.
function Hex.IsPlayerRow(row)
	return row >= Config.Board.PlayerRowStart and row < Config.Board.Rows
end

function Hex.IsEnemyRow(row)
	return row >= 0 and row < Config.Board.PlayerRowStart
end

-- Reflect a row across the board midline: row 0 <-> row Rows-1, etc. Used
-- to mirror an opponent's placement into your enemy zone for the ghost army.
function Hex.MirrorRow(row)
	return Config.Board.Rows - 1 - row
end

function Hex.LocalToGrid(localPos)
	local cols, rows = Config.Board.Cols, Config.Board.Rows
	local best, bestDist
	for r = 0, rows - 1 do
		for c = 0, cols - 1 do
			local p = Hex.GridToLocal(c, r)
			local d = (Vector3.new(p.X, 0, p.Z) - Vector3.new(localPos.X, 0, localPos.Z)).Magnitude
			if not bestDist or d < bestDist then
				bestDist = d
				best = { c, r }
			end
		end
	end
	local size = Config.Board.HexSize
	if bestDist and bestDist <= size then
		return best[1], best[2]
	end
	return nil
end

function Hex.Key(col, row)
	return col .. "," .. row
end

function Hex.FromKey(key)
	local c, r = string.match(key, "^(%-?%d+),(%-?%d+)$")
	return tonumber(c), tonumber(r)
end

return Hex
