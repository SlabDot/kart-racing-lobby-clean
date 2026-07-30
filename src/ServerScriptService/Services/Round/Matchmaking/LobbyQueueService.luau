--@title: LobbyQueueService
--[[@description:
	Pad-based matchmaking. Each "Queue <mode> <n>" station has N stand pads; a player
	standing on a pad claims a slot (walking off releases it). When every pad in a
	station is occupied, a short countdown runs and the party is handed to MatchLaunch,
	which decides between a reserved match server and running it here. This module owns
	occupancy and the countdown; it does not know how a match starts.

	The per-station occupancy snapshot ({ [stationName] = { capacity, count, countdown,
	pads = { [i]=userId } } }) drives QueueDisplay, which renders the station screens +
	teleporters server-side (built once, replicated to every client).
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local QueueLayout = require(Shared.QueueLayout)
local Network = require(Shared.Network)
local Zones = require(Shared.Zones)
local Import = require(script:FindFirstAncestor("Services").Import)
local MatchService = Import("MatchService")
local QueueDisplay = Import("QueueDisplay")
local MatchLaunch = Import("MatchLaunch")
local MatchmakingService = Import("MatchmakingService")
local ZoneService = Import("ZoneService")
local Analytics = Import("Analytics")

local POLL_INTERVAL = 0.25
local PAD_RADIUS = 7 -- XZ studs from pad center to count as "standing on it"
local PAD_Y_BAND = 8 -- vertical tolerance (HRP sits above the pad top)
local COUNTDOWN_SECONDS = 5
-- Cap on how long a launched station stays latched waiting for its party to leave (see launch).
local LAUNCH_RELEASE_TIMEOUT = 30

local LobbyQueueService = {}

local stations: { QueueLayout.Station } = {}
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
	-- Already queued in the Play menu: the ticket wins and the pad releases them. Holding both would
	-- commit one player to two matchmaking flows, and each can launch a match on its own.
	if MatchmakingService.HasTicket(player.UserId) then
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

local function launch(station: QueueLayout.Station)
	local r = rt(station.name)
	if r.launching then
		return
	end
	r.launching = true

	local players = stationPlayers(station)
	-- One pad = one team, in pad order.
	local teams: { { number } } = {}
	for _, pad in station.pads do
		local team = r.occupants[pad.index]
		if team and #team > 0 then
			table.insert(teams, table.clone(team))
		end
	end

	MatchLaunch.start({
		players = players,
		teams = teams,
		modeId = station.mode,
		teamSize = station.teamSize,
	}, function(ok, reason)
		if not ok then
			warn(string.format("[LobbyQueueService] station %q could not launch (%d player(s)): %s — the countdown restarts",
				station.name, #players, tostring(reason)))
			r.launching = false
			r.deadline = nil
			return
		end
		-- Hold the latch until the party is actually off the pads, whichever way they left (a
		-- teleport removes them; an in-lobby match gives them a MatchId, which drops them from
		-- occupancy). Releasing it right away would let the station fire a SECOND launch for players
		-- who are still standing there mid-handoff; never releasing it killed the station for the
		-- rest of the server's life, since `tick` only launches while `not launching`.
		task.spawn(function()
			local deadline = os.clock() + LAUNCH_RELEASE_TIMEOUT
			repeat
				task.wait(1)
			until #stationPlayers(station) == 0 or os.clock() > deadline
			r.launching = false
			r.deadline = nil
		end)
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
