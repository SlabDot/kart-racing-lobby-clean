--!strict
--@title: WindmillController
--[[@description:
	Spins the windmill fans on maps that ship them (Desert: Animations/WindMills/WindMill/Fans).
	Client-side and purely visual -- the blades are anchored decoration, so nothing about them needs
	to agree across clients and the server is left out of it entirely.

	A map opts in by structure alone: any `Fans` part under a `WindMills` folder turns. Each mill gets
	its own speed and starting phase so a row of them doesn't read as one rigid machine.
]]

local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local PerfMode = Import("PerfMode")

local WindmillController = {}

local FOLDER_NAME = "WindMills"
local FAN_NAME = "Fans"

local SPEED = 0.7 -- radians/sec, roughly a turn every 9 seconds
local SPEED_SPREAD = 0.25 -- fraction of SPEED the per-mill variation covers

type Fan = { base: CFrame, speed: number, angle: number }

local fans: { [BasePart]: Fan } = {}
local rng = Random.new()

local function adopt(inst: Instance)
	if inst.Name ~= FAN_NAME or not inst:IsA("BasePart") or fans[inst] then
		return
	end
	if not inst:FindFirstAncestor(FOLDER_NAME) then
		return
	end
	-- The blades are the same mesh on every mill, so the spin axis is the part's own X (its thin one)
	-- and a single sign turns them all the way the pitch is cut for.
	fans[inst] = {
		base = inst.CFrame,
		speed = SPEED * (1 + rng:NextNumber(-SPEED_SPREAD, SPEED_SPREAD)),
		angle = rng:NextNumber(0, math.pi * 2),
	}
end

local function step(dt: number)
	if PerfMode.on() then
		return
	end
	for part, fan in fans do
		if part.Parent then
			fan.angle = (fan.angle + fan.speed * dt) % (math.pi * 2)
			part.CFrame = fan.base * CFrame.Angles(fan.angle, 0, 0)
		else
			fans[part] = nil
		end
	end
end

function WindmillController:Init() end

function WindmillController:Start()
	-- One sweep for what is already loaded, then per-instance: a map arrives (clone) or streams in long
	-- after boot, and a full workspace walk on a timer is not worth paying for a handful of blades.
	for _, inst in Workspace:GetDescendants() do
		adopt(inst)
	end
	Workspace.DescendantAdded:Connect(adopt)
	RunService.RenderStepped:Connect(step)
end

return WindmillController
