--!strict
--@title: _WreckDelivery
--[[@description:
	The wreck's pick-up: a clean copy of the kart drives in from behind onto the server's stamped respawn
	point and is swapped for the real kart there; then the driver's own client auto-drives down the road.
]]

local Debris = game:GetService("Debris")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Config = require(ReplicatedStorage.Config.KartHealthConfig)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local RoadPath = require(ReplicatedStorage.Scripts.RoadPath)
local SoundKit = require(ReplicatedStorage.Scripts.SoundKit)
local VFX = require(ReplicatedStorage.Scripts.Abilities.Util.VFX)
local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local PerfMode = Import("PerfMode")
local InputGather = Import("InputGather")
local RiderRagdoll = require(script.Parent._RiderRagdoll)

local WreckDelivery = {}

-- Real kart hidden, copy still rolling, for at least this long after the respawn: covers the snap reaching every view.
WreckDelivery.SWAP_SECONDS = 0.15
-- The copy only blends onto the real kart once that kart has actually snapped (within this of the copy).
local FOLLOW_CATCH_STUDS = 25
local FOLLOW_BLEND_SECONDS = 0.12
local SWAP_MAX_SECONDS = 0.6
local MAX_LIFE = 3
local FAR_STUDS = 400
local OFFSCREEN_STUDS = 120
local GROUND_UP = 8
local GROUND_DOWN = 40
local HOVER_MAX = 6
local SCREECH_SOUND, SCREECH_ID = "Tire Screech", "rbxassetid://115262469683867"
local AIM_STUDS = 35
-- Heading error that asks for full lock; under the deadband it holds straight, and the wheel turns at STEER_RATE per second.
local FULL_LOCK = math.rad(45)
local STEER_DEADBAND = math.rad(3)
local STEER_RATE = 3
local STRIP = { "Script", "LocalScript", "ModuleScript", "Sound", "ParticleEmitter", "Beam", "Trail", "Highlight",
	"BillboardGui", "JointInstance", "Constraint", "Attachment" }
-- Extra speed it comes in with, peaking mid-run and settled back to RespawnSpeed as it arrives.
local SURGE = 60
-- The last stretch it turns from the road's heading onto the stamped one, so the swap has nothing to snap.
local YAW_BLEND_STUDS = 12
local HEADING_STUDS = 4
local AHEAD_STUDS = 30
-- A road segment further than this from the stamp is some other stretch of track: drive in straight.
local ROAD_MATCH_STUDS = 40
local BOB_DEPTH = 0.5
local DUST_COLOR = Color3.fromRGB(205, 190, 165)
local BOOST_COLOR = Color3.fromRGB(255, 150, 50)
local LAND_SOUND, LAND_ID = "Car Slam", "rbxassetid://86557030712478"

export type Handle = {
	model: Model,
	focus: BasePart,
	back: Vector3,
	conn: RBXScriptConnection?,
	-- The copy's pose this frame: the rider's jump aims at it.
	pivot: CFrame,
	onArrive: (() -> ())?,
	-- Set by handOver: the real kart the copy blends onto, and how far the blend has come (0..1).
	follow: Model?,
	blend: number,
}

local localPlayer = Players.LocalPlayer

function WreckDelivery.leadSeconds(): number
	return Config.WreckDeliveryStuds / (Config.RespawnSpeed + SURGE / 6)
end

local function stripped(d: Instance): boolean
	for _, class in STRIP do
		if d:IsA(class) then
			return true
		end
	end
	return d:IsA("Model") and d.Name == "Bubble"
end

local function groundParams(exclude: { Instance }): RaycastParams
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = exclude
	params.CollisionGroup = "Probes"
	return params
end

local function visible(target: CFrame): boolean
	local cam = Workspace.CurrentCamera
	if not cam then
		return false
	end
	local dist = (cam.CFrame.Position - target.Position).Magnitude
	if dist > FAR_STUDS then
		return false
	end
	local _, onScreen = cam:WorldToViewportPoint(target.Position)
	return onScreen or dist <= OFFSCREEN_STUDS
