--!strict
--@title: LevelRewardService
--[[@description:
	Pays the account-level ladder (Config/LevelRewardConfig) the first time a level is reached.

	Claim-before-grant, keyed per level, so a race crossing three levels pays all three and a re-entry
	pays none. A profile that arrives ALREADY above the ladder is baselined instead of paid: the ladder
	shipped after the game did, and back-paying every level an existing account had already climbed is
	a windfall nobody earned.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local AnalyticsConfig = require(ReplicatedStorage.Config.AnalyticsConfig)
local CatalogKinds = require(ReplicatedStorage.Config.CatalogKinds)
local ShopConfig = require(ReplicatedStorage.Config.ShopConfig)
local LevelRewardConfig = require(ReplicatedStorage.Config.LevelRewardConfig)
local Import = require(script:FindFirstAncestor("Services").Import)

local LevelRewardService = {}

local CLAIMED = "ClaimedLevels"

local function claimed(player: Player, level: number): boolean
	local DataService = Import("DataService")
	return DataService:Get(player, { CLAIMED, tostring(level) }) == true
end

local function markClaimed(player: Player, level: number)
	Import("DataService"):Set(player, { CLAIMED, tostring(level) }, true)
end

-- One id of one of `kinds`, from what this player does NOT already own -- a top-of-the-ladder prize
-- they already have is the ladder ending in nothing. The KIND is drawn from those with anything left,
-- so a player holding every kart skin still gets an ability one.
local function rollGrant(player: Player, kinds: { string }): ShopConfig.Grant?
	local Catalog = Import("Catalog")
	local pools: { { kind: string, ids: { string } } } = {}
	for _, kind in kinds do
		local ids: { string } = {}
		for _, id in CatalogKinds.rollableIds(kind) do
			if not Catalog.owns(player, kind, id) then
				table.insert(ids, id)
			end
		end
		if #ids > 0 then
			table.insert(pools, { kind = kind, ids = ids })
		end
	end
	if #pools == 0 then
		return nil
	end
	local pool = pools[math.random(#pools)]
	local field = CatalogKinds.Kinds[pool.kind].grantField
	return { [field] = { pool.ids[math.random(#pool.ids)] } } :: any
end

-- ── the ladder ──────────────────────────────────────────────────────────────
-- Every level up to `level` that has never paid. Walked from the bottom rather than paying only the
-- level just reached: a race can cross more than one, and a player who jumped 9 to 11 is still owed
-- level 10.
function LevelRewardService.pay(player: Player, level: number): { number }
	local DataService = Import("DataService")
	if not DataService:GetProfile(player) then
		return {}
	end
	local Grants = Import("Grants")
	local Notify = Import("Notify")
	local paid: { number } = {}

	for _, at in LevelRewardConfig.paidUpTo(level) do
		if claimed(player, at) then
			continue
		end
		-- Marked BEFORE the grant, which yields on the inventory write: a second payout landing inside
		-- that window would pass the check above and pay twice.
		markClaimed(player, at)
		table.insert(paid, at)

		local row = LevelRewardConfig.rowFor(at)
		if not row then
			continue
		end
		local sku = "level:" .. tostring(at)
		local rewards = {}
		-- The rolled half is folded into the row's own grant, so one apply covers both and the refund
		-- below still answers for everything the level promised.
		local grant = row.grant
		if row.roll then
			local rolled = rollGrant(player, row.roll)
			if rolled then
				grant = if grant then table.clone(grant) else {}
				for field, value in rolled do
					(grant :: any)[field] = value
				end
			end
		end
		if grant then
			local report = Grants.apply(player, grant, sku, AnalyticsConfig.Transaction.LevelReward)
			rewards = Grants.rewardsOf(report)
			-- A prize that can't land -- an item at its stack cap -- is paid back at its own value: the
			-- level is claimed either way and would otherwise pay nothing once and forever. An unlock
			-- already owned never reaches here any more; it mints a tradeable spare instead (Grants).
			-- A SPRAY is the exception that still does: it has no spare, so a duplicate converts here.
			local refund = 0
			for _, missed in report.missed do
				refund += Grants.voltsValueOf(missed)
			end
			if refund > 0 then
				DataService:Increment(player, "Coins", refund)
				Import("Analytics").earnedVolts(player, refund, AnalyticsConfig.Transaction.LevelReward, sku)
				table.insert(rewards, { kind = "Volts", id = "Volts", qty = refund })
			end
		end
		Notify.granted(player, rewards)
	end
	return paid
end

-- An account that reached its level before this ladder existed owes nothing: mark what it already
-- passed as claimed without paying it. Runs on profile load, so the FIRST level such an account
-- reaches after today is the first one that pays.
local function baseline(player: Player)
	local DataService = Import("DataService")
	local book0 = DataService:Get(player, CLAIMED)
	if type(book0) == "table" and next(book0) ~= nil then
		return -- this profile has met the ladder before; its claims are its own
	end
	local level = tonumber(DataService:Get(player, "Level")) or 1
	local book: { [string]: boolean } = {}
	for _, at in LevelRewardConfig.paidUpTo(level) do
		book[tostring(at)] = true
	end
	DataService:Set(player, CLAIMED, book)
end

function LevelRewardService:Start()
	local DataService = Import("DataService")
	DataService.ProfileLoaded:Connect(baseline)
	for _, player in Players:GetPlayers() do
		if DataService:GetProfile(player) then
			baseline(player)
		end
	end
end

return LevelRewardService
