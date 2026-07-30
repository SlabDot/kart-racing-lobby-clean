--@title: FootballBall
--[[@description:
	The football, simulated SERVER-SIDE and owned by the server. It is deliberately NOT a
	BounceBallService knock-prop: that system hands a prop's network ownership to the nearest driver
	and lets that one client apply the kick, which is fine for scenery but not for a ball two teams
	are fighting over — the ball then lives on one player's machine, jumps when ownership changes
	hands, and arrives late for everyone else.

	Here the server keeps ownership (SetNetworkOwner(nil)) and Roblox physics handles gravity, the
	floor and the walls, so every client sees ONE ball at ONE position. Karts are not physical on the
	server (KartRegistry holds their live pose instead), so kart contact is done by hand each frame:
	sphere-vs-kart-box, which both kicks the ball AND pushes it back out — that is what stops the ball
	sitting inside a kart, since the collision group has karts driving through it.

	Also owns: the team-coloured trail, the molten look at speed, who touched it last, the kickoff
	hold, the goal-line sweep, and returning a lost ball to the centre spot.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local FootballConfig = require(ReplicatedStorage.Config.FootballConfig)
local KartCollisionGroups = require(ServerScriptService.Services.KartService.Physics.Groups)
local KartRegistry = require(ServerScriptService.Services.KartService.Registry)

local FootballBall = {}

local BALL_CFG = FootballConfig.Ball
local KICK = FootballConfig.Kick
local TRAIL_NAME = "FootballTrail"
local SKIN = 0.3 -- studs of clearance left after pushing the ball out of a kart
local MIN_CLOSING = 2 -- studs/s of approach below which a kart just leans on the ball
local LOST_IDLE = 25 -- seconds at rest away from home before the ball is fetched back
local LOST_DROP = 120 -- studs below home = it left the world

local ball: BasePart? = nil
local home: CFrame? = nil
local goals: { BasePart } = {}
local players: { number } = {}
local radius = 1

local trail: Trail? = nil
local glow: PointLight? = nil
local restColor: Color3? = nil
local restMaterial: Enum.Material? = nil
local hot = false

local lastPos: Vector3? = nil
local lastSpeed = 0
local lastTouch: number? = nil
local frozenUntil = 0
local idleFor = 0

--=== setup ================================================================================

-- Heavier and deader than BounceBallService's beach-ball numbers, so the ball settles and can be
-- dribbled instead of pinging off every wall.
function FootballBall.applyPhysics()
	local part = ball
	if not part then
		return
	end
	part.CustomPhysicalProperties = BALL_CFG.Physics
	part.Anchored = false
	part.CanCollide = true
	part.CanQuery = true -- abilities still hit it
	part.Massless = false
	if part:IsA("MeshPart") and part.CollisionFidelity == Enum.CollisionFidelity.Box then
		part.CollisionFidelity = Enum.CollisionFidelity.Default
	end
	-- Karts drive THROUGH it (their contact system ignores this group) and it still bounces off the
	-- pitch and walls. Kart contact is resolved by hand in step().
	KartCollisionGroups.setKartPassthrough(part)
	-- The whole point: one authority. Nothing else may take this ball.
	pcall(function()
		part:SetNetworkOwner(nil)
	end)
end

function FootballBall.attach(part: BasePart)
	ball = part
	home = part.CFrame
	radius = math.max(part.Size.X, part.Size.Y, part.Size.Z) / 2
	restColor, restMaterial = part.Color, part.Material
	lastPos, lastSpeed, lastTouch, hot, idleFor = nil, 0, nil, false, 0

	for _, d in part:GetChildren() do
		if string.find(d.Name, TRAIL_NAME, 1, true) == 1 then
			d:Destroy()
		end
	end

	FootballBall.applyPhysics()

	local a0 = Instance.new("Attachment")
	a0.Name = TRAIL_NAME .. "A0"
	a0.Position = Vector3.new(0, radius * 0.55, 0)
	a0.Parent = part
	local a1 = Instance.new("Attachment")
	a1.Name = TRAIL_NAME .. "A1"
	a1.Position = Vector3.new(0, -radius * 0.55, 0)
	a1.Parent = part

	local t = Instance.new("Trail")
	t.Name = TRAIL_NAME
	t.Attachment0, t.Attachment1 = a0, a1
	t.Lifetime = BALL_CFG.TrailLifetime
	t.MinLength = 0.5
	t.WidthScale = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1),
		NumberSequenceKeypoint.new(1, 0.1),
	})
	t.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.25),
		NumberSequenceKeypoint.new(1, 1),
	})
	t.LightEmission = 0.8
	t.FaceCamera = true
	t.Parent = part
	trail = t

	local light = Instance.new("PointLight")
	light.Name = TRAIL_NAME .. "Glow"
	light.Range = radius * 4
	light.Brightness = 0
	light.Parent = part
	glow = light

	FootballBall.paint(Color3.fromRGB(255, 255, 255))
