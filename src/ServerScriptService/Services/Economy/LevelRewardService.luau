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
local AbilityShopConfig = require(ReplicatedStorage.Config.AbilityShopConfig)
local CatalogKinds = require(ReplicatedStorage.Config.CatalogKinds)
local ShopConfig = require(ReplicatedStorage.Config.ShopConfig)
local LevelRewardConfig = require(ReplicatedStorage.Config.LevelRewardConfig)
local SlotConfig = require(ReplicatedStorage.Scripts.Abilities.Util.AbilitySlotConfig)
local AbilityConfigs = require(ReplicatedStorage.Scripts.Abilities)
local Import = require(script:FindFirstAncestor("Services").Import)

local LevelRewardService = {}

local CLAIMED = "ClaimedLevels"

-- Loans handed out by level 15, per player: the rack to put back and the id to take away. Server-local
-- on purpose -- the PROFILE half is AdminLoan's ledger, which is what survives a crash; this is only
-- what the timer needs to undo, and a player who leaves takes their expiry with them.
type Held = { id: string, rack: { string }, mirror: string? }
local held: { [number]: Held } = {}

local function claimed(player: Player, level: number): boolean
	local DataService = Import("DataService")
	return DataService:Get(player, { CLAIMED, tostring(level) }) == true
end

local function markClaimed(player: Player, level: number)
	Import("DataService"):Set(player, { CLAIMED, tostring(level) }, true)
end

-- ── the temporary ability ───────────────────────────────────────────────────
-- One ability of `rarity`, preferring one they don't already own: handing a player something already
-- in their garage is a reward that reads as nothing happening.
local function rollAbility(player: Player, rarity: string): string?
	local owned = Import("DataService"):Get(player, "OwnedAbilities")
	local ownedSet: { [string]: boolean } = {}
	if type(owned) == "table" then
		for _, id in owned do
			ownedSet[tostring(id)] = true
		end
	end
	local fresh, any = {}, {}
	for _, id in AbilityConfigs.playerIds() do
		if AbilityShopConfig.rarityOf(id) == rarity then
			table.insert(any, id)
			if not ownedSet[id] then
				table.insert(fresh, id)
			end
		end
	end
	local pool = if #fresh > 0 then fresh else any
	if #pool == 0 then
		return nil
	end
	return pool[math.random(#pool)]
end

local function takeBack(uid: number)
	local rec = held[uid]
	if not rec then
		return
	end
	held[uid] = nil
	local player = Players:GetPlayerByUserId(uid)
	local DataService = Import("DataService")
	if not player or not DataService:GetProfile(player) then
		return
	end
	Import("AdminLoan").close(player, "OwnedAbilities", rec.id)
	DataService:Set(player, "EquippedAbilities", rec.rack)
	if rec.mirror then
		DataService:Set(player, "EquippedAbility", rec.mirror)
	end
	local AbilityService = Import("AbilityService")
	AbilityService.normalizeLoadout(player)
	AbilityService.stampLoadout(player)
end

-- Lend it AND equip it. A five-minute unlock the player has to go and find in the garage is a reward
-- most of them never spend; it goes in the last slot, the way a forced loadout does, leaving their own
-- picks in the slots above it.
local function lend(player: Player, loan: LevelRewardConfig.Loan): string?
	local id = rollAbility(player, loan.rarity)
	if not id then
		return nil
	end
	local DataService = Import("DataService")
	if not Import("AdminLoan").open(player, "OwnedAbilities", id, "Level Reward") then
		return nil -- already theirs for real; nothing to lend and nothing to take back
	end

	local rack = DataService:Get(player, "EquippedAbilities")
	local snapshot: { string } = if type(rack) == "table" then table.clone(rack) else {}
	local mirror = DataService:Get(player, "EquippedAbility")
	held[player.UserId] = {
		id = id,
		rack = snapshot,
		mirror = if type(mirror) == "string" then mirror else nil,
	}

	local rack2: { string } = table.clone(snapshot)
	local width = SlotConfig.clampCount(math.max(#rack2, SlotConfig.DEFAULT_SLOTS))
	rack2[width] = id
	-- A duplicate is what normalizeLoadout removes, and it would remove THIS one: an earlier slot
	-- holding the same id gives way instead.
	for i = 1, width - 1 do
		if rack2[i] == id then
			rack2[i] = nil
		end
	end
	DataService:Set(player, "EquippedAbilities", rack2)
	local AbilityService = Import("AbilityService")
	AbilityService.normalizeLoadout(player)
	AbilityService.stampLoadout(player)

	local uid = player.UserId
	task.delay(loan.minutes * 60, function()
		if held[uid] and held[uid].id == id then
			takeBack(uid)
		end
	end)
	return id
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
			-- A prize that can't land -- a spray already owned, an item at its stack cap -- is paid back
			-- at its own value: the level is claimed either way and would otherwise pay nothing once and
			-- forever.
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
		if row.loan then
			local id = lend(player, row.loan)
			if id then
				table.insert(rewards, { kind = "Abilities", id = id, qty = 1 })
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

	-- The profile is about to be released and must not be saved holding a lent ability. Same rule as
	-- AdminForceLoadout's: the loan is undone here, not left to a timer that outlives the session.
	Players.PlayerRemoving:Connect(function(player)
		takeBack(player.UserId)
		held[player.UserId] = nil
	end)
end

return LevelRewardService
