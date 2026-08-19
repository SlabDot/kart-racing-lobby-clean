--@title: badge_config
--[[@description: Roblox badge ids and the profile thresholds that earn them. BadgeService is the only
	reader; a badge is created on the experience's Create page and its id pasted here. ]]

local BadgeConfig = {}

-- Awarding really does hand out the badge from a Studio playtest, and a badge cannot be taken back —
-- so a dev resetting their data mid-test would keep every badge they re-earned. Flip to test the flow.
BadgeConfig.AwardInStudio = false

BadgeConfig.Tutorial = 3476611533761147 -- Finish Tutorial
BadgeConfig.Friendship = 3796177092602008 -- raced with someone from your party
BadgeConfig.Traveler = 588288287934457 -- played every map in MapConfig
BadgeConfig.Streak = 2629390877580799 -- The Streak
BadgeConfig.Distance = 2633333948157040 -- Far Away

-- Lifetime win totals, ascending. A payout that crosses several steps at once awards each of them.
BadgeConfig.WinLadder = {
	{ wins = 1, id = 629179368700723 }, -- First Win
	{ wins = 10, id = 2465506753135925 }, -- Rising Star
	{ wins = 25, id = 4009776251031033 }, -- Champion
	{ wins = 50, id = 4058750301213738 }, -- Unstoppable
}

-- The letter badges every player is handed on join. Awarded in THIS order, one web call at a time:
-- the badge list reads newest first, so R,E,V,O lands as "OVER" with the O on the end.
BadgeConfig.Letters = {
	3792250696945480, -- R
	2283942391766855, -- E
	3760693152833122, -- V
	4182725591442261, -- O
}

BadgeConfig.StreakGoal = 10

-- KartStats distance is in studs and the garage sheet reads 1 stud as 1 metre (ItemStatsConfig), so
-- this is 50 km.
BadgeConfig.DistanceGoal = 50000

return table.freeze(BadgeConfig)
