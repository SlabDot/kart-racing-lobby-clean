--@title: TempAbilityService
--[[@description:
	TEMPORARY abilities: the 15m / 30m / 1h grants that come out of quests, level-ups, codes and
	ranked rewards. Held as `TempAbilities` on the profile -- abilityId -> the unix time it runs out --
	never in OwnedAbilities, so a buy path, the catalogue and the ranked rack all still read the player
	as not owning it.

	Access is granted the same way the stock shelf's loan is (AbilityService.hasAccess), which is what
	keeps a rented ability out of ranked and the tutorial without a second rule.

	The clock is WALL TIME from the moment the token is used: an hour is an hour whether or not the
	player is online, and a server dying mid-timer cannot leak the ability the way a task.delay would.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)
local AbilityConfigs = require(Shared.Abilities)
local Zones = require(Shared.Zones)
local AbilityShopConfig = require(ReplicatedStorage.Config.AbilityShopConfig)
local AnalyticsConfig = require(ReplicatedStorage.Config.AnalyticsConfig)

local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")

local TempAbilityService = {}

local FIELD = "TempAbilities"
-- How often the sweep looks for an expiry. A rented ability outstaying its welcome by a few seconds
-- costs nothing; a per-second pass over every profile does.
local SWEEP = 10

local function book(player: Player): { [string]: number }
	local raw = DataService:Get(player, FIELD)
	return if type(raw) == "table" then raw else {}
end

-- THE RENTAL LASTS THE RACE. Nothing expires while its holder is driving: an ability that dies
-- between corners is a card that stops answering in the middle of the thing it was spent on, and no
-- amount of HUD makes that read as anything but the game taking it away. Same promise the stock
-- shelf's loan makes (StockShopService.raceLoans), and the same reason the rack is never repaired
-- mid-race. The clock is still wall time -- it simply cannot run out until they are out of the match,
-- which is also when AbilityService repairs the rack anyway.
local function frozen(player: Player): boolean
	return player:GetAttribute(Zones.ATTR) == Zones.Zone.Match
end

-- Is this rental still good? A frozen one counts however far past its stamp it is, or it would stop
-- FIRING mid-race while sitting in the rack -- which is the half of the promise hasAccess answers.
local function live(player: Player, endsAt: any): boolean
	return type(endsAt) == "number" and (endsAt > os.time() or frozen(player))
end

-- Drops what has run out and reports the ids that went, so the caller can repair the rack and say so.
local function prune(player: Player): { string }
	if not DataService:GetProfile(player) or frozen(player) then
		return {}
	end
	local now = os.time()
	local expired: { string } = {}
	local kept: { [string]: number } = {}
	for id, endsAt in book(player) do
		if type(endsAt) == "number" and endsAt > now then
			kept[id] = endsAt
		else
			table.insert(expired, id)
		end
	end
	if #expired > 0 then
		DataService:Set(player, FIELD, kept)
	end
	return expired
end

-- Which ability a rental of `rarity` hands over. Prefers one the player does NOT own -- a rental of
-- something already theirs is a token they can only trade away -- but falls back to the whole tier
-- rather than paying nothing: a trade is still worth something, an empty reward never is.
function TempAbilityService.rollRental(player: Player, rarity: string?): string?
	local owned = DataService:Get(player, "OwnedAbilities")
	local ownedSet: { [string]: boolean } = {}
	if type(owned) == "table" then
		for _, id in owned do
			ownedSet[tostring(id)] = true
		end
	end
	local fresh, any = {}, {}
	for _, id in AbilityConfigs.playerIds() do
		if rarity == nil or AbilityShopConfig.rarityOf(id) == rarity then
			table.insert(any, id)
			if not ownedSet[id] then
				table.insert(fresh, id)
			end
		end
	end
	local pool = if #fresh > 0 then fresh else any
	return if #pool > 0 then pool[math.random(#pool)] else nil
end

function TempAbilityService.has(player: Player, abilityId: string): boolean
	return live(player, book(player)[abilityId])
end

-- Seconds left, 0 when it is not held. What the HUD counts down.
function TempAbilityService.secondsLeft(player: Player, abilityId: string): number
	local endsAt = book(player)[abilityId]
	return if type(endsAt) == "number" then math.max(0, endsAt - os.time()) else 0
end

-- Every one still running. The shape normalizeLoadout wants: a plain list of ids.
function TempAbilityService.activeIds(player: Player): { string }
	local out: { string } = {}
	for id, endsAt in book(player) do
		if live(player, endsAt) then
			table.insert(out, id)
		end
	end
	return out
end

-- Start (or EXTEND) a rental. ANY positive length runs: the 15/30/60 rule belongs to the TOKEN (its
-- label is the contract, TokenConfig.Durations), while a rental already running is just a stamp --
-- which is what lets an admin hand out a one-minute one to watch an expiry land.
--
-- Using a second token on an ability already being rented ADDS to what is left rather than replacing
-- it -- a token that shortens the timer is a token nobody would spend.
-- Refuses an ability the player owns outright: the caller hands the token back rather than burning it.
function TempAbilityService.grant(player: Player, abilityId: string, seconds: number, source: string?): (boolean, string?)
	if not DataService:GetProfile(player) then
		return false, "no-profile"
	end
	if seconds <= 0 then
		return false, "bad-duration"
	end
	if AbilityConfigs.isDisabled(abilityId) or AbilityConfigs.isAdminOnly(abilityId) then
		return false, "unavailable"
	end
	-- OUTRIGHT, so an event handing everyone Dance Party for ten minutes does not swallow a rental of
	-- it that a quest or a code paid out in the meantime (Catalog.ownsOutright).
	if Import("Catalog").ownsOutright(player, "Abilities", abilityId) then
		return false, "already-owned"
	end
	prune(player)
	local copy = table.clone(book(player))
	local standing = copy[abilityId]
	local from = if type(standing) == "number" and standing > os.time() then standing else os.time()
	copy[abilityId] = from + seconds
	DataService:Set(player, FIELD, copy)
	Import("Analytics").reward(
		player,
		AnalyticsConfig.RewardKind.Ability,
		abilityId,
		source or AnalyticsConfig.RewardSource.Token
	)
	Network:FireClient("TempAbilityChanged", player, abilityId, copy[abilityId] - os.time())
	return true
end

-- Hand one back early (the admin panel's only caller).
function TempAbilityService.revoke(player: Player, abilityId: string): boolean
	if not DataService:GetProfile(player) or not book(player)[abilityId] then
		return false
	end
	local copy = table.clone(book(player))
	copy[abilityId] = nil
	DataService:Set(player, FIELD, copy)
	Import("AbilityService").normalizeLoadout(player)
	Network:FireClient("TempAbilityChanged", player, abilityId, 0)
	return true
end

-- One prune, and the ids it took are what gets announced: pruning twice (once to ask, once to tell)
-- was an expiry that silently repaired the rack and never said a word.
--
-- `quiet` is the rejoin: a rental that ran out while the player was away is not news, and a toast at
-- the join lands on a client whose HUD has not finished binding anyway. The rack is still repaired.
local function sweep(player: Player, quiet: boolean?): number
	local expired = prune(player)
	if #expired == 0 then
		return 0
	end
	if not quiet then
		for _, id in expired do
			Network:FireClient("TempAbilityChanged", player, id, 0)
		end
	end
	Import("AbilityService").normalizeLoadout(player)
	return #expired
end

function TempAbilityService:Init()
	Network.getRemoteEvent("TempAbilityChanged")
end

function TempAbilityService:Start()
	-- A profile can arrive holding a rental that ran out while it was offline: the wall clock kept
	-- running, so the first thing this does is settle up.
	DataService.ProfileLoaded:Connect(function(player)
		sweep(player, true)
	end)
	task.spawn(function()
		while true do
			task.wait(SWEEP)
			for _, player in Players:GetPlayers() do
				sweep(player)
			end
		end
	end)
end

return TempAbilityService
