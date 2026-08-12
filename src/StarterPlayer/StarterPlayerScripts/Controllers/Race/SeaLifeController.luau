--!strict
--@title: SeaLifeController
--[[@description:
	Gives the Underwater map's creatures an idle: the fish (Animated/FISH parts) hold station in the
	current, and the jellyfish (Animated/JELLY models) pulse up and sink back the way they swim.
	Client-side and purely visual -- both sets are anchored and non-collidable, so nothing here needs
	to agree across clients or with the server.

	Opt-in by structure, same as the other map animators: parts under a `FISH` folder, models under a
	`JELLY` one.

	Neither swims anywhere. They are placed by hand over a track, and a creature that travels ends up
	inside a rock or across the racing line; the motion is deliberately local to where the artist put
	it, and every offset is symmetric about the authored pose so nothing depends on which way a mesh
	was modelled to face.
]]

local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local PerfMode = Import("PerfMode")

local SeaLifeController = {}

local FISH_FOLDER = "FISH"
local JELLY_FOLDER = "JELLY"

-- FISH. Every one of these meshes is longest along its own Z, so that axis is the body line: the
-- glide runs along it and the yaw turns about the fish's own vertical. Amplitudes are fractions of
-- the fish's length, so a 50-stud one and a 250-stud one move by the same amount RELATIVE to itself.
local FISH_GLIDE = 0.09 -- of body length, forward and back
local FISH_BOB = 0.05 -- of body length, vertically
local FISH_YAW = math.rad(7)
local FISH_ROLL = math.rad(5)
local FISH_PERIOD_MIN, FISH_PERIOD_MAX = 3.4, 5.6

-- JELLY. A pulse is a quick push up and a long slow sink, not a sine -- that rhythm is most of what
-- reads as "jellyfish" -- plus a slow drift-turn so ten of them don't hang in the water identically.
local JELLY_RISE = 0.35 -- share of the cycle spent pushing up
local JELLY_SINK_EASE = 1.4 -- >1 sinks fast at first, then hangs
local JELLY_LIFT = 0.22 -- of the model's height
local JELLY_DRIFT = 0.06 -- of its height, sideways
local JELLY_TILT = math.rad(4)
local JELLY_SPIN = math.rad(6) -- per second, direction varies per jelly
local JELLY_PERIOD_MIN, JELLY_PERIOD_MAX = 4.5, 7

type Fish = { base: CFrame, length: number, w: number, phase: number }
type Jelly = { model: Model, base: CFrame, center: Vector3, height: number, w: number, phase: number, spin: number }

local fish: { [BasePart]: Fish } = {}
local jellies: { [Model]: Jelly } = {}
local rng = Random.new()
local clock = 0

local function adoptFish(part: BasePart)
	local period = rng:NextNumber(FISH_PERIOD_MIN, FISH_PERIOD_MAX)
	fish[part] = {
		base = part.CFrame,
		length = part.Size.Z,
		w = math.pi * 2 / period,
		phase = rng:NextNumber(0, math.pi * 2),
	}
end

local function adoptJelly(model: Model)
	local base = model:GetPivot()
	local cf, size = model:GetBoundingBox()
	local period = rng:NextNumber(JELLY_PERIOD_MIN, JELLY_PERIOD_MAX)
	jellies[model] = {
		model = model,
		base = base,
		-- The model pivot sits down at the tentacles, so a tilt taken there would swing the bell like a
		-- pendulum; the body centre keeps it to a lean.
		center = cf.Position,
		height = size.Y,
		w = math.pi * 2 / period,
		phase = rng:NextNumber(0, 1),
		spin = if rng:NextNumber() < 0.5 then -JELLY_SPIN else JELLY_SPIN,
	}
end

local function adopt(inst: Instance)
	if inst:IsA("BasePart") and not fish[inst] and inst:FindFirstAncestor(FISH_FOLDER) then
		adoptFish(inst)
	elseif inst:IsA("Model") and not jellies[inst] and inst.Parent and inst.Parent.Name == JELLY_FOLDER then
		adoptJelly(inst)
	end
end

local function stepFish()
	for part, f in fish do
		if not part.Parent then
			fish[part] = nil
			continue
		end
		local t = clock * f.w + f.phase
		local yaw = FISH_YAW * math.sin(t)
		-- Banking follows the rate of turn, not the angle, so the fish leans INTO each turn and comes
		-- level as it straightens -- the same coupling that sells a plane turning.
		local roll = FISH_ROLL * math.cos(t)
		local glide = f.length * FISH_GLIDE * math.sin(t * 0.5)
		local bob = f.length * FISH_BOB * math.sin(t * 0.7 + f.phase)
		part.CFrame = CFrame.new(0, bob, 0)
			* f.base
			* CFrame.new(0, 0, glide)
			* CFrame.Angles(0, yaw, roll)
	end
end

local function stepJelly()
	for model, j in jellies do
		if not model.Parent then
			jellies[model] = nil
			continue
		end
		local p = (clock / (math.pi * 2 / j.w) + j.phase) % 1
		local pulse
		if p < JELLY_RISE then
			pulse = math.sin(p / JELLY_RISE * (math.pi / 2))
		else
			pulse = (1 - (p - JELLY_RISE) / (1 - JELLY_RISE)) ^ JELLY_SINK_EASE
		end
		local lift = j.height * JELLY_LIFT * pulse
		local drift = j.height * JELLY_DRIFT * math.sin(clock * j.w * 0.3 + j.phase)
		local tilt = JELLY_TILT * math.sin(clock * j.w * 0.45 + j.phase)
		local turn = CFrame.new(j.center + Vector3.new(drift, lift, 0))
			* CFrame.Angles(0, clock * j.spin, 0)
			* CFrame.Angles(tilt, 0, tilt * 0.6)
			* CFrame.new(-j.center)
		model:PivotTo(turn * j.base)
	end
end

local function step(dt: number)
	if PerfMode.on() then
		return
	end
	clock += dt
	stepFish()
	stepJelly()
end

function SeaLifeController:Init() end

function SeaLifeController:Start()
	for _, inst in Workspace:GetDescendants() do
		adopt(inst)
	end
	Workspace.DescendantAdded:Connect(adopt)
	RunService.RenderStepped:Connect(step)
end

return SeaLifeController
