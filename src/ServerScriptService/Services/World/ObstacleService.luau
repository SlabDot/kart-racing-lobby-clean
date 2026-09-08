--!strict
--@title: ObstacleService
--[[@description:
	Makes authored map hazards behave: a Ramp part gets the boost + launch numbers the sim reads off
	whatever it is standing on, a Boulder gets the ones the wall response reads off what it hit.
	Runs on every tagged instance that enters the world, so each arena clone is prepared as it loads.

	Only the hard variant of a map ships an Obstacles folder (MapInstance.applyVariant), so there is
	no per-kart gate here -- if it is in the world, it is live.
]]

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local ObstacleConfig = require(ReplicatedStorage.Config.ObstacleConfig)
local SurfaceMaterials = require(ReplicatedStorage.Scripts.Kart.Sim.Surface.SurfaceMaterials)
local WallClassify = require(ReplicatedStorage.Scripts.Kart.Sim.Wall.WallClassify)

local ObstacleService = {}

local prepped: { [Instance]: true } = {}
local audited: { [Instance]: true } = {}

local function setDefault(part: BasePart, attr: string, value: any)
	if part:GetAttribute(attr) == nil then
		part:SetAttribute(attr, value)
	end
end

local function partsOf(inst: Instance): { BasePart }
	if inst:IsA("BasePart") then
		return { inst }
	end
	local out = {}
	for _, d in inst:GetDescendants() do
		if d:IsA("BasePart") then
			table.insert(out, d)
		end
	end
	return out
end

-- A ramp only launches if a kart can DRIVE ONTO it. Past the sim's step-climb band its leading edge
-- is a wall: the kart crashes into a ramp that renders perfectly and never fires. Nothing else in the
-- game would ever notice, so say it once, with the number and the path needed to fix it.
local function auditEntry(ramp: Instance, part: BasePart)
	if audited[ramp] then
		return
	end
	audited[ramp] = true
	-- Walk DOWNHILL, not along the longest axis: a ramp built as a tilted slab is commonly longest
	-- across its slope, and sampling that way runs at constant height and never finds the low edge.
	-- The deck normal's horizontal part points downhill.
	local up = part.CFrame.UpVector
	local downhill = Vector3.new(up.X, 0, up.Z)
	if downhill.Magnitude < 1e-3 then
		return -- flat: no entry edge to be a step
	end
	downhill = downhill.Unit
	local reach = math.max(part.Size.X, part.Size.Z)
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	local below = RaycastParams.new()
	below.FilterType = Enum.RaycastFilterType.Exclude
	below.FilterDescendantsInstances = { ramp }

	local lowY, lowGroundY: number? = nil, nil
	for t = 0.30, 0.49, 0.03 do
		local from = part.Position + downhill * (reach * t) + Vector3.yAxis * (part.Size.Y * 1.5)
		local drop = Vector3.yAxis * -(part.Size.Y * 5)
		local onRamp = workspace:Raycast(from, drop, params)
		if onRamp and onRamp.Instance:IsDescendantOf(ramp) and (lowY == nil or onRamp.Position.Y < lowY) then
			lowY = onRamp.Position.Y
			local ground = workspace:Raycast(from, drop, below)
			lowGroundY = if ground then ground.Position.Y else nil
		end
	end
	if lowY == nil or lowGroundY == nil then
		return
	end
	local step = lowY - lowGroundY
	local band = WallClassify.STEP_CLIMB_HEIGHT
	if step <= band then
		return
	end
	warn(string.format(
		"[ObstacleService] %s sits %.1f studs above the ground at its low edge -- over the %.1f-stud"
			.. " climb band, so its entry is a WALL and a kart crashes into it instead of driving up."
			.. " Drop it onto the surface.",
		ramp:GetFullName(), step, band))
end