end

function WreckDelivery.stop(handle: Handle?)
	if not handle then
		return
	end
	if handle.conn then
		handle.conn:Disconnect()
		handle.conn = nil
	end
	handle.model:Destroy()
end

local function gamePath(layer: string): RoadPath.Path?
	local arena = MatchLayer.arenaFor(layer)
	local gl = arena and arena:FindFirstChild("GameLogic")
	if not gl then
		local current = Workspace:FindFirstChild("CurrentMap")
		gl = current and current:FindFirstChild("GameLogic", true)
	end
	return RoadPath.read(gl)
end

-- The racing line from `behind` studs back of where the stamp projects onto it to AHEAD_STUDS past, with the
-- distance along it (0 at the projection) and the stamp's side offset. nil when no nearby segment runs its way.
local function roadTrack(path: RoadPath.Path?, target: Vector3, forward: Vector3, behind: number): ({ Vector3 }?, { number }, number)
	if not path or #path.positions < 2 then
		return nil, {}, 0
	end
	local positions = path.positions
	local n = #positions
	local function node(i: number): Vector3?
		if path.loop then
			return positions[((i - 1) % n) + 1]
		end
		return positions[i]
	end
	local nearest = RoadPath.nearestIndex(path, target)
	local bestA, bestT, bestD = 0, 0, math.huge
	for a = nearest - 1, nearest do
		local p, q = node(a), node(a + 1)
		if p and q then
			local dx, dz = q.X - p.X, q.Z - p.Z
			local len2 = dx * dx + dz * dz
			if len2 > 1e-6 then
				local t = math.clamp(((target.X - p.X) * dx + (target.Z - p.Z) * dz) / len2, 0, 1)
				local ox, oz = target.X - (p.X + dx * t), target.Z - (p.Z + dz * t)
				if ox * ox + oz * oz < bestD then
					bestA, bestT, bestD = a, t, ox * ox + oz * oz
				end
			end
		end
	end
	local p, q = node(bestA), node(bestA + 1)
	if not p or not q or bestD > ROAD_MATCH_STUDS * ROAD_MATCH_STUDS then
		return nil, {}, 0
	end
	local tangent = Vector3.new(q.X - p.X, 0, q.Z - p.Z).Unit
	if tangent:Dot(forward) < 0 then
		return nil, {}, 0
	end
	local proj = p:Lerp(q, bestT)
	local lateral = (target - proj):Dot(Vector3.new(-tangent.Z, 0, tangent.X))
	local back: { Vector3 } = {}
	local backDist: { number } = {}
	local dist, prev, k = 0, proj, bestA
	while dist < behind and #back < n do
		local nd = node(k)
		if not nd then
			break
		end
		dist += Vector3.new(nd.X - prev.X, 0, nd.Z - prev.Z).Magnitude
		table.insert(back, nd)
		table.insert(backDist, -dist)
		prev, k = nd, k - 1
	end
	local pts: { Vector3 } = {}
	local cum: { number } = {}
	for i = #back, 1, -1 do
		table.insert(pts, back[i])
		table.insert(cum, backDist[i])
	end
	table.insert(pts, proj)
	table.insert(cum, 0)
	dist, prev, k = 0, proj, bestA + 1
	while dist < AHEAD_STUDS and #pts < n + #back + 1 do
		local nd = node(k)
		if not nd then
			break
		end
		dist += Vector3.new(nd.X - prev.X, 0, nd.Z - prev.Z).Magnitude
		table.insert(pts, nd)
		table.insert(cum, dist)
		prev, k = nd, k + 1
	end
	return pts, cum, lateral
end

