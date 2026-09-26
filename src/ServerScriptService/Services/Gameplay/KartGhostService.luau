--!strict
--@title: KartGhostService
--[[@description:
	Situational ghosting, Forza-style: a kart that just respawned (until back up to speed), is
	driving the wrong way, or whose driver's pose stream has gone stale collides with nobody. Owns the
	replicated Ghosted / GhostReason attributes every contact path skips. Switch + knobs: KartGhostConfig.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local ServerScriptService = game:GetService("ServerScriptService")

local Config = require(ReplicatedStorage.Config.KartGhostConfig)
local Enums = require(ReplicatedStorage.Scripts.Enums)
local HealthConfig = require(ReplicatedStorage.Config.KartHealthConfig)
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local RoadPath = require(ReplicatedStorage.Scripts.RoadPath)
local KartRegistry = require(ServerScriptService.Services.KartService.Registry)
-- By path: KartService is a folder, and Import indexes by module name.
local KartService = require(ServerScriptService.Services.KartService.Main)

local KartGhostService = {}

type Watch = {
	lastPos: Vector3?,
	unstuckTick: any,
	respawnedAt: any,
	respawnUntil: number?,
	wrongFor: number,
}

local watches: { [Model]: Watch } = {}
-- Keyed by the layer's RoadNodes folder, so a new arena's folder never reads a stale path.
local paths: { [Instance]: RoadPath.Path } = setmetatable({}, { __mode = "k" }) :: any
local noPath: { [Instance]: true } = setmetatable({}, { __mode = "k" }) :: any
local heartbeat: RBXScriptConnection? = nil
local sinceEval = 0

local function pathFor(layer: string): RoadPath.Path?
	local folder = KartService:RoadNodesForLayer(layer)
	if not folder then
		return nil
	end
	local cached = paths[folder]
	if cached or noPath[folder] then
		return cached
	end
	local read = RoadPath.read(folder.Parent)
	if read then
		paths[folder] = read
	else
		noPath[folder] = true
	end
	return read
end

local function setGhost(model: Model, reason: string?)
	local want = if reason then true else nil
	if model:GetAttribute(Config.GhostedAttr) ~= want then
		model:SetAttribute(Config.GhostedAttr, want)
	end
	if model:GetAttribute(Config.ReasonAttr) ~= reason then
		model:SetAttribute(Config.ReasonAttr, reason)
	end
end

local function reasonFor(model: Model, inst: any, w: Watch, layer: string, clock: number, dt: number): string?
	local state = inst.state
	local pos: Vector3 = state.position
	local a = state.velDirAngle or state.yaw or 0
	local v = state.velocity or 0
	local vx, vz = -math.cos(a) * v, math.sin(a) * v
	local speed = math.abs(v)

	local tick = model:GetAttribute("UnstuckTick")
	local respawned = model:GetAttribute(HealthConfig.RespawnedAttr)
	local lastPos = w.lastPos
	local jumped = lastPos ~= nil and (pos - lastPos).Magnitude > Config.TeleportStuds + speed * dt * 2
	if tick ~= w.unstuckTick or respawned ~= w.respawnedAt or jumped then
		w.unstuckTick, w.respawnedAt = tick, respawned
		w.respawnUntil = clock + Config.RejoinMaxSeconds
	end
	w.lastPos = pos
	if model:GetAttribute("Parked") == true then
		w.wrongFor = 0
		return nil
	end
	local bumped = model:GetAttribute(HealthConfig.BumpGhostAttr)
	if typeof(bumped) == "number" and workspace:GetServerTimeNow() < bumped then
		return "bumped"
	end
	local rollEnds = model:GetAttribute(HealthConfig.RollEndsAttr)
	if typeof(rollEnds) == "number" then
		local sinceEnd = workspace:GetServerTimeNow() - rollEnds
		if sinceEnd >= 0 and sinceEnd < Config.HitGhostSeconds then
			return "recovering"
		end
	end
	local rejoin = w.respawnUntil
	if rejoin then
		-- A wreck respawn lands immune and already at speed: ghosting it would only flash the kart see-through.
		local immune = model:GetAttribute("Effect_Immune_Until")
		if speed >= Config.RejoinSpeed or clock >= rejoin
			or (typeof(immune) == "number" and immune > workspace:GetServerTimeNow()) then
			w.respawnUntil = nil
		else
			return "respawn"
		end
	end

	if (inst.ownerUserId or 0) >= 0 then
		local at = KartRegistry.lastPoseAt(inst)
		if at and workspace:GetServerTimeNow() - at > Config.StalePoseSeconds then
			return "stale"
		end
	end

	-- Reverse gear is backing up, not driving the wrong way: ghosting it fades your own kart out from under you.
	local path = if v >= Config.WrongWayMinSpeed then pathFor(layer) else nil
	local heading = path and RoadPath.headingAt(path, pos)
	if heading and (vx * heading.X + vz * heading.Z) / speed < Config.WrongWayDot then
		w.wrongFor += dt
	else
		w.wrongFor = 0
	end
	if w.wrongFor >= Config.WrongWaySeconds then
		return "wrongWay"
	end
	return nil
end

local function evaluate(dt: number)
	local clock = os.clock()
	local anywhere = workspace:GetAttribute(HealthConfig.AnywhereAttr) == true
	for model, w in watches do
		local layer = MatchLayer.kartLayer(model)
		local inst = KartRegistry.instByModel(model)
		local scene = model.Parent and model.Parent.Parent
		-- PostRace freezes clients (no poses = "stale") and the podium teleports karts (= "respawn").
		local postRace = scene ~= nil and scene:GetAttribute("Phase") == Enums.Phase.PostRace
		if postRace or not inst or not inst.state or not (MatchLayer.isMatch(layer) or anywhere) then
			w.lastPos, w.respawnUntil, w.wrongFor = nil, nil, 0
			setGhost(model, nil)
			continue
		end
		setGhost(model, reasonFor(model, inst, w, layer, clock, dt))
	end
end

local function step(dt: number)
	sinceEval += dt
	if sinceEval < Config.EvalInterval then
		return
	end
	local elapsed = sinceEval
	sinceEval = 0
	evaluate(elapsed)
end

local function track(model: Model)
	watches[model] = {
		lastPos = nil,
		unstuckTick = model:GetAttribute("UnstuckTick"),
		respawnedAt = model:GetAttribute(HealthConfig.RespawnedAttr),
		respawnUntil = nil,
		wrongFor = 0,
	}
end

local function untrack(model: Model)
	watches[model] = nil
end

local function refresh()
	local on = Config.enabled()
	if on and not heartbeat then
		heartbeat = RunService.Heartbeat:Connect(step)
	elseif not on and heartbeat then
		heartbeat:Disconnect()
		heartbeat = nil
		for model in watches do
			setGhost(model, nil)
		end
	end
end

function KartGhostService:Init() end

function KartGhostService:Start()
	MatchScene.observeKarts(track, untrack)
	workspace:GetAttributeChangedSignal(Config.Attr):Connect(refresh)
	refresh()
end

return KartGhostService
