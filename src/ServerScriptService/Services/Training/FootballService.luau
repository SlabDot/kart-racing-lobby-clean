--@title: FootballService
--[[@description:
	Hidden kart football on the lobby's "Football (TEST)" pitch, off unless FootballConfig.Enabled.
	/football [1|2] parks you on that team's pads in your own kart; the ball is kicked by the normal
	knock-prop path, and a ball over the line scores for the other team, credited to whoever touched
	it last (own goals included). First to FootballConfig.ScoreToWin wins, then the score wipes and a
	new match kicks off.

	Football players are stamped InTraining, so driving, abilities, the T loadout panel, the leave HUD
	and the M key all come from the training path — leaving is TrainingService.leaveTraining, and this
	service tracks teams, score and the mode's one rule: slot 1 is Jump and cannot be changed.

	Split: FootballBall owns the ball (trail / heat / touches / goal line), FootballDisplay the board.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local RunService = game:GetService("RunService")

local FootballConfig = require(ReplicatedStorage.Config.FootballConfig)
local Network = require(ReplicatedStorage.Scripts.Network)
local SoundKit = require(ReplicatedStorage.Scripts.SoundKit)
local VFX = require(ReplicatedStorage.Scripts.Abilities.Util.VFX)
local Zones = require(ReplicatedStorage.Scripts.Zones)
local KartService = require(ServerScriptService.Services.KartService.Main)
local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")
local FootballBall = Import("FootballBall")
local FootballDisplay = Import("FootballDisplay")
local TrainingService = Import("TrainingService")
local ZoneService = Import("ZoneService")

local TEAM_ATTR = "FootballTeam" -- also read by the client (AbilitySwitchPanel locks slot 1 off it)
local HIGHLIGHT_NAME = "FootballTeamTint"
local JOIN_DEBOUNCE = 1.5 -- anyone can type /football, so respawns are rate-limited
local PAINT_INTERVAL = 1

local FootballService = {}

local root: Instance? = nil
local ball: BasePart? = nil
local goals: { BasePart } = {} -- goals[i] is the goal team i DEFENDS
local pads: { { BasePart } } = {}
local facing: { Vector3 } = {} -- team i's driving direction (toward the goal it attacks)

local roster: { [Player]: number } = {}
local lastJoin: { [Player]: number } = {}
local savedLoadout: { [Player]: { string } } = {}
local goalsBy: { [number]: number } = {}
local scores = { 0, 0 }
local matchOver = false
local sincePaint = 0

-- Reuses the admin announce banner: a chat command's caller is a player, so the answer has to land
-- on their screen, and this pitch isn't worth its own UI.
local function notify(player: Player, title: string, text: string)
	Network:FireClient("AdminAnnounce", player, title, text)
end

function FootballService.notify(player: Player, text: string)
	notify(player, "⚽ FOOTBALL", text)
end

local function broadcast(title: string, text: string)
	for p in roster do
		notify(p, title, text)
	end
end

local function pick(lines: { string }): string
	return lines[math.random(#lines)]
end

local function playerCount(): number
	local n = 0
	for _ in roster do
		n += 1
	end
	return n
end

local function teamRosters(): { { number } }
	local out: { { number } } = { {}, {} }
	for p, team in roster do
		table.insert(out[team], p.UserId)
	end
	return out
end

local function refresh(status: string?)
	-- The ball resolves kart contact itself, against exactly these userIds.
	local ids: { number } = {}
	for p in roster do
		table.insert(ids, p.UserId)
	end
	FootballBall.setPlayers(ids)

	if root then
		root:SetAttribute("Team1Score", scores[1])
		root:SetAttribute("Team2Score", scores[2])
	end
	FootballDisplay.apply({
		scores = scores,
		target = FootballConfig.ScoreToWin,
		teams = teamRosters(),
		status = status or (if playerCount() == 0 then "PITCH EMPTY" else string.format("%d ON THE PITCH", playerCount())),
	})
end

--=== loadout: slot 1 is Jump, the other two are the player's own ============================

-- Snapshot the garage loadout and force Jump into the locked slot. Restored on the way out, so a
-- kickabout never rewrites what the player drives with in a real race.
local function lockLoadout(player: Player)
	if savedLoadout[player] or not DataService:GetProfile(player) then
		return
	end
	local locked = FootballConfig.LockedAbility
	local slot = FootballConfig.LockedSlot

	local current = DataService:Get(player, "EquippedAbilities")
	current = if type(current) == "table" then current else {}
	savedLoadout[player] = table.clone(current)

	local owned = DataService:Get(player, "OwnedAbilities")
	if type(owned) == "table" and not table.find(owned, locked) then
		local copy = table.clone(owned)
		table.insert(copy, locked)
		DataService:Set(player, "OwnedAbilities", copy)
	end

	local width = math.max(#current, 3)
	local built: { string } = {}
	for i = 1, width do
		local id = current[i]
		built[i] = if type(id) == "string" and #id > 0 then id else locked
	end
	-- No ability may hold two slots: whatever the locked slot displaced takes over the slot Jump
	-- was already sitting in.
	local displaced = built[slot]
	for i = 1, width do
		if i ~= slot and built[i] == locked then
			built[i] = displaced
		end
	end
	built[slot] = locked
	DataService:Set(player, "EquippedAbilities", built)
	DataService:Set(player, "EquippedAbility", built[1])
end

local function restoreLoadout(player: Player)
	local saved = savedLoadout[player]
	savedLoadout[player] = nil
	if not saved or #saved == 0 or not DataService:GetProfile(player) then
		return
	end
	DataService:Set(player, "EquippedAbilities", saved)
	DataService:Set(player, "EquippedAbility", saved[1])
end

-- AbilityService asks this before honouring an equip, so the pitch's locked slot can't be edited
-- through the T panel, the shop, or a hand-fired remote.
function FootballService.lockedSlot(player: Player): number?
	return if roster[player] then FootballConfig.LockedSlot else nil
end

--=== spawning =============================================================================

-- The marker parts are authored rotated, so Size.Y is a LOCAL axis, not the world height.
local function worldHalfHeight(part: BasePart): number
	local cf, s = part.CFrame, part.Size
	return (math.abs(cf.RightVector.Y) * s.X + math.abs(cf.UpVector.Y) * s.Y + math.abs(cf.LookVector.Y) * s.Z) / 2
end

local function kartPositions(): { Vector3 }
	local out: { Vector3 } = {}
	for p in roster do
		local kart = KartService:GetKartModel(p)
		local pos = if kart then KartService:LivePositionByModel(kart) else nil
		if pos then
			table.insert(out, pos)
		end
	end
	return out
end

-- First pad on this team's end with nobody parked on it; once they're all taken, fan out in rows
-- behind them (toward the team's own goal, so nobody is pushed into the pitch).
local function spawnCFrame(team: number): CFrame?
	local teamPads = pads[team]
	if not teamPads or #teamPads == 0 then
		return nil
	end
	local taken = kartPositions()
	local back = -facing[team] * FootballConfig.RowSpacing
	for row = 0, 3 do
		for _, pad in teamPads do
			local at = pad.Position - Vector3.new(0, worldHalfHeight(pad), 0) + back * row
			local free = true
			for _, pos in taken do
				if (Vector3.new(pos.X, 0, pos.Z) - Vector3.new(at.X, 0, at.Z)).Magnitude < FootballConfig.SlotClear then
					free = false
					break
				end
			end
			if free then
				-- Kart forward is -Body.RightVector (repo convention), so the RIGHT axis is what
				-- gets pointed backwards down the pitch.
				return CFrame.fromMatrix(at, -facing[team], Vector3.yAxis)
			end
		end
	end
	local pad = teamPads[1]
	return CFrame.fromMatrix(pad.Position - Vector3.new(0, worldHalfHeight(pad), 0), -facing[team], Vector3.yAxis)
end

-- Team colour on the kart, so a glance tells you who to pass to. Re-applied on the paint tick
-- because a kart respawn hands back a brand new model.
local function paintKart(player: Player, team: number)
	local model = KartService:GetKartModel(player)
	if not model or model:FindFirstChild(HIGHLIGHT_NAME) then
		return
	end
	local color = FootballConfig.Teams[team].color
	local hl = Instance.new("Highlight")
	hl.Name = HIGHLIGHT_NAME
	hl.Adornee = model
	hl.DepthMode = Enum.HighlightDepthMode.Occluded
	hl.FillColor = color
	hl.FillTransparency = 0.7
	hl.OutlineColor = color
	hl.OutlineTransparency = 0.1
	hl.Parent = model
end

--=== goals ================================================================================

local function goalSound(name: string, at: BasePart, volume: number)
	local s = SoundKit.play(name, at, volume)
	if s then
		-- The pitch is ~420 studs end to end; the default rolloff would leave the far team in silence.
		s.RollOffMode = Enum.RollOffMode.Linear
		s.RollOffMaxDistance = 900
	end
end

local function celebrate(at: Vector3, color: Color3, big: boolean)
	VFX.burstSphere(at, color, 8, if big then 190 else 110, 0.8)
	VFX.burstRing(at, color, 6, if big then 220 else 150, 0.9)
	local rig = ReplicatedStorage.Assets:FindFirstChild("VFX")
	rig = rig and rig:FindFirstChild("Collision")
	if rig and rig:IsA("BasePart") then
		VFX.playRig(rig, CFrame.new(at))
	end
end

local function kickoff(freeze: number)
	FootballBall.kickoff(freeze)
end

local function nameOf(userId: number?): string?
	if not userId then
		return nil
	end
	local p = Players:GetPlayerByUserId(userId)
	return if p then p.DisplayName else nil
end

local function finishMatch(winner: number)
	matchOver = true
	local team = FootballConfig.Teams[winner]
	local text = string.format("%s WINS  %d — %d", team.name, scores[1], scores[2])
	broadcast("🏆  FULL TIME", text)
	refresh(text)
	kickoff(FootballConfig.WinIntermission)
	for _, goal in goals do
		celebrate(goal.Position, team.color, true)
	end
	if ball then
		goalSound("Finish", ball, 1)
	end

	task.delay(FootballConfig.WinIntermission, function()
		if not matchOver then
			return
		end
		matchOver = false
		scores[1], scores[2] = 0, 0
		table.clear(goalsBy)
		kickoff(1.5)
		broadcast("⚽  KICKOFF", string.format("new match — first to %d", FootballConfig.ScoreToWin))
		refresh("KICKOFF")
	end)
end

local function onGoal(conceded: number)
	local scorer = if conceded == 1 then 2 else 1
	local speed = FootballBall.speed()
	local toucher = FootballBall.lastTouch()
	local toucherTeam: number? = nil
	for p, team in roster do
		if p.UserId == toucher then
			toucherTeam = team
		end
	end
	local ownGoal = toucherTeam == conceded
	scores[scorer] += 1

	local who = nameOf(toucher)
	local headline: string
	if ownGoal and who then
		headline = pick(FootballConfig.Lines.ownGoal)
	elseif speed >= FootballConfig.ScreamerSpeed then
		headline = pick(FootballConfig.Lines.screamer)
	elseif speed < 45 then
		headline = pick(FootballConfig.Lines.tapin)
	else
		headline = pick(FootballConfig.Lines.normal)
	end

	if toucher and not ownGoal then
		goalsBy[toucher] = (goalsBy[toucher] or 0) + 1
		if goalsBy[toucher] == 3 then
			headline = pick(FootballConfig.Lines.hatTrick)
		end
	end

	local credit = if who then (if ownGoal then string.format("%s (own goal)", who) else who) else "a scramble"
	local detail = string.format("%s  ·  %s  %d — %d",
		credit, FootballConfig.Teams[scorer].name, scores[1], scores[2])
	broadcast("⚽  " .. headline, detail)
	refresh(string.format("%s  ·  %s", headline, credit))

	local net = goals[conceded]
	celebrate(net.Position, FootballConfig.Teams[scorer].color, false)
	goalSound("Lap", net, 1)

	if scores[scorer] >= FootballConfig.ScoreToWin then
		finishMatch(scorer)
	else
		kickoff(FootballConfig.KickoffFreeze)
	end
end

--=== joining / leaving ====================================================================

local function drop(player: Player)
	if not roster[player] then
		return
	end
	local model = KartService:GetKartModel(player)
	local hl = model and model:FindFirstChild(HIGHLIGHT_NAME)
	if hl then
		hl:Destroy()
	end
	roster[player] = nil
	player:SetAttribute(TEAM_ATTR, nil)
	restoreLoadout(player)
	if playerCount() == 0 then
		matchOver = false
		scores[1], scores[2] = 0, 0
		table.clear(goalsBy)
		kickoff(0)
	end
	refresh()
end

local function smallestTeam(): number
	local counts = { 0, 0 }
	for _, team in roster do
		counts[team] += 1
	end
	return if counts[2] < counts[1] then 2 else 1
end

-- (ok, message). The message is player-facing: whoever calls this is a chat command, so the
-- reason has to reach the player, not just the server console.
function FootballService.join(player: Player, team: number?): (boolean, string)
	if not FootballConfig.Enabled then
		return false, "football is switched off"
	end
	if not (ball and #goals == 2 and pads[1] and pads[2]) then
		return false, "the pitch is not set up in this place"
	end
	local matchId = player:GetAttribute("MatchId")
	if typeof(matchId) == "string" and matchId ~= "" then
		return false, "you're in a match"
	end
	local index = team or smallestTeam()
	if index ~= 1 and index ~= 2 then
		return false, "pick team 1 or 2"
	end
	local now = os.clock()
	if (lastJoin[player] or 0) + JOIN_DEBOUNCE > now then
		return false, "slow down"
	end
	lastJoin[player] = now

	local previous = roster[player]
	roster[player] = index
	local floor = spawnCFrame(index)
	if not floor or not KartService:SpawnFor(player, nil, floor) then
		roster[player] = previous
		return false, "couldn't spawn your kart"
	end

	lockLoadout(player)
	player:SetAttribute(TEAM_ATTR, index)
	player:SetAttribute(Zones.TRAINING_ATTR, true)
	KartService.SetDriveEnabled(player, true)
	Network:FireClient("TrainingState", player, true)
	paintKart(player, index)
	refresh()
	if playerCount() == 1 then
		kickoff(1.5) -- first one on: put the ball back on the spot
	end
	return true, string.format("%s — %s is Jump, pick the other two with T. Score in the far net (M to leave)",
		FootballConfig.Teams[index].name, FootballConfig.LockedAbility)
end

function FootballService.leave(player: Player)
	if not roster[player] then
		return
	end
	TrainingService.leaveTraining(player) -- clears InTraining, which drops them via ZoneService
	drop(player)
end

function FootballService.isPlaying(player: Player): boolean
	return roster[player] ~= nil
end

--=== boot =================================================================================

-- Spawn pads live in Spawns/<folder>; each is matched to the team whose net it sits nearest, so the
-- folders can be named and re-organised in Studio without touching code.
local function resolvePitch(pitch: Instance): boolean
	for i, team in FootballConfig.Teams do
		local goal = pitch:FindFirstChild(team.goal, true)
		if not (goal and goal:IsA("BasePart")) then
			warn(`[FootballService] {team.goal} missing under {pitch.Name}`)
			return false
		end
		goals[i] = goal
	end
	local axis = (goals[2].Position - goals[1].Position) * Vector3.new(1, 0, 1)
	if axis.Magnitude < 1 then
		warn("[FootballService] the two goals sit on top of each other")
		return false
	end
	facing[1], facing[2] = axis.Unit, -axis.Unit

	local spawns = pitch:FindFirstChild(FootballConfig.SpawnsFolderName, true)
	if not spawns then
		warn(`[FootballService] no {FootballConfig.SpawnsFolderName} folder under {pitch.Name}`)
		return false
	end
	for _, folder in spawns:GetChildren() do
		local parts: { BasePart } = {}
		local centre = Vector3.zero
		for _, p in folder:GetChildren() do
			if p:IsA("BasePart") then
				table.insert(parts, p)
				centre += p.Position
			end
		end
		if #parts == 0 then
			continue
		end
		centre /= #parts
		table.sort(parts, function(a, b)
			return a.Name < b.Name
		end)
		local team = if (centre - goals[1].Position).Magnitude <= (centre - goals[2].Position).Magnitude then 1 else 2
		if pads[team] then
			for _, p in parts do
				table.insert(pads[team], p)
			end
		else
			pads[team] = parts
		end
	end
	for i, team in FootballConfig.Teams do
		if not pads[i] then
			warn(`[FootballService] no spawn pads near {team.goal}`)
			return false
		end
	end
	return true
end

local function step(dt: number)
	local live = playerCount() > 0 and not matchOver
	local conceded = FootballBall.step(dt, live)
	if conceded then
		onGoal(conceded)
	end

	sincePaint += dt
	if sincePaint >= PAINT_INTERVAL then
		sincePaint = 0
		for p, team in roster do
			paintKart(p, team)
		end
	end
end

function FootballService:Init()
	if not FootballConfig.Enabled then
		return
	end
	Network.getRemoteEvent("AdminAnnounce")
end

function FootballService:Start()
	if not FootballConfig.Enabled then
		return
	end

	local pitch = workspace:FindFirstChild(FootballConfig.RootName, true)
	if not pitch then
		warn(`[FootballService] {FootballConfig.RootName} not found in Workspace`)
		return
	end
	root = pitch

	local found = pitch:FindFirstChild(FootballConfig.BallName, true)
	if not (found and found:IsA("BasePart")) then
		warn(`[FootballService] {FootballConfig.BallName} not found under {pitch.Name}`)
		return
	end
	ball = found

	if not resolvePitch(pitch) then
		return
	end

	Import("AbilityService").setSlotLockHook(FootballService.lockedSlot)

	FootballBall.attach(found)
	FootballBall.setGoals(goals)
	FootballDisplay.build(pitch, found.Position)
	refresh()

	RunService.Heartbeat:Connect(step)

	ZoneService.Changed:Connect(function(player, zone)
		if roster[player] and zone ~= Zones.Zone.Training then
			drop(player)
		end
	end)

	Players.PlayerRemoving:Connect(function(player)
		lastJoin[player] = nil
		drop(player)
	end)
end

return FootballService
