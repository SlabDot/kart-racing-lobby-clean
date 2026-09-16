--@title: BotSkill
--[[@description:
	One number per player — how well they race, 0..1 — and the only thing that reads it is the tier
	roll that builds their next grid (BotConfig.rollTier). Finish first in a field of four and the
	rating climbs; trail it and the rating falls, and the karts that turn up next time move with it.

	WHY THIS RATHER THAN THE GOVERNOR. BotGovernor can only bend a bot that is already on the track,
	and bending it is a thing the player can see: a car that eases off mid-corner is the tell. Picking
	the FIELD instead happens before the lights, costs nothing to watch, and leaves every bot driving
	its own tier honestly for the whole race. The band still exists as a floor under a runaway result;
	it no longer has to carry the difficulty.

	It is an estimate of a player, not a ranking of them: never shown, never compared, and moved a
	quarter of the way toward each result so one bad start is not a demotion.

	Pure helper: no Init/Start.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local BotConfig = require(ReplicatedStorage.Config.BotConfig)
local RankConfig = require(ReplicatedStorage.Config.RankConfig)
local TutorialConfig = require(ReplicatedStorage.Config.TutorialConfig)
local Import = require(script:FindFirstAncestor("Services").Import)

local BotSkill = {}

local KEY = "BotSkill"

local function clamp(n: number): number
	return math.clamp(n, BotConfig.Skill.Min, BotConfig.Skill.Max)
end

function BotSkill.of(player: Player): number
	local ok, value = pcall(function()
		return Import("DataService"):Get(player, KEY)
	end)
	if not ok or type(value) ~= "number" then
		return BotConfig.Skill.Default
	end
	return clamp(value)
end

local function streakOf(player: Player): number
	local ok, streak = pcall(function()
		return Import("DataService"):Get(player, "WinStreak")
	end)
	return if ok and type(streak) == "number" then streak else 0
end

-- A run of wins, read as difficulty rather than as history. The rating is a running average and cannot
-- move faster than one race at a time, so a player five deep into a streak spends several more races
-- beating a field they have already proved is beatable. This lifts the NEXT grid immediately, is
-- capped, and is never stored: break the streak and it is gone the same race.
local function streakBump(player: Player): number
	local skill = BotConfig.Skill
	local n = streakOf(player)
	if n < skill.StreakBumpFrom then
		return 0
	end
	return math.min(skill.StreakBumpMax, (n - skill.StreakBumpFrom + 1) * skill.StreakBump)
end

-- What one player's grid should be built around. RANKED reads the ladder instead of this rating: the
-- trophies already say how well they race, and a Bronze player whose casual rating has quietly climbed
-- would otherwise meet a Grandmaster's field for Bronze trophies. The streak bump is casual-only for
-- the same reason -- a ranked streak has already been paid in trophies, and paying it twice would have
-- the ladder and the grid disagreeing about who this player is.
local function ratingOf(player: Player, ranked: boolean): number
	if not ranked then
		return clamp(BotSkill.of(player) + streakBump(player))
	end
	local ok, trophies = pcall(function()
		return Import("DataService"):Get(player, { "Ranked", "Trophies" })
	end)
	return clamp(RankConfig.botSkillFor(if ok and type(trophies) == "number" then trophies else 0))
end

-- The rating a grid should be built for. Averaged rather than taken off the best of them: in a 2v2
-- the field has to be raceable for both sides, and pinning it to the strongest player buries the
-- other one. nil when there is no human to build for (a bot-only sim), which rolls tiers flat.
function BotSkill.forField(players: { Player }, modeId: string?): number?
	local ranked = RankConfig.isRanked(modeId)
	local total, n = 0, 0
	for _, p in players do
		total += ratingOf(p, ranked)
		n += 1
	end
	if n == 0 then
		return nil
	end
	-- The drift is the LAST thing that happens, once, on the averaged rating: rolled inside ratingOf it
	-- would be averaged away again by any field with more than one human in it.
	if ranked then
		return clamp(RankConfig.driftSkill(total / n))
	end
	-- ...and so is the spike, for the same reason: it is one question asked of one grid ("is this the
	-- hard one?"), not something each human in the lobby rolls separately.
	local skill = BotConfig.Skill
	local spike = if math.random() < skill.SpikeChance
		then skill.SpikeBoost.Min + math.random() * (skill.SpikeBoost.Max - skill.SpikeBoost.Min)
		else 0
	return clamp(total / n + spike)
end

function BotSkill.strongKitUnlocked(players: { Player }): boolean
	local tier = RankConfig.tierById(BotConfig.StrongKit.UnlockRank)
	if not tier then
		return true
	end
	for _, p in players do
		local ok, trophies = pcall(function()
			return Import("DataService"):Get(p, { "Ranked", "Trophies" })
		end)
		if not (ok and type(trophies) == "number" and trophies >= tier.min) then
			return false
		end
	end
	return true
end

-- How fast this race moves the rating. A run of wins climbs faster than the same wins spread out:
-- three in a row means the grid has been beatable three times running, and waiting six races to react
-- to that is six races of the player already knowing the answer. Only ever accelerates a RESULT ABOVE
-- the current rating -- a streak must never make a loss cost more.
--
-- Read before Match writes this race's own WinStreak, so it is the streak the player arrived on.
local function learnFor(player: Player, result: number): number
	local skill = BotConfig.Skill
	local current = BotSkill.of(player)
	if result <= current then
		return skill.Learn
	end
	local n = streakOf(player)
	if n < skill.StreakFrom then
		return skill.Learn
	end
	return math.min(skill.LearnMax, skill.Learn + (n - skill.StreakFrom + 1) * skill.StreakLearn)
end

-- Blend one race in. `place` is the finishing position (1 = won), `fieldSize` everyone who was in it,
-- bots included — beating three AI karts is the signal, and it is the only signal a solo player
-- generates. A field of one says nothing, and neither does the tutorial: it is a race the player is
-- meant to win, so cashing it would rate every first-timer as good.
function BotSkill.record(player: Player, place: number?, fieldSize: number, modeId: string?)
	if modeId == TutorialConfig.ModeId or fieldSize < 2 then
		return
	end
	local pos = tonumber(place)
	if not pos or pos < 1 then
		return
	end
	local result = math.clamp((fieldSize - pos) / (fieldSize - 1), 0, 1)
	local current = BotSkill.of(player)
	local next_ = clamp(current + (result - current) * learnFor(player, result))
	Import("DataService"):Set(player, KEY, next_)
end

return BotSkill
