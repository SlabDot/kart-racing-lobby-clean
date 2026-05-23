--@title: RoundService
--@author: wharkk
--@date: 04/23/26
--[[@description:
	Top level game loop. Drives an endless state machine:

	  Intermission  - wait for MinPlayers then sit idle a few seconds
	  Voting        - pick candidate maps and open a transferable vote
	  Loading       - unload previous map, load the winner, spawn a
	                  kart for each player on top of their SpawnX
	                  part, then fire KartDriveEnable(false) per
	                  driver (KartPhysics respects it and zeros
	                  throttle/steer input) so karts fall under
	                  gravity to the floor but nobody can roll off
	                  the line before the countdown finishes
	  Countdown     - HUD countdown 3, 2, 1, GO
	  Racing        - fire KartDriveEnable(true) per driver, start
	                  lap counting, run for the full MaxRaceTime;
	                  winner is whoever has the most laps when the
	                  buzzer hits
	  PostRace      - pay out coins (winner gets Rewards.WinnerCoins,
	                  everyone else who completed MinLapsForPayout+
	                  laps gets Rewards.LoserCoins), broadcast the
	                  scoreboard, and MAP_UNLOAD_LEAD_TIME seconds
	                  before the map disappears despawn all karts
	                  and pivot every player back to
	                  Workspace.Lobby.GameLogic.LobbySpawnLocation

	Vote candidates rotate through every C(mapCount, VoteCandidateCount)
	combination in random order before any trio repeats. With 4 maps
	and 3 slots that means the 4 possible trios each show exactly
	once per cycle before reshuffling.

	The player's equipped kart is used when RoundService auto-spawns karts 
	at race start; otherwise the FALLBACK_KART entry is used.

	Remotes:
		RoundPhase (S->C)      { phase, duration, data }
		Countdown (S->C)       count (3, 2, 1; 0 means GO)
		Scoreboard (S->C)      results: { ResultEntry }
		KartDriveEnable (S->C) enabled (per driver, flips client gate)
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Shared
local Config = ReplicatedStorage.Config

local Network = require(Shared.Network)
local Enums = require(Shared.Enums)
local MapConfig = require(Config.MapConfig)
local RoundConfig = require(Config.RoundConfig)
local Rewards = require(Config.Rewards)

local MapService = require(script.Parent.MapService)
local VotingService = require(script.Parent.VotingService)
local LapService = require(script.Parent.LapService)
local KartService = require(script.Parent.KartService)
local DataService = require(script.Parent.DataService)

local FALLBACK_KART = "Default"
local MAP_UNLOAD_LEAD_TIME = 1
local OWNERSHIP_PROPAGATION_DELAY = 0.2

local RoundService = {}

local usedCombinations: { [string]: boolean } = {}
local lobbySpawn: BasePart? = nil

local function broadcastPhase(phase: string, duration: number?, data: any?)
	Network:FireAllClients("RoundPhase", {
		phase = phase,
		duration = duration,
		data = data,
	})
end

local function shuffle<T>(list: { T })
	for i = #list, 2, -1 do
		local j = math.random(1, i)
		list[i], list[j] = list[j], list[i]
	end
end

local function nChooseK(n: number, k: number): number
	local r = 1
	for i = 1, k do
		r = r * (n - i + 1) / i
	end
	return math.floor(r + 0.5)
end

local function canonicalKey(subset: { string }): string
	local sorted = table.clone(subset)
	table.sort(sorted)
	return table.concat(sorted, "|")
end

local function pickCandidates(allMaps: { string }): { string }
	local k = math.min(RoundConfig.VoteCandidateCount, #allMaps)

	if #allMaps <= k then
		local copy = table.clone(allMaps)
		shuffle(copy)
		return copy
	end

	local totalCombos = nChooseK(#allMaps, k)
	local used = 0
	for _ in usedCombinations do
		used += 1
	end
	if used >= totalCombos then
		usedCombinations = {}
	end

	for _ = 1, 200 do
		local pool = table.clone(allMaps)
		shuffle(pool)
		local subset = {}
		for i = 1, k do
			table.insert(subset, pool[i])
		end
		local key = canonicalKey(subset)
		if not usedCombinations[key] then
			usedCombinations[key] = true
			return subset
		end
	end

	local pool = table.clone(allMaps)
	shuffle(pool)
	local subset = {}
	for i = 1, k do
		table.insert(subset, pool[i])
	end
	return subset
end

local function waitForMinPlayers()
	while #Players:GetPlayers() < RoundConfig.MinPlayers do
		task.wait(1)
	end
end

local function setKartsDriving(enabled: boolean)
	local karts = workspace:FindFirstChild("Karts")
	if not karts then
		return
	end

	for _, kart in karts:GetChildren() do
		if not kart:IsA("Model") then
			continue
		end
		local body = kart:FindFirstChild("Body")
		if not (body and body:IsA("BasePart")) then
			continue
		end
		local owner = KartService:GetOwner(kart)
		if enabled then
			body:SetNetworkOwner(owner)
		else
			body:SetNetworkOwner(nil)
		end
	end

	-- When unlocking, give ownership a moment to settle before firing the
	-- drive enable; otherwise the client starts writing the LinearVelocity
	-- constraint while the server snapshot is still authoritative and the
	-- kart rubber-bands at race start.
	if enabled then
		task.wait(OWNERSHIP_PROPAGATION_DELAY)
	end

	for _, kart in karts:GetChildren() do
		if not kart:IsA("Model") then
			continue
		end
		local owner = KartService:GetOwner(kart)
		if owner then
			Network:FireClient("KartDriveEnable", owner, enabled)
		end
	end
end

local function teleportToLobby(players: { Player })
	if not lobbySpawn then
		warn(`[{script.Name}]: teleportToLobby skipped - lobbySpawn was not resolved at Init`)
		return
	end
	local pivot = lobbySpawn.CFrame

	for _, player in players do
		local character = player.Character
		if not character then
			continue
		end

		local humanoid = character:FindFirstChildOfClass("Humanoid")
		if humanoid then
			humanoid.Sit = false
		end

		character:PivotTo(pivot)
	end
end

local function spawnKartsAtMap(players: { Player }): { Player }
	local spawnParts = MapService:GetSpawnParts()
	local spawned: { Player } = {}

	for index, player in players do
		local part = spawnParts[index] or spawnParts[1]
		if not part then
			continue
		end

		local floorCFrame = part.CFrame + Vector3.new(0, part.Size.Y / 2, 0)
		local choice = DataService:Get(player, "EquippedKart") or FALLBACK_KART
		if KartService:SpawnFor(player, choice, floorCFrame) then
			table.insert(spawned, player)
		end
	end

	return spawned
end

local function awardCoins(results: { any })
	for _, entry in results do
		if entry.lap < Rewards.MinLapsForPayout then
			continue
		end
		local player = Players:GetPlayerByUserId(entry.userId)
		if not player then
			continue
		end
		local amount = if entry.position == 1 then Rewards.WinnerCoins else Rewards.LoserCoins
		DataService:Increment(player, "Coins", amount)
	end
end

local function runRacingPhase(players: { Player }, mapName: string): { any }
	setKartsDriving(true)
	LapService:StartRace(mapName, players)
	broadcastPhase(Enums.Phase.Racing, RoundConfig.MaxRaceTime, { mapName = mapName })

	task.wait(RoundConfig.MaxRaceTime)

	local results = LapService:GetResults()
	LapService:EndRace()
	return results
end

local function runRound()
	broadcastPhase(Enums.Phase.Intermission, RoundConfig.IntermissionTime)
	waitForMinPlayers()
	task.wait(RoundConfig.IntermissionTime)

	local allMaps = MapConfig.GetAll()
	if #allMaps == 0 then
		warn(`[{script.Name}]: no maps configured in MapConfig`)
		task.wait(5)
		return
	end

	local candidates = pickCandidates(allMaps)
	broadcastPhase(Enums.Phase.Voting, RoundConfig.VoteTime, { candidates = candidates })
	VotingService:OpenVote(candidates, RoundConfig.VoteTime)
	task.wait(RoundConfig.VoteTime)
	local winner = VotingService:Close()
	if not winner then
		winner = candidates[math.random(1, #candidates)]
	end

	broadcastPhase(Enums.Phase.Loading, RoundConfig.LoadingTime, { mapName = winner })
	KartService:DespawnAll()
	MapService:Load(winner)
	local participants = spawnKartsAtMap(Players:GetPlayers())
	setKartsDriving(false)
	task.wait(RoundConfig.LoadingTime)

	broadcastPhase(Enums.Phase.Countdown, RoundConfig.CountdownTime, { mapName = winner })
	for i = RoundConfig.CountdownTime, 1, -1 do
		Network:FireAllClients("Countdown", i)
		task.wait(1)
	end
	Network:FireAllClients("Countdown", 0)

	local results = runRacingPhase(participants, winner)
	awardCoins(results)

	broadcastPhase(Enums.Phase.PostRace, RoundConfig.PostRaceTime, { mapName = winner })
	Network:FireAllClients("Scoreboard", results)
	task.wait(math.max(0, RoundConfig.PostRaceTime - MAP_UNLOAD_LEAD_TIME))

	KartService:DespawnAll()
	task.delay(0.1, function()
		teleportToLobby(Players:GetPlayers())
	end)
	
	task.wait(MAP_UNLOAD_LEAD_TIME)

	MapService:Unload()
end

function RoundService:Init()
	Network.getRemoteEvent("RoundPhase")
	Network.getRemoteEvent("Countdown")
	Network.getRemoteEvent("Scoreboard")
	Network.getRemoteEvent("KartDriveEnable")

	local maybeSpawn = workspace:FindFirstChild("LobbySpawnLocation", true)
	if maybeSpawn and maybeSpawn:IsA("BasePart") then
		lobbySpawn = maybeSpawn
	else
		warn(`[{script.Name}]: Workspace.Lobby.GameLogic.LobbySpawnLocation missing; post-race teleport disabled`)
	end
end

function RoundService:Start()
	task.spawn(function()
		while true do
			local ok, err = pcall(runRound)
			if not ok then
				warn(`[{script.Name}]: round error: {err}`)
				task.wait(2)
			end
		end
	end)
end

return RoundService
