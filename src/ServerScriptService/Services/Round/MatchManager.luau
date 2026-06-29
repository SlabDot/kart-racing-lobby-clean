--@title: MatchManager
--[[@description:
	Drives the in-lobby (instanced) matches. All matches share ONE physical map (loaded once,
	never unloaded while matches run); each match is a layer on it (see MatchLayer / Match). The
	lobby queue calls MatchManager:Begin(party) when a station fills — no teleport, the race runs
	right here. Caps concurrency. Not the legacy auto-loop RoundService (which stays disabled in
	the lobby); this is on-demand, party-formed matches.

	party = { players: { Player }, teams: { { userId } }?, bots: number? }   -- teams nil ⇒ FFA; bots fill the grid
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Services = ServerScriptService.Services

local Network = require(Shared.Network)
local MapConfig = require(Config.MapConfig)
local MapService = require(Services.Map.MapService)
local KartService = require(Services.KartService.Main)
local Match = require(script.Parent.Match)

local MAX_CONCURRENT = 6

local MatchManager = {}

local sharedMap: string? = nil
local active: { [string]: any } = {}
local activeCount = 0
local counter = 0

-- Load THE shared map once (the first loadable map in MapConfig). All matches layer on it.
local function ensureMap(): boolean
	if sharedMap then
		return true
	end
	for _, name in MapConfig.GetAll() do
		if MapService:Exists(name) then
			local model = MapService:Load(name)
			if model then
				sharedMap = name
				KartService:SetFallRescueY(MapService:GetFallRescueY())
				print(`[MatchManager] shared map loaded: {name}`)
				return true
			end
		end
	end
	warn("[MatchManager] no loadable map (MapConfig entry with a matching Assets.Maps folder)")
	return false
end

function MatchManager:ActiveCount(): number
	return activeCount
end

-- Load the shared race map if it isn't already (so callers — e.g. MatchDebug — can place karts on
-- the real track instead of the lobby). Returns true once a map is live.
function MatchManager:EnsureMapLoaded(): boolean
	return ensureMap()
end

function MatchManager:Begin(party: { players: { Player }, teams: { { number } }?, bots: number? }): string?
	if not party or type(party.players) ~= "table" or #party.players == 0 then
		return nil
	end
	if activeCount >= MAX_CONCURRENT then
		warn("[MatchManager] at capacity — match request dropped")
		return nil
	end
	if not ensureMap() then
		return nil
	end

	-- Never put a player who's already in a match into a second one: their kart would inherit the new
	-- layer while the old match still lists them, and the old match's teardown would despawn it out
	-- from under this one. Drop any already-in-match member (the queue path can't hit this, but the
	-- debug entrypoints can).
	local players: { Player } = {}
	for _, p in party.players do
		local mid = p:GetAttribute("MatchId")
		if typeof(mid) == "string" and mid ~= "" then
			warn(string.format("[MatchManager] %s already in match %q — not starting a duplicate", p.Name, mid))
		else
			table.insert(players, p)
		end
	end
	if #players == 0 then
		return nil
	end

	local teams = party.teams
	if type(teams) ~= "table" or #teams == 0 then
		teams = {} -- FFA: one team per player
		for _, p in players do
			table.insert(teams, { p.UserId })
		end
	end

	counter += 1
	local id = "M" .. counter
	local match = Match.new(id, players, sharedMap :: string, teams, function(m)
		if active[m.id] then
			active[m.id] = nil
			activeCount -= 1
		end
		print(`[MatchManager] match {m.id} ended ({activeCount} active)`)
	end, party.bots)
	active[id] = match
	activeCount += 1
	print(`[MatchManager] starting {id} on {sharedMap} ({#players} player(s), {activeCount} active)`)

	task.spawn(function()
		local ok, err = pcall(match.run)
		if not ok then
			warn(`[MatchManager] match {id} error: {err}`)
			if active[id] then
				active[id] = nil
				activeCount -= 1
			end
		end
	end)
	return id
end

function MatchManager:Init()
	-- Ensure the race/lap remotes exist even though the legacy RoundService/LapService are
	-- disabled in the lobby place (they'd otherwise be created lazily on first fire).
	for _, name in
		{ "RoundPhase", "Countdown", "Scoreboard", "KartDriveEnable", "MatchInfo", "LapUpdated", "RacePositions", "RacerFinished", "LapRejected" }
	do
		Network.getRemoteEvent(name)
	end
end

function MatchManager:Start() end

return MatchManager
