--@title: TrainingDummyService
--[[@description:
	Practice dummies in the training area: parked bot karts players test abilities on. Each is a
	real, targetable kart (BotDriver spawns a locked bot with a synthetic owner id on the TRAINING
	layer, the one the training player is on), so every ability sees it as an enemy and its
	knockback/fling/slow/… actually land — the bot's server sim reacts and the pose streams.

	Placement is data-driven: tag anchor parts "TrainingDummy" in the training area; one dummy
	spawns at each, hidden marker → facing the training spawn. Reset: a dummy knocked out of place
	(or tipped) returns to its home pose with effects cleared once it's settled a few seconds, or
	once every player has left its area; a dummy that falls off the world resets instantly.
]]

local RunService = game:GetService("RunService")
local CollectionService = game:GetService("CollectionService")
local ServerScriptService = game:GetService("ServerScriptService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Players = game:GetService("Players")

local Import = require(script:FindFirstAncestor("Services").Import)
local BotDriver = Import("BotDriver")
local DummyRider = require(script.Parent.DummyRider)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local KartRegistry = require(ServerScriptService.Services.KartService.Registry)
local PlayerConns = require(script:FindFirstAncestor("Services").Core.PlayerConns)

local TrainingDummyService = {}

local TAG = "TrainingDummy"
local DEFAULT_KART = "Kart5" -- override per marker with a `KartId` string attribute

local DISP_THRESH = 6 -- studs from home (XZ) before it counts as knocked out of place
local TIP_UP = 0.85 -- UpVector.Y below this = tipped onto its side
local FALL_BELOW = 60 -- studs under home Y = fell out of the world → instant reset
local REST_MOVE = 1.5 -- studs/monitor-tick under which it counts as "at rest"
local REST_TIME = 4 -- seconds displaced + at rest before it returns home
local ABANDON_DIST = 120 -- no player kart within this…
local ABANDON_TIME = 6 -- …for this long (while displaced) → return home
local MONITOR_INTERVAL = 0.4

-- Ram push: driving into a dummy shoves it, but heavily (moves at only PUSH_TRANSFER of your
-- speed) so it's "a bit hard" to move.
local PUSH_TRANSFER = 0.45 -- dummy moves at ~45% of your speed → heavy but clearly shoves
local PUSH_MAX = 60 -- studs/sec cap on how fast a dummy can be shoved
local PUSH_MIN_KART_SPEED = 6 -- you have to actually be driving into it
local PUSH_RANGE_PAD = 5 -- extra studs of reach (contact can hold your kart slightly apart)

type Dummy = {
	model: Model,
	ownerId: number,
	home: CFrame,
	lastPos: Vector3,
	restT: number,
	abandonT: number,
}

local dummies: { Dummy } = {}

-- Kart forward is local -X, so the yaw that faces world dir d is atan2(d.Z, -d.X). Point dummies
-- at the training spawn if we can find it, else leave them axis-aligned.
local function facingYaw(fromPos: Vector3): number
	local spawn = workspace:FindFirstChild("TrainingSpawn", true)
	if spawn and spawn:IsA("BasePart") then
		local d = spawn.Position - fromPos
		local flat = Vector3.new(d.X, 0, d.Z)
		if flat.Magnitude > 1e-3 then
			local u = flat.Unit
			return math.atan2(u.Z, -u.X)
		end
	end
	return 0
end

-- Where a kart ACTUALLY is. The server stopped writing Body.CFrame per tick (Kart_ServerWriteBody),
-- so a kart's Body -- and therefore its model pivot -- is pinned to its spawn for its whole life. Every
-- read below is a distance test, and against the pivot they all silently compared spawn points: a
-- knocked dummy never read as displaced, so it never rested, never counted as abandoned and never
-- reset; and the shove test met players at the dummy's old parking spot instead of where it now sits.
local function livePos(kart: Model): Vector3
	local st = KartRegistry.stateByModel(kart)
	return if st and st.position then st.position else kart:GetPivot().Position
end

local function nearestPlayerDist(pos: Vector3): number
	local best = math.huge
	for _, kart in MatchScene.eachKart() do
		local oid = kart:GetAttribute("OwnerUserId")
		if typeof(oid) == "number" and oid > 0 then -- real player karts only (dummies are negative)
			local d = (livePos(kart) - pos).Magnitude
			if d < best then
				best = d
			end
		end
	end
	return best
end

local function floorUnder(marker: BasePart): Vector3
	local rp = RaycastParams.new()
	rp.FilterType = Enum.RaycastFilterType.Exclude
	local ignore: { Instance } = { marker }
	local matches = workspace:FindFirstChild("Matches")
	if matches then
		table.insert(ignore, matches) -- don't land on other karts
	end
	rp.FilterDescendantsInstances = ignore
	local hit = workspace:Raycast(marker.Position + Vector3.new(0, 6, 0), Vector3.new(0, -400, 0), rp)
	return if hit then hit.Position else marker.Position
end

local function registerMarkers(markers: { BasePart })
	local specs: { { cf: CFrame, kartId: string? } } = {}
	for _, m in markers do
		m.Anchored = true
		m.CanCollide = false
		m.CanQuery = false -- so each kart's ground raycast passes THROUGH the marker to the real floor
		m.Transparency = 1 -- the marker is just a placement anchor
		local base = floorUnder(m)
		local kartId = m:GetAttribute("KartId")
		table.insert(specs, {
			cf = CFrame.new(base + Vector3.new(0, 3, 0)) * CFrame.fromOrientation(0, facingYaw(base), 0),
			kartId = if typeof(kartId) == "string" then kartId else DEFAULT_KART,
		})
	end
	for _, pair in BotDriver.spawnDummies(specs) do
		local kartId = pair.model:GetAttribute("KartId")
		DummyRider.seat(pair.model, if typeof(kartId) == "string" then kartId else DEFAULT_KART)
		table.insert(dummies, {
			model = pair.model,
			ownerId = pair.model:GetAttribute("OwnerUserId") :: number,
			home = pair.home,
			lastPos = pair.home.Position,
			restT = 0,
			abandonT = 0,
		})
	end
end

local function monitor()
	for _, d in dummies do
		if not d.model.Parent then
			continue
		end
		-- Orientation only; the pivot's POSITION is the frozen spawn (see livePos).
		local upY = d.model:GetPivot().UpVector.Y
		local pos = livePos(d.model)
		local home = d.home.Position

		if pos.Y < home.Y - FALL_BELOW then
			BotDriver.resetDummy(d.ownerId)
			d.restT, d.abandonT, d.lastPos = 0, 0, home
			continue
		end

		local flat = Vector3.new(pos.X - home.X, 0, pos.Z - home.Z)
		local displaced = flat.Magnitude > DISP_THRESH or upY < TIP_UP
		if not displaced then
			d.restT, d.abandonT, d.lastPos = 0, 0, pos
			continue
		end

		local moved = (pos - d.lastPos).Magnitude
		d.lastPos = pos
		d.restT = if moved <= REST_MOVE then d.restT + MONITOR_INTERVAL else 0
		d.abandonT = if nearestPlayerDist(pos) > ABANDON_DIST then d.abandonT + MONITOR_INTERVAL else 0
		if d.restT >= REST_TIME or d.abandonT >= ABANDON_TIME then
			BotDriver.resetDummy(d.ownerId)
			d.restT, d.abandonT, d.lastPos = 0, 0, home
		end
	end
end

-- Each frame: any player kart driving INTO a dummy shoves it (heavily). Uses the kart's Speed
-- attribute + facing (reliable server-side) rather than position deltas.
local function stepPush()
	if #dummies == 0 then
		return
	end
	local players: { { pos: Vector3, forward: Vector3, speed: number, reach: number } } = {}
	for _, k in MatchScene.eachKart() do
		local oid = k:GetAttribute("OwnerUserId")
		if typeof(oid) == "number" and oid > 0 and k.Parent then
			-- Live pose from the registry (the physical Body is no longer moved server-side). yaw-only
			-- CFrame reproduces how the Body was written, so forward = -RightVector still holds.
			local st = KartRegistry.stateByModel(k)
			local pos: Vector3?, forward: Vector3?
			if st then
				pos = st.position
				forward = -(CFrame.fromOrientation(0, st.yaw, 0).RightVector)
			else
				local body = k:FindFirstChild("Body") :: BasePart?
				if body then
					pos = body.Position
					forward = -body.CFrame.RightVector
				end
			end
			if pos and forward then
				local spd = if st then st.velocity else k:GetAttribute("Speed")
				local ext = k:GetExtentsSize()
				table.insert(players, {
					pos = pos,
					forward = forward, -- kart forward = -Body.RightVector
					speed = if typeof(spd) == "number" then math.abs(spd) else 0,
					reach = math.max(ext.X, ext.Z) / 2,
				})
			end
		end
	end
	if #players == 0 then
		return
	end

	for _, d in dummies do
		-- PrimaryPart as well: a dummy is a bot kart, and the thin-replication strip ships a bot as its
		-- overlapProbe alone (no `Body` server-side — the client grafts one). Asking only for Body
		-- skipped every dummy here, which is the whole shove feature.
		local body = if d.model.Parent
			then (d.model:FindFirstChild("Body") :: BasePart?) or d.model.PrimaryPart
			else nil
		if not body then
			continue
		end
		local dpos = livePos(d.model)
		local dRadius = math.max(body.Size.X, body.Size.Z) / 2
		for _, p in players do
			if p.speed < PUSH_MIN_KART_SPEED then
				continue
			end
			local away = Vector3.new(dpos.X - p.pos.X, 0, dpos.Z - p.pos.Z)
			local dist = away.Magnitude
			if dist > p.reach + dRadius + PUSH_RANGE_PAD then
				continue
			end
			local dir = if dist > 0.1 then away.Unit else Vector3.new(p.forward.X, 0, p.forward.Z).Unit
			local fwd = Vector3.new(p.forward.X, 0, p.forward.Z)
			if fwd.Magnitude > 1e-3 and fwd.Unit:Dot(dir) < 0 then
				continue -- facing away — not driving into it
			end
			BotDriver.pushDummy(d.ownerId, dir, math.clamp(p.speed * PUSH_TRANSFER, 0, PUSH_MAX))
		end
	end
end

-- OCCUPANCY-DRIVEN. A dummy is a live bot: its kart replicates to whoever streams the training
-- area (the lobby is 57 studs away) and its sim steps every frame -- a standing cost for a corner
-- of the map nobody is in most of the time. So the dummies exist only while someone is actually
-- training (the InTraining attribute, which survives a garage visit), with a grace on the way down
-- so hopping out and back doesn't rebuild the line-up.
local DESPAWN_GRACE = 20

local markerList: { BasePart } = {}
local spawned = false
local despawnToken = 0

local function traineeCount(): number
	local n = 0
	for _, p in Players:GetPlayers() do
		if p:GetAttribute("InTraining") == true then
			n += 1
		end
	end
	return n
end

local function despawnAll()
	for _, d in dummies do
		BotDriver.despawnDummy(d.ownerId)
	end
	table.clear(dummies)
	spawned = false
end

local function reconcile()
	local occupied = traineeCount() > 0
	if occupied then
		despawnToken += 1
		if not spawned then
			spawned = true
			if #markerList > 0 then
				registerMarkers(markerList)
			end
		end
	elseif spawned then
		despawnToken += 1
		local token = despawnToken
		task.delay(DESPAWN_GRACE, function()
			if token == despawnToken and spawned and traineeCount() == 0 then
				despawnAll()
			end
		end)
	end
end

function TrainingDummyService:Init() end

function TrainingDummyService:Start()
	for _, inst in CollectionService:GetTagged(TAG) do
		if inst:IsA("BasePart") then
			table.insert(markerList, inst)
		end
	end

	-- Late/runtime tagging: tag a marker while the game runs and its dummy spawns (if anyone is
	-- there to see it; otherwise it joins the line-up on the next spawn-up).
	CollectionService:GetInstanceAddedSignal(TAG):Connect(function(inst)
		if inst:IsA("BasePart") then
			table.insert(markerList, inst)
			if spawned then
				registerMarkers({ inst })
			end
		end
	end)

	local function bindPlayer(p: Player)
		PlayerConns.track(p, p:GetAttributeChangedSignal("InTraining"):Connect(reconcile))
	end
	for _, p in Players:GetPlayers() do
		bindPlayer(p)
	end
	Players.PlayerAdded:Connect(bindPlayer)
	Players.PlayerRemoving:Connect(function()
		task.defer(reconcile)
	end)
	reconcile()

	local since = 0
	RunService.Heartbeat:Connect(function(dt)
		if #dummies == 0 then
			return
		end
		stepPush()
		since += dt
		if since >= MONITOR_INTERVAL then
			since = 0
			monitor()
		end
	end)
end

return TrainingDummyService
