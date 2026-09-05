--!strict
--@title: RankService
--[[@description:
	The ranked ladder's only writer. `settle` moves a player's trophies for one finished ranked match,
	runs placement matches while they last, soft-resets a profile left over from an older season, and
	pays each tier's reward the first time it is reached. Numbers all live in Config/RankConfig.

	Inert until RankConfig.RankedModes names a mode: `settle` answers nil for anything else, so the
	call in Match.payout costs a table lookup while ranked is off.
]]

local BadgeService = game:GetService("BadgeService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Log = require(ReplicatedStorage.Scripts.Log)
local Network = require(ReplicatedStorage.Scripts.Network)
local RankConfig = require(ReplicatedStorage.Config.RankConfig)
local CatalogKinds = require(ReplicatedStorage.Config.CatalogKinds)
local ShopConfig = require(ReplicatedStorage.Config.ShopConfig)
local AnalyticsConfig = require(ReplicatedStorage.Config.AnalyticsConfig)
local Import = require(script:FindFirstAncestor("Services").Import)

local RankService = {}

export type Result = {
	before: number,
	after: number,
	delta: number,
	tier: RankConfig.Tier,
	promoted: boolean,
	demoted: boolean,
	placement: boolean, -- this match was one of the placement matches
	placementsLeft: number,
	rewarded: { string }, -- tier ids whose reward paid out on this settle
}

local function read(player: Player, key: string, fallback: number): number
	local DataService = Import("DataService")
	return tonumber(DataService:Get(player, { "Ranked", key })) or fallback
end

local function write(player: Player, key: string, value: any)
	Import("DataService"):Set(player, { "Ranked", key }, value)
end

-- Trophies as an Economy resource: gains are a Source, losses and the season reset are a Sink, and
-- the balance is what the player now holds. `at` is the tier, so every chart splits by band.
local function trophyFlow(player: Player, delta: number, transaction: string, at: string)
	if delta == 0 then
		return
	end
	local Analytics = Import("Analytics")
	Analytics.economy(player, if delta > 0 then AnalyticsConfig.Flow.Source else AnalyticsConfig.Flow.Sink,
		AnalyticsConfig.CURRENCY_RANK, delta, read(player, "Trophies", 0), transaction, at)
end

-- Carries a profile into the live season: last season's finish is parked, the trophies are dropped
-- `SoftResetTiers` down, and placements re-open. A brand-new profile lands here too (stored season 0),
-- where the soft reset is a no-op from 0 and all it does is stamp the season.
local function ensureSeason(player: Player)
	if read(player, "Season", 0) == RankConfig.Season then
		return
	end
	local finished = read(player, "Trophies", 0)
	write(player, "LastTrophies", finished)
	write(player, "Trophies", RankConfig.softResetTrophies(finished))
	-- The soft reset is the ladder's one big Sink. Without it a season rollover reads as every ranked
	-- player quietly losing trophies to nothing.
	trophyFlow(player, RankConfig.softResetTrophies(finished) - finished,
		AnalyticsConfig.Transaction.SeasonReset, `Season{RankConfig.Season}`)
	write(player, "Peak", 0)
	write(player, "Placements", 0)
	write(player, "Streak", 0)
	write(player, "Wins", 0)
	write(player, "Losses", 0)
	write(player, "Season", RankConfig.Season)
	Log.printf("[Rank] %s placed into season %d from %d trophies", player.Name, RankConfig.Season, finished)
end

-- Ids of `kind` this player could still be given: the rollable pool (CatalogKinds keeps the personal
-- and Gamepass exclusions, shared with the screen that advertises it), less the ladder's own bans and
-- what this player already owns.
local function drawable(player: Player, kind: string): { string }
	local Catalog = Import("Catalog")
	local out: { string } = {}
	for _, id in CatalogKinds.rollableIds(kind) do
		if not RankConfig.RollExcluded[id] and not Catalog.owns(player, kind, id) then
			table.insert(out, id)
		end
	end
	return out
end

-- What this tier actually hands THIS player. A `roll` tier promises a different thing to everyone, so
-- the grant is built here; owning the whole pool falls back to the tier's own `grant`, which is why a
-- rolled tier still carries one.
local function grantFor(player: Player, tier: RankConfig.Tier): ShopConfig.Grant?
	if not tier.roll then
		return tier.grant
	end
	local pool = drawable(player, tier.roll)
	if #pool == 0 then
		return tier.grant
	end
	local field = CatalogKinds.Kinds[tier.roll].grantField
	return { [field] = { pool[math.random(#pool)] } } :: any
end

-- The Roblox badge for a tier, off the caller's thread: AwardBadge is a web call and the payout loop
-- it runs inside is not waiting on it. Several tiers share one badge (Bronze I-III are all Bronze),
-- so the ownership check is what keeps this from re-awarding on every rung.
local function awardRankBadge(player: Player, tier: RankConfig.Tier)
	local badgeId = if tier.badge then RankConfig.RankBadges[tier.badge] else nil
	if not badgeId then
		return
	end
	task.spawn(function()
		local ok, err = pcall(function()
			if not BadgeService:UserHasBadgeAsync(player.UserId, badgeId) then
				BadgeService:AwardBadge(player.UserId, badgeId)
			end
		end)
		if not ok then
			Log.printf("[Rank] %s badge for %s failed: %s", tier.badge, player.Name, tostring(err))
		end
	end)
end

-- Every tier at or below `trophies` that has never paid. Walked from the bottom rather than paying
-- only the tier just entered: a placement run can cross four tiers in one settle, and a player who
-- jumped Bronze I to Silver II is still owed the three rewards underneath.
local function payTiers(player: Player, trophies: number): { string }
	local DataService = Import("DataService")
	local Grants = Import("Grants")
	local Notify = Import("Notify")
	local _, top = RankConfig.tierAt(trophies)
	local paid: { string } = {}
	for i = 1, top do
		local tier = RankConfig.Tiers[i]
		if DataService:Get(player, { "Ranked", "ClaimedTiers", tier.id }) == true then
			continue
		end
		-- Marked BEFORE the grant, which yields on the inventory write: a second settle landing inside
		-- that window would pass the check above and pay twice.
		DataService:Set(player, { "Ranked", "ClaimedTiers", tier.id }, true)
		table.insert(paid, tier.id)
		awardRankBadge(player, tier)
		local grant = grantFor(player, tier)
		if not grant then
			continue
		end
		local sku = "rank:" .. tier.id
		local report = Grants.apply(player, grant, sku, AnalyticsConfig.Transaction.RankReward)
		local rewards = Grants.rewardsOf(report)
		-- A prize that cannot land -- an item at its stack cap -- is paid back at its own value, since
		-- the tier is marked claimed either way and would otherwise pay nothing once and forever. An
		-- unlock already owned never reaches here any more: it mints a tradeable spare (Grants), which
		-- is also what replaced the unpriced-unlock hole this refund could never cover. A SPRAY has no
		-- spare, so a duplicate one still lands here and converts at its price.
		local refund = 0
		for _, missed in report.missed do
			refund += Grants.voltsValueOf(missed)
		end
		if refund > 0 then
			DataService:Increment(player, "Coins", refund)
			Import("Analytics").earnedVolts(player, refund, AnalyticsConfig.Transaction.RankReward, sku)
			table.insert(rewards, { kind = "Volts", id = "Volts", qty = refund })
		end
		Notify.granted(player, rewards)
	end
	return paid
end

-- One finished ranked match. nil for anything that is not ranked, or a player with no profile loaded.
function RankService.settle(player: Player, won: boolean, modeId: string?): Result?
	if not RankConfig.isRanked(modeId) then
		return nil
	end
	local DataService = Import("DataService")
	if not DataService:GetProfile(player) then
		return nil
	end
	ensureSeason(player)

	local before = read(player, "Trophies", 0)
	local tier, tierIndex = RankConfig.tierAt(before)
	local placements = read(player, "Placements", 0)
	local placing = placements < RankConfig.Placement.Matches

	local delta
	if placing then
		-- Read BEFORE it is bumped: the first win of a run pays the tier's plain gain, and the bonus is
		-- what the wins already behind it are worth.
		local streak = read(player, "Streak", 0)
		if won then
			delta = RankConfig.placementGain(streak, tier)
			streak += 1
		else
			delta = if RankConfig.Placement.LoseTrophies then -tier.lose else 0
			streak = 0
		end
		write(player, "Streak", streak)
		write(player, "Placements", placements + 1)
	else
		delta = if won then tier.win else -tier.lose
	end

	local after = math.max(0, before + delta)
	write(player, "Trophies", after)
	-- The TIER they raced at, not the one they landed in: "what does a win pay at Gold" is the
	-- question, and a promotion would otherwise credit the gain to the tier above.
	trophyFlow(player, after - before,
		if won then AnalyticsConfig.Transaction.RankedWin else AnalyticsConfig.Transaction.RankedLoss,
		tier.label)
	DataService:Increment(player, { "Ranked", if won then "Wins" else "Losses" }, 1)
	if after > read(player, "Peak", 0) then
		write(player, "Peak", after)
	end

	local newTier, newIndex = RankConfig.tierAt(after)
	local result: Result = {
		before = before,
		after = after,
		delta = after - before,
		tier = newTier,
		promoted = newIndex > tierIndex,
		demoted = newIndex < tierIndex,
		placement = placing,
		placementsLeft = math.max(0, RankConfig.Placement.Matches - read(player, "Placements", 0)),
		rewarded = payTiers(player, after),
	}
	Log.printf("[Rank] %s %s: %d -> %d (%+d) %s%s", player.Name, if won then "win" else "loss",
		before, after, result.delta, newTier.label,
		if placing then string.format(" [placement, %d left]", result.placementsLeft) else "")
	return result
end

-- A LIVE RANKED MATCH WALKED OUT OF. Charged instead of `settle`, never alongside it: the quitter is
-- gone before the payout loop runs, so this is the only thing their profile hears about the match.
-- It does not consume a placement -- they didn't play one -- and it never promotes.
function RankService.settleLeave(player: Player, modeId: string?): Result?
	if not RankConfig.isRanked(modeId) then
		return nil
	end
	local DataService = Import("DataService")
	if not DataService:GetProfile(player) then
		return nil
	end
	ensureSeason(player)

	local before = read(player, "Trophies", 0)
	local tier, tierIndex = RankConfig.tierAt(before)
	local after = math.max(0, before - RankConfig.forfeitLoss(tier))
	write(player, "Trophies", after)
	write(player, "Streak", 0)
	trophyFlow(player, after - before, AnalyticsConfig.Transaction.RankedForfeit, tier.label)
	DataService:Increment(player, { "Ranked", "Losses" }, 1)
	DataService:Increment(player, { "Ranked", "Leaves" }, 1)

	local newTier, newIndex = RankConfig.tierAt(after)
	Log.printf("[Rank] %s forfeited: %d -> %d (%+d) %s", player.Name, before, after, after - before, newTier.label)
	return {
		before = before,
		after = after,
		delta = after - before,
		tier = newTier,
		promoted = false,
		demoted = newIndex < tierIndex,
		placement = false,
		placementsLeft = math.max(0, RankConfig.Placement.Matches - read(player, "Placements", 0)),
		rewarded = {},
	}
end

-- Read-only snapshot for any surface that wants to draw the player's rank.
function RankService.snapshot(player: Player)
	local trophies = read(player, "Trophies", 0)
	local tier = RankConfig.tierAt(trophies)
	return {
		trophies = trophies,
		peak = read(player, "Peak", 0),
		tier = tier,
		placementsLeft = math.max(0, RankConfig.Placement.Matches - read(player, "Placements", 0)),
		wins = read(player, "Wins", 0),
		losses = read(player, "Losses", 0),
	}
end

function RankService:Init()
	if not RankConfig.Enabled then
		return -- a dark ladder is a quiet one: nothing can reach a tier, so nothing owes a reward
	end
	-- Built here rather than at the first vote: the client fires the pick back the instant the ban
	-- screen opens, and a remote created in the same breath has not replicated to it yet.
	for _, name in { RankConfig.Ban.OpenRemote, RankConfig.Ban.PickRemote, RankConfig.Ban.StateRemote } do
		Network.getRemoteEvent(name)
	end
	for _, tier in RankConfig.Tiers do
		if tier.note and not tier.grant and not tier.roll then
			warn(`[Rank] {tier.label} pays nothing: {tier.note}`)
		end
	end
end

function RankService:Start() end

return RankService
