--@title: PlayerData (client)
--[[@description: Typed per-domain read + change facade over DataController. Getters are nil-safe
	before data arrives (return sensible defaults); the on*Changed helpers defer their subscription
	until data is ready and hand the listener the freshly-read value — so callers drop the
	OnReady/pcall boilerplate. Change signals fire on the server's whole-table Set, matching
	DataController's OnChange contract (nested mutations the server never does won't fire). ]]

local DataController = require(script.Parent)

local PlayerData = {}

function PlayerData.isReady(): boolean
	return DataController:IsReady()
end

function PlayerData.onReady(fn: () -> ())
	DataController:OnReady(fn)
end

local function get(key: string, default: any): any
	local v = DataController:Get(key)
	if v == nil then
		return default
	end
	return v
end

function PlayerData.coins(): number
	return tonumber(get("Coins", 0)) or 0
end
function PlayerData.level(): number
	return tonumber(get("Level", 1)) or 1
end
function PlayerData.xp(): number
	return tonumber(get("XP", 0)) or 0
end
function PlayerData.wins(): number
	return tonumber(get("Wins", 0)) or 0
end
function PlayerData.streak()
	local s = get("Streak", nil)
	return if type(s) == "table" then s else { Count = 0, LastDay = "" }
end
function PlayerData.quests()
	local q = get("Quests", nil)
	return if type(q) == "table" then q else { Day = "", Progress = {}, Claimed = {} }
end
function PlayerData.inventory(): { [string]: number }
	local i = get("Inventory", nil)
	return if type(i) == "table" then i else {}
end
function PlayerData.itemCount(itemId: string): number
	return tonumber(PlayerData.inventory()[itemId]) or 0
end
function PlayerData.ownedKarts(): { string }
	local o = get("OwnedKarts", nil)
	return if type(o) == "table" then o else {}
end
function PlayerData.equippedKart(): string
	return get("EquippedKart", "")
end
function PlayerData.ownsKart(kartId: string): boolean
	for _, k in PlayerData.ownedKarts() do
		if k == kartId then
			return true
		end
	end
	return false
end
function PlayerData.equippedAbilities(): { string }
	local l = get("EquippedAbilities", nil)
	return if type(l) == "table" then l else {}
end
function PlayerData.equippedAbility(): string
	return get("EquippedAbility", "")
end
function PlayerData.ownedAbilities(): { string }
	local o = get("OwnedAbilities", nil)
	return if type(o) == "table" then o else {}
end

-- Defer the subscription until ready, fire once with the current value, then on each change.
local function onKey(key: string, read: () -> any, fn: (value: any) -> ())
	DataController:OnReady(function()
		fn(read())
		DataController:OnChange(key, function()
			fn(read())
		end)
	end)
end

function PlayerData.onCoinsChanged(fn: (coins: number) -> ())
	onKey("Coins", PlayerData.coins, fn)
end
function PlayerData.onQuestsChanged(fn: (quests: any) -> ())
	onKey("Quests", PlayerData.quests, fn)
end
function PlayerData.onInventoryChanged(fn: (inv: { [string]: number }) -> ())
	onKey("Inventory", PlayerData.inventory, fn)
end
function PlayerData.onEquippedKartChanged(fn: (kartId: string) -> ())
	onKey("EquippedKart", PlayerData.equippedKart, fn)
end
function PlayerData.onOwnedKartsChanged(fn: (karts: { string }) -> ())
	onKey("OwnedKarts", PlayerData.ownedKarts, fn)
end

function PlayerData.socialRewardClaimed(): boolean
	return get("GroupRewardClaimed", false) == true
end
function PlayerData.onSocialRewardChanged(fn: (claimed: boolean) -> ())
	onKey("GroupRewardClaimed", PlayerData.socialRewardClaimed, fn)
end

-- Loadout spans two replicated keys (the slots + the slot-1 mirror); one signal covers both.
function PlayerData.onLoadoutChanged(fn: (abilities: { string }, primary: string) -> ())
	DataController:OnReady(function()
		local function emit()
			fn(PlayerData.equippedAbilities(), PlayerData.equippedAbility())
		end
		emit()
		DataController:OnChange("EquippedAbilities", emit)
		DataController:OnChange("EquippedAbility", emit)
	end)
end

return PlayerData
