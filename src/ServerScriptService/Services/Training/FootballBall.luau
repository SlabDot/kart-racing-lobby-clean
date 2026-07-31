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
local FootballKick = require(ReplicatedStorage.Scripts.FootballKick)
local KartCollisionGroups = require(ServerScriptService.Services.KartService.Physics.Groups)
local KartRegistry = require(ServerScriptService.Services.KartService.Registry)

local FootballBall = {}

local BALL_CFG = FootballConfig.Ball
local KICK = FootballConfig.Kick
local TRAIL_NAME = "FootballTrail"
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

local function collideKarts()
	local part = ball
	if not part then
		return
	end
	local centre = part.Position
	local startVel = part.AssemblyLinearVelocity
	local vel = startVel
	local reach = radius + KICK.contactMargin
	local moved = false

	for _, userId in players do
		local inst = KartRegistry.instByUserId(userId)
		local st = inst and inst.state
		local body = inst and inst.rootPart
		if not (st and st.position and typeof(body) == "Instance" and body:IsA("BasePart")) then
			continue
		end

		local kartCF = CFrame.new(st.position) * CFrame.fromOrientation(0, st.yaw or 0, 0)
		local half = body.Size / 2
		local dist, normal, surface = FootballKick.contact(kartCF, half, centre, radius)
		if dist >= reach then
			continue
		end

		-- Never leave the ball inside a kart. The collision group has karts driving through it, so
		-- this positional push is the only thing keeping the ball out.
		if dist < radius then
			centre = surface + normal * FootballKick.SKIN
			moved = true
		end

		local closing = FootballKick.kartVelocity(
			st.velDirAngle or st.yaw or 0, st.velocity or 0, st.verticalVel or 0
		):Dot(normal)
		local spin: Vector3?
		vel, spin = FootballKick.resolve(vel, normal, closing, radius)
		if spin then
			part.AssemblyAngularVelocity = spin
		end
		lastTouch = userId
	end

	-- Write ONLY what changed. Assigning CFrame to a server-owned physics part forces a replication
	-- snapshot and resets the solver, so doing it every frame a kart was merely NEAR the ball fed
	-- clients a stream of teleports, defeated their interpolation, and is what made a dribble feel
	-- like the ball was lagging behind the kart.
	if moved then
		part.CFrame = CFrame.new(centre) * part.CFrame.Rotation
	end
	if vel ~= startVel then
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
