--@title: RoundService
--@author: Catalinz9
--@date: 04/23/26
--[[@description:
	Top-level game loop: an endless Intermission -> Voting -> Loading -> Countdown
	-> Racing -> PostRace state machine. Karts spawn locked (KartDriveEnable(false))
	through Loading/Countdown so nobody rolls off the line, then unlock for Racing.
	PostRace pays out coins, broadcasts the scoreboard, and teleports everyone back
	to the lobby. Vote candidates rotate through every C(maps, VoteCandidateCount)
	combination before any repeats. Auto-spawn uses the player's equipped kart, else
	FALLBACK_KART.

	Remotes:
		RoundPhase (S->C)      { phase, duration, data }
		Countdown (S->C)       count (3, 2, 1; 0 means GO)
		Scoreboard (S->C)      results: { ResultEntry }
		KartDriveEnable (S->C) enabled (per driver, flips client gate)
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.Shared
local Config = ReplicatedStorage.Config
local Services = ServerScriptService.Services

local Network = require(Shared.Network)
local Enums = require(Shared.Enums)
local MapConfig = require(Config.MapConfig)
local RoundConfig = require(Config.RoundConfig)
local Rewards = require(Config.Rewards)
local Progression = require(Config.Progression)

local MapService = require(Services.Map.MapService)
local QuestService = require(Services.QuestService)
local VotingService = require(script.Parent.VotingService)
local LapService = require(script.Parent.LapService)
local MatchService = require(script.Parent.MatchService)
local KartService = require(Services.KartService.Main)
local DataService = require(Services.DataService)
local AdminVehicleSwap = require(Services.AdminVehicleSwap)

local FALLBACK_KART = "Default"
local MAP_UNLOAD_LEAD_TIME = 1

local RoundService = {}

local usedCombinations: { [string]: boolean } = {}
local lobbySpawn: BasePart? = nil
local currentPhase: string = Enums.Phase.Intermission
local currentPhaseDuration: number? = nil
local currentPhaseData: any = nil
local currentPhaseSetAt: number = os.clock()

-- Current round's team assignment, set at spawn. participantSpawnFloor holds each
-- player's start-pad floor CFrame for the death-respawn fallback.
local currentTeamOf: { [Player]: number } = {}
local currentTeams: { [number]: { Player } } = {}
local currentTeamSize: number = 0
local participantSpawnFloor: { [Player]: CFrame } = {}

local function teamTag(teamId: number): string
	return "T" .. teamId
end

local function broadcastPhase(phase: string, duration: number?, data: any?)
	currentPhase = phase
	currentPhaseDuration = duration
	currentPhaseData = data
	currentPhaseSetAt = os.clock()
	Network:FireAllClients("RoundPhase", {
		phase = phase,
		duration = duration,
		data = data,
	})
end

-- Late-join catch-up: phase broadcasts aren't replayed by Roblox, so a client
-- that joins mid-phase would see nothing until the NEXT transition (up to a full
-- race later). The client asks once its controllers are bound; we reply on the
-- same RoundPhase remote with the REMAINING duration so countdowns line up.
local function syncPhaseToPlayer(player: Player)
	local remaining: number? = nil
	if currentPhaseDuration then
		remaining = math.max(0, currentPhaseDuration - (os.clock() - currentPhaseSetAt))
	end
	Network:FireClient("RoundPhase", player, {
		phase = currentPhase,
		duration = remaining,
		data = currentPhaseData,
	})
	-- The voting UI runs on VotingService's own OpenVote remote; replay that too.
	VotingService:SyncTo(player)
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
		if kart:IsA("Model") then
			KartService:SetLockedForRound(kart, not enabled)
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

-- Assign teams, then spawn each player's kart grouped by team (teammates land on
-- adjacent pads) and stamp the team tag. Records the assignment + start floors.
local function spawnKartsAtMap(players: { Player }): { Player }
	local spawnParts = MapService:GetSpawnParts()
	local spawned: { Player } = {}

	local teamOf, teams = MatchService:AssignTeams(players)
	currentTeamOf = teamOf
	currentTeams = teams
	currentTeamSize = MatchService:GetTeamSize()
	table.clear(participantSpawnFloor)

	-- Team order so teammates get neighbouring pads.
	local ordered: { Player } = {}
	local teamIds: { number } = {}
	for teamId in teams do
		table.insert(teamIds, teamId)
	end
	table.sort(teamIds)
	for _, teamId in teamIds do
		for _, player in teams[teamId] do
			table.insert(ordered, player)
		end
	end

	-- One kart per pad, capped at MaxPlayers. Extra players sit the round out.
	local cap = math.min(RoundConfig.MaxPlayers or #spawnParts, #spawnParts)
	for index, player in ordered do
		if index > cap then
			break
		end
		local part = spawnParts[index]
		if not part then
			continue
		end

		local floorCFrame = part.CFrame + Vector3.new(0, part.Size.Y / 2, 0)
		participantSpawnFloor[player] = floorCFrame
		local choice = DataService:Get(player, "EquippedKart") or FALLBACK_KART
		local model = KartService:SpawnFor(player, choice, floorCFrame)
		if model then
			model:SetAttribute("TeamId", teamTag(teamOf[player] or index))
			table.insert(spawned, player)
		end
	end

	return spawned
end

-- Team score = summed laps scaled by (configured size / members still present), so
-- a team isn't punished when a teammate quits. FFA (size <= 1) is just most laps.
-- Equal scores (the COMMON case with a lap goal — every finisher has LapGoal laps)
-- tie-break on the team's best finishing position, so first across the line wins
-- rather than table iteration order.
-- Returns the per-team scores and the winning team id (nil if none scored).
local function computeTeamScores(results: { any }): ({ [number]: { score: number, laps: number, present: number } }, number?)
	local effectiveSize = math.max(1, currentTeamSize)
	local lapByTeam: { [number]: number } = {}
	local bestPosByTeam: { [number]: number } = {}
	for _, entry in results do
		local player = Players:GetPlayerByUserId(entry.userId)
		local teamId = player and currentTeamOf[player]
		if teamId then
			lapByTeam[teamId] = (lapByTeam[teamId] or 0) + entry.lap
			local pos = tonumber(entry.position) or math.huge
			bestPosByTeam[teamId] = math.min(bestPosByTeam[teamId] or math.huge, pos)
		end
	end

	local scores: { [number]: { score: number, laps: number, present: number } } = {}
	for teamId, members in currentTeams do
		local present = 0
		for _, p in members do
			if p.Parent == Players then present += 1 end
		end
		local laps = lapByTeam[teamId] or 0
		local score = if present > 0 then laps * (effectiveSize / present) else 0
		scores[teamId] = { score = score, laps = laps, present = present }
	end

	local bestId: number? = nil
	local bestScore = -1
	local bestPos = math.huge
	for teamId, s in scores do
		local pos = bestPosByTeam[teamId] or math.huge
		if s.score > bestScore or (s.score == bestScore and pos < bestPos) then
			bestScore = s.score
			bestPos = pos
			bestId = teamId
		end
	end
	-- Nobody scored a lap: no winner (everyone gets the loser payout path).
	if bestScore <= 0 then
		return scores, nil
	end
	return scores, bestId
end

-- Tag each result with its team, pay out coins (winning team WinnerCoins, others
-- who raced enough LoserCoins, plus FinishBonus for hitting the lap goal), and
-- persist Wins/Races. Stamps entry.coins so the client win screen can show the
-- payout. Returns the winning team id. Mutates `results`.
local function scoreAndAward(results: { any }): number?
	local scores, winningTeamId = computeTeamScores(results)

	for _, entry in results do
		local player = Players:GetPlayerByUserId(entry.userId)
		local teamId = player and currentTeamOf[player]
		entry.teamId = teamId
		entry.teamScore = teamId and scores[teamId] and scores[teamId].score or nil
		entry.won = teamId ~= nil and teamId == winningTeamId

		if not player then continue end
		DataService:Increment(player, "Races", 1)
		if entry.won then
			DataService:Increment(player, "Wins", 1)
		end

		-- XP: every lap pays, finishing and winning stack on top. Level-ups are
		-- applied here (server-authoritative); the win screen reads entry.xp /
		-- entry.newLevel for its "+XP" and "LEVEL UP" lines.
		local xpGain = entry.lap * (Rewards.XPPerLap or 0)
		if entry.finished then
			xpGain += Rewards.XPFinish or 0
		end
		if entry.won then
			xpGain += Rewards.XPWin or 0
		end
		entry.xp = xpGain
		if xpGain > 0 then
			local level = tonumber(DataService:Get(player, "Level")) or 1
			local xp = tonumber(DataService:Get(player, "XP")) or 0
			local newLevel, newXp, gained = Progression.grant(level, xp, xpGain)
			DataService:Set(player, "XP", newXp)
			if gained > 0 then
				DataService:Set(player, "Level", newLevel)
				entry.newLevel = newLevel
				-- Level-up Volts drop, per level gained (separate from the race payout
				-- below so it pays even on a 0-lap MinLapsForPayout miss).
				local levelVolts = (Rewards.LevelUpVolts or 0) * gained
				if levelVolts > 0 then
					entry.levelVolts = levelVolts
					DataService:Increment(player, "Coins", levelVolts)
				end
			end
		end

		if entry.lap < Rewards.MinLapsForPayout then
			entry.coins = 0
			continue
		end
		local amount = if entry.won then Rewards.WinnerCoins else Rewards.LoserCoins
		if entry.finished then
			amount += Rewards.FinishBonus or 0
		end
		entry.coins = amount
		DataService:Increment(player, "Coins", amount)
	end

	return winningTeamId
end

-- Re-spawn a participant's kart mid-race after a death (auto-spawn is off, so they
-- otherwise strand on-foot). Last on-road pose, fallback to their start pad.
local function respawnRacerAfterDeath(player: Player, character: Model)
	if not character:FindFirstChild("HumanoidRootPart") then
		character:WaitForChild("HumanoidRootPart", 5)
	end
	if player.Parent ~= Players or player.Character ~= character then return end

	local target = KartService:GetLastRoadCFrame(player) or participantSpawnFloor[player]
	if not target then return end

	local model = KartService:SpawnFor(player, nil, target)
	if model and currentTeamOf[player] then
		model:SetAttribute("TeamId", teamTag(currentTeamOf[player]))
	end
end

local function runRacingPhase(players: { Player }, mapName: string): { any }
	setKartsDriving(true)
	LapService:StartRace(mapName, players)
	broadcastPhase(Enums.Phase.Racing, RoundConfig.MaxRaceTime, { mapName = mapName })

	-- Watch for mid-race deaths and put racers back in a kart on the track.
	local racing = true
	local conns: { RBXScriptConnection } = {}
	for _, player in players do
		table.insert(conns, player.CharacterAdded:Connect(function(character)
			if not racing then return end
			task.spawn(respawnRacerAfterDeath, player, character)
		end))
	end

	-- MaxRaceTime is the hard cap; the race ends early once every racer has hit
	-- the lap goal, or FinishGraceTime after the first finisher (stragglers rank
	-- by laps). Abandonment also ends it: every racer gone, or — in team mode —
	-- the entire opposition gone (no point driving out the clock unopposed; the
	-- remaining team takes the win via team scoring). Poll cheap server state.
	local deadline = os.clock() + RoundConfig.MaxRaceTime
	while os.clock() < deadline do
		task.wait(0.25)
		if LapService:IsRaceComplete() then
			break
		end
		local firstAt = LapService:FirstFinishAt()
		if firstAt and os.clock() - firstAt >= RoundConfig.FinishGraceTime then
			break
		end
		local present = 0
		local teamCount = 0
		local teamsSeen: { [number]: true } = {}
		for _, p in players do
			if p.Parent == Players then
				present += 1
				local t = currentTeamOf[p]
				if t and not teamsSeen[t] then
					teamsSeen[t] = true
					teamCount += 1
				end
			end
		end
		if present == 0 then
			break -- race abandoned
		end
		if currentTeamSize >= 2 and teamCount <= 1 then
			break -- whole opposing team left; FFA (size <= 1) is exempt so solo runs finish
		end
	end

	racing = false
	for _, c in conns do c:Disconnect() end

	local results = LapService:GetResults()
	LapService:EndRace()
	return results
end

local function runRound()
	-- A crashed previous round (pcall in Start) can skip its cleanup; make sure a
	-- stale map rescue plane never harasses the lobby.
	KartService:SetFallRescueY(nil)
	broadcastPhase(Enums.Phase.Intermission, RoundConfig.IntermissionTime)
	waitForMinPlayers()
	task.wait(RoundConfig.IntermissionTime)

	local allMaps = MapConfig.GetAll()
	if #allMaps == 0 then
		warn(`[{script.Name}]: no maps configured in MapConfig`)
		task.wait(5)
		return
	end

	-- DEV FAST-PATH: a configured ForcedMap skips the vote ceremony and loads that
	-- map straight away (solo auto-play). Clear RoundConfig.ForcedMap to restore
	-- the normal candidates → vote → winner flow.
	local winner: string
	local forced = RoundConfig.ForcedMap
	if type(forced) == "string" and #forced > 0 then
		winner = forced
	else
		local candidates = pickCandidates(allMaps)
		broadcastPhase(Enums.Phase.Voting, RoundConfig.VoteTime, { candidates = candidates })
		VotingService:OpenVote(candidates, RoundConfig.VoteTime)
		task.wait(RoundConfig.VoteTime)
		winner = VotingService:Close() or candidates[math.random(1, #candidates)]
	end

	broadcastPhase(Enums.Phase.Loading, RoundConfig.LoadingTime, { mapName = winner })
	KartService:DespawnAll()
	local mapModel = MapService:Load(winner)
	if not mapModel then
		-- No usable map under Assets.Maps; bail this round cleanly (loop restarts at
		-- Intermission) rather than race with no ground.
		warn(`[{script.Name}]: map '{winner}' failed to load; skipping round`)
		teleportToLobby(Players:GetPlayers())
		broadcastPhase(Enums.Phase.Intermission, RoundConfig.IntermissionTime)
		task.wait(RoundConfig.IntermissionTime)
		return
	end
	-- Rescue plane just under the loaded map: driving off the track recovers in
	-- ~a second instead of falling to FallenPartsDestroyHeight.
	KartService:SetFallRescueY(MapService:GetFallRescueY())
	local participants = spawnKartsAtMap(Players:GetPlayers())
	setKartsDriving(false)
	task.wait(RoundConfig.LoadingTime)

	broadcastPhase(Enums.Phase.Countdown, RoundConfig.CountdownTime, { mapName = winner })
	for i = RoundConfig.CountdownTime, 1, -1 do
		Network:FireAllClients("Countdown", i)
		task.wait(1)
	end
	-- RESERVED (race SFX, wire later): client should SoundKit.play("Go", …) on
	-- this Countdown==0 GO. Sounds are already authored in Shared.SoundLibrary:
	--   "Go" → here · "Lap" → LapService lap-complete · "Finish" → Scoreboard below
	--   "Coin" → coin pickup. Play them client-side off these broadcasts.
	Network:FireAllClients("Countdown", 0)

	local results = runRacingPhase(participants, winner)
	scoreAndAward(results)
	-- Daily quest progress rides the same result rows (races/laps/wins).
	for _, entry in results do
		local p = Players:GetPlayerByUserId(entry.userId)
		if p then
			QuestService.AddRaceResult(p, entry)
		end
	end

	broadcastPhase(Enums.Phase.PostRace, RoundConfig.PostRaceTime, { mapName = winner })
	-- RESERVED (race SFX, wire later): client should SoundKit.play("Finish", …) on Scoreboard.
	Network:FireAllClients("Scoreboard", results)
	task.wait(math.max(0, RoundConfig.PostRaceTime - MAP_UNLOAD_LEAD_TIME))

	AdminVehicleSwap.restoreAll()
	KartService:DespawnAll()
	task.delay(0.1, function()
		teleportToLobby(Players:GetPlayers())
	end)
	
	task.wait(MAP_UNLOAD_LEAD_TIME)

	KartService:SetFallRescueY(nil)
	MapService:Unload()
end

function RoundService:Init()
	Network.getRemoteEvent("RoundPhase")
	Network.getRemoteEvent("Countdown")
	Network.getRemoteEvent("Scoreboard")
	Network.getRemoteEvent("KartDriveEnable")
	Network.getRemoteEvent("RoundPhaseSyncRequest")
	Network.OnServerEvent("RoundPhaseSyncRequest"):Connect(syncPhaseToPlayer)

	local maybeSpawn = workspace:FindFirstChild("LobbySpawnLocation", true)
	if maybeSpawn and maybeSpawn:IsA("BasePart") then
		lobbySpawn = maybeSpawn
	else
		warn(`[{script.Name}]: Workspace.Lobby.GameLogic.LobbySpawnLocation missing; post-race teleport disabled`)
	end
end

function RoundService:Start()
	-- Out-of-race respawns land in the lobby, not the world spawn. SpawnLocation
	-- lobby pads get the engine-native RespawnLocation; a plain Part lobby spawn
	-- falls back to the CharacterAdded pivot below. Restricted to non-race phases
	-- so mid-race death recovery (respawnRacerAfterDeath) keeps full control.
	local function bindLobbyRespawn(player: Player)
		if lobbySpawn and lobbySpawn:IsA("SpawnLocation") then
			player.RespawnLocation = lobbySpawn
		end
		player.CharacterAdded:Connect(function(character)
			if not lobbySpawn then return end
			if currentPhase == Enums.Phase.Racing
				or currentPhase == Enums.Phase.Loading
				or currentPhase == Enums.Phase.Countdown then
				return
			end
			task.defer(function()
				if player.Character ~= character then return end
				local root = character:FindFirstChild("HumanoidRootPart") or character:WaitForChild("HumanoidRootPart", 5)
				if root and character.Parent then
					character:PivotTo((lobbySpawn :: BasePart).CFrame + Vector3.new(0, 4, 0))
				end
			end)
		end)
	end
	Players.PlayerAdded:Connect(bindLobbyRespawn)
	for _, p in Players:GetPlayers() do
		bindLobbyRespawn(p)
	end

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