end

function FootballBall.setGoals(list: { BasePart })
	goals = list
end

-- The userIds allowed to touch the ball, refreshed by FootballService when the roster changes.
function FootballBall.setPlayers(list: { number })
	players = list
end

--=== look =================================================================================

-- Tint the trail + glow, called with the scoring team's colour on every touch, so you can read who
-- last hit the ball from across the pitch.
function FootballBall.paint(color: Color3)
	if trail then
		trail.Color = ColorSequence.new(color)
	end
	if glow then
		glow.Color = color
	end
end

local function setHot(on: boolean)
	local part = ball
	if hot == on or not part then
		return
	end
	hot = on
	if on then
		part.Color = BALL_CFG.FireColor
		part.Material = Enum.Material.Neon
	else
		part.Color = restColor or part.Color
		part.Material = restMaterial or part.Material
	end
	if glow then
		glow.Brightness = if on then 3 else 0
	end
	if trail then
		trail.Lifetime = if on then BALL_CFG.TrailLifetime * 2 else BALL_CFG.TrailLifetime
	end
end

--=== state ================================================================================

function FootballBall.lastTouch(): number?
	return lastTouch
end

function FootballBall.speed(): number
	return lastSpeed
end

function FootballBall.isFrozen(): boolean
	return os.clock() < frozenUntil
end

function FootballBall.freeze(seconds: number)
	local part = ball
	if not part then
		return
	end
	frozenUntil = os.clock() + seconds
	part.Anchored = true
	part.AssemblyLinearVelocity = Vector3.zero
	part.AssemblyAngularVelocity = Vector3.zero
	lastPos = part.Position
	lastSpeed = 0
end

-- Drop the ball on the centre spot and hold it there. `freezeFor` 0 releases it immediately.
function FootballBall.kickoff(freezeFor: number)
	local part = ball
	if not part or not home then
		return
	end
	lastTouch = nil
	idleFor = 0
	setHot(false)
	FootballBall.paint(Color3.fromRGB(255, 255, 255))
	part.Anchored = true
	part.AssemblyLinearVelocity = Vector3.zero
	part.AssemblyAngularVelocity = Vector3.zero
	part:PivotTo(home)
	FootballBall.applyPhysics()
	FootballBall.freeze(freezeFor)
end

--=== kart contact =========================================================================

-- Kart yaw convention: forward is -RightVector of a yaw-only rotation (see docs / TrainingDummyService).
local function dirFromYaw(angle: number): Vector3
	return -(CFrame.fromOrientation(0, angle, 0).RightVector)
end

local function kartVelocity(st: any): Vector3
	local along = dirFromYaw(st.velDirAngle or st.yaw or 0) * (st.velocity or 0)
	return Vector3.new(along.X, st.verticalVel or 0, along.Z)
end

-- Closest point on the kart box to the ball centre, in the box's own space, plus the outward normal.
local function contact(kartCF: CFrame, half: Vector3, centre: Vector3): (number, Vector3, Vector3)
	local rel = kartCF:PointToObjectSpace(centre)
	local closest = Vector3.new(
		math.clamp(rel.X, -half.X, half.X),
		math.clamp(rel.Y, -half.Y, half.Y),
		math.clamp(rel.Z, -half.Z, half.Z)
	)
	local delta = rel - closest
	local dist = delta.Magnitude
	local normal: Vector3
	if dist > 1e-3 then
		normal = delta / dist
	else
		-- Centre swallowed by the box: leave along the face it is nearest, so a ball that ended up
		-- inside a kart pops out sideways rather than through the length of it.
		local px = half.X - math.abs(rel.X)
		local py = half.Y - math.abs(rel.Y)
		local pz = half.Z - math.abs(rel.Z)
		if px <= py and px <= pz then
			normal = Vector3.new(if rel.X >= 0 then 1 else -1, 0, 0)
		elseif py <= pz then
			normal = Vector3.new(0, if rel.Y >= 0 then 1 else -1, 0)
		else
			normal = Vector3.new(0, 0, if rel.Z >= 0 then 1 else -1)
		end
		dist = 0
	end
	return dist, kartCF:VectorToWorldSpace(normal), kartCF:PointToWorldSpace(closest + normal * radius)
end

