--@title: Match
--[[@description:
	One instanced race ("layer") on the shared map: spawns a queue-formed party onto the shared
	spawn grid (karts inherit the player's MatchId so clients only see/collide their own layer),
	runs Loading → Countdown → Racing → PostRace, tracks laps via a per-match LapTracker, pays out,
	then despawns and returns players to the lobby. All round/lap network events are fired to THIS
	match's members only (FireClient), so the existing race HUD controllers work per-layer with no
	changes. Closure-table handle (no metatables), driven by MatchManager. Map is shared + already
	loaded; this never loads/unloads it.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Services = ServerScriptService.Services

local Network = require(Shared.Network)
local Enums = require(Shared.Enums)
local RoundConfig = require(Config.RoundConfig)
local Rewards = require(Config.Rewards)
local Progression = require(Config.Progression)
local MapService = require(Services.Map.MapService)
local KartService = require(Services.KartService.Main)
local DataService = require(Services.DataService)
local MatchLayer = require(Shared.MatchLayer)
local MatchScene = require(Shared.MatchScene)
local LapTracker = require(script.Parent.LapTracker)
local BotDriver = require(script.Parent.BotDriver)

local FALLBACK_KART = "Default"

local Match = {}

-- id: unique layer string; players: the party; mapName: shared map; teams: { { userId } };
-- onEnd(self): called when the match is fully torn down; botCount: AI racers to fill the grid.
function Match.new(id: string, players: { Player }, mapName: string, teams: { { number } }, onEnd: (any) -> (), botCount: number?)
	local self = { id = id }
	local fillBots = botCount or 0

	local teamOf: { [number]: number } = {}
	for ti, team in teams do
		for _, uid in team do
			teamOf[uid] = ti
		end
	end

	-- Each racer's start-pad floor, for the on-death respawn (so a fall/death isn't a DNF).
	local spawnFloors: { [number]: CFrame } = {}

	local function members(): { Player }
		local out = {}
		for _, p in players do
			if p.Parent == Players then
				table.insert(out, p)
			end
		end
		return out
	end

	local function send(remoteName: string, payload: any)
		for _, p in members() do
			Network:FireClient(remoteName, p, payload)
		end
	end

	local function phase(name: string, duration: number?, data: any?)
		send("RoundPhase", { phase = name, duration = duration, data = data })
	end

	local function setLayer(active: boolean)
		for _, p in players do
			p:SetAttribute(MatchLayer.VIEW_ATTR, if active then id else "")
			p:SetAttribute(MatchLayer.KART_ATTR, if active then id else "") -- read by kart spawn
		end
	end

	local function lockMyKarts(locked: boolean)
		local folder = MatchScene.kartsFolder(id) -- this match's own scene Karts folder
		if not folder then
			return
		end
		for _, kart in folder:GetChildren() do
			if kart:IsA("Model") then
				KartService:SetLockedForRound(kart, locked)
			end
		end
	end

	local function spawnGrid()
		local pads = MapService:GetSpawnParts()
		local ordered = {}
		for _, p in players do
			table.insert(ordered, p)
		end
		table.sort(ordered, function(a, b)
			return (teamOf[a.UserId] or 99) < (teamOf[b.UserId] or 99)
		end)
		local placed = 0
		for i, p in ordered do
			local pad = pads[i]
			if not pad then
				break -- more players than pads: extras sit out
			end
			local floor = pad.CFrame + Vector3.new(0, pad.Size.Y / 2, 0)
			spawnFloors[p.UserId] = floor
			local kartId = DataService:Get(p, "EquippedKart") or FALLBACK_KART
			local model = KartService:SpawnFor(p, kartId, floor)
			if model then
				model:SetAttribute("TeamId", "T" .. tostring(teamOf[p.UserId] or i))
				KartService:SetLockedForRound(model, true)
			end
			placed += 1
		end
		-- Fill the rest of the grid with AI racers, held on the line until the countdown's GO.
		if fillBots > 0 then
			BotDriver.spawnOnPads(id, pads, placed + 1, fillBots, true)
		end
	end

	-- Put a racer back in a kart after a mid-race death (last on-road pose, else start pad), so
	-- they keep racing instead of being stranded / pulled to the lobby. MatchId is still set on
	-- the player, so the new kart re-inherits the layer.
	local function respawnRacer(player: Player, character: Model)
		if not character:FindFirstChild("HumanoidRootPart") then
			character:WaitForChild("HumanoidRootPart", 5)
		end
		if player.Parent ~= Players or player.Character ~= character then
			return
		end
		local target = KartService:GetLastRoadCFrame(player) or spawnFloors[player.UserId]
		if not target then
			return
		end
		local model = KartService:SpawnFor(player, nil, target)
		if model then
			model:SetAttribute("TeamId", "T" .. tostring(teamOf[player.UserId] or 0))
		end
	end

	local function despawnAll()
		for _, p in players do
			KartService:DespawnFor(p)
		end
	end

	local function returnToLobby()
		local spawn: BasePart? = nil
		for _, name in { "LobbySpawnLocation", "SpawnLocation" } do
			local found = workspace:FindFirstChild(name, true)
			if found and found:IsA("BasePart") then
				spawn = found
				break
			end
		end
		if not spawn then
			return
		end
		for _, p in players do
			local char = p.Character
			if char then
				local hum = char:FindFirstChildOfClass("Humanoid")
				if hum then
					hum.Sit = false
				end
				char:PivotTo(spawn.CFrame + Vector3.new(0, 4, 0))
			end
		end
	end

	local function payout(results: { any })
		local winnerTeam = results[1] and teamOf[results[1].userId]
		for _, entry in results do
			local p = Players:GetPlayerByUserId(entry.userId)
			if not p then
				continue
			end
			DataService:Increment(p, "Races", 1)
			local won = winnerTeam ~= nil and teamOf[entry.userId] == winnerTeam
			entry.won = won
			if won then
				DataService:Increment(p, "Wins", 1)
				DataService:Increment(p, "WinStreak", 1)
			else
				DataService:Set(p, "WinStreak", 0)
			end
			local coins = if won then (Rewards.WinnerCoins or 100) else (Rewards.LoserCoins or 25)
			if entry.finished then
				coins += Rewards.FinishBonus or 0
			end
			entry.coins = coins
			DataService:Increment(p, "Coins", coins)

			local xp = entry.lap * (Rewards.XPPerLap or 0)
			if entry.finished then
				xp += Rewards.XPFinish or 0
			end
			if won then
				xp += Rewards.XPWin or 0
			end
			entry.xp = xp
			if xp > 0 then
				local level = tonumber(DataService:Get(p, "Level")) or 1
				local curXp = tonumber(DataService:Get(p, "XP")) or 0
				local nl, nx, gained = Progression.grant(level, curXp, xp)
				DataService:Set(p, "XP", nx)
				if gained > 0 then
					DataService:Set(p, "Level", nl)
					entry.newLevel = nl
				end
			end
		end
	end

	function self.run()
		local conns: { RBXScriptConnection } = {}
		local lap: any = nil
		local tornDown = false

		-- One guaranteed teardown, run on normal end AND on any error in the body below. Without this
		-- a throw anywhere mid-run would strand the party — players keep their MatchId (so they can
		-- never re-queue or get pivoted home) and the karts/bots/scene leak. Idempotent.
		local function teardown()
			if tornDown then
				return
			end
			tornDown = true
			for _, c in conns do
				c:Disconnect()
			end
			table.clear(conns)
			if lap then
				pcall(lap.stop)
			end
			despawnAll()
			BotDriver.clearLayer(id) -- remove this match's AI racers before the scene is dropped
			setLayer(false)
			task.wait(0.15) -- let the kart unmount settle, else the pivot below gets stomped
			pcall(returnToLobby)
			MatchScene.destroyScene(id) -- karts despawned + players cleared → drop the empty scene
			phase(Enums.Phase.Intermission, nil, nil) -- clears the client race HUD back to lobby
			if onEnd then
				onEnd(self)
			end
		end
		self.cleanup = teardown

		local ok, err = pcall(function()
			setLayer(true)
			KartService:SetFallRescueY(MapService:GetFallRescueY())

			phase(Enums.Phase.Loading, RoundConfig.LoadingTime, { mapName = mapName })
			spawnGrid()
			task.wait(RoundConfig.LoadingTime)

			phase(Enums.Phase.Countdown, RoundConfig.CountdownTime, { mapName = mapName })
			for i = RoundConfig.CountdownTime, 1, -1 do
				send("Countdown", i)
				task.wait(1)
			end
			send("Countdown", 0)
			lockMyKarts(false)
			BotDriver.release(id) -- AI racers off the line at GO, same instant as players

			phase(Enums.Phase.Racing, RoundConfig.MaxRaceTime, { mapName = mapName })
			lap = LapTracker.new(mapName, members(), send)
			lap.start()

			-- Recover mid-race deaths into a kart on the track (see respawnRacer).
			local racing = true
			for _, p in members() do
				table.insert(conns, p.CharacterAdded:Connect(function(char)
					if racing then
						task.spawn(respawnRacer, p, char)
					end
				end))
			end

			local deadline = os.clock() + RoundConfig.MaxRaceTime
			while os.clock() < deadline do
				task.wait(0.25)
				if lap.isComplete() then
					break
				end
				local firstAt = lap.firstFinishAt()
				if firstAt and os.clock() - firstAt >= RoundConfig.FinishGraceTime then
					break
				end
				if #members() == 0 then
					break
				end
			end
			racing = false
			lap.stop()

			local results = lap.results()
			payout(results)
			send("Scoreboard", results)
			phase(Enums.Phase.PostRace, RoundConfig.PostRaceTime, { mapName = mapName })
			task.wait(RoundConfig.PostRaceTime)
		end)

		if not ok then
			warn(string.format("[Match] %s run error: %s", id, tostring(err)))
		end
		teardown()
	end

	return self
end

return Match
