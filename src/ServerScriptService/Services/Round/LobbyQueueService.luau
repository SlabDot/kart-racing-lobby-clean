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
local MatchService = require(script.Parent.MatchService)
local QueueDisplay = require(script.Parent.QueueDisplay)
local MatchManager = require(script.Parent.MatchManager)
local MatchmakingConfig = require(Config.MatchmakingConfig)

local POLL_INTERVAL = 0.25
local PAD_RADIUS = 7 -- XZ studs from pad center to count as "standing on it"
local PAD_Y_BAND = 8 -- vertical tolerance (HRP sits above the pad top)
local COUNTDOWN_SECONDS = 5

local LobbyQueueService = {}

local stations: { QueueLayout.Station } = {}
-- Per-station runtime: each pad holds a TEAM (a list of userIds, up to station.teamSize), plus a
-- countdown deadline. One pad = one team.
type Runtime = { occupants: { [number]: { number } }, deadline: number?, launching: boolean }
local runtime: { [string]: Runtime } = {}
local lastBroadcast: string? = nil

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
	if player:GetAttribute("InTraining") == true then
		return nil, nil, math.huge
	end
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

	return {
		mode = station.mode,
		teamSize = station.teamSize,
		expectedUserIds = expected,
		teams = teams,
	}
end

local function launch(station: QueueLayout.Station)
	local r = rt(station.name)
	if r.launching then
		return
	end
	r.launching = true

	local players: { Player } = {}
	for _, team in r.occupants do
		for _, uid in team do
			local p = Players:GetPlayerByUserId(uid)
			if p then
				table.insert(players, p)
			end
		end
	end
	local data = buildTeleportData(station)

	-- MatchPlaceId unset = in-lobby (instanced) matchmaking: run the match RIGHT HERE as a layer
	-- on the shared map (no teleport). The short delay lets the party mount their karts + leave
	-- the pads (and they're excluded from occupancy once they carry a MatchId) before the station
	-- re-evaluates. Set MatchmakingConfig.MatchPlaceId to switch to the reserved-server path below.
	local targetPlace = MatchmakingConfig.MatchPlaceId
	if targetPlace == nil or targetPlace == 0 then
		MatchManager:Begin({ players = players, teams = data.teams })
		task.delay(2, function()
			r.launching = false
			r.deadline = nil
		end)
		return
	end

	if RunService:IsStudio() then
		warn(string.format(
			"[LobbyQueueService] (Studio) would teleport %d player(s) to place %d for a %s match | teamSize=%d teams=%d",
			#players, targetPlace, station.mode, data.teamSize, #data.teams
		))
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
			warn("[LobbyQueueService] ReserveServer failed: " .. tostring(code))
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
			warn("[LobbyQueueService] Teleport failed: " .. tostring(err))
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

	local queueRoot = workspace:FindFirstChild("QUEUE 1")
	local queuesFolder = queueRoot and queueRoot:FindFirstChild("Queues")
	stations = QueueLayout.allStations(queuesFolder)
	if #stations == 0 then
		warn("[LobbyQueueService] no queue stations found under Workspace.QUEUE 1.Queues")
		return
	end
	for _, s in stations do
		print(string.format("[LobbyQueueService] station %q mode=%s pads=%d teamSize=%d (cap=%d)",
			s.name, s.mode, #s.pads, s.teamSize, #s.pads * s.teamSize))
	end

	-- Build the server-authoritative screens + teleporters once; replicates to all clients.
	QueueDisplay.build(stations)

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
