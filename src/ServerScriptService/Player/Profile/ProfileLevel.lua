--[[
	ProfileLevel — account-level XP curve + AwardXP.

	The match's per-unit "level" is separate from the persistent ACCOUNT
	level lives here. Account level is purely cosmetic / progression — it
	doesn't affect match power.

	XP curve: `xpToNext(level) = floor(BASE_XP * level ^ CURVE_EXP)`.
	  • level  1 →   100 xp
	  • level  5 →   ~660 xp
	  • level 10 → ~2,500 xp
	  • level 25 → ~13k xp
	Easy to swap for a hand-tuned table if you want specific thresholds.

	Public:
	  XpToNext(level)              — cost of the NEXT level-up
	  XpForTotalLevel(level)       — cumulative xp to reach this level from 0
	  AwardXP(player, amount, why) — adds xp, loops level-ups, fires Changed
	                                 via PlayerProfile.Update.
--]]

local ServerScriptService = game:GetService("ServerScriptService")
local PlayerProfile = require(ServerScriptService:WaitForChild("Player"):WaitForChild("Profile"):WaitForChild("PlayerProfile"))

local ProfileLevel = {}

local BASE_XP   = 100
local CURVE_EXP = 1.4
local MAX_LEVEL = 100      -- safety cap; xp above MAX_LEVEL just stockpiles

function ProfileLevel.XpToNext(level)
	if level >= MAX_LEVEL then return math.huge end
	return math.floor(BASE_XP * (level ^ CURVE_EXP))
end

function ProfileLevel.XpForTotalLevel(level)
	local total = 0
	for L = 1, level - 1 do
		total = total + ProfileLevel.XpToNext(L)
	end
	return total
end

-- Add XP to a player's profile and roll any unlocked level-ups. Returns
-- (levelsGained, newLevel). `why` is a free-text reason for logging.
function ProfileLevel.AwardXP(player, amount, why)
	amount = math.max(0, math.floor(amount or 0))
	if amount == 0 then return 0, nil end

	local startLevel
	local gained = 0

	PlayerProfile.Update(player, function(profile)
		startLevel = profile.level or 1
		profile.xp      = (profile.xp or 0) + amount
		profile.totalXp = (profile.totalXp or 0) + amount

		while profile.level < MAX_LEVEL do
			local need = ProfileLevel.XpToNext(profile.level)
			if profile.xp < need then break end
			profile.xp    = profile.xp - need
			profile.level = profile.level + 1
			gained = gained + 1
		end
		if profile.level >= MAX_LEVEL then profile.xp = 0 end
	end)

	if gained > 0 then
		print(("[Profile] %s +%d XP (%s) → level %d (+%d)"):format(
			player.Name, amount, why or "?", startLevel + gained, gained))
	end
	return gained, (startLevel or 1) + gained
end

return ProfileLevel