-- tan(slope) of the deck, from the median of a grid of rays dropped onto it. Median, not mean: the
-- end caps and the rounded lip are part of the same mesh and would drag an average flat.
local function deckSlopeTan(part: BasePart): number?
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	local angles = {}
	for x = -0.4, 0.4, 0.2 do
		for z = -0.4, 0.4, 0.2 do
			local from = part.Position
				+ part.CFrame:VectorToWorldSpace(Vector3.new(part.Size.X * x, 0, part.Size.Z * z))
				+ Vector3.yAxis * (part.Size.Y * 1.5)
			local hit = workspace:Raycast(from, Vector3.yAxis * -(part.Size.Y * 4), params)
			if hit and hit.Instance == part then
				table.insert(angles, math.acos(math.clamp(hit.Normal.Y, -1, 1)))
			end
		end
	end
	if #angles == 0 then
		return nil
	end
	table.sort(angles)
	return math.tan(angles[math.ceil(#angles / 2)])
end

local function prepRamp(ramp: Instance)
	for _, part in partsOf(ramp) do
		setDefault(part, ObstacleConfig.BOOST_POWER_ATTR, ObstacleConfig.RampBoostPower)
		setDefault(part, ObstacleConfig.BOOST_DURATION_ATTR, ObstacleConfig.RampBoostDuration)
		setDefault(part, ObstacleConfig.LAUNCH_ATTR, ObstacleConfig.RampLaunchScale)
		setDefault(part, ObstacleConfig.HANG_ATTR, ObstacleConfig.RampHangScale)
		-- Its sides and end cap stand at ~90deg, so taking the ramp at an angle or half-on hits a wall
		-- and rebounds off the thing the kart is driving onto. Soften the RESPONSE, never the class:
		-- SurfaceKind="Drive" here reads better and is a trap -- the eviction probe only counts
		-- contacts that classify as walls, so a Drive ramp cannot push a kart back out of itself, and
		-- anyone who creeps inside stays there.
		setDefault(part, ObstacleConfig.NO_BOUNCE_ATTR, true)
		-- Without this a ramp built out of sand hands back 0.65 speed at the exact moment it is
		-- meant to hand out a boost.
		setDefault(part, "Material", "Road")
		if part:GetAttribute(ObstacleConfig.SLOPE_ATTR) == nil then
			local tan = deckSlopeTan(part)
			if tan then
				part:SetAttribute(ObstacleConfig.SLOPE_ATTR, tan)
			end
		end
		SurfaceMaterials.invalidate(part)
	end
end

local function prepBoulder(boulder: Instance)
	for _, part in partsOf(boulder) do
		-- A rock is a wall at every angle: left to the normal, its lower faces classify as drive and
		-- a kart rides UP the thing it is supposed to crash into. Safe here because a boulder part is
		-- single-purpose -- it has no drivable face to lose.
		setDefault(part, "SurfaceKind", "Wall")
		setDefault(part, ObstacleConfig.KEEP_SPEED_ATTR, ObstacleConfig.BoulderKeepSpeed)
		setDefault(part, ObstacleConfig.STUN_ATTR, ObstacleConfig.BoulderStunTicks)
		part.CanQuery = true
	end
end

local function prep(inst: Instance, kind: (Instance) -> ())
	if prepped[inst] or not inst:IsDescendantOf(workspace) then
		return -- a library template; its clones are prepped as they land in the world
	end
	prepped[inst] = true
	kind(inst)
end

function ObstacleService:Init() end

function ObstacleService:Start()
	if not RunService:IsServer() then
		return
	end
	local function watch(tag: string, kind: (Instance) -> ())
		for _, inst in CollectionService:GetTagged(tag) do
			prep(inst, kind)
		end
		CollectionService:GetInstanceAddedSignal(tag):Connect(function(inst)
			prep(inst, kind)
		end)
		CollectionService:GetInstanceRemovedSignal(tag):Connect(function(inst)
			prepped[inst] = nil
			audited[inst] = nil
		end)
	end
	watch(ObstacleConfig.RAMP_TAG, function(ramp)
		prepRamp(ramp)
		-- Deferred: an arena clone is parented whole, and a ray cast mid-parent can miss the road it
		-- is being measured against.
		task.defer(function()
			local part = if ramp:IsA("BasePart") then ramp else ramp:FindFirstChildWhichIsA("BasePart", true)
			if ramp.Parent and part then
				auditEntry(ramp, part)
			end
		end)
	end)
	watch(ObstacleConfig.BOULDER_TAG, prepBoulder)
end

return ObstacleService
