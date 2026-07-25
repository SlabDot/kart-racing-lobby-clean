--@title: LobbyQueueService
--[[@description:
	Pad-based matchmaking. Each "Queue <mode> <n>" station has N stand pads; a player
	standing on a pad claims a slot (walking off releases it). When every pad in a
	station is occupied, a short countdown runs and then the party is teleported to a
	reserved match server with TeleportData (teamSize / expectedUserIds / teams) that
	MatchService ingests on arrival. In Studio (no TeleportService) it logs the launch
	instead so the queue flow is still testable.

	The per-station occupancy snapshot ({ [stationName] = { capacity, count, countdown,
	pads = { [i]=userId } } }) drives QueueDisplay, which renders the station screens +
	teleporters server-side (built once, replicated to every client).
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TeleportService = game:GetService("TeleportService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local QueueLayout = require(Shared.QueueLayout)
local Network = require(Shared.Network)
local Zones = require(Shared.Zones)
local Import = require(script:FindFirstAncestor("Services").Import)
local MatchService = Import("MatchService")
local QueueDisplay = Import("QueueDisplay")
local MatchManager = Import("MatchManager")
local ZoneService = Import("ZoneService")
local Analytics = Import("Analytics")
local MatchmakingConfig = require(Config.MatchmakingConfig)

local POLL_INTERVAL = 0.25
local PAD_RADIUS = 7 -- XZ studs from pad center to count as "standing on it"
local PAD_Y_BAND = 8 -- vertical tolerance (HRP sits above the pad top)
local COUNTDOWN_SECONDS = 5

local LobbyQueueService = {}

local stations: { QueueLayout.Station } = {}
local warnedInLobbyFallback = false
-- Per-station runtime: each pad holds a TEAM (a list of userIds, up to station.teamSize), plus a
-- countdown deadline. One pad = one team.
type Runtime = { occupants: { [number]: { number } }, deadline: number?, launching: boolean }
local runtime: { [string]: Runtime } = {}
local lastBroadcast: string? = nil

-- Mirrors the live InQueue attribute so the 4Hz poll only writes on a flip. Tracks the ATTRIBUTE
-- rather than what we last asked for: ZoneService both revokes the flag on its own (entering a match
-- or spectate) and drops a `true` while the player outranks the queue zone, either of which would
-- strand a memo of our intent permanently out of sync.
local queueFlag: { [Player]: boolean } = {}
local queueFlagConns: { [Player]: RBXScriptConnection } = {}

local function trackQueueFlag(player: Player)
	if queueFlagConns[player] then
		return
	end
	queueFlag[player] = player:GetAttribute(Zones.QUEUE_ATTR) == true
	queueFlagConns[player] = player:GetAttributeChangedSignal(Zones.QUEUE_ATTR):Connect(function()
		queueFlag[player] = player:GetAttribute(Zones.QUEUE_ATTR) == true
	end)
end

local function untrackQueueFlag(player: Player)
	local conn = queueFlagConns[player]
	if conn then
		conn:Disconnect()
	end
	queueFlagConns[player] = nil
	queueFlag[player] = nil
end

local function rt(name: string): Runtime
	local r = runtime[name]
	if not r then
		r = { occupants = {}, deadline = nil, launching = false }
		runtime[name] = r
	end
	return r
end

-- Closest pad (across all stations) a player is currently standing on, or nil.
local function padUnderPlayer(player: Player): (QueueLayout.Station?, number?, number)
	local character = player.Character
	local hrp = character and character:FindFirstChild("HumanoidRootPart") :: BasePart?
	if not hrp then
		return nil, nil, math.huge
	end
	if player:GetAttribute(Zones.TRAINING_ATTR) == true then
		return nil, nil, math.huge
	end
	-- Deliberately NOT excluding players with the garage open. InGarage is client-asserted, so letting
	-- it release a pad would hand the client a lever to hold a matchmaking slot indefinitely. Being
	-- matched out of the showroom is handled where it belongs: ZoneService revokes the garage flag on
	-- entering a match, and the client's Garage transition owner tears the room down on that.
	-- In an active match (instancing): not available to matchmake.
	local matchId = player:GetAttribute("MatchId")
	if typeof(matchId) == "string" and matchId ~= "" then
		return nil, nil, math.huge
	end
	local pos = hrp.Position
	local bestStation, bestPad, bestDist = nil, nil, math.huge
	for _, station in stations do
		for _, pad in station.pads do
			if math.abs(pos.Y - pad.center.Y) <= PAD_Y_BAND then
				local dx, dz = pos.X - pad.center.X, pos.Z - pad.center.Z
				local d2 = dx * dx + dz * dz
				local radius = pad.radius or PAD_RADIUS
				if d2 <= radius * radius and d2 < bestDist then
					bestStation, bestPad, bestDist = station, pad.index, d2
				end
			end
		end
	end
	return bestStation, bestPad, bestDist
end

-- Recompute every station's occupancy from current player positions. Each player claims their
-- single nearest pad; per pad the nearest `teamSize` players fill the team (overflow is dropped).
local function recomputeOccupancy()
	for _, station in stations do
		rt(station.name).occupants = {}
	end
	type Claim = { uid: number, dist: number }
	local byPad: { [string]: { Claim } } = {}
	local meta: { [string]: { station: string, pad: number, teamSize: number } } = {}
	for _, player in Players:GetPlayers() do
		local station, padIndex, dist = padUnderPlayer(player)
		local queued = station ~= nil
		if queueFlag[player] ~= queued then
			ZoneService.setFlag(player, Zones.QUEUE_ATTR, queued)
			queueFlag[player] = player:GetAttribute(Zones.QUEUE_ATTR) == true
		end
		if station and padIndex then
			local key = station.name .. "#" .. padIndex
			if not byPad[key] then
				byPad[key] = {}
				meta[key] = { station = station.name, pad = padIndex, teamSize = station.teamSize }
			end
			table.insert(byPad[key], { uid = player.UserId, dist = dist })
		end
	end
	for key, claims in byPad do
		table.sort(claims, function(a, b)
			return a.dist < b.dist
		end)
		local m = meta[key]
		local team: { number } = {}
		for i = 1, math.min(#claims, m.teamSize) do
			table.insert(team, claims[i].uid)
		end
		rt(m.station).occupants[m.pad] = team
	end
end

local function occupantCount(station: QueueLayout.Station): number
	local n = 0
	for _, team in rt(station.name).occupants do
		n += #team
	end
	return n
end

-- Full = every pad has its full team (all slots taken).
local function isFull(station: QueueLayout.Station): boolean
	if #station.pads == 0 then
		return false
	end
	local occ = rt(station.name).occupants
	for _, pad in station.pads do
		local team = occ[pad.index]
		if not team or #team < station.teamSize then
			return false
		end
	end
	return true
end

local function stationPlayers(station: QueueLayout.Station): { Player }
	local players: { Player } = {}
	for _, team in rt(station.name).occupants do
		for _, uid in team do
			local p = Players:GetPlayerByUserId(uid)
			if p then
				table.insert(players, p)
			end
		end
	end
	return players
end

local function buildTeleportData(station: QueueLayout.Station)
	local r = rt(station.name)
	-- One pad = one team, in pad order.
	local teams: { { number } } = {}
	local expected: { number } = {}
	for _, pad in station.pads do
		local team = r.occupants[pad.index]
		if team and #team > 0 then
			table.insert(teams, table.clone(team))
			for _, uid in team do
				table.insert(expected, uid)
			end
		end
	end

	-- Per-user, not one id for the party: the Match funnel starts on the pad in THIS place and
	-- finishes on the match server, and a shared id would merge every party member's run into one.
	-- String keys: TeleportData is JSON-serialised across the teleport, which would turn a numeric
	-- key into a string anyway.
	local funnelSessions: { [string]: string } = {}
	for _, p in stationPlayers(station) do
		funnelSessions[tostring(p.UserId)] = Analytics.sessionId(p, "Match") or Analytics.beginSession(p, "Match")
	end

	return {
		mode = station.mode,
		teamSize = station.teamSize,
		expectedUserIds = expected,
		teams = teams,
		funnelSessions = funnelSessions,
	}
end

local function launch(station: QueueLayout.Station)
	local r = rt(station.name)
	if r.launching then
		return
	end
	r.launching = true

	local players: { Player } = stationPlayers(station)
	local data = buildTeleportData(station)
	for _, p in players do
		Analytics.funnel(p, "Match", "TeleportIssued", { teamSize = station.teamSize })
	end

	-- Run the match IN-LOBBY (MatchManager arenas, no teleport) when there's no match place configured
	-- OR in Studio (which can't reserve a server). The short delay lets the party mount their karts +
	-- leave the pads (excluded from occupancy once they carry a MatchId) before the station re-evaluates.
	-- A LIVE server with MatchPlaceId set reserves + teleports below instead.
	local targetPlace = MatchmakingConfig.MatchPlaceId
	if targetPlace == nil or targetPlace == 0 or RunService:IsStudio() then
		-- Announced ONCE per server, not per launch: with MatchPlaceId unset this branch is every
		-- match, and "why did nobody teleport?" has no other answer in the log. MatchmakingService
		-- already warns for the same condition on its own path.
		if not warnedInLobbyFallback then
			warnedInLobbyFallback = true
			warn(string.format("[LobbyQueueService] running matches IN-LOBBY (no teleport): %s. Set MatchmakingConfig.MatchPlaceId to teleport to a reserved server.",
				if RunService:IsStudio() then "Studio can't reserve servers" else "MatchmakingConfig.MatchPlaceId is 0/unset"))
		end
		-- No teleport on this path, so nothing else will report the arrival.
		for _, p in players do
			Analytics.funnel(p, "Match", "MatchArrived", { teamSize = station.teamSize })
		end
		MatchManager:Begin({ players = players, teams = data.teams })
		task.delay(2, function()
			r.launching = false
			r.deadline = nil
		end)
		return
	end

	task.spawn(function()
		local ok, code = pcall(function()
			return TeleportService:ReserveServer(targetPlace)
		end)
		if not ok or type(code) ~= "string" then
			warn(string.format("[LobbyQueueService] ReserveServer(%d) failed for station %q (%d player(s)) — party stays in the lobby and the countdown restarts: %s",
				targetPlace, station.name, #players, tostring(code)))
			r.launching = false
			r.deadline = nil
			return
		end
		local opts = Instance.new("TeleportOptions")
		opts.ReservedServerAccessCode = code
		opts:SetTeleportData(data)
		local tpOk, err = pcall(function()
			TeleportService:TeleportAsync(targetPlace, players, opts)
		end)
		if not tpOk then
			warn(string.format("[LobbyQueueService] TeleportAsync(%d) failed for station %q (%d player(s)) — party stays in the lobby and the countdown restarts: %s",
				targetPlace, station.name, #players, tostring(err)))
			r.launching = false
			r.deadline = nil
		end
	end)
end

local function snapshot(): { [string]: any }
	local payload: { [string]: any } = {}
	for _, station in stations do
		local r = rt(station.name)
		local pads: { [number]: { number } } = {}
		for i = 1, #station.pads do
			pads[i] = r.occupants[i] or {}
		end
		local countdown: number? = nil
		if r.deadline then
			countdown = math.max(0, math.ceil(r.deadline - os.clock()))
		end
		payload[station.name] = {
			capacity = #station.pads * station.teamSize,
			count = occupantCount(station),
			teamCount = #station.pads,
			teamSize = station.teamSize,
			countdown = countdown,
			pads = pads, -- pads[i] = { userId, ... } (the team standing on pad i)
		}
	end
	return payload
end

-- Public read of the current per-station occupancy (the Duels leaderboard renders 1v1 stations).
function LobbyQueueService.GetSnapshot(): { [string]: any }
	return snapshot()
end

local function tick()
	recomputeOccupancy()
	for _, station in stations do
		local r = rt(station.name)
		local full = isFull(station)
		if full and not r.launching then
			if not r.deadline then
				r.deadline = os.clock() + COUNTDOWN_SECONDS
				for _, p in stationPlayers(station) do
					Analytics.funnel(p, "Match", "QueueFull", { teamSize = station.teamSize })
				end
			elseif os.clock() >= r.deadline then
				launch(station)
			end
		elseif not full then
			r.deadline = nil
		end
	end

	local snap = snapshot()
	-- Re-render (server-authoritative screens + teleporters) only when something changed.
	local key = game:GetService("HttpService"):JSONEncode(snap)
	if key ~= lastBroadcast then
		lastBroadcast = key
		QueueDisplay.apply(snap)
		Network:FireAllClients("QueueSnapshot", snap) -- client VS HUD reads this
	end
end

function LobbyQueueService:Init() end

function LobbyQueueService:Start()
	-- Only the hub (lobby / Studio) matchmakes; reserved match servers skip the pads.
	if not MatchService:IsHubServer() then
		return
	end

	-- Recursive: the queue rig moved (Workspace.Lobby."QUEUE 1".Queues); find it wherever it lives.
	local queueRoot = workspace:FindFirstChild("QUEUE 1", true)
	local queuesFolder = queueRoot and queueRoot:FindFirstChild("Queues")
	stations = QueueLayout.allStations(queuesFolder)
	if #stations == 0 then
		warn("[LobbyQueueService] no queue stations found under \"QUEUE 1\".Queues")
		return
	end

	-- Build the server-authoritative screens + teleporters once; replicates to all clients.
	QueueDisplay.build(stations)

	for _, p in Players:GetPlayers() do
		trackQueueFlag(p)
	end
	Players.PlayerAdded:Connect(trackQueueFlag)
	Players.PlayerRemoving:Connect(untrackQueueFlag)

	local acc = 0
	RunService.Heartbeat:Connect(function(dt)
		acc += dt
		if acc < POLL_INTERVAL then
			return
		end
		acc = 0
		tick()
	end)
end

return LobbyQueueService