local function collideKarts()
	local part = ball
	if not part then
		return
	end
	local centre = part.Position
	local vel = part.AssemblyLinearVelocity
	local reach = radius + KICK.contactMargin
	local touched = false

	for _, userId in players do
		local inst = KartRegistry.instByUserId(userId)
		local st = inst and inst.state
		local body = inst and inst.rootPart
		if not (st and st.position and typeof(body) == "Instance" and body:IsA("BasePart")) then
			continue
		end

		local kartCF = CFrame.new(st.position) * CFrame.fromOrientation(0, st.yaw or 0, 0)
		local half = body.Size / 2
		local dist, normal, surface = contact(kartCF, half, centre)
		if dist >= reach then
			continue
		end

		-- Never leave the ball inside a kart. The collision group has karts driving through it, so
		-- this positional push is the only thing keeping the ball out.
		if dist < radius then
			centre = surface + normal * SKIN
		end

		-- Only a kart moving INTO the ball kicks it. Without this the base kick fires on mere contact,
		-- so the ball squirts away from anyone parked against it and can never be dribbled.
		local closing = kartVelocity(st):Dot(normal)
		local desired = if closing > MIN_CLOSING
			then math.clamp(closing * KICK.transfer + KICK.base, 0, KICK.maxSpeed)
			else 0
		local outward = vel:Dot(normal)
		if desired > outward then
			vel += normal * (desired - outward)
			-- The normal runs kart -> ball, so a downward one means the kart came down ON the ball:
			-- that's the spike (what Jump is for). Anything flatter gets the usual loft.
			local lift = if normal.Y < -0.3
				then -desired * (KICK.spike or 0)
				else desired * KICK.up
			vel = Vector3.new(vel.X, math.clamp(vel.Y + lift, -KICK.maxUp, KICK.maxUp), vel.Z)
			if desired - outward > KICK.hitBoost then
				local spin = math.min(desired / math.max(radius, 1), KICK.maxSpin)
				part.AssemblyAngularVelocity = Vector3.yAxis:Cross(normal) * spin
			end
		end
		lastTouch = userId
		touched = true
	end

	if touched then
		part.CFrame = CFrame.new(centre) * (part.CFrame.Rotation)
		part.AssemblyLinearVelocity = vel
	end
end

--=== goal line ============================================================================

-- The nets are thin trigger planes and a hard shot covers more than their thickness in one frame, so
-- test the ball's whole travel and inflate the plane's thin axis by the ball radius — otherwise only
-- a dead-centre hit would count.
local function crossed(goal: BasePart, from: Vector3, to: Vector3): boolean
	local half = goal.Size / 2
	local thin = math.min(half.X, half.Y, half.Z)
	half += Vector3.new(
		if half.X == thin then radius else 0,
		if half.Y == thin then radius else 0,
		if half.Z == thin then radius else 0
	)

	local delta = to - from
	local steps = math.clamp(math.ceil(delta.Magnitude / math.max(thin, 1)), 1, 16)
	for i = 0, steps do
		local rel = goal.CFrame:PointToObjectSpace(from + delta * (i / steps))
		if math.abs(rel.X) <= half.X and math.abs(rel.Y) <= half.Y and math.abs(rel.Z) <= half.Z then
			return true
		end
	end
	return false
end

-- A ball nobody can reach (wedged behind a net, or fallen out of the world) would stall the match.
local function fetchIfLost(dt: number): boolean
	local part = ball
	if not part or not home then
		return false
	end
	if part.Position.Y < home.Position.Y - LOST_DROP then
		FootballBall.kickoff(1)
		return true
	end
	local away = (part.Position - home.Position).Magnitude > 60
	if lastSpeed > 3 or not away then
		idleFor = 0
		return false
	end
	idleFor += dt
	if idleFor >= LOST_IDLE then
		FootballBall.kickoff(1)
		return true
	end
	return false
end

-- Returns the index of the goal the ball just went into, or nil. `live` false still runs the visuals
-- and the kart push (a ball left mid-flight when the pitch empties has to settle) but never scores.
function FootballBall.step(dt: number, live: boolean): number?
	local part = ball
	if not part then
		return nil
	end
	if FootballBall.isFrozen() then
		lastPos = part.Position
		return nil
	end
	if part.Anchored then
		FootballBall.applyPhysics() -- the freeze just expired
	end

	collideKarts()

	local pos = part.Position
	local from = lastPos or pos
	lastPos = pos
	lastSpeed = if dt > 0 then (pos - from).Magnitude / dt else 0

	if lastSpeed >= BALL_CFG.FireSpeed then
		setHot(true)
	elseif lastSpeed <= BALL_CFG.CoolSpeed then
		setHot(false)
	end

	if not live then
		return nil
	end
	if fetchIfLost(dt) then
		return nil
	end
	for i, goal in goals do
		if crossed(goal, from, pos) then
			return i
		end
	end
	return nil
end

return FootballBall
