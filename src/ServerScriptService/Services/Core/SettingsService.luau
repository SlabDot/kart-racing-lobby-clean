--@title: SettingsService
--[[@description: Persists the client's Settings panel — volumes, quality, HUD scale, reduced motion,
	and the keybind overrides — into the profile's `Settings` map so a rejoin doesn't come back at full
	volume on default binds. The client owns the values (they are its own prefs and nothing server-side
	reads them); this only stores what it sends and hands it back on the next load via the replica. The one exception is the 1v1 opt-out, which is
	mirrored onto a server attribute because it is a rule about what OTHER players may do to you.

	Nothing here trusts the payload: it is a flat map of the client's own preference keys, so it is
	capped by count and by value size, and only the two known key prefixes are accepted. A player who
	spams a fabricated map wastes their OWN profile budget and nobody else's. ]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Network = require(ReplicatedStorage.Scripts.Network)
local RateLimit = require(ReplicatedStorage.Scripts.RateLimit)

local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")

-- Prefixes the client writes as player attributes: SettingsController's rows and Keybinds' per-action
-- overrides. Anything else is not a preference and does not belong in the profile. These MUST match
-- the two ATTR_PREFIX constants client-side (SettingsController / Shared.Keybinds).
local PREFIXES = { "Setting_", "Keybind_" }
-- Room for every authored row plus a bind per action per device, with slack for rows added later.
local MAX_KEYS = 120
local MAX_VALUE_CHARS = 120
-- Seconds between accepted saves per player. The client already debounces; this is the backstop.
local SAVE_RATE = 1

-- The one preference somebody OTHER than its owner has to see: a 1v1 is sent AT you, so DuelService
-- and the challenger's profile card both need the answer. Mirrored onto a server-owned attribute
-- because the client's own Setting_* attribute is local to that client and never replicates up.
local DUEL_KEY = "Setting_DuelInvites"
local DUEL_ATTR = "DuelsBlocked"

local SettingsService = {}

local function accepted(key: string): boolean
	for _, p in PREFIXES do
		if string.sub(key, 1, #p) == p then
			return true
		end
	end
	return false
end

-- Strings, numbers and booleans only: the profile is DataStore-bound, so a table or an Instance here
-- would fail the save for the whole profile, not just this field.
local function value(v: any): any
	local t = typeof(v)
	if t == "boolean" then
		return v
	elseif t == "number" then
		return if v == v and v ~= math.huge and v ~= -math.huge then v else nil
	elseif t == "string" then
		return if #v <= MAX_VALUE_CHARS then v else nil
	end
	return nil
end

local function sanitise(payload: any): { [string]: any }?
	if type(payload) ~= "table" then
		return nil
	end
	local out: { [string]: any } = {}
	local n = 0
	for k, v in payload do
		if type(k) ~= "string" or not accepted(k) then
			continue
		end
		local clean = value(v)
		if clean == nil then
			continue
		end
		n += 1
		if n > MAX_KEYS then
			break
		end
		out[k] = clean
	end
	return out
end

local function stampSocial(player: Player)
	local map = DataService:Get(player, "Settings")
	local allowed = if type(map) == "table" then map[DUEL_KEY] else nil
	player:SetAttribute(DUEL_ATTR, allowed == false)
end

function SettingsService:Init()
	Network.getRemoteEvent("SettingsSave")
end

function SettingsService:Start()
	-- The client debounces, so a save is one write per settled change, not one per slider frame.
	local saveLimit = RateLimit.New(SAVE_RATE)
	DataService.ProfileLoaded:Connect(stampSocial)
	Network.OnServerEvent("SettingsSave"):Connect(function(player: Player, payload: any)
		if not saveLimit:CheckRate(player) then
			return
		end
		local clean = sanitise(payload)
		if clean then
			DataService:Set(player, "Settings", clean)
			stampSocial(player)
		end
	end)
end

-- For anything server-side that ends up caring what a player chose (a quality hint, say). Reads the
-- stored map rather than a live client value: this is persistence, not a live channel.
function SettingsService.get(player: Player, key: string): any
	local map = DataService:Get(player, "Settings")
	return if type(map) == "table" then map[key] else nil
end

return SettingsService
