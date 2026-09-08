--!strict
--@title: RiftStormService
--[[@description:
	The Rift Storm. Wells tear open on the road ahead of the field and drag whatever drives near them
	off its line (Effects.singularity, the ability system's own vortex). The OZN raid's opposite
	number: that one aims at you from the sky, this one sits on the road and has to be steered around.

	Same contract as the raid, and for the same reasons: the wells are the server's (it decides who is
	inside one), a well is three numbers on the wire and the clients build the look, and the pull is
	re-stamped per tick so leaving one ends it rather than serving a sentence.

	POSITIONS COME FROM KartRegistry, never from a kart Model: the server does not move the Body, so a
	Model's CFrame is where the kart was built. Measuring off that is what once put a whole event
	178,000 studs from the race.

	Armed with /rift; Match opens a session per race, and arming opens one on whatever is running.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local ServerScriptService = game:GetService("ServerScriptService")

local Config = require(ReplicatedStorage.Config.RiftConfig)
local MapConfig = require(ReplicatedStorage.Config.MapConfig)
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local RoadPath = require(ReplicatedStorage.Scripts.RoadPath)
local Network = require(ReplicatedStorage.Scripts.Network)
local Effects = require(ReplicatedStorage.Scripts.Abilities.Util.Effects)
local Log = require(ReplicatedStorage.Scripts.Log)
local KartRegistry = require(ServerScriptService.Services.KartService.Registry)
local PlayerConns = require(script:FindFirstAncestor("Services").Core.PlayerConns)

local RiftStormService = {}

local RAY_UP = 250
local RAY_DOWN = 900
local ARENA_MATCH = 2500 -- a road further than this from the karts belongs to another arena slot

type Well = { id: number, pos: Vector3, opens: number, closes: number }

type Kart = { model: Model, uid: number, pos: Vector3 }

type Session = {
	layer: string,
	path: RoadPath.Path,
	active: boolean,
	wells: { Well },
	nextOpen: number,
	rayParams: RaycastParams,
	said: boolean,
}

local sessions: { [string]: Session } = {}
local nextId = 0
local heartbeat: RBXScriptConnection? = nil
local accumulated = 0

local function armed(): boolean
	local attr = workspace:GetAttribute(Config.Attr)
	if typeof(attr) == "boolean" then
		return attr
	end
	return Config.Enabled == true
end

local function hardOnly(): boolean
	return Config.HardOnly and workspace:GetAttribute(Config.AnyMapAttr) ~= true
end

local function viewersOf(layer: string): { Player }
	local out: { Player } = {}
	for _, player in Players:GetPlayers() do
		if MatchLayer.viewLayer(player) == layer then
			table.insert(out, player)
		end
	end
	return out
end

local function fire(layer: string, payload: any)
	for _, player in viewersOf(layer) do
		Network:FireClient(Config.Remote, player, payload)
	end
end

-- The sim's position, not the model's: see the header.
local function kartsOf(layer: string): { Kart }
	local out: { Kart } = {}
	local kf = MatchScene.kartsFolder(layer)
	if not kf then
		return out
	end
	for _, m in kf:GetChildren() do
		if not m:IsA("Model") then
			continue
		end
		local uid = m:GetAttribute("OwnerUserId")
		local id = if typeof(uid) == "number" then uid else 0
		local pos = KartRegistry.positionByModel(m) or KartRegistry.positionByUserId(id)
		if pos then
			table.insert(out, { model = m, uid = id, pos = pos })
		end
	end
	return out
end

local function wireWell(well: Well): any
	return { i = well.id, p = well.pos, o = well.opens, c = well.closes }
end

local function snapshotFor(session: Session): any
	local rows: { any } = {}
	for _, well in session.wells do
		table.insert(rows, wireWell(well))
	end
	return { live = true, wells = rows }
end

local function open(session: Session, karts: { Kart }, now: number)
	local kart = karts[math.random(1, #karts)]
	local idx = RoadPath.nearestIndex(session.path, kart.pos)
	local speed = math.abs(KartRegistry.velocityByModel(kart.model) or 0)
	local lead = math.clamp(speed * Config.LeadSeconds, Config.LeadMin, Config.LeadMax)
	local node = session.path.positions[idx]
	local heading = RoadPath.headingAt(session.path, node) or Vector3.xAxis
	local side = Vector3.new(-heading.Z, 0, heading.X)
	local own = math.clamp((kart.pos.X - node.X) * side.X + (kart.pos.Z - node.Z) * side.Z,
		-Config.MaxLateral, Config.MaxLateral)

	local aim = RoadPath.lookahead(session.path, idx, lead)
	local aimSide = RoadPath.headingAt(session.path, aim) or Vector3.xAxis
	local at = aim + Vector3.new(-aimSide.Z, 0, aimSide.X) * (own + (math.random() * 2 - 1) * Config.Spread)
	local hit = workspace:Raycast(at + Vector3.yAxis * RAY_UP, Vector3.yAxis * -RAY_DOWN, session.rayParams)
	-- A road node is on the road by definition, so a missed ray falls back to its height rather than
	-- cancelling the well.
	local pos = if hit then hit.Position else Vector3.new(at.X, aim.Y, at.Z)

	-- Never under somebody. A mouth that tears open beneath a kart is a hit it was not offered a way
	-- out of, which is the one thing this event is built not to be.
	for _, other in karts do
		if (Vector3.new(other.pos.X, 0, other.pos.Z) - Vector3.new(pos.X, 0, pos.Z)).Magnitude
			< Config.ClearOfKarts then
			return
		end
	end

	nextId += 1
	local well: Well = {
		id = nextId,
		pos = pos,
		opens = workspace:GetServerTimeNow(),
		closes = workspace:GetServerTimeNow() + Config.OpenSeconds + Config.LiveSeconds + Config.CloseSeconds,
	}
	table.insert(session.wells, well)
	fire(session.layer, { well = wireWell(well) })
	if not session.said then
		session.said = true
		Log.printf("[Rift] first well on %s at %.0f,%.0f,%.0f -- sent to %d viewer(s)",
			session.layer, pos.X, pos.Y, pos.Z, #viewersOf(session.layer))
	end
end

local function stepSession(session: Session, now: number)
	local stamp = workspace:GetServerTimeNow()
	for i = #session.wells, 1, -1 do
		if stamp >= session.wells[i].closes then
			table.remove(session.wells, i)
		end
	end

	local karts = kartsOf(session.layer)
	for _, well in session.wells do
		-- Only a well with its mouth fully open pulls: OpenSeconds is the window a driver gets to read
		-- it and change line, and it has to be a window where nothing happens to them.
		if stamp < well.opens + Config.OpenSeconds or stamp >= well.closes - Config.CloseSeconds then
			continue
		end
		for _, kart in karts do
			local away = Vector3.new(kart.pos.X - well.pos.X, 0, kart.pos.Z - well.pos.Z).Magnitude
			if away <= Config.Radius and not Effects.isImmune(kart.model) then
				Effects.singularity(kart.model, well.pos, Config.PullSeconds)
			end
		end
	end

	if now >= session.nextOpen and #session.wells < Config.MaxLive and #karts > 0 then
		local band = Config.Interval
		session.nextOpen = now + band.Min + math.random() * (band.Max - band.Min)
		open(session, karts, now)
	end
end

local function stepAll()
	local now = os.clock()
	for _, session in sessions do
		if session.active then
			stepSession(session, now)
		end
	end
end

local function ensureHeartbeat()
	if heartbeat then
		return
	end
	heartbeat = RunService.Heartbeat:Connect(function(dt)
		accumulated += dt
		if accumulated < 1 / Config.TickHz then
			return
		end
		accumulated = 0
		stepAll()
	end)
end

local function stopHeartbeat()
	if not heartbeat then
		return
	end
	for _ in sessions do
		return
	end
	heartbeat:Disconnect()
	heartbeat = nil
end

--- The arena whose road actually runs under this layer's karts. An attribute survives on a clone that
--- is still being torn down, so when two claim one layer the karts are the tie-break.
local function arenaUnder(layer: string): (Instance?, number)
	local karts = kartsOf(layer)
	local named = MatchLayer.arenaFor(layer)
	if #karts == 0 then
		return named, 0
	end
	local probe = karts[1].pos
	local arenas = workspace:FindFirstChild("Arenas")
	local best: Instance? = nil
	local bestD = math.huge
	for _, arena in (if arenas then arenas:GetChildren() else { named } :: { any }) do
		if not arena then
			continue
		end
		local path = RoadPath.read(arena:FindFirstChild("GameLogic"))
		if not path or #path.positions < 2 then
			continue
		end
		local idx = RoadPath.nearestIndex(path, probe)
		local d = (path.positions[idx] - probe).Magnitude
		if d < bestD then
			best, bestD = arena, d
		end
	end
	return best or named, bestD
end

--- Start the storm for one race. Every refusal says which gate shut it.
function RiftStormService.start(mapRoot: Instance?, layer: string, mapName: string?): boolean
	if sessions[layer] then
		return false
	end
	if not armed() then
		return false -- stood down: the normal state of a parked event, not a fault to report
	end
	if not MatchLayer.isMatch(layer) then
		Log.printf("[Rift] not opened on %s: not a match layer", layer)
		return false
	end
	if hardOnly() and not MapConfig.HasObstacles(mapName) then
		Log.printf("[Rift] not opened on %s: %s is not a hard map (/rift anymap lifts this)",
			layer, tostring(mapName))
		return false
	end
	local path = if mapRoot then RoadPath.read(mapRoot:FindFirstChild("GameLogic")) else nil
	if not path or #path.positions < 2 then
		Log.printf("[Rift] not opened on %s: %s has no RoadNodes", layer, tostring(mapName))
		return false
	end
	local here = kartsOf(layer)
	if #here > 0 then
		local idx = RoadPath.nearestIndex(path, here[1].pos)
		local away = (path.positions[idx] - here[1].pos).Magnitude
		if away > ARENA_MATCH then
			Log.printf("[Rift] not opened on %s: road %.0f studs from the karts -- wrong arena", layer, away)
			return false
		end
	end

	local rayParams = RaycastParams.new()
	rayParams.FilterType = Enum.RaycastFilterType.Exclude
	local kf = MatchScene.kartsFolder(layer)
	rayParams.FilterDescendantsInstances = if kf then { kf } else {}

	sessions[layer] = {
		layer = layer,
		path = path,
		active = true,
		wells = {},
		nextOpen = os.clock() + Config.FirstDelay,
		rayParams = rayParams,
		said = false,
	}
	ensureHeartbeat()
	fire(layer, snapshotFor(sessions[layer]))
	Log.printf("[Rift] storm open on %s (%s)", layer, tostring(mapName))
	return true
end

function RiftStormService.stop(layer: string)
	local session = sessions[layer]
	if not session then
		return
	end
	session.active = false
	sessions[layer] = nil
	fire(layer, { live = false })
	stopHeartbeat()
end

function RiftStormService.openLive(): number
	local opened = 0
	for _, kf in MatchScene.allKartFolders() do
		local scene = kf.Parent
		local layer = if scene then scene.Name else ""
		if not MatchLayer.isMatch(layer) or sessions[layer] then
			continue
		end
		if not (scene and scene:GetAttribute("Map")) then
			continue -- the lobby has a kart folder too, and it is not a race
		end
		local arena = arenaUnder(layer)
		local map = scene:GetAttribute("Map")
		if RiftStormService.start(arena, layer, if typeof(map) == "string" then map else nil) then
			opened += 1
		end
	end
	return opened
end

--- /rift now. One well in front of the caller, this second.
function RiftStormService.openNow(player: Player?): string
	local layer = if player then MatchLayer.viewLayer(player) else ""
	local session = sessions[layer]
	if not session then
		RiftStormService.openLive()
		session = sessions[layer]
	end
	if not session then
		return "no storm here (see console)"
	end
	local karts = kartsOf(layer)
	local me: { Kart } = {}
	for _, kart in karts do
		if player and kart.uid == player.UserId then
			table.insert(me, kart)
		end
	end
	if #me == 0 then
		return "no kart of yours here"
	end
	local before = #session.wells
	open(session, me, os.clock())
	return if #session.wells > before then "well opening" else "blocked (too close to a kart)"
end

function RiftStormService.setAnyMap(on: boolean)
	workspace:SetAttribute(Config.AnyMapAttr, on)
	Log.printf("[Rift] hard-map gate %s", if on then "LIFTED (any map)" else "back on")
	if on and armed() then
		RiftStormService.openLive()
	end
end

function RiftStormService.setArmed(on: boolean, by: string?)
	workspace:SetAttribute(Config.Attr, on)
	Log.printf("[Rift] storm %s%s", if on then "ARMED" else "stood down", if by then " by " .. by else "")
	if on then
		RiftStormService.openLive()
	else
		for layer in sessions do
			RiftStormService.stop(layer)
		end
	end
end

function RiftStormService.status(): string
	local races, wells = 0, 0
	for _, session in sessions do
		races += 1
		wells += #session.wells
	end
	return string.format("storm %s%s, %d race(s), %d well(s)",
		if armed() then "ARMED" else "off",
		if hardOnly() then "" else " (any map)",
		races, wells)
end

function RiftStormService:Init() end

function RiftStormService:Start()
	Network.getRemoteEvent(Config.Remote)

	local function sendState(player: Player)
		local session = sessions[MatchLayer.viewLayer(player)]
		Network:FireClient(Config.Remote, player, if session then snapshotFor(session) else { live = false })
	end

	Network.OnServerEvent(Config.Remote):Connect(sendState)

	local function watch(player: Player)
		PlayerConns.track(player, player:GetAttributeChangedSignal(MatchLayer.VIEW_ATTR):Connect(function()
			sendState(player)
		end))
	end
	for _, player in Players:GetPlayers() do
		watch(player)
	end
	Players.PlayerAdded:Connect(watch)
end

return RiftStormService
