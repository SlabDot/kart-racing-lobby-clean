--@title: PlayerData.Coins
--[[@description: The wallet. Coins (branded "Volts") accessors over DataService — read, grant, and
	an atomic spend guard so callers stop repeating read-then-Increment. DataService owns the field. ]]

local DataService = require(script.Parent.Parent)

local Coins = {}

function Coins.Get(player: Player): number
	return tonumber(DataService:Get(player, "Coins")) or 0
end

function Coins.CanAfford(player: Player, cost: number): boolean
	return Coins.Get(player) >= cost
end

function Coins.Grant(player: Player, amount: number)
	DataService:Increment(player, "Coins", amount)
end

-- Returns false (no spend) if the profile isn't loaded or the player can't afford it.
function Coins.TrySpend(player: Player, cost: number): boolean
	if not DataService:GetProfile(player) then
		return false
	end
	if Coins.Get(player) < cost then
		return false
	end
	DataService:Increment(player, "Coins", -cost)
	return true
end

return Coins
