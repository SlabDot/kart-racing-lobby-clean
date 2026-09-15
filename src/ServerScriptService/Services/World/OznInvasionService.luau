--!strict
--@title: OznInvasionService
--[[@description:
	The OZN invasion. Ships patrol the lap; a kart that comes near one gets LOCKED, and a locked ship
	turns, chases and bombs the road in front of it until it is shaken off -- outrun it, or wear one
	and it lets you go satisfied. That is the whole game the raid asks you to play, and it is why
	patrol pace sits well under a racing kart's.

	THE FLEET IS SERVER-OWNED, unlike everything else the raid draws: where a ship is decides who it
	bombs, so it cannot be a per-client flourish. It costs a handful of numbers a few times a second.
	Bombs stay what they were -- an impact point and the synced-clock instant it lands, sent to the
	players who perceive that match -- and the blast is the server's own proximity test at its own
	instant, so a client can draw the raid wrong but never change what it does.

	ON for hard maps (OznConfig.Enabled + HardOnly); /ozn off stands it down for a server and /ozn arms
	it again, opening on whatever is already racing. /ozn debug walks the path and says where it stops.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local ServerScriptService = game:GetService("ServerScriptService")

local Config = require(ReplicatedStorage.Config.OznConfig)
local MapConfig = require(ReplicatedStorage.Config.MapConfig)
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local RoadPath = require(ReplicatedStorage.Scripts.RoadPath)
local Network = require(ReplicatedStorage.Scripts.Network)
local Effects = require(ReplicatedStorage.Scripts.Abilities.Util.Effects)
local KartDamage = require(ReplicatedStorage.Scripts.Abilities.Util.KartDamage)
local Log = require(ReplicatedStorage.Scripts.Log)
local KartRegistry = require(ServerScriptService.Services.KartService.Registry)
local PlayerConns = require(script:FindFirstAncestor("Services").Core.PlayerConns)
local Import = require(script:FindFirstAncestor("Services").Import)

local OznInvasionService = {}

-- The impact ray. Generous at both ends because it is aimed at a ROAD NODE and a node is authored
-- wherever the map's author put it: some sit well above their tarmac, some are cut into a hill. A tight
-- ray is how the raid spent a race reporting "no ground under the aim" over a perfectly solid road.
local RAY_UP = 250
local RAY_DOWN = 900
-- A road a kart is racing on is a couple of thousand studs from it at the very most. Arena SLOTS sit
-- tens of thousands apart, so past this the path came from another copy of the map -- which is what a
-- recycled layer id gets you while a previous round's arena is still being torn down, and it flies the
-- whole raid a hundred thousand studs from the race.
local ARENA_MATCH = 2500

type Bomb = { id: number, pos: Vector3, at: number, target: number, ship: number }

type Ship = {
	id: number,
	idx: number, -- where it is along the racing line, as a fractional node index
	pos: Vector3,
	lift: number, -- its own slice of the ceiling
	wander: number, -- phase of its lateral drift, so four ships are not one line
	target: number?, -- the userId it has locked
	loseAt: number?, -- ...and when it gives up, if that kart stays away this long
	cooldown: { [number]: number }, -- userId -> os.clock before it may take them again
	nextDrop: number,
	nextGrab: number, -- ...and before it may pick anybody up again
}

type Kart = { model: Model, uid: number, pos: Vector3 }

type Session = {
	layer: string,
	path: RoadPath.Path,
	spacing: number,
	ships: { Ship },
	active: boolean,
	live: { [number]: Bomb },
	liveCount: number,
	rayParams: RaycastParams,
	huntAt: number, -- nothing is bombed until here: the grid is packed at the flag
	-- 0 to 1, driven by the director. 0 is CALM: the ships stay in the sky, patrolling and taking
	-- nobody, so a lull is a breath rather than an empty map. 1 is everything it has.
	intensity: number,
	nextDrop: number, -- THE RAID'S OWN CLOCK, not a ship's: see stepShips
	sendAt: number,
	hitAt: { [number]: number }, -- userId -> os.clock it was last caught (Config.HitGrace)
	grabbedAt: { [number]: number }, -- ...and when it was last picked up (Config.GrabVictimCooldown)
	said: boolean, -- the first bomb reports itself; after that the console stays quiet
	missed: boolean, -- ...and so does the first aim that finds nothing, with its numbers
}

local sessions: { [string]: Session } = {}
-- Asked for, waiting out its opening delay. Held so a second start (an admin arming what Match already
-- queued) cannot open the same race twice.
local pending: { [string]: boolean } = {}
local nextId = 0
local nextShipId = 0
local heartbeat: RBXScriptConnection? = nil
local accumulated = 0

-- The live switch: the attribute wins where it is set (that is what /ozn writes), the config default
-- answers when it is not.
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

-- WHERE A KART IS, asked of the SIM. THE SERVER DOES NOT MOVE THE BODY -- KartRegistry is the single
-- source of truth and its own header says so -- meaning `model:GetPivot()` here returns where the kart
-- was BUILT, not where it is. Every distance the raid measured off that was nonsense: it read the
-- karts 178,000 studs from their own road and refused to open on a perfectly good arena.
-- FIND-only. MatchScene.kartsFolder is create-or-get on the server, and this runs from a Heartbeat:
-- a session that outlives its match would re-create the scene teardown had just destroyed, every
-- frame, leaving the party perceiving a layer whose karts are gone.
local function findScene(layer: string): Folder?
	local root = workspace:FindFirstChild("Matches")
	local scene = root and root:FindFirstChild(MatchScene.sceneId(layer))
	return if scene and scene:IsA("Folder") then scene :: Folder else nil
end

local function findKartsFolder(layer: string): Folder?
	local scene = findScene(layer)
	local kf = scene and scene:FindFirstChild("Karts")
	return if kf and kf:IsA("Folder") then kf :: Folder else nil
end

local function kartsOf(layer: string): { Kart }
	local out: { Kart } = {}
	local kf = findKartsFolder(layer)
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
		if not pos then
			continue -- not registered = not simulating = not somewhere to measure a raid against
		end
		table.insert(out, { model = m, uid = id, pos = pos })
	end
	return out
end

local function flat(a: Vector3, b: Vector3): number
	return (Vector3.new(a.X, 0, a.Z) - Vector3.new(b.X, 0, b.Z)).Magnitude
end

local function shipRows(session: Session): { any }
	local rows: { any } = {}
	for _, ship in session.ships do
		table.insert(rows, { i = ship.id, p = ship.pos, u = ship.target or 0 })
	end
	return rows
end

local function wireBomb(bomb: Bomb): any
	return { i = bomb.id, p = bomb.pos, t = bomb.at, u = bomb.target, s = bomb.ship }
end

local function snapshotFor(session: Session): any
	local bombs: { any } = {}
	for _, bomb in session.live do
		table.insert(bombs, wireBomb(bomb))
	end
	return { live = true, hunt = session.intensity > 0, ships = shipRows(session), bombs = bombs }
end

local function releaseLock(ship: Ship, uid: number, now: number)
	ship.cooldown[uid] = now + Config.LockCooldown
	ship.target = nil
	ship.loseAt = nil
end

local function detonate(session: Session, bomb: Bomb)
	session.live[bomb.id] = nil
	session.liveCount -= 1
	local caught = false
	for _, kart in kartsOf(session.layer) do
		if (kart.pos - bomb.pos).Magnitude > Config.BlastRadius or Effects.isImmune(kart.model) then
			continue
		end
		local away = Vector3.new(kart.pos.X - bomb.pos.X, 0, kart.pos.Z - bomb.pos.Z)
		if away.Magnitude < 1e-3 then
			away = Vector3.xAxis
		end
		away = away.Unit
		local reach = math.clamp((kart.pos - bomb.pos).Magnitude / Config.BlastRadius, 0, 1)
		KartDamage.hit(kart.model, Config.Damage + (Config.DamageEdge - Config.Damage) * reach, away)
		Effects.shove(kart.model, away * Config.BumpStuds, Config.BumpSeconds)
		session.hitAt[kart.uid] = os.clock()
		caught = caught or kart.uid == bomb.target
	end
	-- A HIT IS AN ENDING. The ship it was aimed for got what it was chasing, so it lets go and goes
	-- back to the lap: without this a kart that takes one is bombed again while it is still tumbling,
	-- which is not difficulty, it is a kart that never drives again.
	if caught then
		local now = os.clock()
		for _, ship in session.ships do
			if ship.id == bomb.ship and ship.target == bomb.target then
				releaseLock(ship, bomb.target, now)
			end
		end
	end
end

-- One point on the road, `studs` up the chain from `idx`, `lat` studs across it, dropped onto whatever
-- the ray finds. Solved along the PATH rather than along the kart's nose, so a bomb aimed at a racer
-- mid-corner still lands on the track.
--
-- The ray is an accuracy pass, NOT the answer: a road node is on the road by definition, so a miss
-- falls back to the node's own height rather than cancelling the bomb. Cancelling is what turned a
-- whole race into "no ground under the aim" with a solid road under every one of them.
local function impactAt(session: Session, idx: number, studs: number, lat: number): (Vector3, boolean)
	local aim = RoadPath.lookahead(session.path, idx, studs)
	local heading = RoadPath.headingAt(session.path, aim) or Vector3.xAxis
	local side = Vector3.new(-heading.Z, 0, heading.X)
	local at = aim + side * lat
	local hit = workspace:Raycast(at + Vector3.yAxis * RAY_UP, Vector3.yAxis * -RAY_DOWN, session.rayParams)
	if hit then
		return hit.Position, true
	end
	return Vector3.new(at.X, aim.Y, at.Z), false
end

local function commit(session: Session, ship: Ship, pos: Vector3, target: number, delay: number)
	nextId += 1
	local bomb: Bomb = {
		id = nextId,
		pos = pos,
		at = workspace:GetServerTimeNow() + Config.FallSeconds + delay,
		target = target,
		ship = ship.id,
	}
	session.live[bomb.id] = bomb
	session.liveCount += 1
	fire(session.layer, { bomb = wireBomb(bomb) })
	-- The VIEWER COUNT is the half of this that cannot be seen from either end: a bomb committed to
	-- nobody looks identical, from the server, to a bomb the clients ignored.
	if not session.said then
		session.said = true
		Log.printf("[Ozn] first bomb away on %s at %.0f,%.0f,%.0f -- sent to %d viewer(s)",
			session.layer, pos.X, pos.Y, pos.Z, #viewersOf(session.layer))
	end
	-- The bots get to flinch. Guarded because the raid is not allowed to depend on it: a bot-side
	-- fault must cost the flinch, never the bombing.
	local Bots = Import("BotDriver")
	if Bots and Bots.scatter then
		Bots.scatter(session.layer, pos, Config.BlastRadius)
	end
	task.delay(Config.FallSeconds + delay, function()
		if session.active and session.live[bomb.id] then
			detonate(session, bomb)
		end
	end)
end

-- A ship bombs the road in front of the kart it has locked: the stretch that kart covers WHILE THE
-- BOMB FALLS, biased a shade long and scattered around the line it is actually on. Aim short and a
-- fast kart is never in danger, which is most of what makes a hazard read as set dressing.
-- Returns how many it committed, which is also what makes `pcall(bombTarget, ...)` type.
local function bombTarget(session: Session, ship: Ship, kart: Kart): number
	local idx = RoadPath.nearestIndex(session.path, kart.pos)
	local speed = math.abs(KartRegistry.velocityByModel(kart.model) or 0)
	local lead = math.clamp(speed * Config.LeadSeconds * Config.LeadBias, Config.LeadMin, Config.LeadMax)
	local node = session.path.positions[idx]
	local heading = RoadPath.headingAt(session.path, node) or Vector3.xAxis
	local side = Vector3.new(-heading.Z, 0, heading.X)
	-- Clamped: a kart rescued, flung or driving the scenery reads as a huge lateral offset, and the
	-- aim would follow it off the map instead of bombing the road it is coming back to.
	local own = math.clamp((kart.pos.X - node.X) * side.X + (kart.pos.Z - node.Z) * side.Z,
		-Config.MaxLateral, Config.MaxLateral)

	local chance = Config.SalvoChanceLow + (Config.SalvoChance - Config.SalvoChanceLow) * session.intensity
	local salvo = if math.random() < chance then Config.SalvoCount else 1
	local sent = 0
	for k = 0, salvo - 1 do
		if session.liveCount >= Config.MaxLive then
			break
		end
		local lat = own + (math.random() * 2 - 1) * Config.Spread
		local at, onGround = impactAt(session, idx, lead + k * Config.SalvoGapStuds, lat)
		if not onGround and not session.missed then
			session.missed = true
			Log.printf("[Ozn] %s: no ray hit at lead %.0f lat %.0f (node %d) -- using the node height",
				session.layer, lead, lat, idx)
		end
		commit(session, ship, at, kart.uid, k * Config.SalvoGapSeconds)
		sent += 1
	end
	return sent
end

-- IT PICKS YOU UP. A locked ship that is genuinely overhead holds its beam for a beat, lifts the kart,
-- carries it, and lets go: the lift is the UFO ability's own (Effects.levitate), and the fall is most
-- of what it costs. The beat before it is the only warning, which is why the ship has to be close
-- enough to be seen doing it.
local function tryGrab(session: Session, ship: Ship, kart: Kart, now: number): boolean
	if now < ship.nextGrab or now < (session.grabbedAt[kart.uid] or -math.huge) then
		return false
	end
	if flat(ship.pos, kart.pos) > Config.GrabRange or Effects.isImmune(kart.model) then
		return false
	end
	ship.nextGrab = now + Config.GrabCooldown
	session.grabbedAt[kart.uid] = now + Config.GrabVictimCooldown
	local at = workspace:GetServerTimeNow()
	fire(session.layer, { grab = {
		s = ship.id,
		u = kart.uid,
		t = at,
		e = at + Config.GrabWindUp + Config.GrabSeconds,
	} })
	task.delay(Config.GrabWindUp, function()
		if session.active and kart.model.Parent then
			Effects.levitate(kart.model, Config.GrabLift, Config.GrabSeconds)
		end
	end)
	Log.printf("[Ozn] %s: ship %d took %d", session.layer, ship.id, kart.uid)
	return true
end

local function pointOnPath(session: Session, ship: Ship, now: number): Vector3
	local n = #session.path.positions
	local idx = ((math.floor(ship.idx) - 1) % n) + 1
	local at = session.path.positions[idx]
	local heading = RoadPath.headingAt(session.path, at) or Vector3.xAxis
	local side = Vector3.new(-heading.Z, 0, heading.X)
	local drift = math.sin(now / Config.WanderSeconds * math.pi * 2 + ship.wander) * Config.LateralWander
	return at + side * drift + Vector3.yAxis * (Config.SaucerHeight + ship.lift)
end

-- Who this ship takes: the nearest kart inside its aggro ring that it has not just let go of, and that
-- no other ship is already on. A pack all locked by one ship is one bombing run pretending to be four.
local function acquire(session: Session, ship: Ship, karts: { Kart }, now: number): Kart?
	local best: Kart? = nil
	local bestD = Config.AggroRadius
	for _, kart in karts do
		if (ship.cooldown[kart.uid] or 0) > now then
			continue
		end
		local taken = false
		for _, other in session.ships do
			if other ~= ship and other.target == kart.uid then
				taken = true
				break
			end
		end
		if taken then
			continue
		end
		local d = flat(ship.pos, kart.pos)
		if d < bestD then
			best, bestD = kart, d
		end
	end
	return best
end

local function stepShips(session: Session, dt: number, now: number)
	local karts = kartsOf(session.layer)
	local byId: { [number]: Kart } = {}
	for _, kart in karts do
		byId[kart.uid] = kart
	end
	local hunting = now >= session.huntAt and session.intensity > 0

	for _, ship in session.ships do
		local kart = if ship.target then byId[ship.target] else nil
		if ship.target and (not kart or session.intensity <= 0) then
			-- Calm lets everyone go. The ships stay up there -- the map never empties between acts --
			-- but nothing in the sky is coming for anybody.
			ship.target, ship.loseAt, kart = nil, nil, nil
		end

		if kart then
			-- OUTRUN IT. Distance alone is not escape: hold it for EscapeSeconds and the lock breaks, so
			-- one boost past the ring buys nothing and a clean stretch of road buys everything.
			local d = flat(ship.pos, kart.pos)
			if d > Config.EscapeRadius then
				ship.loseAt = ship.loseAt or (now + Config.EscapeSeconds)
			else
				ship.loseAt = nil
			end
			if ship.loseAt and now >= ship.loseAt then
				releaseLock(ship, kart.uid, now)
				kart = nil
			end
		elseif hunting then
			kart = acquire(session, ship, karts, now)
			if kart then
				ship.target = kart.uid
				ship.loseAt = nil
				ship.nextDrop = now + Config.LockDelay -- a beat to be seen turning before the first falls
			end
		end

		if kart then
			local want = kart.pos + Vector3.yAxis * (Config.SaucerHeight + ship.lift)
			local step = want - ship.pos
			local reach = Config.ChaseSpeed * dt
			ship.pos = if step.Magnitude <= reach then want else ship.pos + step.Unit * reach
			ship.idx = RoadPath.nearestIndex(session.path, ship.pos)
			if hunting then
				tryGrab(session, ship, kart, now)
			end
		else
			ship.idx += Config.PatrolSpeed * dt / session.spacing
			local n = #session.path.positions
			if ship.idx > n then
				ship.idx -= n
			end
			local want = pointOnPath(session, ship, now)
			local step = want - ship.pos
			local reach = Config.PatrolSpeed * dt * 1.6 -- it may cut a corner to rejoin its own lane
			ship.pos = if step.Magnitude <= reach then want else ship.pos + step.Unit * reach
		end
	end
end

-- THE BOMBING IS THE RAID'S OWN CLOCK, and it is deliberately not a ship's. Hanging every bomb off a
-- lock means one fault anywhere in the hunt -- a ship on the wrong arena, an aggro ring nobody enters,
-- a cooldown that never clears -- is a raid that drops nothing at all, and that has now happened twice.
-- Locked karts are simply bombed FIRST: the hunt decides who, never whether.
local function bombSomeone(session: Session, now: number)
	local heat = session.intensity
	if heat <= 0 or now < session.huntAt or now < session.nextDrop then
		return
	end
	-- Everything about how hard it is bombing rides the intensity: the gap between bombs, how many may
	-- be in the air, and how often one is a salvo. Read together they are the difference between a
	-- raid warming up and a raid at its worst, which is the thing a flat rate could never say.
	local ceiling = Config.MaxLiveLow + (Config.MaxLive - Config.MaxLiveLow) * heat
	if session.liveCount >= ceiling then
		return
	end
	local lo, hi = Config.DropInterval, Config.DropIntervalPeak
	local gapMin = lo.Min + (hi.Min - lo.Min) * heat
	local gapMax = lo.Max + (hi.Max - lo.Max) * heat
	session.nextDrop = now + gapMin + math.random() * (gapMax - gapMin)

	local all = kartsOf(session.layer)
	local karts: { Kart } = {}
	for _, kart in all do
		if now - (session.hitAt[kart.uid] or -math.huge) >= Config.HitGrace then
			table.insert(karts, kart)
		end
	end
	if #karts == 0 then
		return
	end
	local hunted: { Kart } = {}
	for _, kart in karts do
		for _, ship in session.ships do
			if ship.target == kart.uid then
				table.insert(hunted, kart)
				break
			end
		end
	end
	local pool = if #hunted > 0 then hunted else karts
	local kart = pool[math.random(1, #pool)]

	-- Whichever ship is nearest gets the credit, so the beam comes out of something overhead.
	local ship = session.ships[1]
	if not ship then
		return
	end
	for _, other in session.ships do
		if other.target == kart.uid or flat(other.pos, kart.pos) < flat(ship.pos, kart.pos) then
			ship = other
		end
	end
	bombTarget(session, ship, kart)
end

local function stepAll(dt: number)
	local now = os.clock()
	for _, session in sessions do
		if not session.active then
			continue
		end
		stepShips(session, dt, now)
		bombSomeone(session, now)
		if now >= session.sendAt then
			session.sendAt = now + 1 / Config.ShipSendHz
			fire(session.layer, { hunt = session.intensity > 0, ships = shipRows(session) })
		end
	end
end

local function ensureHeartbeat()
	if heartbeat then
		return
	end
	heartbeat = RunService.Heartbeat:Connect(function(dt)
		accumulated += dt
		if accumulated < 1 / Config.ShipTickHz then
			return
		end
		local step = accumulated
		accumulated = 0
		stepAll(step)
	end)
end

-- Parks itself: with no raid running there is nothing to step, and this is a server Heartbeat.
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

--- Start the raid for one race. Every refusal SAYS SO: this is armed by hand and then watched for, and
--- a silent no leaves an admin staring at an empty sky with no way to tell which gate shut it.
function OznInvasionService.start(mapRoot: Instance?, layer: string, mapName: string?, delay: number?): boolean
	if sessions[layer] or pending[layer] then
		return false -- already raiding this one; not a refusal worth a line
	end
	if not armedFor(layer) then
		return false -- stood down: the normal state of a parked event, not a fault to report
	end
	if not MatchLayer.isMatch(layer) then
		Log.printf("[Ozn] not opened on %s: not a match layer", layer)
		return false
	end
	if hardOnly() and not MapConfig.HasObstacles(mapName) then
		Log.printf("[Ozn] not opened on %s: %s is not a hard map (/ozn anymap lifts this)",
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
		Log.printf("[Ozn] raid opens on %s in %ds", layer, wait)
		task.delay(wait, function()
			pending[layer] = nil
			OznInvasionService.start(mapRoot, layer, mapName, 0)
		end)
		return true
	end

	local path = if mapRoot then RoadPath.read(mapRoot:FindFirstChild("GameLogic")) else nil
	if not path or #path.positions < 2 then
		Log.printf("[Ozn] not opened on %s: %s has no RoadNodes to bomb along", layer, tostring(mapName))
		return false
	end
	-- THE ROAD MUST BE UNDER THE KARTS. A stale arena still carrying this layer's tag hands back a
	-- perfectly good path from another slot, and the raid then patrols a hundred thousand studs from
	-- the race: ships in the sky, nothing ever near anybody, nothing ever locked.
	local here = kartsOf(layer)
	if #here > 0 then
		local idx = RoadPath.nearestIndex(path, here[1].pos)
		local away = (path.positions[idx] - here[1].pos).Magnitude
		if away > ARENA_MATCH then
			Log.printf("[Ozn] not opened on %s: road %.0f studs from the karts (kart %.0f,%.0f,%.0f;"
				.. " road %.0f,%.0f,%.0f) -- wrong arena",
				layer, away, here[1].pos.X, here[1].pos.Y, here[1].pos.Z,
				path.positions[idx].X, path.positions[idx].Y, path.positions[idx].Z)
			return false
		end
	end

	local rayParams = RaycastParams.new()
	rayParams.FilterType = Enum.RaycastFilterType.Exclude
	local kf = findKartsFolder(layer)
	rayParams.FilterDescendantsInstances = if kf then { kf } else {}

	local now = os.clock()
	local session: Session = {
		layer = layer,
		path = path,
		spacing = RoadPath.meanSpacing(path),
		ships = {},
		active = true,
		live = {},
		liveCount = 0,
		rayParams = rayParams,
		huntAt = now + Config.FirstDropDelay,
		intensity = 1,
		nextDrop = now + Config.FirstDropDelay,
		sendAt = 0,
		hitAt = {},
		grabbedAt = {},
		said = false,
		missed = false,
	}
	-- Spread around the lap, so the raid is something you drive INTO rather than something that starts
	-- on top of the grid.
	local n = #path.positions
	for i = 1, Config.Saucers do
		nextShipId += 1
		local ship: Ship = {
			id = nextShipId,
			idx = 1 + (i - 1) * (n / Config.Saucers),
			pos = Vector3.zero,
			lift = (math.random() * 2 - 1) * Config.HeightJitter,
			wander = math.random() * math.pi * 2,
			target = nil,
			loseAt = nil,
			cooldown = {},
			nextDrop = 0,
			nextGrab = os.clock() + Config.GrabCooldown,
		}
		ship.pos = pointOnPath(session, ship, now)
		table.insert(session.ships, ship)
	end

	sessions[layer] = session
	ensureHeartbeat()
	fire(layer, snapshotFor(session))
	Log.printf("[Ozn] invasion open on %s (%s): %d ships on patrol", layer, tostring(mapName), #session.ships)
	return true
end

--- 0 to 1, from the director. At 0 the ships are still up there and still patrolling -- a lull in the
--- running order should be a breath, not the sky switching off -- they simply take nobody and drop
--- nothing. Everything between is the raid finding its peak and coming back down.
function OznInvasionService.setIntensity(layer: string, heat: number)
	local session = sessions[layer]
	if not session then
		return
	end
	local was = session.intensity
	session.intensity = math.clamp(heat, 0, 1)
	if session.intensity <= 0 then
		for _, ship in session.ships do
			ship.target, ship.loseAt = nil, nil
		end
	elseif was <= 0 then
		session.huntAt = math.min(session.huntAt, os.clock() + Config.FirstDropDelay)
	end
	if (was > 0) ~= (session.intensity > 0) then
		fire(layer, { hunt = session.intensity > 0, ships = shipRows(session) })
	end
end

function OznInvasionService.stop(layer: string)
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

-- The arena a layer is ACTUALLY racing on: the one whose road runs under its karts. `arenaFor` answers
-- from an attribute, and an attribute survives on a clone that is still being torn down -- so when two
-- copies claim one layer, the karts are the tie-break and the only honest one.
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

--- Open the raid on every race ALREADY RUNNING. Arming is something an admin does because they want to
--- see it now, and waiting for the next flag reads as the command having failed.
function OznInvasionService.openLive(): number
	local opened = 0
	local seen = 0
	for _, kf in MatchScene.allKartFolders() do
		local scene = kf.Parent
		local layer = if scene then scene.Name else ""
		-- `isMatch` only says "not the training layer", so the lobby answers it too. A race is a scene
		-- carrying the Map attribute Match.phase writes -- without this, /ozn anymap bombs the LOBBY.
		if not MatchLayer.isMatch(layer) or sessions[layer] then
			continue
		end
		if not (scene and scene:GetAttribute("Map")) then
			continue
		end
		seen += 1
		local arena = arenaUnder(layer)
		local map = if scene then scene:GetAttribute("Map") else nil
		if OznInvasionService.start(arena, layer, if typeof(map) == "string" then map else nil, 0) then
			opened += 1
		end
	end
	if seen == 0 then
		Log.printf("[Ozn] nothing running: no match kart folders")
	end
	return opened
end

--- /ozn now. The nearest ship takes the caller and bombs them at once: the interval is seconds long
--- and an admin checking whether the thing works should not have to wait one out.
function OznInvasionService.dropNow(player: Player?): string
	local layer = if player then MatchLayer.viewLayer(player) else ""
	local session = sessions[layer]
	if not session then
		OznInvasionService.openLive()
		session = sessions[layer]
	end
	if not session then
		return "no raid here (see console)"
	end
	local me: Kart? = nil
	for _, kart in kartsOf(layer) do
		if player and kart.uid == player.UserId then
			me = kart
		end
	end
	if not me then
		return "you have no kart here"
	end
	local mine = me :: Kart
	local ship = session.ships[1]
	if not ship then
		return "this raid has no ships"
	end
	for _, other in session.ships do
		if flat(other.pos, mine.pos) < flat(ship.pos, mine.pos) then
			ship = other
		end
	end
	ship.target = mine.uid
	ship.loseAt = nil
	ship.cooldown[mine.uid] = 0
	session.huntAt = 0
	local ok, res = pcall(bombTarget, session, ship, mine)
	if not ok then
		return "FAILED: " .. tostring(res)
	end
	return string.format("locked you, %d away", res)
end

--- /ozn anymap. Lifts the hard-map gate for this server, so a raid can be watched on whatever is
--- already loaded. Arming again picks it up.
--- /ozn from the chat: the caller's OWN race. An admin typing it is standing in one match and means
--- that one; the panel is where "every race on this server" lives.
function OznInvasionService.setForPlayer(player: Player, on: boolean): string
	local layer = MatchLayer.viewLayer(player)
	if not MatchLayer.isMatch(layer) then
		return "you are not in a race"
	end
	OznInvasionService.stop(layer)
	overrides[layer] = on
	if not on then
		return "off for your race"
	end
	local arena = arenaUnder(layer)
	local scene = MatchScene.scene(layer)
	local map = if scene then scene:GetAttribute("Map") else nil
	if OznInvasionService.start(arena, layer, if typeof(map) == "string" then map else nil, 0) then
		return "on for your race"
	end
	return "could not open (see console)"
end

function OznInvasionService.setAnyMap(on: boolean)
	workspace:SetAttribute(Config.AnyMapAttr, on)
	Log.printf("[Ozn] hard-map gate %s", if on then "LIFTED (any map)" else "back on")
	if on and armed() then
		OznInvasionService.openLive()
	end
end

--- /ozn. The attribute is the switch; arming also opens on whatever is racing right now.
function OznInvasionService.setArmed(on: boolean, by: string?)
	workspace:SetAttribute(Config.Attr, on)
	table.clear(overrides) -- a server-wide switch is the last word: no race keeps its own answer
	Log.printf("[Ozn] invasion %s%s", if on then "ARMED" else "stood down", if by then " by " .. by else "")
	if on then
		OznInvasionService.openLive()
	else
		for layer in sessions do
			OznInvasionService.stop(layer)
		end
	end
end

function OznInvasionService.armed(): boolean
	return armed()
end

function OznInvasionService.status(): string
	local races = 0
	for _ in sessions do
		races += 1
	end
	return string.format("invasion %s%s, %d race(s)",
		if armed() then "ARMED" else "off",
		if hardOnly() then "" else " (any map)",
		races)
end

--- /ozn debug. The DETAIL goes to the server console, which has room for it; what comes back is one
--- short line, because the admin channel merges a command's prints into a single 42-character notice
--- and a paragraph in there is exactly as unreadable as no answer.
function OznInvasionService.debug(player: Player?): string
	local function say(fmt: string, ...)
		Log.printf("[Ozn] " .. fmt, ...)
	end
	local n = 0
	for layer, session in sessions do
		n += 1
		local locked = 0
		for _, ship in session.ships do
			if ship.target then
				locked += 1
			end
		end
		say("%s: %d ships, %d locked, %d bombs, %d nodes", layer, #session.ships, locked,
			session.liveCount, #session.path.positions)
	end
	say("armed=%s anymap=%s sessions=%d", tostring(armed()), tostring(not hardOnly()), n)
	if not player then
		return "see console"
	end

	local layer = MatchLayer.viewLayer(player)
	local scene = findScene(layer) -- a debug command must not build the scene it reports on
	local map = if scene then scene:GetAttribute("Map") else nil
	local karts = kartsOf(layer)
	say("you: layer=%s match=%s karts=%d map=%s hard=%s", layer, tostring(MatchLayer.isMatch(layer)),
		#karts, tostring(map),
		tostring(MapConfig.HasObstacles(if typeof(map) == "string" then map else nil)))

	local session = sessions[layer]
	if not session then
		local arena, away = arenaUnder(layer)
		say("no session; best arena=%s, its road %.0f studs from your karts",
			tostring(arena and arena.Name), away)
		return "no raid here - see console"
	end
	local me: Kart? = nil
	for _, kart in karts do
		if kart.uid == player.UserId then
			me = kart
		end
	end
	if not me then
		say("you have no kart on %s", layer)
		return "no kart of yours here"
	end
	local mine = me :: Kart
	local near = math.huge
	for _, s2 in session.ships do
		near = math.min(near, flat(s2.pos, mine.pos))
	end
	local idx = RoadPath.nearestIndex(session.path, mine.pos)
	local road = (session.path.positions[idx] - mine.pos).Magnitude
	local _, onGround = impactAt(session, idx, Config.LeadMin, 0)
	say("nearest ship %.0f (locks at %d), road %.0f away, ray %s", near, Config.AggroRadius, road,
		if onGround then "hit" else "missed")
	return string.format("ship %.0f road %.0f", near, road)
end

function OznInvasionService:Init() end

function OznInvasionService:Start()
	-- Created up front so a client's hello has something to fire at before the listener binds.
	Network.getRemoteEvent(Config.Remote)

	local function sendState(player: Player)
		local session = sessions[MatchLayer.viewLayer(player)]
		Network:FireClient(Config.Remote, player, if session then snapshotFor(session) else { live = false })
	end

	Network.OnServerEvent(Config.Remote):Connect(sendState)

	-- Racing, spectating, back in the lobby: what a player can see is the match they perceive, and the
	-- state is the whole answer.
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

return OznInvasionService
