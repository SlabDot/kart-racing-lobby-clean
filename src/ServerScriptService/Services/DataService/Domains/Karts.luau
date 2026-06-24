--@title: PlayerData.Karts
--@description: Owned/equipped kart accessors over DataService. Equip validates ownership.

local DataService = require(script.Parent.Parent)

local Karts = {}

function Karts.GetOwned(player: Player): { string }
	local owned = DataService:Get(player, "OwnedKarts")
	return if type(owned) == "table" then owned else {}
end

function Karts.Owns(player: Player, kartId: string): boolean
	for _, id in Karts.GetOwned(player) do
		if id == kartId then
			return true
		end
	end
	return false
end

function Karts.Grant(player: Player, kartId: string): boolean
	if Karts.Owns(player, kartId) then
		return false
	end
	DataService:Update(player, "OwnedKarts", function(list)
		list = if type(list) == "table" then table.clone(list) else {}
		table.insert(list, kartId)
		return list
	end)
	return true
end

function Karts.GetEquipped(player: Player): string
	return DataService:Get(player, "EquippedKart") or ""
end

function Karts.Equip(player: Player, kartId: string): boolean
	if not Karts.Owns(player, kartId) then
		return false
	end
	DataService:Set(player, "EquippedKart", kartId)
	return true
end

return Karts
