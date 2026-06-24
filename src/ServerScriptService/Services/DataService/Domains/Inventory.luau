--@title: PlayerData.Inventory
--[[@description: Read accessors for the item inventory over DataService. Writes stay in
	InventoryService (the owner, which also clamps maxStack + rolls crates) — this is the
	read side so other systems don't re-walk the raw table. ]]

local DataService = require(script.Parent.Parent)

local Inventory = {}

function Inventory.GetAll(player: Player): { [string]: number }
	local inv = DataService:Get(player, "Inventory")
	return if type(inv) == "table" then inv else {}
end

function Inventory.GetCount(player: Player, itemId: string): number
	return tonumber(Inventory.GetAll(player)[itemId]) or 0
end

return Inventory
