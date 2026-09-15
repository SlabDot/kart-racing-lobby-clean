--!strict
--@title: Round.KartProgress
--[[@description:
	Per-kart leveling. The kart a player raced with earns XP each match (+bonus on a win) and levels
	up on the shared Progression curve, dropping Volts per level gained (reward is Volts-only for now).
	Called from both payout paths (RoundService.scoreAndAward + Match.payout).
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = ReplicatedStorage:WaitForChild("Config")
local Progression = require(Config:WaitForChild("Progression"))
local Rewards = require(Config:WaitForChild("Rewards"))
local AnalyticsConfig = require(Config:WaitForChild("AnalyticsConfig"))
local Analytics = require(script:FindFirstAncestor("Services").Import)("Analytics")

local KartProgress = {}

export type Result = { xpGain: number, level: number, xp: number, levelsGained: number, volts: number }

-- Accrue a match's worth of XP onto `kartId` for `player`. `won` adds the win bonus. Persists the
-- kart's level/xp as WHOLE-TABLE Sets (so the client's OnChange on "KartLevels"/"KartXP" fires) and
-- pays out level-up Volts. Returns the outcome for the win screen, or nil if nothing was granted.
--
-- `budget` is what is left of the race's Volt ceiling (Rewards.MaxVoltsPerRace) once everything else
-- has been paid; the LEVEL still lands, only its drop is trimmed. Absent = no ceiling.
-- `bonus` is kart XP the race already earned (overtakes).
function KartProgress.accrue(DataService: any, player: Player, kartId: string, won: boolean, budget: number?, bonus: number?): Result?
	if type(kartId) ~= "string" or kartId == "" then
		return nil
	end
	local xpGain = (Rewards.KartXPPerMatch or 0) + (bonus or 0)
	if won then
		xpGain += Rewards.KartXPWin or 0
	end
	if xpGain <= 0 then
		return nil
	end

	local rawLevels = DataService:Get(player, "KartLevels")
	local rawXps = DataService:Get(player, "KartXP")
	local levels = if type(rawLevels) == "table" then table.clone(rawLevels) else {}
	local xps = if type(rawXps) == "table" then table.clone(rawXps) else {}

	local level = tonumber(levels[kartId]) or 1
	local xp = tonumber(xps[kartId]) or 0
	local newLevel, newXp, gained = Progression.grant(level, xp, xpGain)

	levels[kartId] = newLevel
	xps[kartId] = newXp
	DataService:Set(player, "KartLevels", levels)
	DataService:Set(player, "KartXP", xps)

	local volts = 0
	if gained > 0 then
		Analytics.levelUp(player, AnalyticsConfig.LevelScope.Kart, newLevel, kartId)
		for reached = newLevel - gained + 1, newLevel do
			volts += Rewards.kartLevelVolts(reached)
		end
		if budget then
			volts = math.max(math.min(volts, budget), 0)
		end
		if volts > 0 then
			DataService:Increment(player, "Coins", volts)
			Analytics.earnedVolts(player, volts, AnalyticsConfig.Transaction.KartLevelUp, kartId)
		end
	end

	return { xpGain = xpGain, level = newLevel, xp = newXp, levelsGained = gained, volts = volts }
end

return KartProgress
