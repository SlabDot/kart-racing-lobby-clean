local module = {}

--------------------------------------------------------------------------------------------------------------
-- Services
local CollectionService = game:GetService("CollectionService")
local RunService = game:GetService("RunService")

-- Constants
local GAME_TABLE_TAG = "GameTable"
local GOLD_TABLE_TAG = "GoldTable"

-- Variables
local GameTableEntries = {}
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
-- Track Tables

local function TrackTable(gameTableModel)
	local GameTableEntry = {}
	GameTableEntry.Model = gameTableModel
	GameTableEntry.Seat1 = gameTableModel.Seat1
	GameTableEntry.Seat2 = gameTableModel.Seat2
	
	table.insert(GameTableEntries, GameTableEntry)
end

local function TrackTables()
	for _, currentGameTableModel in ipairs(CollectionService:GetTagged(GAME_TABLE_TAG)) do
		if not currentGameTableModel:IsA("Model") then continue end                              -- Not a Model
		if CollectionService:HasTag(currentGameTableModel, GOLD_TABLE_TAG) then continue end     -- Has Gold Table Tag
		
		TrackTable(currentGameTableModel)
	end
	
	table.sort(GameTableEntries, function(a, b)
		return a.Model.Name < b.Model.Name
	end)
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module:FindSeat()
	
	local emptyTableSeat = nil
	
	for _, GameTableEntry in ipairs(GameTableEntries) do
		local numPlayers = 0
		if GameTableEntry.Seat1.Occupant then numPlayers +=1 end
		if GameTableEntry.Seat2.Occupant then numPlayers +=1 end
		
		-- Skip full tables
		if numPlayers == 2 then continue end
		
		-- If 1 player at the Table, return the empty seat
		if numPlayers == 1 then
			if GameTableEntry.Seat1.Occupant then return GameTableEntry.Seat2
			elseif GameTableEntry.Seat2.Occupant then return GameTableEntry.Seat1 end
		end
		
		-- If no player, record this table as a back up
		if numPlayers == 0 and emptyTableSeat == nil then
			emptyTableSeat = GameTableEntry.Seat1
		end
	end
	
	return emptyTableSeat
end
--------------------------------------------------------------------------------------------------------------



--------------------------------------------------------------------------------------------------------------
function module:Initialize()
	TrackTables()
end
--------------------------------------------------------------------------------------------------------------

return module
