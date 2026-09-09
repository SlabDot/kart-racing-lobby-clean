--!strict
--@title: BoulderRunService
--[[@description:
	Boulder Run. One enormous rock rolls the lap behind the field and sheds smaller ones as it goes.

	IT PUNISHES BOTH ENDS. The roller paces off whoever is LAST and rubber-bands to hold a set gap
	behind them, so falling off the back means a rock is on you and the only answer is to drive; the
	debris it sheds rolls FORWARD faster than the pack and sweeps up through the field until it reaches
	the leader. No position on the road is safe on its own, which is what stops it being a tax on
	whoever is already losing.

	Everything is measured in NODE INDEX along the racing line (RoadPath.loopDelta handles the wrap),
	because "who is last" and "how far behind is the rock" are questions about progress, not about
	distance -- two karts on opposite sides of a hairpin are close together and half a lap apart.

	POSITIONS COME FROM KartRegistry, never from a kart Model: the server does not move the Body.

	ON for hard maps (BoulderRunConfig.Enabled + HardOnly); /boulder off stands it down for a server.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local ServerScriptService = game:GetService("ServerScriptService")

local Config = require(ReplicatedStorage.Config.BoulderRunConfig)
local MapConfig = require(ReplicatedStorage.Config.MapConfig)
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local RoadPath = require(ReplicatedStorage.Scripts.RoadPath)
local Network = require(ReplicatedStorage.Scripts.Network)
local Effects = require(ReplicatedStorage.Scripts.Abilities.Util.Effects)
local Log = require(ReplicatedStorage.Scripts.Log)
local KartRegistry = require(ServerScriptService.Services.KartService.Registry)
local PlayerConns = require(script:FindFirstAncestor("Services").Core.PlayerConns)

local BoulderRunService = {}

local ARENA_MATCH = 2500 -- a road further than this from the karts belongs to another arena slot

type Rock = {
	id: number,
	idx: number, -- progress along the racing line, as a fractional node index
	pos: Vector3,
	lat: number, -- studs off the centre line
	speed: number,
	weave: number, -- phase of its wander; the roller does not use it
	dies: number?, -- debris only
}

type Kart = { model: Model, uid: number, pos: Vector3, idx: number }

type Session = {
	layer: string,
	path: RoadPath.Path,
	spacing: number,
	nodes: number,
	active: boolean,
	roller: Rock,
	debris: { Rock },
	nextShed: number,
	rolling: boolean, -- a wave is running; between them there is no rock at all
	intensity: number, -- 0 to 1 from the director; 0 parks the rock, and it owns the shedding rate
	directed: boolean, -- a director is driving it, so the internal wave timer stands down
	waveAt: number, -- ...and when that changes
	waveStart: number, -- when THIS wave began, which is what its size is measured from
	startAt: number,
	sendAt: number,
	hitAt: { [number]: number },
	said: boolean,
}

local sessions: { [string]: Session } = {}
-- Asked for, waiting out its opening delay. Held so a second start (an admin arming what Match already
-- queued) cannot open the same race twice.
local pending: { [string]: boolean } = {}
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

-- ONE RACE'S OWN ANSWER, and it beats the server-wide switch. A chat command is aimed by the admin
-- who typed it -- they are standing in one match, not running the server -- while the panel and the
-- config default speak for everything. Cleared when the race ends (see stop), or a recycled layer id
-- would hand the next race the last one's argument.
local overrides: { [string]: boolean } = {}

local function armedFor(layer: string): boolean
	local own = overrides[layer]
	if own ~= nil then
		return own
	end
	return armed()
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

-- The sim's position, not the model's: the server does not move a kart's Body, so a Model's CFrame is
-- where it was built. See KartRegistry's own header.
local function kartsOf(session: Session): { Kart }
	local out: { Kart } = {}
	local kf = MatchScene.kartsFolder(session.layer)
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
			table.insert(out, { model = m, uid = id, pos = pos, idx = RoadPath.nearestIndex(session.path, pos) })
		end
	end
	return out
end

-- Where a fractional node index sits in the world, `lat` studs across the road. Interpolated between
-- the two nodes rather than snapped to one: a rock the size of a house stepping 49 studs at a time
-- reads as a slideshow.
local function pointAt(session: Session, idx: number, lat: number): Vector3
	local n = session.nodes
	local positions = session.path.positions
	local i = ((math.floor(idx) - 1) % n) + 1
	local nextI = (i % n) + 1
	local a, b = positions[i], positions[nextI]
	local at = a:Lerp(b, idx - math.floor(idx))
	local heading = b - a
	local flat = Vector3.new(heading.X, 0, heading.Z)
	if flat.Magnitude < 1e-3 then
		return at
	end
	local dir = flat.Unit
	return at + Vector3.new(-dir.Z, 0, dir.X) * lat
end

local function wireRock(rock: Rock): any
	return { i = rock.id, p = rock.pos }
end

-- How big it is right now: it grows across the wave and the hit test uses this same number.
local function rollerRadius(session: Session, now: number): number
	local a = math.clamp((now - session.waveStart) / Config.GrowSeconds, 0, 1)
	return Config.Radius + (Config.RadiusMax - Config.Radius) * a
end

local function wireRoller(session: Session, now: number): any
	return { i = 0, p = session.roller.pos, r = rollerRadius(session, now) }
end

local function snapshotFor(session: Session): any
	local rows: { any } = {}
	for _, rock in session.debris do
		table.insert(rows, wireRock(rock))
	end
	return { live = true, rolling = session.rolling, roller = wireRoller(session, os.clock()), debris = rows }
end

local function hit(session: Session, kart: Kart, from: Vector3, out: number, up: number,
	tumble: number, stun: number)
	local now = os.clock()
	if now - (session.hitAt[kart.uid] or -math.huge) < Config.HitGrace or Effects.isImmune(kart.model) then
		return
	end
	session.hitAt[kart.uid] = now
	local away = Vector3.new(kart.pos.X - from.X, 0, kart.pos.Z - from.Z)
	if away.Magnitude < 1e-3 then
		away = Vector3.xAxis
	end
	Effects.fling(kart.model, away.Unit, out, up)
	Effects.tumble(kart.model, Config.TumbleRate, tumble)
	Effects.stun(kart.model, stun)
end

-- Drop it in behind whoever is last, a good gap back. Every wave starts as a fresh chase rather than
-- resuming wherever the last one gave up.
local function placeBehind(session: Session, karts: { Kart }, gap: number)
	if #karts == 0 then
		return
	end
	local last = karts[1].idx
	for _, kart in karts do
		if RoadPath.loopDelta(kart.idx, last, session.nodes) < 0 then
			last = kart.idx
		end
	end
	session.roller.idx = last - gap / session.spacing
	if session.roller.idx < 1 then
		session.roller.idx += session.nodes
	end
	session.roller.pos = pointAt(session, session.roller.idx, 0) + Vector3.yAxis * Config.Height
end

local function shed(session: Session)
	if #session.debris >= Config.MaxDebris then
		return
	end
	nextId += 1
	local band = Config.DebrisSpeed
	table.insert(session.debris, {
		id = nextId,
		idx = session.roller.idx,
		pos = session.roller.pos,
		lat = (math.random() * 2 - 1) * Config.DebrisSpread,
		speed = band.Min + math.random() * (band.Max - band.Min),
		weave = math.random() * math.pi * 2,
		dies = os.clock() + Config.DebrisLife,
	})
end

local function stepSession(session: Session, dt: number, now: number)
	local karts = kartsOf(session)
	local roller = session.roller

	-- THE WAVE. Between waves there is no rock and no debris at all: the relief is half of what makes
	-- the next rumble work, and a hazard nobody can do anything about stops being looked at.
	if not session.directed and now >= session.waveAt then
		session.rolling = not session.rolling
		local band = if session.rolling then Config.WaveOn else Config.WaveOff
		session.waveAt = now + band.Min + math.random() * (band.Max - band.Min)
		if session.rolling then
			session.waveStart = now
			placeBehind(session, karts, Config.TrailStuds * 1.6)
			session.nextShed = now + 1
		else
			table.clear(session.debris)
			fire(session.layer, { rolling = false })
		end
	end
	if not session.rolling then
		return
	end

	-- WHO IS LAST, in progress rather than in distance: the roller holds its gap behind them, closing
	-- when they drop off and easing when they drive. A racer who is being caught can always drive out
	-- of it, which is the difference between a chase and a countdown.
	local trail = Config.TrailStuds / session.spacing
	local behind = math.huge
	for _, kart in karts do
		local delta = RoadPath.loopDelta(kart.idx, roller.idx, session.nodes)
		if delta >= 0 and delta < behind then
			behind = delta
		end
	end
	local speed = Config.Speed
	if behind < math.huge then
		local err = behind - trail
		speed = math.clamp(Config.Speed + err * session.spacing * 0.35, Config.MinSpeed, Config.MaxSpeed)
	end
	roller.speed = speed
	roller.idx += speed * dt / session.spacing
	if roller.idx > session.nodes then
		roller.idx -= session.nodes
	end
	roller.pos = pointAt(session, roller.idx, 0) + Vector3.yAxis * Config.Height

	local radius = rollerRadius(session, now)
	for _, kart in karts do
		if (Vector3.new(kart.pos.X - roller.pos.X, 0, kart.pos.Z - roller.pos.Z)).Magnitude <= radius then
			hit(session, kart, roller.pos, Config.FlingOut, Config.FlingUp, Config.TumbleSeconds,
				Config.StunSeconds)
		end
	end

	for i = #session.debris, 1, -1 do
		local rock = session.debris[i]
		if rock.dies and now >= rock.dies then
			table.remove(session.debris, i)
			continue
		end
		rock.idx += rock.speed * dt / session.spacing
		if rock.idx > session.nodes then
			rock.idx -= session.nodes
		end
		local lat = rock.lat * math.sin(now / Config.DebrisWeave * math.pi * 2 + rock.weave)
		rock.pos = pointAt(session, rock.idx, lat) + Vector3.yAxis * (Config.DebrisRadius * 0.5)
		local spent = false
		for _, kart in karts do
			if (Vector3.new(kart.pos.X - rock.pos.X, 0, kart.pos.Z - rock.pos.Z)).Magnitude
				<= Config.DebrisRadius + 4 then
				hit(session, kart, rock.pos, Config.DebrisFlingOut, Config.DebrisFlingUp,
					Config.DebrisTumbleSeconds, Config.DebrisStun)
				spent = Config.DebrisBreaksOnHit
			end
		end
		if spent then
			table.remove(session.debris, i)
		end
	end

	if now >= session.nextShed then
		local heat = session.intensity
		local lo, hi = Config.ShedInterval, Config.ShedIntervalPeak
		session.nextShed = now
			+ (lo.Min + (hi.Min - lo.Min) * heat)
			+ math.random() * ((lo.Max + (hi.Max - lo.Max) * heat) - (lo.Min + (hi.Min - lo.Min) * heat))
		shed(session)
	end
end

local function stepAll(dt: number)
	local now = os.clock()
	for _, session in sessions do
		if not session.active or now < session.startAt then
			continue
		end
		stepSession(session, dt, now)
		if session.rolling and now >= session.sendAt then
			session.sendAt = now + 1 / Config.SendHz
			local rows: { any } = {}
			for _, rock in session.debris do
				table.insert(rows, wireRock(rock))
			end
			fire(session.layer, { rolling = true, roller = wireRoller(session, now), debris = rows })
			if not session.said then
				session.said = true
				Log.printf("[Boulder] rolling on %s -- %d viewer(s)", session.layer, #viewersOf(session.layer))
			end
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
		local step = accumulated
		accumulated = 0
		stepAll(step)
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

--- The arena whose road actually runs under this layer's karts: an attribute survives on a clone still
--- being torn down, so when two claim one layer the karts are the tie-break.
local function arenaUnder(layer: string): (Instance?, number)
	local named = MatchLayer.arenaFor(layer)
	local kf = MatchScene.kartsFolder(layer)
	local probe: Vector3? = nil
	if kf then
		for _, m in kf:GetChildren() do
			if m:IsA("Model") then
				local uid = m:GetAttribute("OwnerUserId")
				probe = KartRegistry.positionByModel(m)
					or KartRegistry.positionByUserId(if typeof(uid) == "number" then uid else 0)
				if probe then
					break
				end
			end
		end
	end
	if not probe then
		return named, 0
	end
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

--- Start the run for one race. Every refusal says which gate shut it.
function BoulderRunService.start(mapRoot: Instance?, layer: string, mapName: string?, delay: number?): boolean
	if sessions[layer] or pending[layer] then
		return false
	end
	if not armedFor(layer) then
		return false -- stood down: the normal state of a parked event, not a fault to report
	end
	if not MatchLayer.isMatch(layer) then
		Log.printf("[Boulder] not opened on %s: not a match layer", layer)
		return false
	end
	if hardOnly() and not MapConfig.HasObstacles(mapName) then
		Log.printf("[Boulder] not opened on %s: %s is not a hard map (/boulder anymap lifts this)",
			layer, tostring(mapName))
		return false
	end
	-- NOTHING EXISTS UNTIL THE DELAY IS UP -- no ships, no rock, no session at all. A hard race has to
	-- be a race before it is an event, and everything the world is read for (who is last, where they
	-- are) is read when it opens rather than at the flag, when the grid has not moved yet. An admin
	-- arming it by hand passes 0: they are asking to see it, not to wait for it.
	local wait = delay or Config.OpenDelay
	if wait > 0 then
		pending[layer] = true
		Log.printf("[Boulder] run opens on %s in %ds", layer, wait)
		task.delay(wait, function()
			pending[layer] = nil
			BoulderRunService.start(mapRoot, layer, mapName, 0)
		end)
		return true
	end

	local path = if mapRoot then RoadPath.read(mapRoot:FindFirstChild("GameLogic")) else nil
	if not path or #path.positions < 2 then
		Log.printf("[Boulder] not opened on %s: %s has no RoadNodes", layer, tostring(mapName))
		return false
	end

	local session: Session = {
		layer = layer,
		path = path,
		spacing = RoadPath.meanSpacing(path),
		nodes = #path.positions,
		active = true,
		roller = { id = 0, idx = 1, pos = Vector3.zero, lat = 0, speed = Config.Speed, weave = 0, dies = nil },
		debris = {},
		nextShed = os.clock() + Config.FirstDelay,
		rolling = false,
		intensity = 1,
		directed = false,
		waveAt = os.clock() + Config.FirstDelay,
		waveStart = os.clock() + Config.FirstDelay,
		startAt = os.clock() + Config.FirstDelay,
		sendAt = 0,
		hitAt = {},
		said = false,
	}

	local karts = kartsOf(session)
	if #karts > 0 then
		local idx = RoadPath.nearestIndex(path, karts[1].pos)
		local away = (path.positions[idx] - karts[1].pos).Magnitude
		if away > ARENA_MATCH then
			Log.printf("[Boulder] not opened on %s: road %.0f studs from the karts -- wrong arena",
				layer, away)
			return false
		end
		-- IT STARTS BEHIND THE LAST RACER, a good gap back: a rock that spawns on the grid has eaten
		-- somebody before the race has a shape.
		placeBehind(session, karts, Config.TrailStuds * 2)
	end
	session.roller.pos = pointAt(session, session.roller.idx, 0) + Vector3.yAxis * Config.Height

	sessions[layer] = session
	ensureHeartbeat()
	fire(layer, snapshotFor(session))
	Log.printf("[Boulder] run open on %s (%s)", layer, tostring(mapName))
	return true
end

--- Roll for `seconds` without the wave machinery interrupting: what the director hands out IS the
--- wave, and a rock that vanishes halfway through its own act is a chase nobody got to finish.
function BoulderRunService.roll(layer: string, seconds: number)
	local session = sessions[layer]
	if not session then
		return
	end
	local now = os.clock()
	session.startAt = 0
	session.rolling = true
	session.waveStart = now
	session.waveAt = now + seconds + 1
	session.nextShed = now + 1
	placeBehind(session, kartsOf(session), Config.TrailStuds * 1.6)
end

--- 0 to 1, from the director. 0 parks the rock entirely (there is no gentle version of being run over)
--- and everything above it is how heavily it sheds; the internal wave timer stands down while a
--- director is driving, because the running order is the wave now.
function BoulderRunService.setIntensity(layer: string, heat: number)
	local session = sessions[layer]
	if not session then
		return
	end
	session.directed = true
	session.intensity = math.clamp(heat, 0, 1)
	local rolling = session.intensity > 0
	if rolling == session.rolling then
		return
	end
	session.rolling = rolling
	if rolling then
		session.startAt = 0
		session.waveStart = os.clock()
		session.nextShed = os.clock() + 1
		placeBehind(session, kartsOf(session), Config.TrailStuds * 1.6)
	else
		table.clear(session.debris)
		fire(session.layer, { rolling = false })
	end
end

function BoulderRunService.stop(layer: string)
	local session = sessions[layer]
	if not session then
		return
	end
	session.active = false
	sessions[layer] = nil
	overrides[layer] = nil -- the race is over; the argument about it goes with it
	pending[layer] = nil -- ...and one that was still counting down never opens at all
	fire(layer, { live = false })
	stopHeartbeat()
end

function BoulderRunService.openLive(): number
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
		if BoulderRunService.start(arena, layer, if typeof(map) == "string" then map else nil, 0) then
			opened += 1
		end
	end
	return opened
end

--- /boulder now. Puts the rock right behind the caller and lets it off the leash at once.
function BoulderRunService.here(player: Player?): string
	local layer = if player then MatchLayer.viewLayer(player) else ""
	local session = sessions[layer]
	if not session then
		BoulderRunService.openLive()
		session = sessions[layer]
	end
	if not session then
		return "no run here (see console)"
	end
	local mine: Kart? = nil
	for _, kart in kartsOf(session) do
		if player and kart.uid == player.UserId then
			mine = kart
		end
	end
	if not mine then
		return "no kart of yours here"
	end
	local now = os.clock()
	session.startAt = 0
	session.nextShed = now
	session.rolling = true
	session.waveStart = now
	session.waveAt = now + Config.WaveOn.Max
	session.roller.idx = (mine :: Kart).idx - Config.TrailStuds / session.spacing
	if session.roller.idx < 1 then
		session.roller.idx += session.nodes
	end
	session.roller.pos = pointAt(session, session.roller.idx, 0) + Vector3.yAxis * Config.Height
	return "it is behind you"
end

--- /boulder from the chat: the caller's OWN race. An admin typing it is standing in one match and means
--- that one; the panel is where "every race on this server" lives.
function BoulderRunService.setForPlayer(player: Player, on: boolean): string
	local layer = MatchLayer.viewLayer(player)
	if not MatchLayer.isMatch(layer) then
		return "you are not in a race"
	end
	BoulderRunService.stop(layer)
	overrides[layer] = on
	if not on then
		return "off for your race"
	end
	local arena = arenaUnder(layer)
	local scene = MatchScene.scene(layer)
	local map = if scene then scene:GetAttribute("Map") else nil
	if BoulderRunService.start(arena, layer, if typeof(map) == "string" then map else nil, 0) then
		return "on for your race"
	end
	return "could not open (see console)"
end

function BoulderRunService.setAnyMap(on: boolean)
	workspace:SetAttribute(Config.AnyMapAttr, on)
	Log.printf("[Boulder] hard-map gate %s", if on then "LIFTED (any map)" else "back on")
	if on and armed() then
		BoulderRunService.openLive()
	end
end

function BoulderRunService.setArmed(on: boolean, by: string?)
	workspace:SetAttribute(Config.Attr, on)
	table.clear(overrides) -- a server-wide switch is the last word: no race keeps its own answer
	Log.printf("[Boulder] run %s%s", if on then "ARMED" else "stood down", if by then " by " .. by else "")
	if on then
		BoulderRunService.openLive()
	else
		for layer in sessions do
			BoulderRunService.stop(layer)
		end
	end
end

function BoulderRunService.status(): string
	local races, rocks = 0, 0
	for _, session in sessions do
		races += 1
		rocks += #session.debris
	end
	return string.format("run %s%s, %d race(s), %d rock(s)",
		if armed() then "ARMED" else "off",
		if hardOnly() then "" else " (any map)",
		races, rocks)
end

function BoulderRunService:Init() end

function BoulderRunService:Start()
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

return BoulderRunService
