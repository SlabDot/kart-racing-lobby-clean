--@title: ProfileService
--[[@description: Serves the public player-profile card (PlayerProfileController). Answers the
	"ProfileRequest" RemoteFunction with a summary of any userId: name, level, wins, win rate, and the
	most-played kart + top 3 abilities (from the KartPlays/AbilityPlays tallies, falling back to the
	live loadout for players who haven't raced yet) + their most-raced map, which the card wears as its
	backdrop. A player in this server is read live; anyone else (a global leaderboard entry) is read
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

local function build(userId: number, displayName: string, username: string, data: any): any?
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

	return {
		userId = userId,
		displayName = displayName,
		username = username,
		level = tonumber(data.Level) or 1,
		wins = wins,
		races = races,
		winRate = if races > 0 then math.floor(wins / races * 100 + 0.5) else 0,
		equippedKart = equippedKart,
		topKart = topKey(data.KartPlays) or equippedKart,
		topMap = topKey(data.MapPlays),
		topAbilities = topKeys(data.AbilityPlays, 3, equippedAbilities),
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

local function buildAbsent(userId: number): any?
	local hit = peeked[userId]
	if not (hit and os.clock() - hit.at < CACHE_SECONDS) then
		local data = DataService:PeekAsync(userId)
		-- The name lookup is a web call of its own, so it belongs behind the SAME cache entry — read
		-- outside it, a repeat view of one card still cost a UserService round trip every time.
		local displayName, username = identify(userId)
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
			local data = if profile then profile.Data else DataService:Defaults()
			return build(targetUserId, target.DisplayName, target.Name, data)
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
