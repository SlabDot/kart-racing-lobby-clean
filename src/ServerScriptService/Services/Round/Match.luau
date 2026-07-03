--@title: Match
--[[@description:
	One instanced race on its OWN map instance ("arena slot"): spawns a queue-formed party onto that
	instance's spawn grid (karts inherit the player's MatchId so clients only see/collide their own
	layer), runs Voting → Selection → Loading → Countdown → Racing → PostRace, tracks laps via a
	per-match LapTracker, pays out, then despawns and returns players to the lobby. All round/lap/vote
	network events are fired to THIS match's members only (FireClient), so the existing race HUD +
	vote + selection controllers work per-layer with no changes. Closure-table handle (no metatables),
	driven by MatchManager: the match votes on its candidates, loads that map at its slot offset, and
	destroys it on teardown.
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
local GridCamera = require(script.Parent.GridCamera)
local KartService = require(Services.KartService.Main)
local DataService = require(Services.DataService)
local MatchLayer = require(Shared.MatchLayer)
local MatchScene = require(Shared.MatchScene)
local LapTracker = require(script.Parent.LapTracker)
local BotDriver = require(script.Parent.BotDriver)
local MatchLog = require(script.Parent.MatchLog)
local VoteSession = require(script.Parent.VoteSession)

local FALLBACK_KART = "Default"

local Match = {}

-- id: unique layer string; players: the party; candidates: the map ballot; teams: { { userId } };
-- onEnd(self): called when the match is fully torn down; botCount: AI racers to fill the grid;
-- slotOffset: this match's arena-slot translation (where its own map instance is loaded).
function Match.new(id: string, players: { Player }, candidates: { string }, teams: { { number } }, onEnd: (any) -> (), botCount: number?, slotOffset: Vector3?, botTeamIds: { string }?)
	local self = { id = id }
	local fillBots = botCount or 0
	self.players = players -- the party roster (read by MatchManager:GetActiveSnapshot for the board)
	self.bots = fillBots
	self.phase = nil :: string?
	self.mapName = nil :: string? -- set to the vote winner once resolved (read by GetActiveSnapshot)

	local mapHandle: any = nil -- this match's MapInstance.Handle; loaded after the vote, destroyed on teardown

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
		self.phase = name
		MatchLog.event(id, "phase: %s%s", name, if duration then (" (" .. tostring(duration) .. "s)") else "")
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

	-- StreamingEnabled streams around each player's character; during Selection the character is still
	-- in the lobby, so this match's arena (parked at a far slot offset) never reaches the client and the
	-- selection camera would frame empty space. Point ReplicationFocus at a grid pad to stream the arena
	-- in; nil restores the character-centred default once karts spawn.
	local function setStreamFocus(part: BasePart?)
		for _, p in members() do
			p.ReplicationFocus = part
		end
	end

	-- This match's arena checkpoint positions (for the bots' waypoints), ordered Checkpoint1..N.
	local function checkpointPositions(): { Vector3 }
		local pts: { Vector3 } = {}
		local gameLogic = mapHandle and mapHandle.gameLogic()
		local folder = gameLogic and gameLogic:FindFirstChild("Checkpoints")
		if folder then
			local byIndex: { [number]: Vector3 } = {}
			for _, c in folder:GetChildren() do
				if c:IsA("BasePart") then
					local idx = tonumber(c.Name:match("^Checkpoint(%d+)$"))
					if idx then
						byIndex[idx] = c.Position
					end
				end
			end
			local i = 1
			while byIndex[i] do
				table.insert(pts, byIndex[i])
				i += 1
			end
		end
		return pts
	end

	local function spawnGrid()
		local pads = mapHandle.getSpawnParts()

		-- Face every kart DOWN THE TRACK, not however the spawn pad happens to be rotated — pad authoring
		-- is inconsistent and kart forward is local -X (MathUtil.forwardFromYaw), so a raw pad.CFrame
		-- leaves karts sideways. Shared resolver (Checkpoint1 → LapDetection → pad) keeps the grid parallel,
		-- matches the grid camera, and survives maps with no checkpoints (UnderwaterMap).
		local headingYaw: number? = nil
		do
			local h = GridCamera.trackForward(pads, mapHandle.gameLogic())
			if h then
				headingYaw = math.atan2(h.Z, -h.X)
			end
		end
		local function floorCFrameFor(pad: BasePart): CFrame
			local top = pad.Position + Vector3.new(0, pad.Size.Y / 2, 0)
			if headingYaw then
				return CFrame.new(top) * CFrame.fromOrientation(0, headingYaw, 0)
			end
			return pad.CFrame + Vector3.new(0, pad.Size.Y / 2, 0)
		end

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
			local floor = floorCFrameFor(pad)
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
			BotDriver.spawnOnPads(id, pads, placed + 1, fillBots, true, checkpointPositions(), botTeamIds)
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
			setStreamFocus(nil) -- release any Selection-time stream focus (e.g. an early-error teardown)
			setLayer(false)
			KartService:SetFallRescueYForLayer(id, nil) -- drop this layer's per-match rescue plane
			task.wait(0.15) -- let the kart unmount settle, else the pivot below gets stomped
			pcall(returnToLobby)
			MatchScene.destroyScene(id) -- karts despawned + players cleared → drop the empty scene
			if mapHandle then
				pcall(mapHandle.destroy) -- free this match's arena instance + its slot (below)
				mapHandle = nil
			end
			phase(Enums.Phase.Intermission, nil, nil) -- clears the client race HUD back to lobby
			MatchLog.event(id, "ended")
			if onEnd then
				onEnd(self)
			end
		end
		self.cleanup = teardown

		local ok, err = pcall(function()
			setLayer(true)

			-- VOTE: this match's members ballot on their own candidates (scoped to members, not server-wide).
			phase(Enums.Phase.Voting, RoundConfig.VoteTime, { candidates = candidates })
			MatchLog.trace(id, "vote opened — ballot {%s}", table.concat(candidates, ", "))
			local vote = VoteSession.new(members(), candidates, RoundConfig.VoteTime)
			task.wait(RoundConfig.VoteTime)
			local winner = vote.close()
			self.mapName = winner
			MatchLog.event(id, "vote → %s", winner)

			-- Load THIS match's own map instance at its arena slot. On a failed load, fall back to any
			-- other candidate that loads (the slot is empty, so a duplicate translate is fine).
			mapHandle = MapService:LoadInstance(winner, slotOffset)
			if not mapHandle then
				for _, name in candidates do
					mapHandle = MapService:LoadInstance(name, slotOffset)
					if mapHandle then
						winner = name
						self.mapName = name
						break
					end
				end
			end
			if not mapHandle then
				error(`no loadable map for match {id}`)
			end
			MatchLog.trace(id, "arena loaded: %s @ slot %s", self.mapName or "?", tostring(slotOffset))
			KartService:SetFallRescueYForLayer(id, mapHandle.getFallRescueY())

			-- Camera pose + grid centre framing this arena's start grid, sent to members so the match
			-- view swings onto the real spawn (the grid centre is also the client's stream anchor).
			local gridCamera, gridPos = GridCamera.compute(mapHandle.getSpawnParts(), mapHandle.gameLogic())
			local gridFocus = mapHandle.getSpawnParts()[1]
			MatchLog.event(id, "grid view: pads=%d pose=%s gridPos=%s focus=%s",
				#mapHandle.getSpawnParts(), tostring(gridCamera ~= nil), tostring(gridPos),
				gridFocus and gridFocus:GetFullName() or "nil")

			-- SELECTION: clients open the kart + ability loadout pick; equips persist live via the
			-- existing KartEquipRequest/AbilityEquipRequest remotes, so spawnGrid just reads EquippedKart.
			-- ReplicationFocus streams the far arena to the still-in-lobby clients for the camera.
			if RoundConfig.SelectionTime and RoundConfig.SelectionTime > 0 then
				setStreamFocus(gridFocus)
				phase(Enums.Phase.Selection, RoundConfig.SelectionTime, { mapName = winner, cameraCFrame = gridCamera, gridPos = gridPos })
				task.wait(RoundConfig.SelectionTime)
			end

			phase(Enums.Phase.Loading, RoundConfig.LoadingTime, { mapName = winner, cameraCFrame = gridCamera, gridPos = gridPos })
			spawnGrid()
			-- Karts (and their drivers) are on the grid now, so let streaming follow the character again.
			setStreamFocus(nil)
			task.wait(RoundConfig.LoadingTime)

			phase(Enums.Phase.Countdown, RoundConfig.CountdownTime, { mapName = winner })
			for i = RoundConfig.CountdownTime, 1, -1 do
				send("Countdown", i)
				task.wait(1)
			end
			send("Countdown", 0)
			lockMyKarts(false)
			BotDriver.release(id) -- AI racers off the line at GO, same instant as players

			phase(Enums.Phase.Racing, RoundConfig.MaxRaceTime, { mapName = winner })
			lap = LapTracker.new(winner, mapHandle.gameLogic(), mapHandle.getLapDetection(), members(), send)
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
			phase(Enums.Phase.PostRace, RoundConfig.PostRaceTime, { mapName = self.mapName })
			task.wait(RoundConfig.PostRaceTime)
		end)

		if not ok then
			MatchLog.warn(id, "run error: %s", tostring(err))
		end
		teardown()
	end

	return self
end

return Match
