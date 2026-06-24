--@title: PlayerData.Abilities
--@description: Owned abilities + the 3-slot loadout over DataService.

local DataService = require(script.Parent.Parent)

local Abilities = {}

function Abilities.GetOwned(player: Player): { string }
	local owned = DataService:Get(player, "OwnedAbilities")
	return if type(owned) == "table" then owned else {}
end

function Abilities.Owns(player: Player, abilityId: string): boolean
	for _, id in Abilities.GetOwned(player) do
		if id == abilityId then
			return true
		end
	end
	return false
end

function Abilities.Grant(player: Player, abilityId: string): boolean
	if Abilities.Owns(player, abilityId) then
		return false
	end
	DataService:Update(player, "OwnedAbilities", function(list)
		list = if type(list) == "table" then table.clone(list) else {}
		table.insert(list, abilityId)
		return list
	end)
	return true
end

function Abilities.GetLoadout(player: Player): { string }
	local loadout = DataService:Get(player, "EquippedAbilities")
	return if type(loadout) == "table" then loadout else {}
end

-- The one place the EquippedAbility single-slot mirror is kept in sync with slot 1.
function Abilities.SetLoadout(player: Player, loadout: { string })
	DataService:Set(player, "EquippedAbilities", loadout)
	DataService:Set(player, "EquippedAbility", loadout[1] or "")
end

return Abilities
