--!strict
--@title: NatureSwayController
--[[@description:
	Sways the plants on maps that ship them (Underwater: Animated/Nature), so the scenery drifts in
	the current instead of standing dead still. Client-side and purely visual -- the props are
	anchored, non-collidable and non-queryable, so nothing about the motion needs to agree across
	clients or with the server.

	A map opts in by structure alone: every part under a `Nature` folder sways. Each plant tips about
	its own BASE rather than its centre, or it reads as sliding rather than bending.
]]

local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local PerfMode = Import("PerfMode")

local NatureSwayController = {}

local FOLDER_NAME = "Nature"

-- The current everything leans into, and how far a plant tips at rest. Small on purpose: these props
-- are 100-250 studs tall, so a couple of degrees is already a wide arc at the tip.
local CURRENT = Vector3.new(1, 0, 0.35).Unit
local SWAY = math.rad(2.6)
local LATERAL = 0.4 -- share of SWAY the across-current wobble gets, so it isn't a flat pendulum

-- Two periods per plant instead of one, so the loop doesn't read as a metronome.
local PERIOD_MIN, PERIOD_MAX = 5, 8.5
local PERIOD_RATIO = 0.37 -- the second harmonic, as a fraction of the first period

-- The current gusts rather than holding steady: a slow noise walk that occasionally doubles the
-- lean and occasionally nearly stills it.
local GUST_RATE = 0.08
local GUST = 0.7

type Plant = { base: CFrame, pivot: Vector3, w1: number, w2: number, phase: number, seed: number }

local plants: { [BasePart]: Plant } = {}
local rng = Random.new()
local clock = 0

local function adopt(inst: Instance)
	if not inst:IsA("BasePart") or plants[inst] then
		return
	end
	local folder = inst:FindFirstAncestor(FOLDER_NAME)
	if not folder then
		return
	end
	local base = inst.CFrame
	local period = rng:NextNumber(PERIOD_MIN, PERIOD_MAX)
	plants[inst] = {
		base = base,
		-- Bottom of the mesh in its OWN frame: these are planted on slopes, so their local down is
		-- not world down and a world-space offset would hinge them mid-stem.
		pivot = (base * CFrame.new(0, -inst.Size.Y * 0.5, 0)).Position,
		w1 = math.pi * 2 / period,
		w2 = math.pi * 2 / (period * PERIOD_RATIO),
		phase = rng:NextNumber(0, math.pi * 2),
		seed = rng:NextNumber(0, 100),
	}
end

local function step(dt: number)
	if not next(plants) or PerfMode.on() then
		return
	end
	clock += dt
	local axis = Vector3.new(-CURRENT.Z, 0, CURRENT.X) -- tipping about this leans along the current
	for part, plant in plants do
		if not part.Parent then
			plants[part] = nil
			continue
		end
		local t = clock + plant.phase
		-- math.noise is deterministic per seed, so a plant keeps its own gust rhythm rather than every
		-- plant surging at once.
		local gust = 1 + GUST * math.noise(clock * GUST_RATE, plant.seed)
		local lean = SWAY * gust * (math.sin(t * plant.w1) * 0.75 + math.sin(t * plant.w2) * 0.25)
		local side = SWAY * LATERAL * gust * math.sin(t * plant.w2 * 0.6 + plant.seed)
		local turn = CFrame.fromAxisAngle(axis, lean) * CFrame.fromAxisAngle(CURRENT, side)
		part.CFrame = CFrame.new(plant.pivot) * turn * CFrame.new(-plant.pivot) * plant.base
	end
end

function NatureSwayController:Init() end

function NatureSwayController:Start()
	for _, inst in Workspace:GetDescendants() do
		adopt(inst)
	end
	Workspace.DescendantAdded:Connect(adopt)
	RunService.RenderStepped:Connect(step)
end

return NatureSwayController
