--@title: LobbyQueueService
--[[@description:
	Pad-based matchmaking. Each "Queue <mode> <n>" station has N stand pads; a player
	standing on a pad claims a slot (walking off releases it). When every pad in a
	station is occupied, a short countdown runs and then the party is teleported to a
	reserved match server with TeleportData (teamSize / expectedUserIds / teams) that
	MatchService ingests on arrival. In Studio (no TeleportService) it logs the launch
	instead so the queue flow is still testable.

	Remotes:
		QueueState (S->C) snapshot: { [stationName] = { capacity, count, countdown, pads = { [i]=userId } } }
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TeleportService = game:GetService("TeleportService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)
local QueueLayout = require(Shared.QueueLayout)
local MatchService = require(script.Parent.MatchService)

local POLL_INTERVAL = 0.25
local PAD_RADIUS = 7 -- XZ studs from pad center to count as "standing on it"
local PAD_Y_BAND = 8 -- vertical tolerance (HRP sits above the pad top)
local COUNTDOWN_SECONDS = 5

local LobbyQueueService = {}

local stations: { QueueLayout.Station } = {}
-- Per-station runtime: occupancy padIndex->userId, and countdown deadline.
type Runtime = { occupants: { [number]: number }, deadline: number?, launching: boolean }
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
	local pos = hrp.Position
	local bestStation, bestPad, bestDist = nil, nil, math.huge
	for _, station in stations do
		for _, pad in station.pads do
			if math.abs(pos.Y - pad.center.Y) <= PAD_Y_BAND then
				local dx, dz = pos.X - pad.center.X, pos.Z - pad.center.Z
				local d2 = dx * dx + dz * dz
				if d2 <= PAD_RADIUS * PAD_RADIUS and d2 < bestDist then
					bestStation, bestPad, bestDist = station, pad.index, d2
				end
			end
		end
	end
	return bestStation, bestPad, bestDist
end

-- Recompute every station's occupancy from current player positions. Closest player wins
-- a contested pad.
local function recomputeOccupancy()
	for _, station in stations do
		rt(station.name).occupants = {}
	end
	-- padKey -> { userId, dist } so a closer player evicts a farther one.
	local claims: { [string]: { uid: number, dist: number, station: string, pad: number } } = {}
	for _, player in Players:GetPlayers() do
		local station, padIndex, dist = padUnderPlayer(player)
		if station and padIndex then
			local key = station.name .. "#" .. padIndex
			local prev = claims[key]
			if not prev or dist < prev.dist then
				claims[key] = { uid = player.UserId, dist = dist, station = station.name, pad = padIndex }
			end
		end
	end
	for _, c in claims do
		rt(c.station).occupants[c.pad] = c.uid
	end
end

local function occupantCount(station: QueueLayout.Station): number
	local n = 0
	for _ in rt(station.name).occupants do
		n += 1
	end
	return n
end

local function buildTeleportData(station: QueueLayout.Station)
	local padCount = #station.pads
	local teamMap = QueueLayout.teamAssignment(padCount, station.teamCount)
	local r = rt(station.name)

	local teamsById: { [number]: { number } } = {}
	local expected: { number } = {}
	for padIndex, uid in r.occupants do
		table.insert(expected, uid)
		local teamId = teamMap[padIndex] or padIndex
		teamsById[teamId] = teamsById[teamId] or {}
		table.insert(teamsById[teamId], uid)
	end

	local teams: { { number } } = {}
	local maxTeam = 0
	for _, members in teamsById do
		table.insert(teams, members)
		maxTeam = math.max(maxTeam, #members)
	end
	-- FFA (teamCount == padCount) => teamSize 1; otherwise players-per-team.
	local teamSize = if station.teamCount >= padCount then 1 else maxTeam

	return {
		mode = station.mode,
		teamSize = teamSize,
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
	for _, uid in r.occupants do
		local p = Players:GetPlayerByUserId(uid)
		if p then
			table.insert(players, p)
		end
	end
	local data = buildTeleportData(station)

	if RunService:IsStudio() then
		warn(string.format(
			"[LobbyQueueService] (Studio) would teleport %d player(s) to a %s match | teamSize=%d teams=%d",
			#players, station.mode, data.teamSize, #data.teams
		))
		task.delay(2, function()
			r.launching = false
			r.deadline = nil
		end)
		return
	end

	task.spawn(function()
		local ok, code = pcall(function()
			return TeleportService:ReserveServer(game.PlaceId)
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
			TeleportService:TeleportAsync(game.PlaceId, players, opts)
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
		local pads: { [number]: number } = {}
		for i = 1, #station.pads do
			pads[i] = r.occupants[i] or 0
		end
		local countdown: number? = nil
		if r.deadline then
			countdown = math.max(0, math.ceil(r.deadline - os.clock()))
		end
		payload[station.name] = {
			capacity = #station.pads,
			count = occupantCount(station),
			countdown = countdown,
			pads = pads,
		}
	end
	return payload
end

local function tick()
	recomputeOccupancy()
	for _, station in stations do
		local r = rt(station.name)
		local full = #station.pads > 0 and occupantCount(station) == #station.pads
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
	-- Re-broadcast whenever occupancy/countdown changed (cheap JSON-less compare via tostring).
	local key = game:GetService("HttpService"):JSONEncode(snap)
	if key ~= lastBroadcast then
		lastBroadcast = key
		Network:FireAllClients("QueueState", snap)
	end
end

function LobbyQueueService:Init()
	Network.getRemoteEvent("QueueState")
end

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
		print(string.format("[LobbyQueueService] station %q mode=%s pads=%d teams=%d",
			s.name, s.mode, #s.pads, s.teamCount))
	end

	-- New joiner gets the current board immediately.
	Players.PlayerAdded:Connect(function(player)
		task.wait(1)
		Network:FireClient("QueueState", player, snapshot())
	end)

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
