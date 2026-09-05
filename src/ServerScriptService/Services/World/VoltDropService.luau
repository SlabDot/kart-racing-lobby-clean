--!strict
--@title: VoltDropService
--[[@description:
	Volts lying on the track. Scatters pickup models along a map's racing line (RoadPath nodes, so
	they land ON the road instead of in the scenery) and pays the first driver to sweep one up.

	Three doors in: /voltdrop scatters on demand at a named PLACE (lobby, training, maps, one map by
	name, or a ring around the caller); /voltevent arms the GLOBAL drop, which runs the same place on
	every live server for a while and keeps it stocked; and every race calls startFinale for its last
	30 seconds, which lays bolts AHEAD of the drivers rather than round the whole lap.

	NOTHING is laid at the flag. A race that started scattered was a race where the Volts were gone by
	lap two and the finish was still a procession, which is the thing the finale exists to fix — volt
	day (rushActive) makes that finale busier and worth more instead. What a racer can bank off the
	road in one race is capped by RaceVolts, and the finale stops laying for a racer who is capped.

	A global event is carried by Broadcast to the servers running when it is armed, and by a store
	record to the ones that boot during it — a server that missed the message still joins in.

	NOTHING HERE IS AN INSTANCE. A bolt is a row in `pickups` -- where it is, what it pays, whose match
	it belongs to -- and the models are built by each client off that list (VoltPickupController). The
	server stays authoritative exactly where it was: a claim is a proximity test against the kart
	position KartRegistry already tracks, and the client's pop / spin / collect can't move what's paid.

	Scoping is a SEND, not a visibility trick. A match's bolts go to the players who perceive that
	match and to nobody else, so a co-located match on a shared arena cannot see them however streaming
	feels that day -- which is what a per-player-streamed Model kept failing to guarantee. It is also
	cheaper: a 300-bolt scatter is one table, not 300 replicated model trees.
]]