local function soundAt(pos: Vector3, name: string, id: string, volume: number)
	local anchor = Instance.new("Attachment")
	anchor.WorldPosition = pos
	anchor.Parent = Workspace.Terrain
	local sound = SoundKit.get(name) or SoundKit.fromId(id)
	sound.Volume = volume
	sound.Parent = anchor
	sound:Play()
	Debris:AddItem(anchor, 3)
end

-- nil when there is nothing to deliver: no stamp for this wreck, a thin bot, too far, or perf mode on someone else's kart.
function WreckDelivery.start(kart: Model, at: number, own: boolean): Handle?
	local target = kart:GetAttribute(Config.WreckRespawnAttr)
	local body = MatchScene.bodyOf(kart)
	if typeof(target) ~= "CFrame" or not body or not kart.Parent then
		return nil
	end
	if not own and (PerfMode.on() or not visible(target)) then
		return nil
	end
	-- Unhidden for the one Clone call, so decals and GUIs come across as authored; no frame renders in between.
	RiderRagdoll.paint(kart, false)
	local ok, copy = pcall(function()
		return kart:Clone()
	end)
	RiderRagdoll.paint(kart, true)
	if not ok or not copy then
		return nil
	end
	local model = copy :: Model
	local source = kart:GetPivot()
	for name in model:GetAttributes() do
		-- RBX_* (e.g. RBX_ReimportId from a mesh reimport) is CoreScript-only: writing it throws.
		if string.sub(name, 1, 4) ~= "RBX_" then
			model:SetAttribute(name, nil)
		end
	end
	for _, tag in model:GetTags() do
		model:RemoveTag(tag)
	end
	for _, d in model:GetDescendants() do
		if d.Parent and stripped(d) then
			d:Destroy()
		end
	end
	local parts: { BasePart } = {}
	local offsets: { CFrame } = {}
	local copyBody: BasePart? = nil
	for _, d in model:GetDescendants() do
		for _, tag in d:GetTags() do
			d:RemoveTag(tag)
		end
		if d:IsA("BasePart") then
			d.Anchored = true
			d.CanCollide = false
			d.CanQuery = false
			d.CanTouch = false
			d.LocalTransparencyModifier = 0
			table.insert(parts, d)
			table.insert(offsets, source:ToObjectSpace(d.CFrame))
			if d.Name == body.Name then
				copyBody = d
			end
		end
	end
	if #parts == 0 then
		model:Destroy()
		return nil
	end
	model.Name = "_WreckDelivery"
	local vfx = MatchScene.localVfxParent()
	local params = groundParams({ kart, model, vfx })
	local below = Workspace:Raycast(source.Position + Vector3.new(0, GROUND_UP, 0), Vector3.new(0, -GROUND_DOWN, 0), params)
	local hover = if below then math.clamp(source.Position.Y - below.Position.Y, 0, HOVER_MAX) else 2
	local rot = target.Rotation
	-- Kart forward is -RightVector.
	local forward = Vector3.new(-rot.RightVector.X, 0, -rot.RightVector.Z).Unit
	local arriveAt = at + Config.RespawnDelay
	local speed = Config.RespawnSpeed
	local frames = table.create(#parts) :: { CFrame }
	local handle: Handle = { model = model, focus = copyBody or parts[1], back = -forward, pivot = target, blend = 0 }

	-- Wheels roll about the kart's own axle (its Z: forward is -X), each about its own centre.
	local wheelIdx: { number } = {}
	local wheelPos: { CFrame } = {}
	local wheelRot: { CFrame } = {}
	local wheelRadius: { number } = {}
	for i, p in parts do
		if p.Name:sub(1, 5) == "Wheel" then
			table.insert(wheelIdx, i)
			table.insert(wheelPos, CFrame.new(offsets[i].Position))
			table.insert(wheelRot, offsets[i].Rotation)
			table.insert(wheelRadius, math.max(math.max(p.Size.X, p.Size.Y, p.Size.Z) * 0.5, 0.5))
		end
	end

	local pts, cum, lateral = roadTrack(gamePath(MatchLayer.kartLayer(kart)), target.Position, forward,
		Config.WreckDeliveryStuds + HEADING_STUDS * 2)
	local cursor = 1
	local function sample(s: number): (Vector3, number)
		local line = pts :: { Vector3 }
		while cursor < #cum - 1 and cum[cursor + 1] < s do
			cursor += 1
		end
		while cursor > 1 and cum[cursor] > s do
			cursor -= 1
		end
		local a, b = line[cursor], line[cursor + 1]
		local seg = cum[cursor + 1] - cum[cursor]
		local t = if seg > 1e-4 then (s - cum[cursor]) / seg else 0
		local dx, dz = b.X - a.X, b.Z - a.Z
		local len = math.sqrt(dx * dx + dz * dz)
		local sx, sz = if len > 1e-4 then -dz / len else 0, if len > 1e-4 then dx / len else 0
		return Vector3.new(a.X + dx * t + sx * lateral, 0, a.Z + dz * t + sz * lateral), a.Y + (b.Y - a.Y) * t
	end

	local lead = WreckDelivery.leadSeconds()
	local halfLength = (copyBody or parts[1]).Size.X * 0.5
	local bobSeconds = WreckDelivery.SWAP_SECONDS * 0.9
	local down = Vector3.new(0, -GROUND_DOWN, 0)
	local arrived = false

	local function arrive(ground: Vector3, pivot: CFrame)
		if not PerfMode.on() then
			VFX.burstRing(ground + Vector3.new(0, 0.3, 0), DUST_COLOR, 2, 9, 0.35)
			-- +RightVector is behind the kart: the puff it pulls away from.
			VFX.burstSphere(pivot.Position + pivot.RightVector * halfLength, BOOST_COLOR, 1.2, 4.5, 0.25)
		end
		soundAt(ground, SCREECH_SOUND, SCREECH_ID, 0.35)
		soundAt(ground, LAND_SOUND, LAND_ID, 0.3)
		if handle.onArrive then
			handle.onArrive()
		end
	end

	local function place(dt: number?)
		local tau = Workspace:GetServerTimeNow() - arriveAt
		local s = speed * tau
		if tau < 0 then
			local u = math.min(-tau / lead, 1)
			s = -(speed * lead * u + SURGE * lead * (u * u / 2 - u * u * u / 3))
		end
		local flat, baseY, rot = target.Position + forward * s, target.Position.Y, target.Rotation
		if s < 0 and pts then
			flat, baseY = sample(s)
			local ahead = sample(s + HEADING_STUDS)
			local behind = sample(s - HEADING_STUDS)
			local heading = Vector3.new(ahead.X - behind.X, 0, ahead.Z - behind.Z)
			if heading.Magnitude > 1e-3 then
				local roadRot = CFrame.fromMatrix(Vector3.zero, -heading.Unit, Vector3.yAxis)
				rot = roadRot:Lerp(target.Rotation, 1 - math.clamp(-s / YAW_BLEND_STUDS, 0, 1))
			end
		end
		local hit = Workspace:Raycast(Vector3.new(flat.X, baseY + GROUND_UP, flat.Z), down, params)
		local ground = if hit then hit.Position.Y else baseY
		local y = ground + hover
		if tau >= 0 and tau < bobSeconds then
			y -= BOB_DEPTH * math.sin(math.pi * tau / bobSeconds)
		end
		local pivot = CFrame.new(flat.X, y, flat.Z) * rot
		-- The copy runs on server time, the real kart snaps a ping later: converge onto it so the swap has no pop.
		local live = handle.follow
		if live and live.Parent then
			local livePivot = live:GetPivot()
			if handle.blend > 0 or (livePivot.Position - pivot.Position).Magnitude <= FOLLOW_CATCH_STUDS then
				handle.blend = math.min(1, handle.blend + (dt or 0) / FOLLOW_BLEND_SECONDS)
				pivot = pivot:Lerp(livePivot, handle.blend)
			end
		end
		handle.pivot = pivot
		for i, offset in offsets do
			frames[i] = pivot * offset
		end
		for w, i in wheelIdx do
			frames[i] = pivot * wheelPos[w] * CFrame.fromAxisAngle(Vector3.zAxis, s / wheelRadius[w]) * wheelRot[w]
		end
		Workspace:BulkMoveTo(parts, frames, Enum.BulkMoveMode.FireCFrameChanged)
		if not arrived and tau >= 0 then
			arrived = true
			arrive(Vector3.new(flat.X, ground, flat.Z), pivot)
		end
	end
	place()
	model.Parent = vfx
	handle.conn = RunService.RenderStepped:Connect(place)

	task.delay(MAX_LIFE, function()
		WreckDelivery.stop(handle)
	end)
	return handle
end

-- Blends the copy onto `live` once it has snapped, then calls `done` (the swap); gives up after SWAP_MAX_SECONDS.
function WreckDelivery.handOver(handle: Handle, live: Model, done: () -> ())
	handle.follow = live
	local started = os.clock()
	local conn: RBXScriptConnection
	conn = RunService.RenderStepped:Connect(function()
		local waited = os.clock() - started
		if (handle.blend >= 1 and waited >= WreckDelivery.SWAP_SECONDS) or waited >= SWAP_MAX_SECONDS
			or not handle.model.Parent then
			conn:Disconnect()
			done()
		end
	end)
end

local function gameLogic(): Instance?
	local arena = MatchLayer.arenaFor(MatchLayer.viewLayer(localPlayer))
	local gl = arena and arena:FindFirstChild("GameLogic")
	if gl then
		return gl
	end
	local current = Workspace:FindFirstChild("CurrentMap")
	return current and current:FindFirstChild("GameLogic", true)
end

-- The driver's own client only: its input is the one thing a client may decide, so there is nothing to cheat.
function WreckDelivery.autoDrive(kart: Model)
	local seconds = Config.WreckAutoDriveSeconds
	if seconds <= 0 then
		return
	end
	local deadline = os.clock() + seconds
	local wreckStamp = kart:GetAttribute(Config.WreckedAttr)
	local path = RoadPath.read(gameLogic())
	local idx = 0
	local steer = 0
	local lastAt = os.clock()
	local drive: () -> any
	drive = function()
		local now = os.clock()
		if now >= deadline or not kart.Parent or kart:GetAttribute("Parked") == true
			or kart:GetAttribute(Config.WreckedAttr) ~= wreckStamp then
			if InputGather.autopilot == drive then
				InputGather.autopilot = nil
			end
			return nil
		end
		local dt = math.min(now - lastAt, 0.1)
		lastAt = now
		-- The pivot, not the Body: the Body carries the visual chassis tilt and drift lean, which read as heading noise.
		local pose = kart:GetPivot()
		local want = 0
		if path then
			local pos = pose.Position
			idx = RoadPath.track(path, pos, idx, 6)
			local aim = RoadPath.aimAhead(path, idx, pos, AIM_STUDS)
			local fx, fz = -pose.RightVector.X, -pose.RightVector.Z
			local dx, dz = aim.X - pos.X, aim.Z - pos.Z
			-- Positive cross means the aim is to the left, and steer +1 is right.
			local angle = math.atan2(fz * dx - fx * dz, fx * dx + fz * dz)
			if math.abs(angle) > STEER_DEADBAND then
				want = math.clamp(-angle / FULL_LOCK, -1, 1)
			end
		end
		steer += math.clamp(want - steer, -STEER_RATE * dt, STEER_RATE * dt)
		return { tick = 0, steer = steer, throttle = true, brake = false, drift = false, slow = false }
	end
	InputGather.autopilot = drive
end

return WreckDelivery
