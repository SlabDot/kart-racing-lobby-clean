--@title: MatchService
--@author: Catalinz9
--[[@description:
	Resolves the active match mode (team size) and assigns teams for RoundService.
	Mode priority: dev override (SetModeOverride / `/mode <n>` / Workspace RoundMode
	attr / gated SetMatchMode remote) > TeleportData (teamSize + pre-formed teams) >
	RoundConfig.TeamSize. AssignTeams honors pre-formed groups (TeleportData teams,
	else shared saved TeamId) then auto-balances leftovers. teamSize <= 1 is FFA.

	On a reserved match server it is also the INBOX for the plan the lobby teleported over — teams,
	mode, roster and the AI fill — which MatchHost reads back through GetTeleportPlan to rebuild the
	match here. Every member carries the same payload, so the first arrival read sets it.

	API:
		MatchService:GetTeamSize(): number
		MatchService:GetRequiredPlayers(): number   -- pre-round wait target
		MatchService:GetTeleportPlan(): TeleportPlan   -- what the lobby sent (MatchHost)
		MatchService:SetModeOverride(teamSize: number?)   -- nil clears
		MatchService:AssignTeams(players): (teamOf, teams)
			teamOf : { [Player]: number }   -- 1-based team id
			teams  : { [number]: { Player } }
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config

local Network = require(Shared.Network)
local RoundConfig = require(Config.RoundConfig)
local MatchmakingConfig = require(Config.MatchmakingConfig)
local Log = require(ReplicatedStorage.Scripts.Log)
local Import = require(script:FindFirstAncestor("Services").Import)
local PlayerConns = require(script:FindFirstAncestor("Services").Core.PlayerConns)

local DataService = Import("DataService")
local Analytics = Import("Analytics")

local MODE_ATTRIBUTE = "RoundMode"
-- The pending answer below, said out loud for clients: the HUB button (LobbyHUD.Hub) must not offer a
-- trip the server is going to refuse while the party is still landing. Absent means false, which is
-- what every hub answers -- this module never starts there.
local PENDING_ATTRIBUTE = "HostedMatchPending"

local MatchService = {}

local overrideTeamSize: number? = nil
local teleportTeamSize: number? = nil
local teleportTeams: { { number } }? = nil
-- The rest of the plan the lobby sent, for MatchHost to rebuild the match on this server. Module
-- state is right: one reserved server hosts exactly one party, and every member carries the same
-- payload, so whichever arrival is read first sets it.
local teleportMode: string? = nil
local teleportRoster: { number }? = nil
local teleportBots: number? = nil
local teleportBotTeamIds: { string }? = nil
local teleportTutorial = false
-- THE MATCH THIS SERVER WAS RESERVED FOR, not yet on a grid. True from the first ask on a reserved
-- server until MatchHost has built that grid, or found there was nothing to build. It is the ONLY
-- thing the lobby services refuse on: everything else about this server -- pads, queues, duels,
-- training, the HUD -- runs from boot exactly as it does on the hub, so nothing has to be switched on
-- halfway through a session and nothing races anything else to do it.
--
-- The window it covers is landing to grid, and only that: MatchId is not stamped until the match
-- begins, so for those seconds the ordinary "are you busy" gates say a party being assembled is free.
-- After it those gates are the truth again, including for someone who has just pressed Leave.
--
-- Resolved on first use rather than at require: this module is loaded during the boot, and in Studio
-- the pretence flag (Kart_ForceMatchServer) can be written after it. Latched either way, so the answer
-- cannot change under a match that is already being assembled.
local hostedPending: boolean? = nil
-- The map the launching server pinned (the tutorial pins Desert) and the ballot it sent. Without
-- these the hosted match built its own random ballot, so a first race on the tutorial place ran a
-- random track behind a map VOTE — the one screen a first race is meant never to show.
local teleportMapName: string? = nil
local teleportMapBallot: { string }? = nil
-- Where the launching server lives, so MatchHost can send the party back to it. See MatchLaunch's
-- teleportData: HomePlaceId() cannot answer this on the tutorial place.
local teleportHome: number? = nil
-- How many players the lobby teleported here expecting. Used only when
-- RoundConfig.UseTeleportPlayerCount is set (else MinPlayers wins). Resolved from the
-- first arrival's TeleportData; the same value rides on every group-teleported join.
local teleportPlayerCount: number? = nil

local function shuffle<T>(list: { T })
	for i = #list, 2, -1 do
		local j = math.random(1, i)
		list[i], list[j] = list[j], list[i]
	end
end

local function isAdmin(player: Player): boolean
	if RunService:IsStudio() then return true end
	return player.UserId == game.CreatorId
end

local function ingestTeleportData(player: Player)
	local ok, joinData = pcall(function()
		return player:GetJoinData()
	end)
	if not ok or typeof(joinData) ~= "table" then
		warn(string.format("[MatchService] GetJoinData failed for %s — falling back to RoundConfig team sizes: %s",
			player.Name, tostring(joinData)))
		return
	end
	local td = joinData.TeleportData
	-- Silent here meant the lobby's pre-formed teams were dropped and the match rebuilt them from
	-- RoundConfig — players teleport as a party and arrive on the wrong teams with nothing logged.
	--
	-- ONLY WHERE A PLAN WAS EXPECTED. On a hub NOBODY is teleported in: every ordinary join has no
	-- TeleportData and warning about it made a normal lobby boot look broken, once per player.
	if typeof(td) ~= "table" then
		if MatchService:HostedMatchPending() then
			warn(string.format("[MatchService] %s arrived with no TeleportData — team sizes fall back"
				.. " to RoundConfig", player.Name))
		else
			Log.printf("[MatchService] %s joined the hub with no TeleportData (normal)", player.Name)
		end
		return
	end

	if typeof(td.teamSize) == "number" then
		teleportTeamSize = math.max(0, math.floor(td.teamSize))
	end

	-- Re-adopt the Match funnel session the lobby opened for this player, so the steps logged here
	-- join the pad/queue steps logged in the other place instead of starting a second funnel run.
	local carried = if typeof(td.funnelSessions) == "table" then td.funnelSessions[tostring(player.UserId)] else nil
	if typeof(carried) == "string" then
		Analytics.beginSession(player, "Match", carried)
	end
	-- Same for the tutorial's own funnel, when this is a first race. Safe to do here: TutorialService
	-- waits on this very plan (arrivedForTutorial) before it coaches, so the session is always adopted
	-- before `Arrived` is logged.
	local carriedTutorial = if typeof(td.tutorialSessions) == "table"
		then td.tutorialSessions[tostring(player.UserId)] else nil
	if typeof(carriedTutorial) == "string" then
		Analytics.beginSession(player, "Tutorial", carriedTutorial)
	end
	Analytics.funnel(player, "Match", "MatchArrived", { teamSize = teleportTeamSize })
	-- Player count the lobby is sending: explicit `expectedPlayers`, else the length of
	-- the `expectedUserIds` roster (the field the match-lifecycle docs already document).
	if typeof(td.expectedPlayers) == "number" then
		teleportPlayerCount = math.max(1, math.floor(td.expectedPlayers))
	elseif typeof(td.expectedUserIds) == "table" then
		local n = 0
		for _, uid in td.expectedUserIds do
			if typeof(uid) == "number" then n += 1 end
		end
		if n > 0 then teleportPlayerCount = n end
	end
	if typeof(td.expectedUserIds) == "table" then
		local roster: { number } = {}
		for _, uid in td.expectedUserIds do
			if typeof(uid) == "number" then
				table.insert(roster, uid)
			end
		end
		if #roster > 0 then
			teleportRoster = roster
		end
	end
	if typeof(td.mode) == "string" then
		teleportMode = td.mode
		-- THIS PLAYER WAS SENT HERE TO RACE. Read by the boot screen, which holds instead of opening
		-- onto a reserved server's lobby: there is nothing to do in it, and the only thing coming is
		-- the map vote. Nobody else on this server gets the hold — an ordinary join between races has
		-- no plan and no race to wait for.
		player:SetAttribute("MatchExpected", true)
	end
	if td.tutorial == true then
		teleportTutorial = true
	end
	if typeof(td.mapName) == "string" then
		teleportMapName = td.mapName
	end
	if typeof(td.mapBallot) == "table" then
		local ballot: { string } = {}
		for _, name in td.mapBallot do
			if typeof(name) == "string" then
				table.insert(ballot, name)
			end
		end
		if #ballot > 0 then
			teleportMapBallot = ballot
		end
	end
	if typeof(td.homePlaceId) == "number" and td.homePlaceId > 0 then
		teleportHome = math.floor(td.homePlaceId)
	end

	-- WHAT ACTUALLY LANDED. The plan is built on the OTHER place, so a field missing here is a question
	-- about that server's build, not this one's — and every symptom of a missing field shows up much
	-- later and looks like something else: no bots reads as "the bots are broken", no map pin reads as
	-- "the vote screen is back". One line at the door beats deducing it from the round.
	Log.printf(
		"[MatchService] plan from place %s: mode=%s roster=%d teams=%d bots=%s map=%s ballot=%d tutorial=%s home=%s",
		tostring(td.homePlaceId), tostring(teleportMode),
		if teleportRoster then #teleportRoster else 0,
		if teleportTeams then #teleportTeams else 0,
		tostring(teleportBots), tostring(teleportMapName),
		if teleportMapBallot then #teleportMapBallot else 0,
		tostring(teleportTutorial), tostring(teleportHome))
	-- AI fill. Both halves or neither: a bot count with no team tags would put every bot on FFA and
	-- silently turn the 2v2 that was queued into a free-for-all.
	if typeof(td.bots) == "number" and typeof(td.botTeamIds) == "table" then
		local tags: { string } = {}
		for _, tag in td.botTeamIds do
			if typeof(tag) == "string" then
				table.insert(tags, tag)
			end
		end
		if #tags > 0 then
			teleportBots = #tags
			teleportBotTeamIds = tags
		end
	end
	if typeof(td.teams) == "table" then
		local parsed: { { number } } = {}
		for _, group in td.teams do
			if typeof(group) == "table" then
				local g: { number } = {}
				for _, uid in group do
					if typeof(uid) == "number" then
						table.insert(g, uid)
					end
				end
				if #g > 0 then
					table.insert(parsed, g)
				end
			end
		end
		teleportTeams = if #parsed > 0 then parsed else nil
	end
end

-- The whole match plan the lobby teleported here, for MatchHost to rebuild it with MatchManager. nil
-- fields are simply things the lobby didn't send (an old build, or a hand-made teleport).
export type TeleportPlan = {
	roster: { number }?,
	teams: { { number } }?,
	modeId: string?,
	teamSize: number?,
	bots: number?,
	botTeamIds: { string }?,
	tutorial: boolean?,
	mapName: string?,
	mapBallot: { string }?,
	homePlaceId: number?,
}

function MatchService:GetTeleportPlan(): TeleportPlan
	return {
		roster = teleportRoster,
		teams = teleportTeams,
		modeId = teleportMode,
		teamSize = teleportTeamSize,
		bots = teleportBots,
		botTeamIds = teleportBotTeamIds,
		tutorial = teleportTutorial,
		mapName = teleportMapName,
		mapBallot = teleportMapBallot,
		homePlaceId = teleportHome,
	}
end

function MatchService:GetTeamSize(): number
	if overrideTeamSize ~= nil then return overrideTeamSize end
	if teleportTeamSize ~= nil then return teleportTeamSize end
	return RoundConfig.TeamSize or 0
end

-- How many players the round should wait for before it starts. TeleportData wins only
-- when UseTeleportPlayerCount is set AND the lobby sent a count (production matchmaking);
-- otherwise MinPlayers — so Studio / standalone "just goes" at MinPlayers present.
function MatchService:GetRequiredPlayers(): number
	if RoundConfig.UseTeleportPlayerCount and teleportPlayerCount ~= nil then
		return math.max(1, teleportPlayerCount)
	end
	return math.max(1, RoundConfig.MinPlayers or 1)
end

-- A reserved match server: spun up by the lobby queue's ReserveServer + teleport. It has a
-- PrivateServerId with no owner (VIP servers set PrivateServerOwnerId). Studio is never
-- "reserved" so it behaves as both hub + match for solo testing. A lobby-only place
-- (MatchmakingConfig not pointed here) is NEVER a match server, even a reserved instance —
-- otherwise a reserved copy of the lobby would run the round loop and drag players to a map.
local function isReservedMatchServer(): boolean
	return MatchmakingConfig.IsMatchServer()
end

-- Whether THIS server runs the race loop: ONLY a live reserved match server (a party was teleported
-- in). The public lobby and any Studio session are the hub and never auto-run a race — matches are
-- exercised in-lobby via /matchmaking; the reserved-server flow is only live (Studio can't ReserveServer).
function MatchService:ShouldRunRaceLoop(): boolean
	return isReservedMatchServer()
end

-- Whether THIS server hosts the matchmaking queue pads: the public lobby + Studio, but
-- never a live reserved match server (whose players are racing, not matchmaking).
function MatchService:IsHubServer(): boolean
	return not isReservedMatchServer()
end

-- Is the party this server was reserved for still waiting for its grid? Pads, queues, duels and
-- training all refuse while this is true — a second match formed under the one being assembled is the
-- only thing a match server has ever needed protecting from.
function MatchService:HostedMatchPending(): boolean
	if hostedPending == nil then
		hostedPending = MatchmakingConfig.IsMatchServer()
	end
	return hostedPending == true
end

-- MatchHost, once that grid is built — or once it knows none is coming. From here this server answers
-- like any other lobby, and whoever is racing is refused by their MatchId like anywhere else.
function MatchService:HostedMatchDone()
	if hostedPending == false then
		return
	end
	hostedPending = false
	workspace:SetAttribute(PENDING_ATTRIBUTE, nil)
	Log.print("[MatchService] the hosted match is on its grid — the lobby services stop refusing")
end

function MatchService:SetModeOverride(teamSize: number?)
	if teamSize == nil then
		overrideTeamSize = nil
	else
		overrideTeamSize = math.max(0, math.floor(teamSize))
	end
	Log.printf("[MatchService] mode override = %s (active teamSize=%d)",
		tostring(overrideTeamSize), MatchService:GetTeamSize())
end

function MatchService:AssignTeams(players: { Player }): ({ [Player]: number }, { [number]: { Player } })
	local size = MatchService:GetTeamSize()
	local teamOf: { [Player]: number } = {}
	local teams: { [number]: { Player } } = {}

	if size <= 1 then
		for i, p in players do
			teamOf[p] = i
			teams[i] = { p }
		end
		return teamOf, teams
	end

	local present: { [number]: Player } = {}
	for _, p in players do
		present[p.UserId] = p
	end

	-- Pre-formed groups: TeleportData pairings, else saved TeamId groupings.
	local preformed: { { Player } } = {}
	local assigned: { [Player]: boolean } = {}

	if teleportTeams then
		for _, group in teleportTeams do
			local g: { Player } = {}
			for _, uid in group do
				local p = present[uid]
				if p and not assigned[p] then
					table.insert(g, p)
					assigned[p] = true
				end
			end
			if #g > 0 then table.insert(preformed, g) end
		end
	else
		local byTeamId: { [string]: { Player } } = {}
		for _, p in players do
			local tid = DataService:Get(p, "TeamId")
			if typeof(tid) == "string" and #tid > 0 and tid ~= "FFA" then
				byTeamId[tid] = byTeamId[tid] or {}
				table.insert(byTeamId[tid], p)
				assigned[p] = true
			end
		end
		for _, g in byTeamId do table.insert(preformed, g) end
	end

	-- Leftovers, shuffled for balance.
	local leftovers: { Player } = {}
	for _, p in players do
		if not assigned[p] then table.insert(leftovers, p) end
	end
	shuffle(leftovers)

	-- Build slots from pre-formed groups (splitting any larger than `size`), then
	-- fill each to `size` with leftovers, opening new teams as needed.
	local teamList: { { Player } } = {}
	local function newTeam(): { Player }
		local t: { Player } = {}
		table.insert(teamList, t)
		return t
	end

	for _, g in preformed do
		local t = newTeam()
		for _, p in g do
			if #t >= size then t = newTeam() end
			table.insert(t, p)
		end
	end

	local li = 1
	for _, t in teamList do
		while #t < size and li <= #leftovers do
			table.insert(t, leftovers[li])
			li += 1
		end
	end
	while li <= #leftovers do
		local t = newTeam()
		while #t < size and li <= #leftovers do
			table.insert(t, leftovers[li])
			li += 1
		end
	end

	for teamId, t in teamList do
		teams[teamId] = t
		for _, p in t do
			teamOf[p] = teamId
		end
	end
	return teamOf, teams
end

function MatchService:Init()
	Network.getRemoteEvent("SetMatchMode")
	if MatchService:HostedMatchPending() then
		workspace:SetAttribute(PENDING_ATTRIBUTE, true)
	end
end

function MatchService:Start()
	for _, p in Players:GetPlayers() do
		ingestTeleportData(p)
	end
	Players.PlayerAdded:Connect(ingestTeleportData)

	-- Dev override: Workspace RoundMode number attribute.
	local function readAttr()
		local v = workspace:GetAttribute(MODE_ATTRIBUTE)
		if typeof(v) == "number" then
			MatchService:SetModeOverride(v)
		end
	end
	workspace:GetAttributeChangedSignal(MODE_ATTRIBUTE):Connect(readAttr)
	readAttr()

	-- Dev override: `/mode <n>` / `/mode clear` admin chat command.
	local function bindChat(player: Player)
		PlayerConns.track(player, player.Chatted:Connect(function(message)
			if not isAdmin(player) then return end
			local arg = message:match("^/mode%s+(%S+)$")
			if not arg then return end
			if arg == "clear" or arg == "off" then
				MatchService:SetModeOverride(nil)
			else
				local n = tonumber(arg)
				if n then MatchService:SetModeOverride(n) end
			end
		end))
	end
	for _, p in Players:GetPlayers() do bindChat(p) end
	Players.PlayerAdded:Connect(bindChat)

	-- Gated remote: same-place picker (Studio / creator) can set the mode.
	Network.OnServerEvent("SetMatchMode"):Connect(function(player, teamSize)
		if not isAdmin(player) then return end
		if teamSize == nil then
			MatchService:SetModeOverride(nil)
		elseif typeof(teamSize) == "number" then
			MatchService:SetModeOverride(teamSize)
		end
	end)
end

return MatchService
