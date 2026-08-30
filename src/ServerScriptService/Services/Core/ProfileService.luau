--@title: ProfileService
--[[@description: Serves the public player-profile card (PlayerProfileController). Answers the
	"ProfileRequest" RemoteFunction with a summary of any userId: name, level, wins, win rate, ranked
	trophies, and the
	most-played kart + top 3 abilities (from the KartPlays / AbilityStats race tallies, falling back to the
	live loadout for players who haven't raced yet) + the skins they wear on those + their most-raced
	map, which the card wears as its backdrop. A player in this server is read live; anyone else (a global leaderboard entry) is read
	from their saved profile, cached. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local UserService = game:GetService("UserService")

local Network = require(ReplicatedStorage.Scripts.Network)
local RateLimit = require(ReplicatedStorage.Scripts.RateLimit)
local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")

local ProfileService = {}

local function topKey(map: any): string?
	if type(map) ~= "table" then
		return nil
	end
	local bestKey, bestValue = nil, -math.huge
	for key, value in map do
		if type(value) == "number" and value > bestValue then
			bestKey, bestValue = key, value
		end
	end
	return bestKey
end

-- Up to `n` keys of `map` ranked by value desc; `fallback` ids fill the remaining slots.
local function topKeys(map: any, n: number, fallback: { string }): { string }
	local pairs_: { { id: string, value: number } } = {}
	if type(map) == "table" then
		for key, value in map do
			if type(key) == "string" and type(value) == "number" then
				table.insert(pairs_, { id = key, value = value })
			end
		end
	end
	table.sort(pairs_, function(a, b)
		return a.value > b.value
	end)
	local out: { string } = {}
	local seen: { [string]: boolean } = {}
	for _, entry in pairs_ do
		if #out >= n then
			break
		end
		out[#out + 1] = entry.id
		seen[entry.id] = true
	end
	for _, id in fallback do
		if #out >= n then
			break
		end
		if type(id) == "string" and id ~= "" and not seen[id] then
			out[#out + 1] = id
			seen[id] = true
		end
	end
	return out
end

-- What the profile means by "most used": races, per ability. AbilityPlays is the older tally and is
-- NOT written any more -- ItemStatsService counts the same race under AbilityStats[id].races, so a
-- ranking off AbilityPlays alone found nothing and fell straight through to the equipped loadout,
-- which is the CURRENT three rather than the most used ones. Higher of the two, the same rule the
-- garage stat sheet uses, so profiles saved before the move still rank.
local function playCounts(plays: any, stats: any): { [string]: number }
	local out: { [string]: number } = {}
	if type(plays) == "table" then
		for id, value in plays do
			if type(id) == "string" and type(value) == "number" then
				out[id] = value
			end
		end
	end
	if type(stats) == "table" then
		for id, row in stats do
			if type(id) == "string" and type(row) == "table" then
				local races = tonumber(row.races) or 0
				if races > (out[id] or 0) then
					out[id] = races
				end
			end
		end
	end
	return out
end

-- The skin `key` actually WEARS, or nil. Mirrors GarageData.equippedSkinOf: an equip row for a skin
-- the player no longer owns is not worn, so the card must not paint it either. `legacy` allows the old
-- "<owner>:<skinId>" ownership entries the kart-paint and ability-skin lists still carry.
local function wornSkin(equipped: any, key: string?, owned: any, legacy: boolean): string?
	if not key or type(equipped) ~= "table" then
		return nil
	end
	local id = equipped[key]
	if type(id) ~= "string" or id == "" or id == "Default" then
		return nil
	end
	if type(owned) == "table" then
		for _, entry in owned do
			if entry == id or (legacy and type(entry) == "string" and entry:match(":" .. id .. "$")) then
				return id
			end
		end
	end
	return nil
end

-- `known` is whether these numbers are a READING of this account or a stand-in for one. A card that
-- cannot tell the difference reports "level 1, 0 wins, bottom rank" for a player whose profile simply
-- did not load, which is not a blank card -- it is a wrong one, and it looks exactly like a real
-- beginner. The client leaves the card empty rather than painting fiction.
local function build(userId: number, displayName: string, username: string, data: any, known: boolean?): any?
	if type(data) ~= "table" then
		return nil
	end
	local wins = tonumber(data.Wins) or 0
	local races = tonumber(data.Races) or 0

	-- Fall back to the starting loadout rather than to nothing. A card with no kart and no ability
	-- tiles reads as broken, and the players it happens to are exactly the ones worth showing: someone
	-- on the board whose profile we couldn't read, or who has never equipped anything.
	local defaults = DataService:Defaults()
	local equippedKart = if type(data.EquippedKart) == "string" then data.EquippedKart else defaults.EquippedKart
	local equippedAbilities = if type(data.EquippedAbilities) == "table" and #data.EquippedAbilities > 0
		then data.EquippedAbilities
		else defaults.EquippedAbilities

	local topAbilities = topKeys(playCounts(data.AbilityPlays, data.AbilityStats), 3, equippedAbilities)

	-- Cosmetics ride along so the card shows the loadout they actually race with. The kart slot is a
	-- flat icon, so only the MODEL skin can re-art it; the paint has no art of its own and travels as a
	-- name.
	local abilitySkins: { [string]: string } = {}
	for _, abilityId in topAbilities do
		local skinId = wornSkin(data.EquippedAbilitySkins, abilityId, data.OwnedAbilitySkins, true)
		if skinId then
			abilitySkins[abilityId] = skinId
		end
	end

	return {
		userId = userId,
		known = known ~= false,
		displayName = displayName,
		username = username,
		level = tonumber(data.Level) or 1,
		wins = wins,
		races = races,
		winRate = if races > 0 then math.floor(wins / races * 100 + 0.5) else 0,
		equippedKart = equippedKart,
		kartSkin = wornSkin(data.EquippedKartModelSkins, equippedKart, data.OwnedKartModelSkins, false),
		kartPaint = wornSkin(data.EquippedKartSkins, equippedKart, data.OwnedKartSkins, true),
		abilitySkins = abilitySkins,
		-- The ranked standing, as TROPHIES rather than a tier name: the card resolves the tier itself
		-- through RankConfig, so a re-tuned ladder re-reads every profile instead of showing labels
		-- baked at the moment each card was built.
		trophies = tonumber(type(data.Ranked) == "table" and data.Ranked.Trophies or nil) or 0,
		topKart = topKey(data.KartPlays) or equippedKart,
		topMap = topKey(data.MapPlays),
		topAbilities = topAbilities,
	}
end

-- Absent players only. A DataStore read per card would be a request per click on a board anyone can
-- spam, so a userId is fetched at most once per CACHE_SECONDS and every caller shares the answer.
-- `false` is cached too: a userId with no profile must not re-read on every click.
local CACHE_SECONDS = 180
local peeked: { [number]: { at: number, data: any } } = {}

local function identify(userId: number): (string, string)
	local ok, infos = pcall(function()
		return UserService:GetUserInfosByUserIdsAsync({ userId })
	end)
	local info = ok and infos and infos[1]
	if info then
		return info.DisplayName, info.Username
	end
	return "User " .. userId, "user" .. userId
end

-- An entry was only ever REPLACED, never dropped, and each one holds a whole profile snapshot -- so
-- every userId anyone opened a card for stayed resident for the server's life. Swept on the miss
-- path, which is the only one that grows the table and already pays for two web calls.
local function sweepExpired(now: number)
	for userId, hit in peeked do
		if now - hit.at >= CACHE_SECONDS then
			peeked[userId] = nil
		end
	end
end

local function buildAbsent(userId: number): any?
	local hit = peeked[userId]
	if not (hit and os.clock() - hit.at < CACHE_SECONDS) then
		sweepExpired(os.clock())
		local data, reachable = DataService:PeekAsync(userId)
		-- The name lookup is a web call of its own, so it belongs behind the SAME cache entry — read
		-- outside it, a repeat view of one card still cost a UserService round trip every time.
		local displayName, username = identify(userId)
		-- An unreachable store is NOT cached as "no profile": that would pin a wrong answer to this
		-- userId for the whole cache window, long after the store came back.
		if not reachable then
			return build(userId, displayName, username, DataService:Defaults(), false)
		end
		hit = { at = os.clock(), data = data or false, displayName = displayName, username = username }
		peeked[userId] = hit
	end
	-- No saved profile (or the read failed) still returns a card: the defaults give level 1, a zeroed
	-- record and the starter loadout, which is a truthful "hasn't played" card rather than a blank one.
	return build(userId, hit.displayName, hit.username, hit.data or DataService:Defaults())
end

function ProfileService:Init()
	-- One in-flight request per player: InvokeServer yields, and the absent path yields TWICE (the
	-- profile read, then the name lookup), which is long enough for a mashed board to stack calls.
	local busy: { [Player]: boolean } = {}
	-- `busy` only serialises ONE lookup in flight; a client feeding fresh userIds still drives a real
	-- DataStore read per round trip, and the GetAsync budget is server-wide.
	local askLimit = RateLimit.New(3)
	local remote = Network.getRemoteFunction("ProfileRequest")
	remote.OnServerInvoke = function(player: Player, targetUserId: any): any?
		if type(targetUserId) ~= "number" or targetUserId ~= targetUserId then
			return nil
		end
		if not askLimit:CheckRate(player) then
			return nil
		end
		targetUserId = math.floor(targetUserId)
		local target = Players:GetPlayerByUserId(targetUserId)
		if target then
			-- Present: read the live profile, which is fresher than anything persisted. Defaults cover
			-- the window where they are in the server but their profile hasn't loaded yet.
			local profile = DataService:GetProfile(target)
			-- No loaded profile is the one case a PRESENT player still has nothing to report: they are
			-- mid-load, or the data layer is down (which is what a server booting without DataStores
			-- looks like). Either way these are defaults, not their record.
			local data = if profile then profile.Data else DataService:Defaults()
			return build(targetUserId, target.DisplayName, target.Name, data, profile ~= nil)
		end
		if busy[player] then
			return nil
		end
		busy[player] = true
		local ok, result = pcall(buildAbsent, targetUserId)
		busy[player] = nil
		return if ok then result else nil
	end
	Players.PlayerRemoving:Connect(function(player)
		busy[player] = nil
		askLimit:CleanSource(player)
	end)
end

return ProfileService
