--!strict
--@title: SkillBand
--[[@description:
	Who is close enough to race whom. One rating per queued group -- the ranked ladder's TIER, or the
	account level outside it -- and a band around it that widens with the wait, so a thin queue trades
	an even match for a match at all instead of stalling.

	Shared by the local queue (MatchmakingService) and the cross-server one (GlobalQueue), which is why
	the rating travels ON the queue entry: a remote server sees userIds it has no profile for.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local MatchmakingConfig = require(ReplicatedStorage.Config.MatchmakingConfig)
local RankConfig = require(ReplicatedStorage.Config.RankConfig)
local Import = require(script:FindFirstAncestor("Services").Import)

local SkillBand = {}

-- Anything the band can be asked about: a local queue Group or a GlobalQueue Entry, both of which
-- already carry these two. A nil rating is unrated and races anybody -- a profile that would not read,
-- a member who left, or the band switched off.
export type Rated = { rating: number?, since: number }

local function ratingOf(player: Player, ranked: boolean): number
	local DataService = Import("DataService")
	if ranked then
		local _, tier = RankConfig.tierAt(tonumber(DataService:Get(player, { "Ranked", "Trophies" })) or 0)
		return tier
	end
	local level = tonumber(DataService:Get(player, "Level")) or 1
	return 1 + math.floor((level - 1) / math.max(MatchmakingConfig.Skill.LevelsPerStep, 1))
end

-- A group is rated by its BEST member, so a party cannot walk a smurf into a lower bracket.
--
-- Answers whatever MatchmakingConfig.Skill.Enabled says: the rating is a fact about the group and the
-- band is a policy over it, and the ranked queue's bot-fill wait reads the rating (RankConfig.BotFill)
-- whether or not anyone is banding on it. Switching the band off is `compatible`'s job.
function SkillBand.ratingFor(members: { number }, modeId: string): number?
	local ranked = RankConfig.isRanked(modeId)
	local best: number? = nil
	for _, uid in members do
		local player = Players:GetPlayerByUserId(uid)
		if player then
			local rating = ratingOf(player, ranked)
			best = if best then math.max(best, rating) else rating
		end
	end
	return best
end

-- How many rating steps apart two groups may be after `age` seconds of waiting. nil = no limit left.
--
-- `openAfter` is the caller's own giving-up point rather than the config's, because the band has to
-- open BEFORE that queue fills with bots or it never opens at all: whichever deadline lands first
-- takes the players, and an off-band human is a better race than an AI grid.
function SkillBand.widthAt(age: number, openAfter: number): number?
	local skill = MatchmakingConfig.Skill
	if not skill.Enabled or age >= openAfter then
		return nil
	end
	return skill.StartWidth + math.floor(math.max(age, 0) / math.max(skill.WidenEvery, 1))
end

-- May these two sit in the same match, `now` being server time? The wait counted is the LONGER of the
-- two: the give a group earns by waiting is not taken back by whoever queues next to it.
function SkillBand.compatible(a: Rated, b: Rated, now: number, openAfter: number): boolean
	if not MatchmakingConfig.Skill.Enabled or a.rating == nil or b.rating == nil then
		return true
	end
	local width = SkillBand.widthAt(now - math.min(a.since, b.since), openAfter)
	return width == nil or math.abs(a.rating - b.rating) <= width
end

-- When the band should open for a queue whose bot fill lands in `fillAfter` seconds, or nil seconds
-- for a queue that waits for humans forever. The band opens a beat BEFORE the fill (Skill.OpenLead):
-- opening ON it means the bots and the widened band land in the same tick and the off-band human the
-- widening exists to find never gets picked.
function SkillBand.openFor(fillAfter: number?): number
	local skill = MatchmakingConfig.Skill
	if fillAfter == nil or fillAfter < 0 then
		return skill.OpenAfter
	end
	return math.min(skill.OpenAfter, math.max(fillAfter - skill.OpenLead, 1))
end

return SkillBand
