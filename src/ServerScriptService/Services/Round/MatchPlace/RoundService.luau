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

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Services = ServerScriptService.Services

local Network = require(Shared.Network)
local Log = require(Shared.Log)
local Enums = require(Shared.Enums)
local MatchScene = require(Shared.MatchScene)
local AbilitySweep = require(Shared.Abilities.Util.AbilitySweep)
local MapConfig = require(Config.MapConfig)
local RoundConfig = require(Config.RoundConfig)
local Rewards = require(Config.Rewards)
local Progression = require(Config.Progression)

local Import = require(script:FindFirstAncestor("Services").Import)
local MapService = Import("MapService")
local PlayerReset = Import("PlayerReset")
local GridCamera = Import("GridCamera")
local QuestService = Import("QuestService")
local VotingService = Import("VotingService")
local ShowcasePrep = Import("ShowcasePrep")
local LapService = Import("LapService")
local MatchService = Import("MatchService")
local KartProgress = Import("KartProgress")
local ItemStats = Import("ItemStatsService")
local KartWager = Import("KartWager")
local KartService = require(Services.KartService.Main)
local DataService = Import("DataService")
local AdminVehicleSwap = Import("AdminVehicleSwap")
local Analytics = Import("Analytics")
local AnalyticsConfig = require(Config.AnalyticsConfig)

local FUNNEL_STEP_BY_PHASE = {
	[Enums.Phase.Selection] = "GridSelection",
	[Enums.Phase.Racing] = "RaceStart",
	[Enums.Phase.PostRace] = "ResultsSeen",
}

local FALLBACK_KART = "Default"
local MAP_UNLOAD_LEAD_TIME = 1

local RoundService = {}

-- Dev overrides for the admin chat commands (/skip, /endrace, /fastwin — see KartService/
-- AdminCommands), read by holdPhase and the racing loop. Each is consumed by whatever acts on it, so
-- PostRace still plays in full after a rushed race.
RoundService.dev = { skip = false, rush = false, endRace = false, winnerId = nil :: number? }
RoundService.isRunning = false -- true only where the loop below actually spawned; the commands route on it
local dev = RoundService.dev

-- task.wait(duration) that /skip or /fastwin can cut short. false = it was cut.
local function holdPhase(duration: number): boolean
	local deadline = os.clock() + duration
	while os.clock() < deadline do
		if dev.skip or dev.rush then
			dev.skip = false
			return false
		end
		task.wait(0.1)
	end
	return true
end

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
-- The model skin each player actually RACED, captured at spawn so a post-race unequip can't dodge
-- losing it. Only read when the round turns out to be a 1v1 (see settleDuel).
local participantSpawnModelSkin: { [Player]: string } = {}

local function teamTag(teamId: number): string
	return "T" .. teamId
end

-- AssignTeams hands every player their own team index in FFA (scoring needs distinct ids), but that
-- must not reach the kart as a tag: clients read TeamId for allies/colour and would paint each racer
-- as their own team.
local function teamAttrFor(player: Player): string
	if currentTeamSize <= 1 then return "FFA" end
	local id = currentTeamOf[player]
	return if id then teamTag(id) else "FFA"
end