local CollectionService = game:GetService("CollectionService")
local DataStoreService = game:GetService("DataStoreService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local ServerScriptService = game:GetService("ServerScriptService")

local Config = require(ReplicatedStorage.Config.VoltDropConfig)
local AnalyticsConfig = require(ReplicatedStorage.Config.AnalyticsConfig)
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local RoadPath = require(ReplicatedStorage.Scripts.RoadPath)
local KartRegistry = require(ServerScriptService.Services.KartService.Registry)
local CollisionGroups = require(ServerScriptService.Services.KartService.Physics.Groups)
local Network = require(ReplicatedStorage.Scripts.Network)
local Import = require(script:FindFirstAncestor("Services").Import)
local PlayerConns = require(script:FindFirstAncestor("Services").Core.PlayerConns)

local VoltDropService = {}

local CHECK_INTERVAL = 0.1
local HELLO_EVERY = 1 -- seconds; the client's snapshot request is a remote a player can fire
local RAY_UP = 25 -- start the ground ray this far above the node, so an uphill node still finds floor
local RAY_DOWN = 400
-- Arena slots sit tens of thousands of studs apart, so "which map is this kart in" is decided by
-- distance to the nearest road node and nothing finer.
local ARENA_RADIUS = 2000

type Pickup = {
	id: number, -- what the wire calls it; the client keys its models off this
	position: Vector3,
	amount: number,
	layer: string,
	armAt: number, -- claimable from here on; a drop taken mid-pop never gets to play its animation
	zone: string, -- which place it was scattered at, so an event can restock that place alone
	map: string?, -- the map it was scattered on, so an event can top THAT map up
	event: boolean, -- placed by the global event: swept when the clock runs out
	taken: boolean,
}

-- A live global drop. `endsAt` is os.time (wall clock), not os.clock: it is compared against a
-- record written by another server.
type Event = {
	place: string?, -- nil only on a rush armed with no place: volt day, nothing scattered
	count: number,
	min: number,
	max: number,
	endsAt: number,
	rush: boolean?, -- also flips the volt-day switch on every server for as long as it runs
	by: string?,
}

local pickups: { Pickup } = {}
local byId: { [number]: Pickup } = {}
local nextId = 0
local event: Event? = nil
local rushFromEvent = false
-- Where each claimer was on the previous tick, so collection is a SWEPT test: at race speed a kart
-- covers more than a pickup's radius between ticks and a point test would drive straight through.
local lastSeen: { [string]: Vector3 } = {}
local helloAt: { [Player]: number } = {}

-- Where the bolt RESTS, which is the position a claim is tested against. The template is only read
-- for its height: the client builds the model, but both sides have to agree where the thing sits.
local hover: number? = nil
local function hoverOffset(): number
	if hover then
		return hover
	end
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local templates = assets and assets:FindFirstChild("Templates")
	local model = templates and templates:FindFirstChild(Config.Template)
	local primary = if model and model:IsA("Model") then model.PrimaryPart else nil
	if not primary then
		warn(`[VoltDropService] no Assets.Templates.{Config.Template} with a PrimaryPart — bolts will sit low`)
	end
	hover = Config.Hover + (if primary then primary.Size.Y * Config.Scale * 0.5 else 0)
	return hover
end

-- Who a bolt on `layer` is FOR: the players racing that match plus the ones spectating it. An
-- unlayered drop (lobby, training) is everybody's. This is the whole of the scoping -- there is no
-- second mechanism to disagree with it.
local function viewersOf(layer: string): { Player }
	if layer == "" then
		return Players:GetPlayers()
	end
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

-- Adds are BATCHED to the end of the tick: a scatter lays up to 300 in one call and a finale tops up
-- a dozen at a time, and neither is worth a remote each.
local pendingAdd: { [string]: { any } } = {}
local flushQueued = false

local function flushAdds()
	flushQueued = false
	local queued = pendingAdd
	pendingAdd = {}
	for layer, list in queued do
		fire(layer, { add = list })
	end
end

local function wireRow(pickup: Pickup, rest: boolean?): any
	return {
		i = pickup.id,
		p = pickup.position,
		v = pickup.amount,
		m = MatchLayer.isMatch(pickup.layer), -- a match bolt hides itself once the allowance is spent
		r = rest, -- already lying there when we arrived: no pop
	}
end

local function queueAdd(pickup: Pickup)
	local list = pendingAdd[pickup.layer]
	if not list then
		list = {}
		pendingAdd[pickup.layer] = list
	end
	table.insert(list, wireRow(pickup))
	if not flushQueued then
		flushQueued = true
		task.defer(flushAdds)
	end
end

-- Everything on the layers this player perceives, as they are right now. Sent when they ask (the
-- client's hello) and whenever the match they are watching changes -- arriving mid-race, spectating,
-- going back to the lobby are all the same event as far as this is concerned.
local function sendSnapshot(player: Player)
	local layer = MatchLayer.viewLayer(player)
	local add: { any } = {}
	for _, pickup in pickups do
		if not pickup.taken and (pickup.layer == "" or pickup.layer == layer) then
			table.insert(add, wireRow(pickup, true))
		end
	end
	Network:FireClient(Config.Remote, player, { reset = true, add = add })
end

-- Every live map root: one per running match (Workspace.Arenas), plus the legacy single map.
local function liveMaps(): { Instance }
	local out: { Instance } = {}
	for _, name in { "Arenas", "CurrentMap" } do
		local parent = workspace:FindFirstChild(name)
		if parent then
			for _, child in parent:GetChildren() do
				if child:FindFirstChild("GameLogic") then
					table.insert(out, child)
				end
			end
		end
	end
	return out
end

-- The match whose karts are racing on `path`. "" means "anyone may collect", which is what a lobby
-- drop wants and what an arena nobody is in yet degrades to.
local function layerOf(path: RoadPath.Path): string
	for _, kart in MatchScene.eachKart() do
		local id = kart:GetAttribute("MatchId")
		local userId = kart:GetAttribute("OwnerUserId")
		if type(id) == "string" and id ~= "" and type(userId) == "number" then
			local pos = KartRegistry.positionByUserId(userId)
			if pos and (path.positions[RoadPath.nearestIndex(path, pos)] - pos).Magnitude < ARENA_RADIUS then
				return id
			end
		end
	end
	return ""
end

-- EVERY match racing on this map. A SHARED arena (MatchShareArenas) carries several at once and each
-- needs its own bolts, or a drop is worth per MAP what it is meant to be worth per MATCH -- the
-- matches that were not guessed see an empty road. The arena answers before the grid spawns too: a
-- drop laid during the vote used to come out unlayered, which pays it through the lobby path,
-- outside the race allowance and collectable by a driver who has already swept the road clean. The
-- kart guess is only for the unstamped legacy map.
local function mapLayers(root: Instance): { string }
	local serves = MatchLayer.arenaLayers(root)
	if #serves > 0 then
		return serves
	end
	local path = RoadPath.read(root:FindFirstChild("GameLogic"))
	return { if path then layerOf(path) else "" }
end

-- Karts and other pickups are excluded so a drop lands on the ROAD rather than on whatever happened
-- to be parked under it. Surfaces authored into the NonVolt group are skipped the other way, by the
-- group this ray casts on: they are anchored collision slabs the world still needs (the lobby queue
-- roofs), so they cannot simply be made non-query -- the ray has to pass through them and keep going
-- down to the floor. See KartCollisionGroups.ensureVoltGroups.
local function groundHit(position: Vector3, up: number?): Vector3?
	local params = RaycastParams.new()
	params.CollisionGroup = CollisionGroups.Groups.VoltProbe
	params.FilterType = Enum.RaycastFilterType.Exclude
	local skip: { Instance } = {}
	local matches = workspace:FindFirstChild(MatchScene.MATCHES_ROOT)
	if matches then
		table.insert(skip, matches)
	end
	params.FilterDescendantsInstances = skip
	local hit = workspace:Raycast(position + Vector3.new(0, up or RAY_UP, 0), Vector3.new(0, -RAY_DOWN, 0), params)
	return if hit then hit.Position else nil
end

local function groundAt(position: Vector3): Vector3
	return groundHit(position) or position
end

local function spawnOne(position: Vector3, amount: number, layer: string, zone: string, event: boolean?, map: string?): Pickup
	nextId += 1
	local pickup: Pickup = {
		id = nextId,
		position = position + Vector3.new(0, hoverOffset(), 0),
		amount = amount,
		layer = layer,
		armAt = os.clock() + Config.ArmTime,
		zone = zone,
		map = map,
		event = event == true,
		taken = false,
	}
	table.insert(pickups, pickup)
	byId[pickup.id] = pickup
	queueAdd(pickup)
	return pickup
end

-- Off the list and off every screen that has it. `taken` survives on the row until collectTick sweeps
-- it, so a second claim in the same tick can't pay twice.
local function retire(pickup: Pickup, takenBy: number?)
	if pickup.taken then
		return
	end
	pickup.taken = true
	byId[pickup.id] = nil
	if takenBy then
		fire(pickup.layer, { take = { i = pickup.id, by = takenBy } })
	end
end

local function retireMany(doomed: { Pickup })
	local byLayer: { [string]: { number } } = {}
	for _, pickup in doomed do
		if not pickup.taken then
			pickup.taken = true
			byId[pickup.id] = nil
			local list = byLayer[pickup.layer]
			if not list then
				list = {}
				byLayer[pickup.layer] = list
			end
			table.insert(list, pickup.id)
		end
	end
	for layer, ids in byLayer do
		fire(layer, { gone = ids })
	end
end

local function rollAmount(min: number, max: number): number
	return math.random(math.floor(min), math.floor(max))
end

-- Scatter along a map's racing line: nodes evenly spaced round the lap, each pickup pushed a random
-- distance off the line so a lap doesn't read as a single file of bolts down the centre. A nil
-- `layer` lays a set for every match on the map; naming one restocks that match alone.
local function scatterOnMap(root: Instance, count: number, min: number, max: number, layer: string?, event: boolean?): number
	local path = RoadPath.read(root:FindFirstChild("GameLogic"))
	if not path then
		return 0
	end
	local nodes = #path.positions
	local placed = 0
	for _, on in (if layer then { layer } else mapLayers(root)) do
		for i = 1, count do
			local idx = math.clamp(math.floor((i - 1) / count * nodes) + 1, 1, nodes)
			local node = path.positions[idx]
			local heading = RoadPath.headingAt(path, node) or Vector3.new(0, 0, 1)
			local side = Vector3.new(-heading.Z, 0, heading.X)
			local offset = side * (math.random() * 2 - 1) * Config.Spread
			spawnOne(groundAt(node + offset), rollAmount(min, max), on, "maps", event, root.Name)
		end
		placed += count
	end
	return placed
end

-- Scatter in a ring around a point — the lobby / training drop, and the fallback when an admin runs
-- the command with no race in progress.
local function scatterAround(center: Vector3, count: number, min: number, max: number, zone: string?, radius: number?, event: boolean?): number
	local placed = 0
	for _ = 1, count do
		local angle = math.random() * math.pi * 2
		-- sqrt keeps the density even out to the rim; a flat random bunches everything at the centre.
		local reach = radius or (24 + count * 1.5)
		local at = center + Vector3.new(math.cos(angle), 0, math.sin(angle)) * (12 + math.sqrt(math.random()) * reach)
		-- Anchors sit on lobby floors that overhang nothing: a point with no ground under it is off
		-- the edge of the world, and a pickup left hanging there is unreachable.
		local ground = groundHit(at)
		if ground then
			spawnOne(ground, rollAmount(min, max), "", zone or "here", event)
			placed += 1
		end
	end
	return placed
end

-- The middle of the parts under an instance. Authored places are named FOLDERS as often as they are
-- parts (the queue pads, the shops), and a folder has no position of its own.
local function centerOf(inst: Instance): Vector3?
	if inst:IsA("BasePart") then
		return inst.Position
	end
	local min, max
	for _, d in inst:GetDescendants() do
		if d:IsA("BasePart") then
			min = if min then min:Min(d.Position) else d.Position
			max = if max then max:Max(d.Position) else d.Position
		end
	end
	return if min and max then (min + max) * 0.5 else nil
end

-- The instance a place is scattered around. Authored in Studio and never moved, so the hit is cached
-- until it leaves the DataModel (a match server has no lobby anchors at all).
local anchors: { [string]: Instance } = {}
local function anchorOf(key: string, spec: Config.Place): Vector3?
	local cached = anchors[key]
	if cached and cached.Parent then
		return centerOf(cached)
	end
	-- A tag beats every name below it: the props it finds are free to be renamed or duplicated.
	if spec.Tag then
		for _, found in CollectionService:GetTagged(spec.Tag) do
			local center = if found:IsDescendantOf(workspace) then centerOf(found) else nil
			if center then
				anchors[key] = found
				return center
			end
		end
	end
	for _, name in spec.Anchors or {} do
		local found = workspace:FindFirstChild(name, true)
		local center = if found then centerOf(found) else nil
		if found and center then
			anchors[key] = found
			return center
		end
	end
	return nil
end

-- A place's authored spots. Cached like the anchors and for the same reason: the folder is placed in
-- Studio and never moves, and a match server has none of them at all.
local spotFolders: { [string]: Instance } = {}
local function spotsOf(key: string, spec: Config.Place): { BasePart }
	local folder = spotFolders[key]
	if not (folder and folder.Parent) then
		folder = if spec.Spots then workspace:FindFirstChild(spec.Spots, true) else nil
		if not folder then
			return {}
		end
		spotFolders[key] = folder
	end
	local out: { BasePart } = {}
	for _, child in folder:GetChildren() do
		if child:IsA("BasePart") then
			-- The markers are authored as visible cubes; the bolt is what the player is meant to see.
			child.Transparency = 1
			table.insert(out, child)
		end
	end
	return out
end

-- Studs. A spot with a live bolt this close is already holding one, so a restock tops up the gaps
-- rather than stacking a second bolt on a spot that still has its first.
local SPOT_TAKEN = 6

local function scatterOnSpots(spots: { BasePart }, count: number, min: number, max: number, zone: string, event: boolean?): number
	local free: { BasePart } = {}
	for _, spot in spots do
		local held = false
		for _, pickup in pickups do
			if not pickup.taken and (pickup.position - spot.Position).Magnitude <= SPOT_TAKEN then
				held = true
				break
			end
		end
		if not held then
			table.insert(free, spot)
		end
	end
	local placed = 0
	for _ = 1, math.min(count, #free) do
		local spot = table.remove(free, math.random(#free)) :: BasePart
		spawnOne(groundAt(spot.Position), rollAmount(min, max), "", zone, event)
		placed += 1
	end
	return placed
end

-- Every live map root, narrowed to one map when the place names one. An arena clone keeps the
-- library folder's name, so `root.Name` IS the map name.
local function mapRootsFor(mapName: string?): { Instance }
	if not mapName then
		return liveMaps()
	end
	local out: { Instance } = {}
	for _, root in liveMaps() do
		if root.Name == mapName then
			table.insert(out, root)
		end
	end
	return out
end

type Target = {
	kind: string,
	zone: string,
	root: Instance?,
	layer: string?,
	center: Vector3?,
	radius: number?,
	spots: { BasePart }?,
}

-- Flatten a place into the things to actually scatter on, here, right now. An empty list means the
-- place doesn't exist on this server (no such map running, no lobby on a match server) — not an error.
local function targetsOf(key: string, spec: Config.Place, here: Vector3?): { Target }
	local out: { Target } = {}
	for _, sub in spec.Includes or {} do
		local subKey, subSpec = Config.place(sub)
		if subKey and subSpec then
			for _, target in targetsOf(subKey, subSpec, here) do
				table.insert(out, target)
			end
		end
	end
	if spec.Maps then
		for _, root in mapRootsFor(spec.MapName) do
			for _, layer in mapLayers(root) do
				table.insert(out, { kind = "map", zone = "maps", root = root, layer = layer })
			end
		end
	end
	-- Authored spots win outright where they exist; the ring is what a server without that folder gets.
	local spots = if spec.Spots then spotsOf(key, spec) else {}
	if #spots > 0 then
		table.insert(out, { kind = "spots", zone = key, spots = spots })
	elseif spec.Anchors then
		local center = anchorOf(key, spec)
		if center then
			table.insert(out, { kind = "ring", zone = key, center = center, radius = spec.Radius })
		end
	end
	if spec.Here and here then
		table.insert(out, { kind = "ring", zone = "here", radius = spec.Radius })
	end
	return out
end

local function labelOf(target: Target, spec: Config.Place): string
	if target.kind == "map" and target.root then
		return target.root.Name
	end
	if target.zone == "here" then
		return "around you"
	end
	local _, sub = Config.place(target.zone)
	return if sub then sub.Label else spec.Label
end

local function scatterTarget(target: Target, count: number, min: number, max: number, here: Vector3?, event: boolean?): number
	if target.kind == "map" and target.root then
		return scatterOnMap(target.root, count, min, max, target.layer, event)
	end
	if target.spots then
		return scatterOnSpots(target.spots, count, min, max, target.zone, event)
	end
	local center = target.center or here
	if not center then
		return 0
	end
	return scatterAround(center, count, min, max, target.zone, target.radius, event)
end

-- Where the caller is looking from: their kart if they're driving (forward is -RightVector on these
-- models, not LookVector), else their character. nil when they're neither.
local function facing(player: Player): CFrame?
	local kart = MatchScene.findByOwner(player.UserId)
	local body = kart and MatchScene.bodyOf(kart)
	if body then
		local live = KartRegistry.positionByUserId(player.UserId) or body.Position
		return CFrame.lookAt(live, live - body.CFrame.RightVector)
	end
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if root and root:IsA("BasePart") then
		return root.CFrame
	end
	return nil
end

-- Distance from `point` to the segment a claimer swept this tick.
local function distanceToSweep(point: Vector3, from: Vector3, to: Vector3): number
	local seg = to - from
	local lenSq = seg:Dot(seg)
	if lenSq < 1e-6 then
		return (point - from).Magnitude
	end
	local t = math.clamp((point - from):Dot(seg) / lenSq, 0, 1)
	return (point - (from + seg * t)).Magnitude
end

-- False = not collected, and the bolt stays where it is. A racer who has spent this race's track
-- allowance (RaceVolts) is the ordinary reason: leaving it on the road hands it to somebody who can
-- still bank it, which is the honest reading of a bolt that would have paid them nothing.
local function pay(player: Player, pickup: Pickup): boolean
	local DataService = Import("DataService")
	if not DataService:GetProfile(player) then
		return false
	end
	local amount = pickup.amount
	if MatchLayer.isMatch(pickup.layer) then
		amount = Import("RaceVolts").pickup(player, amount)
		if amount <= 0 then
			return false
		end
	elseif pickup.zone == Config.Training.Zone and not Import("TrainingVolts").claim(player, amount) then
		return false
	else
		DataService:Increment(player, "Coins", amount)
		Import("Analytics").earnedVolts(player, amount, AnalyticsConfig.Transaction.VoltPickup)
	end
	-- The take carries who took it: every client on the layer plays the bolt out (it is their road too),
	-- and the one who took it gets the cue and the fly-to-wallet hint.
	retire(pickup, player.UserId)
	return true
end

type Claimer = { player: Player, position: Vector3, layer: string, key: string }

local function claimers(): { Claimer }
	local out: { Claimer } = {}
	local seen: { [Player]: boolean } = {}
	for _, kart in MatchScene.eachKart() do
		local userId = kart:GetAttribute("OwnerUserId")
		local player = if type(userId) == "number" then Players:GetPlayerByUserId(userId) else nil
		local position = if player then KartRegistry.positionByUserId(userId :: number) else nil
		if player and position then
			seen[player] = true
			local layer = kart:GetAttribute(MatchLayer.KART_ATTR)
			table.insert(out, {
				player = player,
				position = position,
				layer = if type(layer) == "string" then layer else "",
				key = `kart:{userId}`,
			})
		end
	end
	-- On foot as well, so a lobby drop can be walked into. Anyone driving is already listed above.
	for _, player in Players:GetPlayers() do
		if seen[player] then
			continue
		end
		local character = player.Character
		local root = character and character:FindFirstChild("HumanoidRootPart")
		if root and root:IsA("BasePart") then
			table.insert(out, { player = player, position = root.Position, layer = "", key = `foot:{player.UserId}` })
		end
	end
	return out
end

local function collectTick()
	if #pickups == 0 then
		return
	end
	local who = claimers()
	local now = os.clock()
	local live: { Pickup } = {}
	local taken: { [Pickup]: boolean } = {}

	for _, claimer in who do
		local from = lastSeen[claimer.key] or claimer.position
		lastSeen[claimer.key] = claimer.position
		for _, pickup in pickups do
			if taken[pickup] or pickup.taken or now < pickup.armAt then
				continue
			end
			-- A match drop belongs to that match; an unlayered one is fair game for anybody.
			if pickup.layer ~= "" and pickup.layer ~= claimer.layer then
				continue
			end
			if distanceToSweep(pickup.position, from, claimer.position) <= Config.CollectRadius then
				taken[pickup] = pay(claimer.player, pickup)
			end
		end
	end

	for _, pickup in pickups do
		if not pickup.taken then
			table.insert(live, pickup)
		end
	end
	pickups = live
end


-- Scatter `count` pickups on EVERY live map, each worth `min`..`max` Volts. With no race running
-- (or a map with no racing line) it falls back to a ring around `fallback`, if one was given.
-- Returns how many landed and how many maps were used.
function VoltDropService.scatter(count: number?, min: number?, max: number?, fallback: Vector3?): (number, number)
	local n = math.clamp(math.floor(count or Config.Count), 1, Config.MaxCount)
	local lo = math.clamp(math.floor(min or Config.MinVolts), 1, Config.MaxVoltsPerPickup)
	local hi = math.clamp(math.floor(max or Config.MaxVolts), lo, Config.MaxVoltsPerPickup)

	local placed, maps = 0, 0
	for _, root in liveMaps() do
		local landed = scatterOnMap(root, n, lo, hi, nil)
		if landed > 0 then
			placed += landed
			maps += 1
		end
	end
	if placed == 0 and fallback then
		placed = scatterAround(fallback, n, lo, hi)
	end
	return placed, maps
end

-- Drop them right in front of the caller, hanging at eye level in a small arc — the command for
-- WATCHING one: the pop, the spin, the bob, and then the collect when you step into it. Placed just
-- outside the collect radius (and armed on the same delay every drop gets) so standing still doesn't
-- swallow it before the pop has played. Returns how many landed.
function VoltDropService.dropInFront(player: Player, count: number?, min: number?, max: number?): number
	local from = facing(player)
	if not from then
		return 0
	end
	local n = math.clamp(math.floor(count or 3), 1, 24)
	local lo = math.clamp(math.floor(min or Config.MinVolts), 1, Config.MaxVoltsPerPickup)
	local hi = math.clamp(math.floor(max or Config.MaxVolts), lo, Config.MaxVoltsPerPickup)

	for i = 1, n do
		local spread = if n > 1 then (i - 1) / (n - 1) - 0.5 else 0
		local at = from * CFrame.Angles(0, -spread * Config.PreviewArc, 0)
		local point = at.Position + at.LookVector * Config.PreviewDistance
		spawnOne(groundAt(point), rollAmount(lo, hi), "", "here")
	end
	return n
end

-- ONE pickup on an authored spot rather than scattered in a ring: the training drip (TrainingVolts)
-- picks its own places and asks `alive` whether that spot has been swept yet.
function VoltDropService.dropAt(position: Vector3, amount: number, zone: string): number
	return spawnOne(groundAt(position), math.max(math.floor(amount), 1), "", zone).id
end

-- Is that bolt still lying there? False once it has been collected or swept.
function VoltDropService.alive(id: number?): boolean
	return id ~= nil and byId[id] ~= nil
end

-- Scatter at a NAMED place — "lobby", "training", "maps", a map name, or "here" (a ring around
-- `here`, which is the only place that needs the caller's position). Returns how many landed and a
-- human list of what was hit; 0 with an empty list means the place isn't on this server right now.
function VoltDropService.scatterAt(place: string, count: number?, min: number?, max: number?, here: Vector3?, event: boolean?): (number, string)
	local key, spec = Config.place(place)
	if not (key and spec) then
		return 0, ""
	end
	local n = math.clamp(math.floor(count or spec.Count or Config.Count), 1, Config.MaxCount)
	local lo = math.clamp(math.floor(min or Config.MinVolts), 1, Config.MaxVoltsPerPickup)
	local hi = math.clamp(math.floor(max or Config.MaxVolts), lo, Config.MaxVoltsPerPickup)

	local placed = 0
	local hit: { string } = {}
	local named: { [string]: boolean } = {}
	for _, target in targetsOf(key, spec, here) do
		local landed = scatterTarget(target, n, lo, hi, here, event)
		if landed > 0 then
			placed += landed
			local label = labelOf(target, spec)
			if not named[label] then
				named[label] = true
				table.insert(hit, label)
			end
		end
	end
	return placed, table.concat(hit, ", ")
end


local function liveAt(target: Target): number
	local n = 0
	for _, pickup in pickups do
		if not (pickup.event and not pickup.taken) then
			continue
		end
		if target.kind == "map" then
			-- Per match, not per map: co-located matches each keep their own count topped up.
			if target.root and pickup.map == target.root.Name and pickup.layer == (target.layer or "") then
				n += 1
			end
		elseif pickup.zone == target.zone then
			n += 1
		end
	end
	return n
end

-- Bring every target of the running event back up to its count. Called on arrival and on the
-- refresh beat, so a lobby that has been swept clean fills back up and a map that loaded after the
-- event started still gets its share.
local function restock()
	local live = event
	local key, spec = Config.place(if live then live.place else nil)
	if not (live and key and spec) then
		return
	end
	for _, target in targetsOf(key, spec, nil) do
		local missing = live.count - liveAt(target)
		if missing > 0 then
			scatterTarget(target, missing, live.min, live.max, nil, true)
		end
	end
end

local function sweepEventDrops(): number
	local doomed: { Pickup } = {}
	for _, pickup in pickups do
		if pickup.event and not pickup.taken then
			table.insert(doomed, pickup)
		end
	end
	retireMany(doomed)
	return #doomed
end

-- The one place `event` is written. Arming restocks immediately; ending sweeps what nobody took,
-- so a finished event doesn't leave the lobby littered for the rest of the server's life.
local function setEvent(rec: Event?)
	event = rec
	workspace:SetAttribute(Config.Event.Attr, if rec then rec.place else nil)
	workspace:SetAttribute(Config.Event.EndsAttr, if rec then rec.endsAt else nil)
	-- A /voltrush on this server alone is an override an event must not silently undo, so the flag is
	-- only cleared when this server set it from the event in the first place.
	if rec and rec.rush then
		rushFromEvent = true
		workspace:SetAttribute(Config.Rush.Attr, true)
	elseif rushFromEvent then
		rushFromEvent = false
		workspace:SetAttribute(Config.Rush.Attr, nil)
	end
	if rec then
		restock()
	else
		sweepEventDrops()
	end
end

-- Anything off the wire or out of the store, held to the same limits a command is.
local function sanitize(raw: any): Event?
	if type(raw) ~= "table" or type(raw.endsAt) ~= "number" or raw.endsAt <= os.time() then
		return nil
	end
	local rush = raw.rush == true
	local key: string? = nil
	if type(raw.place) == "string" then
		local resolved, spec = Config.place(raw.place)
		if not (resolved and spec) then
			return nil
		end
		key = resolved
	elseif not rush then
		return nil -- a drop with no place scatters nothing; only a rush is allowed to be placeless
	end
	local count = if type(raw.count) == "number" then raw.count else Config.Event.Count
	local lo = if type(raw.min) == "number" then raw.min else Config.Event.MinVolts
	local hi = if type(raw.max) == "number" then raw.max else Config.Event.MaxVolts
	lo = math.clamp(math.floor(lo), 1, Config.MaxVoltsPerPickup)
	return {
		place = key,
		rush = if rush then true else nil,
		count = math.clamp(math.floor(count), 1, Config.MaxCount),
		min = lo,
		max = math.clamp(math.floor(hi), lo, Config.MaxVoltsPerPickup),
		endsAt = math.floor(raw.endsAt),
		by = if type(raw.by) == "string" then raw.by else nil,
	}
end

local function eventStore(): any
	local ok, ds = pcall(function()
		return DataStoreService:GetDataStore(Config.Event.Store)
	end)
	return if ok then ds else nil
end

-- The record is what a server booted mid-event reads. A write that fails costs the event nothing
-- on the servers already running it — they heard the Broadcast.
local function writeRecord(rec: Event?)
	local ds = eventStore()
	if not ds then
		return
	end
	task.spawn(function()
		local ok, err = pcall(function()
			if rec then
				ds:SetAsync(Config.Event.Key, rec)
			else
				ds:RemoveAsync(Config.Event.Key)
			end
		end)
		if not ok then
			warn(`[VoltDropService] event record not saved: {err} — servers starting from now will miss it`)
		end
	end)
end

local function pollRecord()
	local ds = eventStore()
	if not ds then
		return
	end
	local ok, raw = pcall(function()
		return ds:GetAsync(Config.Event.Key)
	end)
	if not ok then
		return
	end
	local rec = sanitize(raw)
	local live = event
	if rec and (not live or live.endsAt ~= rec.endsAt or live.place ~= rec.place) then
		setEvent(rec)
	elseif not rec and live then
		setEvent(nil)
	end
end

-- Arm the global drop: every live server scatters `place` and keeps it stocked until the clock runs
-- out. Returns the event, or nil + why not.
function VoltDropService.startEvent(place: string, minutes: number?, count: number?, min: number?, max: number?, by: string?): (Event?, string?)
	local key, spec = Config.place(place)
	if not (key and spec) then
		return nil, `no such place '{place}'`
	end
	if Config.usesHere(spec) then
		return nil, "'here' is a spot on THIS server; a global drop needs a place every server has"
	end
	local mins = math.clamp(minutes or Config.Event.DefaultMinutes, 1, Config.Event.MaxMinutes)
	local rec = sanitize({
		place = key,
		count = count or Config.Event.Count,
		min = min or Config.Event.MinVolts,
		max = max or Config.Event.MaxVolts,
		endsAt = os.time() + math.floor(mins * 60),
		by = by,
	})
	if not rec then
		return nil, "bad event"
	end
	writeRecord(rec)
	-- Dispatches locally before it leaves, so this server arms itself through the same subscriber.
	Import("Broadcast").publish(Config.Event.Topic, rec :: any)
	return rec
end

-- Volt day, everywhere: the same record as a global drop, with the rush flag set. A place is
-- optional -- without one nothing is scattered and the rush is only the busier, double-paying
-- finale; with one, that place is also kept stocked for the whole run.
function VoltDropService.startRush(place: string?, minutes: number?, count: number?, min: number?, max: number?, by: string?): (Event?, string?)
	local key: string? = nil
	if place and place ~= "" then
		local resolved, spec = Config.place(place)
		if not (resolved and spec) then
			return nil, `no such place '{place}'`
		end
		if Config.usesHere(spec) then
			return nil, "'here' is a spot on THIS server; volt day needs a place every server has"
		end
		key = resolved
	end
	local mins = math.clamp(minutes or Config.Rush.DefaultMinutes, 1, Config.Event.MaxMinutes)
	local rec = sanitize({
		place = key,
		rush = true,
		count = count or Config.Rush.Count,
		min = min or Config.Rush.MinVolts,
		max = max or Config.Rush.MaxVolts,
		endsAt = os.time() + math.floor(mins * 60),
		by = by,
	})
	if not rec then
		return nil, "bad rush"
	end
	writeRecord(rec)
	Import("Broadcast").publish(Config.Event.Topic, rec :: any)
	return rec
end

function VoltDropService.stopEvent(): boolean
	local was = event ~= nil
	writeRecord(nil)
	Import("Broadcast").publish(Config.Event.Topic, { stop = true })
	return was
end

-- The running event, or nil. Copied — callers print it, they don't own it.
function VoltDropService.eventStatus(): Event?
	return if event then table.clone(event) else nil
end


local FINALE = Config.Finale

-- Layers with a finale thread alive, so it can be stopped from outside the match that started it.
-- On an EXCLUSIVE arena a dead race's bolts go when the map does; a SHARED one is never torn down,
-- so a match that ends the hard way (an error before finale.stop(), a server closing the round out)
-- would leave its thread laying bolts for a race nobody is in. MatchManager sweeps on arena release.
local finaleLive: { [string]: boolean } = {}

-- Where each human driver on `layer` who can still BANK one is. Bots are left out (a bolt laid for a
-- driver who can never collect it is a bolt nobody chases) and so is anyone who has spent this race's
-- allowance — the road stops generating for a racer it can no longer pay.
local function finaleRacers(layer: string): { Vector3 }
	local RaceVolts = Import("RaceVolts")
	local out: { Vector3 } = {}
	for _, kart in MatchScene.eachKart() do
		if kart:GetAttribute(MatchLayer.KART_ATTR) ~= layer then
			continue
		end
		local userId = kart:GetAttribute("OwnerUserId")
		if type(userId) ~= "number" or not Players:GetPlayerByUserId(userId) or RaceVolts.left(userId) <= 0 then
			continue
		end
		local pos = KartRegistry.positionByUserId(userId)
		if pos then
			table.insert(out, pos)
		end
	end
	return out
end

-- Spacing is asked WITHIN a layer: with arenas 20000 studs apart no two matches could ever crowd
-- each other, but on a shared one they sit at the same coordinates and would each suppress the
-- others' drops until only the first match's finale had any bolts.
local function crowded(at: Vector3, gap: number, layer: string): boolean
	for _, pickup in pickups do
		if pickup.layer == layer and not pickup.taken and (pickup.position - at).Magnitude < gap then
			return true
		end
	end
	return false
end

local function liveFinale(layer: string): number
	local n = 0
	for _, pickup in pickups do
		if pickup.zone == FINALE.Zone and pickup.layer == layer and not pickup.taken then
			n += 1
		end
	end
	return n
end

local function layFinale(root: Instance, path: RoadPath.Path, layer: string, amount: number)
	local cap = if Config.rushActive() then FINALE.RushLiveCap else FINALE.LiveCap
	local live = liveFinale(layer)
	for _, pos in finaleRacers(layer) do
		local idx = RoadPath.nearestIndex(path, pos)
		for _ = 1, FINALE.PerRacer do
			if live >= cap then
				return
			end
			local studs = FINALE.AheadMin + math.random() * (FINALE.AheadMax - FINALE.AheadMin)
			local node = RoadPath.lookahead(path, idx, studs)
			local heading = RoadPath.headingAt(path, node) or Vector3.new(0, 0, 1)
			local side = Vector3.new(-heading.Z, 0, heading.X)
			local ground = groundHit(node + side * (math.random() * 2 - 1) * FINALE.Spread)
			if ground and not crowded(ground, FINALE.MinGap, layer) then
				spawnOne(ground, amount, layer, FINALE.Zone, nil, root.Name)
				live += 1
			end
		end
	end
end

export type Finale = { overtime: () -> (), stop: () -> () }

-- The closing stretch of ONE match: lay a thin line of bolts down the road ahead of every human
-- driver and keep it topped up until stopped. Sudden death is the same line at the premium rate.
-- Stopping sweeps what is left, so there is nothing to drive through over the podium.
function VoltDropService.startFinale(mapRoot: Instance?, layer: string): Finale?
	if not mapRoot then
		return nil
	end
	local path = RoadPath.read(mapRoot:FindFirstChild("GameLogic"))
	if not path then
		return nil
	end
	local root, road = mapRoot, path
	local amount = if Config.rushActive() then FINALE.RushVolts else FINALE.Volts
	finaleLive[layer] = true

	task.spawn(function()
		while finaleLive[layer] and root.Parent do
			layFinale(root, road, layer, amount)
			local waited = 0
			while finaleLive[layer] and waited < FINALE.Refresh do
				task.wait(0.25)
				waited += 0.25
			end
		end
	end)

	return {
		overtime = function()
			amount = math.max(amount, FINALE.OvertimeVolts)
		end,
		stop = function()
			VoltDropService.sweepLayer(layer)
		end,
	}
end

-- Everything a match still owns on the road: its finale thread, and every bolt laid for it whatever
-- laid them. Idempotent -- the match's own stop() and the arena release both come through here, and
-- a bolt on a finished match's layer is unreachable by anyone regardless.
function VoltDropService.sweepLayer(layer: string): number
	-- hasOwnWorld, not isMatch: training lays bolts of its own, and isMatch left them (and its finale
	-- entry) unreachable for the life of the server. Never sweeps the lobby's shared "".
	if not MatchLayer.hasOwnWorld(layer) then
		return 0
	end
	finaleLive[layer] = nil
	local doomed: { Pickup } = {}
	for _, pickup in pickups do
		if pickup.layer == layer and not pickup.taken then
			table.insert(doomed, pickup)
		end
	end
	retireMany(doomed)
	return #doomed
end

function VoltDropService.clear(): number
	local doomed: { Pickup } = {}
	for _, pickup in pickups do
		if not pickup.taken then
			table.insert(doomed, pickup)
		end
	end
	retireMany(doomed)
	pickups = {}
	return #doomed
end

function VoltDropService.count(): number
	return #pickups
end

-- The ray's own collision group has to exist before the first drop, and which service registers it
-- first is not something either of us should have to know. Idempotent, so KartService doing it too is
-- free; setting RaycastParams.CollisionGroup to an unregistered group is what this avoids.
function VoltDropService:Init()
	CollisionGroups.ensureVoltGroups()
	-- Created here so the client's hello has something to fire at: Network.onClient binds late, but
	-- FireServer on a remote that does not exist yet is a hard error on the client.
	if RunService:IsServer() then
		Network.getRemoteEvent(Config.Remote)
	end
end

function VoltDropService:Start()
	if not RunService:IsServer() then
		return
	end
	local since = 0
	RunService.Heartbeat:Connect(function(dt)
		since += dt
		if since >= CHECK_INTERVAL then
			since = 0
			collectTick()
		end
	end)
	Players.PlayerRemoving:Connect(function(player)
		lastSeen[`kart:{player.UserId}`] = nil
		lastSeen[`foot:{player.UserId}`] = nil
		helloAt[player] = nil
	end)

	-- The client asks once its controller is up (it can boot after a drop was laid), and again is
	-- cheap enough that a stuck client re-asking costs a table walk. Throttled all the same: it is a
	-- remote a player can fire.
	Network.OnServerEvent(Config.Remote):Connect(function(player)
		local now = os.clock()
		if now - (helloAt[player] or 0) < HELLO_EVERY then
			return
		end
		helloAt[player] = now
		sendSnapshot(player)
	end)

	-- Racing, spectating, back in the lobby: the set of bolts a player can see changes with the match
	-- they perceive, and a snapshot is the whole answer.
	local function watch(player: Player)
		PlayerConns.track(player, player:GetAttributeChangedSignal(MatchLayer.VIEW_ATTR):Connect(function()
			sendSnapshot(player)
		end))
	end
	for _, player in Players:GetPlayers() do
		watch(player)
	end
	Players.PlayerAdded:Connect(watch)

	Import("Broadcast").subscribe(Config.Event.Topic, function(msg)
		if type(msg) ~= "table" then
			return
		end
		if msg.stop then
			setEvent(nil)
			return
		end
		local rec = sanitize(msg)
		if rec then
			setEvent(rec)
		end
	end)

	task.spawn(function()
		local sinceRefresh, sincePoll = 0, math.huge -- read the store before the first wait
		while true do
			if sincePoll >= Config.Event.PollSeconds then
				sincePoll = 0
				pollRecord()
			end
			local live = event
			if live and os.time() >= live.endsAt then
				setEvent(nil)
				sinceRefresh = 0
			elseif live and sinceRefresh >= Config.Event.Refresh then
				sinceRefresh = 0
				restock()
			end
			task.wait(Config.Event.Tick)
			sinceRefresh += Config.Event.Tick
			sincePoll += Config.Event.Tick
		end
	end)
end

return VoltDropService
