--@title: BounceBallService
--[[@description:
	Server half of the big bouncy BallsToBounce in the training area. (Box/Barrel/Cone knock
	props are a separate system -- InteractiblePropService.) Karts are kinematic and don't
	physically push these, so the kick is applied on the driver's own machine
	(BounceBallController) for zero lag; this service does setup (unanchor + physics + the
	BounceBall passthrough group so karts drive THROUGH them), hands a ball's network ownership
	to the nearest driver (stamping a `KnockOwner` userId attr + a kind tag), and returns a ball
	home once it's been knocked and left at rest. Props live in Workspace (not Rojo-synced);
	found here by name.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local CollectionService = game:GetService("CollectionService")
local ServerScriptService = game:GetService("ServerScriptService")

local KartCollisionGroups = require(ServerScriptService.Services.KartService.Physics.Groups)
local KartRegistry = require(ServerScriptService.Services.KartService.Registry)
local PhysicsGuard = require(ServerScriptService.Services.Core.PhysicsGuard)
local MatchScene = require(game:GetService("ReplicatedStorage").Scripts.MatchScene)

local BounceBallService = {}

local OWNER_ATTR = "KnockOwner"

-- Prop kinds, matched by name PREFIX (so KnockCone1..N all match). physics = density, friction,
-- elasticity, frictionWeight, elasticityWeight.
type Kind = {
	prefix: string,
	tag: string,
	physics: PhysicalProperties,
	returnIdle: number, -- seconds at rest + displaced before it returns home
	homeThreshold: number, -- studs from home (XZ) past which it counts as displaced
	checkTilt: boolean, -- also return it if knocked over (cones)
	fallBelow: number, -- studs below home Y ⇒ fell out of the world
}

local KINDS: { Kind } = {
	{
		prefix = "BallsToBounce",
		tag = "KnockBall",
		physics = PhysicalProperties.new(0.3, 0.4, 0.45, 1, 3),
		returnIdle = 30,
		homeThreshold = 50,
		checkTilt = false,
		fallBelow = 80,
	},
}

local CLAIM_RANGE = 120
local HANDOFF_MARGIN = 30
local OWNERSHIP_INTERVAL = 0.2
local REST_MOVE = 2 -- studs moved per check-tick under which the prop counts as "at rest"
local CHECK_INTERVAL = 0.5

type Prop = { part: BasePart, home: CFrame, kind: Kind }

local props: { Prop } = {}
local owner: { [BasePart]: Player } = {}
local lastPos: { [BasePart]: Vector3 } = {}
local idle: { [BasePart]: number } = {}

local function kindFor(name: string): Kind?
	for _, kind in KINDS do
		if string.find(name, kind.prefix, 1, true) == 1 then
			return kind
		end
	end
	return nil
end

local function makeKnockable(prop: Prop)
	local part = prop.part
	part.Anchored = false
	part.CanCollide = true
	part.CanQuery = true -- stays queryable so abilities / other systems can still hit it
	part.Massless = false
	part.CustomPhysicalProperties = prop.kind.physics
	if part:IsA("MeshPart") and part.CollisionFidelity == Enum.CollisionFidelity.Box then
		part.CollisionFidelity = Enum.CollisionFidelity.Default
	end
	KartCollisionGroups.setKartPassthrough(part)
	CollectionService:AddTag(part, prop.kind.tag)
	pcall(function()
		part:SetNetworkOwner(nil)
	end)
end

local function kartPosByPlayer(): { [Player]: Vector3 }
	local out: { [Player]: Vector3 } = {}
	for _, model in MatchScene.eachKart() do
		local uid = model:GetAttribute("OwnerUserId")
		local p = if typeof(uid) == "number" then Players:GetPlayerByUserId(uid) else nil
		if p then
			-- The physical Body is server-anchored (KartRegistry is the live source of truth);
			-- GetPivot() would be the stale spawn point, so proximity would never trip.
			out[p] = KartRegistry.positionByUserId(uid) or model:GetPivot().Position
		end
	end
	return out
end

local function setOwner(prop: Prop, newOwner: Player?)
	owner[prop.part] = newOwner
	if newOwner then
		-- Idempotent. From here the ball is client-simulated, which is also the only window in which
		-- it can be handed non-finite physics.
		PhysicsGuard.watch(prop.part, function()
			return owner[prop.part]
		end)
	end
	pcall(function()
		prop.part:SetNetworkOwner(newOwner) -- nil = server
	end)
	prop.part:SetAttribute(OWNER_ATTR, newOwner and newOwner.UserId or nil)
end

local function updateOwnership()
	local kartPos = kartPosByPlayer()
	for _, prop in props do
		if not prop.part.Parent then
			continue
		end
		local pos = prop.part.Position
		local nearest: Player? = nil
		local nearestDist = math.huge
		for p, kp in kartPos do
			local d = (kp - pos).Magnitude
			if d < nearestDist then
				nearestDist = d
				nearest = p
			end
		end

		local current = owner[prop.part]
		if current and current.Parent ~= Players then
			-- Clear the TABLE, not just this local: with no kart in range newOwner stays nil, the
			-- newOwner ~= current test below is false, and setOwner never runs -- so the departed
			-- player stayed in `owner` (and in the PhysicsGuard closure reading it) for good.
			setOwner(prop, nil)
			current = nil
		end

		local newOwner = current
		if not current then
			if nearest and nearestDist <= CLAIM_RANGE then
				newOwner = nearest
			end
		elseif nearest and nearest ~= current and nearestDist <= CLAIM_RANGE then
			local curPos = kartPos[current]
			local curDist = if curPos then (curPos - pos).Magnitude else math.huge
			if curDist - nearestDist > HANDOFF_MARGIN then
				newOwner = nearest
			end
		end

		if newOwner ~= current then
			setOwner(prop, newOwner)
		end
	end
end

local function resetProp(prop: Prop)
	setOwner(prop, nil)
	prop.part.AssemblyLinearVelocity = Vector3.zero
	prop.part.AssemblyAngularVelocity = Vector3.zero
	prop.part:PivotTo(prop.home)
	idle[prop.part] = 0
	lastPos[prop.part] = prop.home.Position
end

-- Return a prop home if it fell out of the world, or it's been knocked out of place / over and
-- left at rest long enough. Position-delta based so it works whoever owns the prop.
local function checkReturn(prop: Prop)
	local part = prop.part
	if not part.Parent then
		return
	end
	local kind = prop.kind
	local pos = part.Position
	local home = prop.home.Position
	if pos.Y < home.Y - kind.fallBelow then
		resetProp(prop)
		return
	end

	local last = lastPos[part]
	local moved = if last then (pos - last).Magnitude else 0
	lastPos[part] = pos

	local displaced = (Vector3.new(pos.X, home.Y, pos.Z) - home).Magnitude > kind.homeThreshold
	local tipped = kind.checkTilt and part.CFrame.UpVector.Y < 0.85
	local outOfPlace = displaced or tipped

	if moved > REST_MOVE or not outOfPlace then
		idle[part] = 0 -- still moving, or sitting where it belongs
		return
	end
	local t = (idle[part] or 0) + CHECK_INTERVAL
	idle[part] = t
	if t >= kind.returnIdle then
		resetProp(prop)
	end
end

function BounceBallService:Init()
	for _, inst in workspace:GetDescendants() do
		if inst:IsA("BasePart") then
			local kind = kindFor(inst.Name)
			if kind then
				table.insert(props, { part = inst, home = inst.CFrame, kind = kind })
			end
		end
	end
end

function BounceBallService:Start()
	if #props == 0 then
		warn("[BounceBallService] no knock-props found in Workspace")
		return
	end
	for _, prop in props do
		makeKnockable(prop)
	end

	local sinceOwner, sinceCheck = 0, 0
	RunService.Heartbeat:Connect(function(dt)
		sinceOwner += dt
		if sinceOwner >= OWNERSHIP_INTERVAL then
			sinceOwner = 0
			updateOwnership()
		end
		sinceCheck += dt
		if sinceCheck >= CHECK_INTERVAL then
			sinceCheck = 0
			for _, prop in props do
				checkReturn(prop)
			end
		end
	end)
end

return BounceBallService
