--[[
	ProfileRewards — centralizes "how does a match payout affect the profile?"

	One function for RoundManager to call when the match ends. Easy to
	tune the placement curve / XP rates in one place; easy to add new
	bonus sources (e.g. "damage-dealt bonus xp", "first-time-this-patron
	bonus coins") without touching the round loop.

	Public:
	  OnMatchEnd(player, info)
	    info = {
	      placement   = number (1..8),
	      damageDealt = number?,
	      patronId    = string?,
	      won         = boolean,
	    }

	Internally bumps:
	  • totalGames / totalWins / placements / bestPlacement
	  • patronHistory[patronId]
	  • totalDamage
	  • coins (placement-based + damage participation)
	  • xp (placement-based)
--]]

local ServerScriptService = game:GetService("ServerScriptService")
local PlayerProfile    = require(ServerScriptService:WaitForChild("Player"):WaitForChild("Profile"):WaitForChild("PlayerProfile"))
local ProfileCurrency  = require(ServerScriptService:WaitForChild("Player"):WaitForChild("Profile"):WaitForChild("ProfileCurrency"))
local ProfileLevel     = require(ServerScriptService:WaitForChild("Player"):WaitForChild("Profile"):WaitForChild("ProfileLevel"))

local ProfileRewards = {}

-- Tune these freely — they're the entire reward economy.
local PLACEMENT_COINS = { 200, 130, 90, 60, 40, 25, 15, 10 }
local PLACEMENT_XP    = { 500, 350, 250, 180, 120,  80, 50, 30 }
local DAMAGE_COINS_PER_1000 = 5     -- bonus coins per 1000 lifetime-damage this match
local DAMAGE_XP_PER_1000    = 20

function ProfileRewards.OnMatchEnd(player, info)
	if not player or not info then return end
	local placement = math.clamp(info.placement or 8, 1, 8)
	local damage    = math.max(0, info.damageDealt or 0)
	local patron    = info.patronId

	-- ── counters ─────────────────────────────────────────────────────
	PlayerProfile.Update(player, function(profile)
		profile.totalGames = (profile.totalGames or 0) + 1
		if placement == 1 then
			profile.totalWins = (profile.totalWins or 0) + 1
		end
		profile.placements[placement] = (profile.placements[placement] or 0) + 1
		if not profile.bestPlacement or placement < profile.bestPlacement then
			profile.bestPlacement = placement
		end
		profile.totalDamage = (profile.totalDamage or 0) + damage
		if patron then
			profile.patronHistory[patron] = (profile.patronHistory[patron] or 0) + 1
		end
	end)

	-- ── rewards ──────────────────────────────────────────────────────
	local placeCoins = PLACEMENT_COINS[placement] or 0
	local placeXp    = PLACEMENT_XP[placement] or 0
	local damageBonusCoins = math.floor((damage / 1000) * DAMAGE_COINS_PER_1000)
	local damageBonusXp    = math.floor((damage / 1000) * DAMAGE_XP_PER_1000)

	ProfileCurrency.AwardCoins(player, placeCoins + damageBonusCoins,
		string.format("match place=%d dmg=%d", placement, damage))
	ProfileLevel.AwardXP(player, placeXp + damageBonusXp,
		string.format("match place=%d dmg=%d", placement, damage))
end

return ProfileRewards
