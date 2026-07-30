--@title: ProfileService
--[[@description: Serves the public player-profile card (PlayerProfileController). Answers the
	"ProfileRequest" RemoteFunction with a summary of a target player present in this server:
	name, level, wins, win rate, and the most-played kart + top 3 abilities (from the KartPlays/
	AbilityPlays tallies, falling back to the live loadout for players who haven't raced yet). ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Network = require(ReplicatedStorage.Scripts.Network)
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

local function build(target: Player): any?
	local profile = DataService:GetProfile(target)
	if not profile then
		return nil
	end
	local data = profile.Data
	local wins = tonumber(data.Wins) or 0
	local races = tonumber(data.Races) or 0

	local equippedKart = if type(data.EquippedKart) == "string" then data.EquippedKart else nil
	local equippedAbilities = if type(data.EquippedAbilities) == "table" then data.EquippedAbilities else {}

	return {
		userId = target.UserId,
		displayName = target.DisplayName,
		username = target.Name,
		level = tonumber(data.Level) or 1,
		wins = wins,
		races = races,
		winRate = if races > 0 then math.floor(wins / races * 100 + 0.5) else 0,
		equippedKart = equippedKart,
		topKart = topKey(data.KartPlays) or equippedKart,
		topAbilities = topKeys(data.AbilityPlays, 3, equippedAbilities),
	}
end

function ProfileService:Init()
	local remote = Network.getRemoteFunction("ProfileRequest")
	remote.OnServerInvoke = function(_player: Player, targetUserId: any): any?
		if type(targetUserId) ~= "number" then
			return nil
		end
		local target = Players:GetPlayerByUserId(targetUserId)
		if not target then
			return nil
		end
		return build(target)
	end
end

return ProfileService
