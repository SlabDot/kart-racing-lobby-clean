--[[
	ProfileCurrency — clean award / spend API for the persistent purses.

	Two currencies:
	  • coins — soft, earned in matches.
	  • gems  — hard, future Robux purchases (no source yet).

	All mutations go through Award* / Spend* so we have ONE place to add
	logging, telemetry, achievement hooks, anti-cheat caps, etc.

	Public:
	  AwardCoins(player, amount, why)  — adds; clamps to >= 0
	  AwardGems(player,  amount, why)  — adds; clamps to >= 0
	  SpendCoins(player, amount)       — returns true on success, false if broke
	  SpendGems(player,  amount)       — returns true on success, false if broke
	  GetCoins(player)                 — read-only
	  GetGems(player)                  — read-only
--]]

local ServerScriptService = game:GetService("ServerScriptService")
local PlayerProfile = require(ServerScriptService:WaitForChild("Player"):WaitForChild("Profile"):WaitForChild("PlayerProfile"))

local ProfileCurrency = {}

local function awardField(player, field, amount, why)
	amount = math.max(0, math.floor(amount or 0))
	if amount == 0 then return 0 end
	PlayerProfile.Update(player, function(profile)
		profile[field] = (profile[field] or 0) + amount
	end)
	print(("[Profile] %s +%d %s (%s)"):format(player.Name, amount, field, why or "?"))
	return amount
end

local function spendField(player, field, amount)
	amount = math.max(0, math.floor(amount or 0))
	if amount == 0 then return true end
	local profile = PlayerProfile.Get(player)
	if not profile or (profile[field] or 0) < amount then return false end
	PlayerProfile.Update(player, function(p) p[field] = p[field] - amount end)
	return true
end

function ProfileCurrency.AwardCoins(player, amount, why) return awardField(player, "coins", amount, why) end
function ProfileCurrency.AwardGems(player,  amount, why) return awardField(player, "gems",  amount, why) end
function ProfileCurrency.SpendCoins(player, amount) return spendField(player, "coins", amount) end
function ProfileCurrency.SpendGems(player,  amount) return spendField(player, "gems",  amount) end

function ProfileCurrency.GetCoins(player)
	local p = PlayerProfile.Get(player); return p and p.coins or 0
end
function ProfileCurrency.GetGems(player)
	local p = PlayerProfile.Get(player); return p and p.gems or 0
end

return ProfileCurrency
