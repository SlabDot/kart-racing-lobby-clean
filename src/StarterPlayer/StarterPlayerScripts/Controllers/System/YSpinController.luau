--@title: YSpinController
--[[@description:
	Spins every instance tagged `YSpin` around the vertical (world Y) axis, turntable-style,
	client-side. Works on a Model (pivots in place) or a lone BasePart. Per-instance speed via
	a `SpinSpeed` number attribute (degrees/sec, default 45; negative reverses). Reacts to tagged
	instances streaming in/out via CollectionService. Purely local + visual.
]]

local CollectionService = game:GetService("CollectionService")
local RunService = game:GetService("RunService")

local TAG = "YSpin"
local DEFAULT_SPEED = 12

local YSpinController = {}

type Spin = { pos: Vector3, rotation: CFrame, angle: number }
local spinning: { [Instance]: Spin } = {}

local function pivotOf(inst: Instance): CFrame?
	if inst:IsA("Model") then
		return inst:GetPivot()
	elseif inst:IsA("BasePart") then
		return inst.CFrame
	end
	return nil
end

local function add(inst: Instance)
	if spinning[inst] or not inst:IsDescendantOf(workspace) then
		return
	end
	local pivot = pivotOf(inst)
	if not pivot then
		return
	end
	spinning[inst] = { pos = pivot.Position, rotation = pivot - pivot.Position, angle = 0 }
end

local function remove(inst: Instance)
	spinning[inst] = nil
end

local function step(dt: number)
	for inst, s in spinning do
		-- A streamed-out or server-destroyed instance keeps its tag on this client, so the tag-removed
		-- signal is not what drops it -- losing the world is.
		if not inst:IsDescendantOf(workspace) then
			spinning[inst] = nil
			continue
		end
		local speed = math.rad(inst:GetAttribute("SpinSpeed") or DEFAULT_SPEED)
		s.angle = (s.angle + speed * dt) % (math.pi * 2)
		local cf = CFrame.new(s.pos) * CFrame.Angles(0, s.angle, 0) * s.rotation
		if inst:IsA("Model") then
			(inst :: Model):PivotTo(cf)
		else
			(inst :: BasePart).CFrame = cf
		end
	end
end

function YSpinController:Start()
	for _, inst in CollectionService:GetTagged(TAG) do
		add(inst)
	end
	CollectionService:GetInstanceAddedSignal(TAG):Connect(add)
	CollectionService:GetInstanceRemovedSignal(TAG):Connect(remove)
	RunService.RenderStepped:Connect(step)
end

return YSpinController