local function broadcastPhase(phase: string, duration: number?, data: any?)
	currentPhase = phase
	currentPhaseDuration = duration
	currentPhaseData = data
	currentPhaseSetAt = os.clock()
	local funnelStep = FUNNEL_STEP_BY_PHASE[phase]
	if funnelStep then
		local mapName = if typeof(data) == "table" then data.mapName else nil
		for _, p in Players:GetPlayers() do
			Analytics.funnel(p, "Match", funnelStep, { mapName = mapName })
		end
	end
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
	-- Replay the lobby counts so a fresh client's loading screen shows the right target.
	Network:FireClient("MatchInfo", player, {
		required = MatchService:GetRequiredPlayers(),
		current = #Players:GetPlayers(),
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
		return MapConfig.OrderBallot(copy)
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
			return MapConfig.OrderBallot(subset)
		end
	end

	local pool = table.clone(allMaps)
	shuffle(pool)
	local subset = {}
	for i = 1, k do
		table.insert(subset, pool[i])
	end
	return MapConfig.OrderBallot(subset)
end

-- Broadcast the pre-round lobby state (players present vs. needed) so the client
-- loading screen can show "waiting for players (x/N)". `required` comes from
-- MatchService (TeleportData when UseTeleportPlayerCount is set, else MinPlayers).
local function broadcastMatchInfo()
	Network:FireAllClients("MatchInfo", {
		required = MatchService:GetRequiredPlayers(),
		current = #Players:GetPlayers(),
	})
end

local function waitForMinPlayers()
	broadcastMatchInfo()
	while #Players:GetPlayers() < MatchService:GetRequiredPlayers() do
		if dev.skip or dev.rush then
			dev.skip = false
			break
		end
		task.wait(1)
		broadcastMatchInfo()
	end
end

local function setKartsDriving(enabled: boolean)
	for _, kart in MatchScene.eachKart() do
		if kart:IsA("Model") then
			KartService:SetLockedForRound(kart, not enabled)
		end
	end
end

-- StreamingEnabled streams content around each player's character; during Selection the character
-- is still in the lobby, so the just-loaded map by the grid never reaches the client and the
-- selection camera would frame empty space. Pointing ReplicationFocus at a grid part streams the
-- track in there instead. nil restores the default (character-centred) focus once karts spawn.
local function setStreamFocus(part: BasePart?)
	for _, player in Players:GetPlayers() do
		player.ReplicationFocus = part
	end
end

local function teleportToLobby(players: { Player })
	if not lobbySpawn then
		warn(`[{script.Name}]: teleportToLobby skipped - lobbySpawn was not resolved at Init`)
		return
	end
	-- +4Y lift matches the other lobby-return paths, and zeroing velocity stops momentum
	-- retained from the kart carrying a single PivotTo through the floor/geometry.
	local pivot = lobbySpawn.CFrame + Vector3.new(0, 4, 0)

	for _, player in players do
		local character = player.Character
		if not character then
			continue
		end

		PlayerReset.apply(player)

		local humanoid = character:FindFirstChildOfClass("Humanoid")
		if humanoid then
			humanoid.Sit = false
		end

		character:PivotTo(pivot)
		local root = character:FindFirstChild("HumanoidRootPart")
		if root and root:IsA("BasePart") then
			root.AssemblyLinearVelocity = Vector3.zero
		end
	end
end

-- The start-grid camera pose + grid centre, framing the loaded map so the client match view
-- (MatchViewController) reads over the real spawn instead of a flat backdrop. Checkpoint1 gives
-- the down-track heading. Both nil if the map has no pads (client stays on the sky view).
local function buildGridCamera(): (CFrame?, Vector3?)
	local _, _, gameLogic = MapService:GetCurrent()
	return GridCamera.compute(MapService:GetSpawnParts(), gameLogic)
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
	table.clear(participantSpawnModelSkin)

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

	-- Face every kart DOWN THE TRACK, not however the spawn pad happens to be rotated. Pad
	-- authoring is inconsistent across maps, which left karts spawning sideways/backwards. Kart
	-- forward is local -X (see MathUtil.forwardFromYaw), so we build the spawn CFrame with
	-- +X = -trackForward. Shared resolver aims at Checkpoint1 → LapDetection → pad, so it matches
	-- the grid camera and works on maps with no checkpoints (UnderwaterMap).
	local _, _, gameLogic = MapService:GetCurrent()
	local gridForward = GridCamera.trackForward(spawnParts, gameLogic)
	local function spawnCFrameFor(part: BasePart): CFrame
		local top = part.Position + Vector3.new(0, part.Size.Y / 2, 0)
		if gridForward then
			local up = Vector3.yAxis
			local plusX = -gridForward -- kart forward is -X, so local +X = -trackForward
			return CFrame.fromMatrix(top, plusX, up, plusX:Cross(up))
		end
		return part.CFrame + Vector3.new(0, part.Size.Y / 2, 0)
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

		local floorCFrame = spawnCFrameFor(part)
		participantSpawnFloor[player] = floorCFrame
		local choice = DataService:Get(player, "EquippedKart") or FALLBACK_KART
		participantSpawnModelSkin[player] = KartWager.racedSkin(DataService, player, choice)
		local model = KartService:SpawnFor(player, choice, floorCFrame)
		if model then
			model:SetAttribute("TeamId", teamAttrFor(player))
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

-- 1v1 stake: a two-player round with one racer per side is a duel, so the loser's personal kart (if
-- they were driving one of their own) goes to the winner. Runs after scoreAndAward, which is what
-- sets entry.won. Any other roster shape stakes nothing.
local function settleDuel(results: { any })
	local teamCount = 0
	for _ in currentTeams do
		teamCount += 1
	end
	if not KartWager.duelShape(#results, teamCount, currentTeamSize, 0) then
		return
	end
	for _, entry in results do
		local player = Players:GetPlayerByUserId(entry.userId)
		entry.racedModelSkin = player and participantSpawnModelSkin[player]
	end
	KartWager.settleFromResults(results)
end

-- Tag each result with its team, pay out coins (winning team WinnerCoins, others
-- who raced enough LoserCoins, plus FinishBonus for hitting the lap goal), and
-- persist Wins/Races. Stamps entry.coins so the client win screen can show the
-- payout. Returns the winning team id. Mutates `results`.
local function scoreAndAward(results: { any }, mapName: string?): number?
	local scores, winningTeamId = computeTeamScores(results)

	for _, entry in results do
		local player = Players:GetPlayerByUserId(entry.userId)
		local teamId = player and currentTeamOf[player]
		entry.teamId = teamId
		entry.teamScore = teamId and scores[teamId] and scores[teamId].score or nil
		entry.won = teamId ~= nil and teamId == winningTeamId

		if not player then continue end
		DataService:Increment(player, "Races", 1)
		DataService:Increment(player, "Laps", entry.lap or 0)
		Analytics.funnel(player, "Match", "RaceFinish")
		if entry.finished then
			Analytics.onboarding(player, "FirstRaceFinish")
		end
		if entry.won then
			DataService:Increment(player, "Wins", 1)
			DataService:Increment(player, "WinStreak", 1)
		else
			DataService:Set(player, "WinStreak", 0)
		end

		-- "Most Played" tallies for the profile card: the map, the kart raced + each equipped ability.
		if type(mapName) == "string" and mapName ~= "" then
			DataService:Increment(player, { "MapPlays", mapName }, 1)
		end
		local kartId = DataService:Get(player, "EquippedKart")
		if type(kartId) == "string" and kartId ~= "" then
			DataService:Increment(player, { "KartPlays", kartId }, 1)
			local kl = KartProgress.accrue(DataService, player, kartId, entry.won)
			if kl then
				entry.kartXp = kl.xpGain
				entry.kartLevel = kl.level
				entry.kartLevelsGained = kl.levelsGained
				entry.kartVolts = kl.volts
			end
		end
		local abilities = DataService:Get(player, "EquippedAbilities")
		if type(abilities) == "table" then
			for _, abilityId in abilities do
				if type(abilityId) == "string" and abilityId ~= "" then
					DataService:Increment(player, { "AbilityPlays", abilityId }, 1)
				end
			end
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
				Analytics.levelUp(player, AnalyticsConfig.LevelScope.Account, newLevel)
				-- Level-up Volts drop, per level gained (separate from the race payout
				-- below so it pays even on a 0-lap MinLapsForPayout miss).
				local levelVolts = (Rewards.LevelUpVolts or 0) * gained
				if levelVolts > 0 then
					entry.levelVolts = levelVolts
					DataService:Increment(player, "Coins", levelVolts)
					Analytics.earnedVolts(player, levelVolts, AnalyticsConfig.Transaction.LevelUp)
				end
			end
		end

		if entry.lap < Rewards.MinLapsForPayout then
			entry.coins = 0
			continue
		end
		-- Off the profile rather than MonetizationService:HasGamepass, which can fall back to a web
		-- call; this runs per player at the end of every race.
		local vip = DataService:Get(player, { "OwnedGamepasses", "VIP", "owned" }) == true
		local mult = if vip then (Rewards.VipPayoutMultiplier or 1) else 1
		local tier = if vip then "vip" else "std"
		local base = math.floor((if entry.won then Rewards.WinnerCoins else Rewards.LoserCoins) * mult)
		local bonus = math.floor((if entry.finished then (Rewards.FinishBonus or 0) else 0) * mult)
		entry.coins = base + bonus
		DataService:Increment(player, "Coins", entry.coins)
		-- Must match Match.payout's economy events exactly (same transactions, same sku, map as a
		-- custom field) -- the two places feed one dashboard.
		Analytics.earnedVolts(player, base, AnalyticsConfig.Transaction.RacePayout, nil, { mapName, tier })
		if bonus > 0 then
			Analytics.earnedVolts(player, bonus, AnalyticsConfig.Transaction.FinishBonus, nil, { mapName, tier })
		end
	end

	-- Garage stat sheet, in a pass of its own: the loop above `continue`s past the payout for a racer
	-- under MinLapsForPayout, and their race still counts on the sheet. Reads entry.coins/levelVolts,
	-- so it has to run after all of them are stamped.
	for _, entry in results do
		local player = Players:GetPlayerByUserId(entry.userId)
		if player then
			ItemStats.recordRace(player, DataService:Get(player, "EquippedKart"), DataService:Get(player, "EquippedAbilities"), entry)
		end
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

	-- Charged to the Unstuck clock; see the matching note in Match.respawnRacer.
	local owed = KartService:RecoveryCooldownRemaining(player)
	if owed > 0 then
		task.wait(owed)
		if player.Parent ~= Players or player.Character ~= character then return end
	end

	local target = KartService:GetLastRoadCFrame(player) or participantSpawnFloor[player]
	if not target then return end

	local model = KartService:SpawnFor(player, nil, target)
	KartService:StampRecovery(player)
	if model then
		model:SetAttribute("TeamId", teamAttrFor(player))
	end
end

local function runRacingPhase(players: { Player }, mapName: string): { any }
	setKartsDriving(true)
	-- No-op unless the volt rush event is on (see VoltDropConfig).
	local _, mapRoot = MapService:GetCurrent()
	Import("VoltDropService").onRaceStart(mapRoot)
	LapService:StartRace(mapName, players)
	broadcastPhase(Enums.Phase.Racing, RoundConfig.MaxRaceTime, { mapName = mapName })

	-- Lazy: AbilityService pulls in LapService, so a top-level require here risks a load cycle.
	local AbilityService = Import("AbilityService")
	for _, player in players do
		AbilityService.recordRaceLoadout(player)
	end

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
		if LapService:IsRaceComplete() or dev.endRace or dev.rush then
			break
		end
		if dev.skip then
			dev.skip = false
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
	dev.endRace = false -- consumed: what follows is the result presentation, which /endrace wants to SEE
	dev.rush = false
	for _, c in conns do c:Disconnect() end

	local results = LapService:GetResults()
	LapService:EndRace()

	-- /endrace <player>: promote them to P1. The team score is driven by LAPS, so a forced win off an
	-- unraced lap needs one credited or scoreAndAward would find no winner at all.
	local forced = dev.winnerId
	dev.winnerId = nil
	if forced then
		local bestLap = 0
		for _, entry in results do
			bestLap = math.max(bestLap, entry.lap or 0)
		end
		for i, entry in results do
			if entry.userId == forced then
				entry.lap = bestLap + 1
				table.remove(results, i)
				table.insert(results, 1, entry)
				break
			end
		end
		for i, entry in results do
			entry.position = i
		end
	end
	return results
end

-- ===== Winner cinematic (PostRace) =====
-- Side-by-side spacing of the winning karts in the hero line (spawn-grid fallback).
local SHOWCASE_SPACING = 9
-- Podium tier offsets (in the Showcase marker's local frame) when a map provides a
-- GameLogic.Showcase marker but no explicit P1/P2/P3 slot parts. X = sideways (right),
-- Y = raised height (world up), Z = back (away from the camera/anchor forward). Rank 1
-- is centred + highest; 2 left, 3 right; 4+ fan out along a back row at ground level.
-- Y values rest the kart pivot ~2.7 studs (pivot-to-wheel) above each step top; step
-- tops are at +3 / +2 / +1 above the marker's ground plane, matching the authored
-- podium geometry. Tune these together with the podium model if a kart floats/sinks.
local KART_REST = 2.7
local PODIUM_OFFSETS: { [number]: Vector3 } = {
	[1] = Vector3.new(0, 3 + KART_REST, 0),
	[2] = Vector3.new(-8, 2 + KART_REST, 1.5),
	[3] = Vector3.new(8, 1 + KART_REST, 1.5),
}
local PODIUM_BACKROW_SPACING = 8
local PODIUM_BACKROW_DEPTH = 6
-- Victory celebration id every winner gets for now. Maps to a VictoryConfig entry on
-- the client (anim + VFX). Per-player / random selection can replace this later.
local DEFAULT_CELEBRATION = "cheer"
-- Grace between firing WinnerShowcase (clients release their local kart control)
-- and the server planting the hero pose, so the authoritative anchored Body
-- CFrame is what the now-frozen clients see — not a frame the driver still owned.
local SHOWCASE_FREEZE_LEAD = 0.25

-- VICTORY / DEFEAT banner before the podium: quiet beat, banner, then the cinematic once it has
-- cleared. Mirrors Match's constants — keep the two in step (BannerConfig hold + 0.91s of motion).
local RESULT_BANNER_DELAY = 0.35
local RESULT_BANNER_LEAD = 2.9

-- Tiered podium slot for `rank` (1-based, 1 = highest finisher among the winners),
-- facing the camera. Used when a map has a GameLogic.Showcase marker but no explicit
-- P1/P2/P3 slot parts. Karts sit AT the tier height — the map's podium geometry is
-- what they rest on.
local function podiumCFrame(anchor: CFrame, rank: number): CFrame
	local o = PODIUM_OFFSETS[rank]
	if not o then
		-- 4+ winners (big team): fan out along a back row at ground level.
		local backIdx = rank - 3
		local side = if backIdx % 2 == 1 then -1 else 1
		local mag = math.ceil(backIdx / 2) * PODIUM_BACKROW_SPACING
		o = Vector3.new(side * mag, KART_REST, PODIUM_BACKROW_DEPTH)
	end
	local pos = anchor.Position
		+ anchor.RightVector * o.X
		+ Vector3.new(0, o.Y, 0)
		- anchor.LookVector * o.Z
	return CFrame.lookAt(pos, pos + anchor.LookVector)
end

-- Compute the hero formation: where each winning kart should sit, plus the payload
-- the clients need to drive the orbit camera + banner. Does NOT move karts yet
-- (see stageWinnerKarts) so we can freeze clients first. Returns nil when nobody won.
--
-- Placement priority: (1) a per-map Workspace.CurrentMap.GameLogic.Showcase marker —
-- if it has explicit child parts P1..Pn those ARE the rank slots; otherwise its CFrame
-- anchors a computed tiered podium. (2) Fallback: the start-grid hero line (legacy).
local function buildShowcase(results: { any }, winningTeamId: number?): any?
	if winningTeamId == nil then
		return nil
	end

	-- Winner rows, in result (finish-sorted) order, so index = finish rank.
	local winners: { any } = {}
	for _, entry in results do
		if entry.won then
			table.insert(winners, {
				name = entry.name,
				userId = entry.userId,
				teamId = entry.teamId,
				rank = #winners + 1,
				celebrationId = DEFAULT_CELEBRATION,
			})
		end
	end
	if #winners == 0 then
		return nil
	end

	-- Map ownerUserId -> kart, then order karts to match the winner (finish) order so
	-- rank 1 really is the top finisher on the podium centre.
	local kartByOwner: { [number]: Model } = {}
	for _, kart in MatchScene.eachKart() do
		local owner = kart:GetAttribute("OwnerUserId")
		if typeof(owner) == "number" then
			kartByOwner[owner] = kart
		end
	end
	local winningKarts: { Model } = {}
	for _, w in winners do
		local k = kartByOwner[w.userId]
		if k then
			table.insert(winningKarts, k)
		end
	end

	-- Resolve the podium marker for the current map (optional).
	local _name, _map, gameLogic = MapService:GetCurrent()
	local marker = gameLogic and gameLogic:FindFirstChild("Showcase")
	local markerPart = (marker and marker:IsA("BasePart")) and marker or nil
	local slotParts: { BasePart } = {}
	if marker then
		local i = 1
		while true do
			local p = marker:FindFirstChild("P" .. i)
			if p and p:IsA("BasePart") then
				table.insert(slotParts, p)
				i += 1
			else
				break
			end
		end
	end

	-- Anchor: the marker's CFrame if present, else the start grid (avg pad + first
	-- pad facing), else the first winning kart's pose.
	local anchorCFrame: CFrame
	if markerPart then
		anchorCFrame = markerPart.CFrame
	else
		local spawnParts = MapService:GetSpawnParts()
		if #spawnParts > 0 then
			local sum = Vector3.zero
			for _, part in spawnParts do
				sum += part.Position
			end
			local center = sum / #spawnParts
			local floorY = spawnParts[1].Position.Y + spawnParts[1].Size.Y / 2
			local at = Vector3.new(center.X, floorY, center.Z)
			anchorCFrame = CFrame.lookAt(at, at + spawnParts[1].CFrame.LookVector)
		else
			local body = if #winningKarts > 0 then winningKarts[1]:FindFirstChild("Body") else nil
			if body and body:IsA("BasePart") then
				anchorCFrame = CFrame.lookAt(body.Position, body.Position + body.CFrame.LookVector)
			else
				anchorCFrame = CFrame.new()
			end
		end
	end

	-- Per-kart slot. Explicit P-parts win; else tiered podium if a marker exists; else
	-- the legacy flat hero line centred on the anchor.
	local right = anchorCFrame.RightVector
	local forward = anchorCFrame.LookVector
	local n = #winningKarts
	local placements: { { model: Model, cframe: CFrame, rank: number } } = {}
	for i, kart in winningKarts do
		local cf: CFrame
		if slotParts[i] then
			cf = slotParts[i].CFrame
		elseif marker then
			cf = podiumCFrame(anchorCFrame, i)
		else
			local off = (i - 1 - (n - 1) / 2) * SHOWCASE_SPACING
			local pos = anchorCFrame.Position + right * off
			cf = CFrame.lookAt(pos, pos + forward)
		end
		table.insert(placements, { model = kart, cframe = cf, rank = i })
	end

	-- Camera focus: the rank-1 kart's slot (raised winner), so the orbit frames the
	-- champion rather than the geometric centre.
	local focusPosition = if #placements > 0 then placements[1].cframe.Position else anchorCFrame.Position

	return {
		placements = placements,
		payload = {
			anchorCFrame = anchorCFrame,
			focusPosition = focusPosition,
			winners = winners,
			teamId = winningTeamId,
			isTeam = currentTeamSize >= 2,
			duration = RoundConfig.ShowcaseTime,
		},
	}
end

-- Plant the hero pose. Bodies are anchored (server-authoritative), so once the
-- clients have frozen their local kart views these CFrames are what everyone
-- sees. The seated riders are welded to the seats and follow the move.
local function stageWinnerKarts(showcase: any)
	for _, place in showcase.placements do
		if place.model.Parent then
			place.model:PivotTo(place.cframe)
		end
	end
end

local function runRound()
	-- A crashed previous round (pcall in Start) can skip its cleanup; make sure a
	-- stale map rescue plane never harasses the lobby.
	KartService:SetFallRescueY(nil)
	broadcastPhase(Enums.Phase.Intermission, RoundConfig.IntermissionTime)
	waitForMinPlayers()
	holdPhase(RoundConfig.IntermissionTime)

	-- Only vote on maps that actually have a loadable asset under Assets.Maps; a stale
	-- config entry (no folder) would otherwise be picked and waste the round on a failed load.
	local allMaps = {}
	for _, name in MapConfig.GetAll() do
		if MapService:Exists(name) then
			table.insert(allMaps, name)
		end
	end
	if #allMaps == 0 then
		warn(`[{script.Name}]: no loadable maps (MapConfig entries with a matching Assets.Maps folder)`)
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
		holdPhase(RoundConfig.VoteTime)
		winner = VotingService:Close() or candidates[math.random(1, #candidates)]
	end

	-- Load the winning map UP FRONT — before the loadout pick — so clients can frame the real
	-- start grid (blurred) behind the kart/ability picker instead of a flat backdrop. The map
	-- sits loaded with no karts through Selection; karts still spawn at the Loading phase below.
	-- No usable map = bail cleanly here (loop restarts at Intermission) rather than race with no
	-- ground; failing now also spares players the selection screen for a round that won't happen.
	KartService:DespawnAll()
	local mapModel = MapService:Load(winner)
	if not mapModel then
		warn(`[{script.Name}]: map '{winner}' failed to load; skipping round`)
		teleportToLobby(Players:GetPlayers())
		broadcastPhase(Enums.Phase.Intermission, RoundConfig.IntermissionTime)
		task.wait(RoundConfig.IntermissionTime)
		return
	end
	-- Camera pose + grid centre framing the grid; rides along in the phase data so the client's
	-- match view looks down the track the player is about to race (see MatchViewController). The
	-- grid centre doubles as the client's stream-readiness anchor.
	local gridCamera, gridPos = buildGridCamera()
	local gridFocus = MapService:GetSpawnParts()[1]

	-- Loadout selection: clients open the SelectionController (kart + 3 ability slots)
	-- for SelectionTime. Choices persist live through the existing KartEquipRequest /
	-- AbilityEquipRequest remotes, so spawnKartsAtMap below just reads EquippedKart /
	-- EquippedAbilities. Anyone who doesn't pick keeps their current loadout. Skipped
	-- when SelectionTime <= 0 (dev fast-path / disabled). ReplicationFocus streams the track
	-- to the lobby-bound clients so the selection camera has real geometry to frame.
	if RoundConfig.SelectionTime and RoundConfig.SelectionTime > 0 then
		setStreamFocus(gridFocus)
		broadcastPhase(Enums.Phase.Selection, RoundConfig.SelectionTime, { mapName = winner, cameraCFrame = gridCamera, gridPos = gridPos })
		holdPhase(RoundConfig.SelectionTime)
	end

	broadcastPhase(Enums.Phase.Loading, RoundConfig.LoadingTime, { mapName = winner, cameraCFrame = gridCamera, gridPos = gridPos })
	-- Rescue plane just under the loaded map: driving off the track recovers in
	-- ~a second instead of falling to FallenPartsDestroyHeight.
	KartService:SetFallRescueY(MapService:GetFallRescueY())
	local participants = spawnKartsAtMap(Players:GetPlayers())
	setKartsDriving(false)
	-- Karts (and their drivers) are on the grid now, so let streaming follow the character again.
	setStreamFocus(nil)
	holdPhase(RoundConfig.LoadingTime)

	broadcastPhase(Enums.Phase.Countdown, RoundConfig.CountdownTime, { mapName = winner })
	for i = RoundConfig.CountdownTime, 1, -1 do
		Network:FireAllClients("Countdown", i)
		if not holdPhase(1) then
			break
		end
	end
	-- RESERVED (race SFX, wire later): client should SoundKit.play("Go", …) on
	-- this Countdown==0 GO. Sounds are already authored in Shared.SoundLibrary:
	--   "Go" → here · "Lap" → LapService lap-complete · "Finish" → Scoreboard below
	--   "Coin" → coin pickup. Play them client-side off these broadcasts.
	Network:FireAllClients("Countdown", 0)

	local results = runRacingPhase(participants, winner)
	local winningTeamId = scoreAndAward(results, winner)
	settleDuel(results)
	-- Daily quest progress rides the same result rows (races/laps/wins).
	for _, entry in results do
		local p = Players:GetPlayerByUserId(entry.userId)
		if p then
			QuestService.AddRaceResult(p, entry)
		end
	end

	broadcastPhase(Enums.Phase.PostRace, RoundConfig.PostRaceTime, { mapName = winner })

	-- Legacy rounds run in the never-destroyed Lobby scene, so nothing else ever wipes their ability
	-- leftovers: end every live effect and clear that scene's VFX/SFX/Props before the podium.
	AbilitySweep.purge(nil)

	-- CS:GO-style victory cinematic: clients release local kart control, the
	-- winning karts snap into a hero line, the camera orbits them while the winner
	-- banner animates in. Then the scoreboard card replaces it. No winner (nobody
	-- scored) skips straight to the card.
	local showcase = buildShowcase(results, winningTeamId)

	-- Personal result first, per racer (never broadcast — it's "did YOU win"), then the podium once
	-- the banner has cleared. Same beat as Match's copy; the lead is the banner's whole reveal.
	task.wait(RESULT_BANNER_DELAY)
	for _, entry in results do
		local p = Players:GetPlayerByUserId(entry.userId)
		if p and p.Parent == Players then
			Network:FireClient("ShowBanner", p, { kind = if entry.won then "Victory" else "Defeat" })
		end
	end
	task.wait(RESULT_BANNER_LEAD)
	local cinematicElapsed = RESULT_BANNER_DELAY + RESULT_BANNER_LEAD

	if showcase and RoundConfig.ShowcaseTime > 0 then
		Network:FireAllClients("WinnerShowcase", showcase.payload)
		task.wait(SHOWCASE_FREEZE_LEAD)
		-- Clean each winner kart (clear lingering ability effects/scale/rigs) and
		-- sweep decoy clones BEFORE posing them, so the podium shot is pristine.
		for _, place in showcase.placements do
			ShowcasePrep.resetKart(place.model)
		end
		ShowcasePrep.sweepClones()
		local _gName, _gMap, gameLogic = MapService:GetCurrent()
		ShowcasePrep.revealPodium(gameLogic)
		stageWinnerKarts(showcase)
		-- Re-assert once mid-cinematic so any late driver frame can't leave a kart
		-- out of formation on a client that froze a beat late.
		task.delay(0.5, function()
			stageWinnerKarts(showcase)
		end)
		holdPhase(RoundConfig.ShowcaseTime)
		cinematicElapsed += SHOWCASE_FREEZE_LEAD + RoundConfig.ShowcaseTime
	end

	-- RESERVED (race SFX, wire later): client should SoundKit.play("Finish", …) on Scoreboard.
	Network:FireAllClients("Scoreboard", results)
	holdPhase(math.max(0, RoundConfig.PostRaceTime - MAP_UNLOAD_LEAD_TIME - cinematicElapsed))

	AdminVehicleSwap.restoreAll()
	KartService:DespawnAll()
	-- Legacy rounds live in the never-destroyed Lobby scene, so there's no destroyScene backstop:
	-- DespawnAll + the decoy render-step teardown + per-trap Debris cover the client props; this
	-- clears any server-side loose-fallback strays.
	MatchScene.sweepLoose()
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
	Network.getRemoteEvent("WinnerShowcase")
	-- Not fired by this loop (overtime is Match's), but the client connects it at startup and would
	-- park on a WaitForChild for a remote this place never creates.
	Network.getRemoteEvent("RaceOvertime")
	Network.getRemoteEvent("ShowBanner")
	Network.getRemoteEvent("KartDriveEnable")
	Network.getRemoteEvent("MatchInfo")
	Network.getRemoteEvent("RoundPhaseSyncRequest")
	Network.OnServerEvent("RoundPhaseSyncRequest"):Connect(syncPhaseToPlayer)

	-- The lobby spawn moved (now Workspace.Lobby.LobbySpawnLocation, a Folder holding a SpawnLocation),
	-- so search recursively and accept either the named part or the SpawnLocation inside it.
	for _, name in { "LobbySpawnLocation", "SpawnLocation" } do
		local found = workspace:FindFirstChild(name, true)
		if found and found:IsA("BasePart") then
			lobbySpawn = found
			break
		end
	end
	if not lobbySpawn then
		warn(`[{script.Name}]: no LobbySpawnLocation/SpawnLocation BasePart in Workspace; post-race teleport disabled`)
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

	-- Keep clients' loading-screen lobby counts live as players come and go.
	Players.PlayerAdded:Connect(broadcastMatchInfo)
	Players.PlayerRemoving:Connect(function()
		-- PlayerRemoving fires before the player leaves the list; discount them.
		Network:FireAllClients("MatchInfo", {
			required = MatchService:GetRequiredPlayers(),
			current = math.max(0, #Players:GetPlayers() - 1),
		})
	end)

	-- Hub vs match server: the public lobby never auto-races (players matchmake on the
	-- queue pads, which teleport parties to reserved match servers). Only a reserved
	-- match server (or Studio) runs the round loop.
	if not MatchService:ShouldRunRaceLoop() then
		Log.print(`[{script.Name}]: lobby/hub server — race loop disabled (queue pads matchmake)`)
		return
	end

	RoundService.isRunning = true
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
