--!strict
--@title: TrainingDummyRider
--[[@description:
	Kills the baked root motion on every training-dummy rider, so the Idle clip poses the body without
	sliding it around the seat.

	This is here rather than in the service that builds those riders (Services/Training/DummyRider)
	because it CANNOT be done from the server: a client evaluates animations itself, and a joint
	Transform written server-side never reaches it. The write also has to land AFTER the Animator's own
	— hence RenderStepped, the same ordering DriverAnimator explains at length for the player's rider.

	Client-only. No dummies in this place (a match server) = nothing tagged = nothing to do. ]]

local CollectionService = game:GetService("CollectionService")
local RunService = game:GetService("RunService")

local TrainingDummyRider = {}

local TAG = "TrainingDummyRider"

-- The Root joint (HumanoidRootPart -> LowerTorso). Motor6D on a legacy rig, AnimationConstraint on a
-- constraint-driven avatar; both expose `.Transform`, and a Motor6D-only lookup silently finds nothing
-- on a modern one. Cached per rig — this runs every frame.
local roots: { [Model]: any } = {}

local function rootJoint(rig: Model): any
	local hrp = rig:FindFirstChild("HumanoidRootPart")
	if not hrp then
		return nil
	end
	for _, d in rig:GetDescendants() do
		if d:IsA("Motor6D") and d.Part0 == hrp then
			return d
		elseif d:IsA("AnimationConstraint") then
			local a0, a1 = d.Attachment0, d.Attachment1
			if (a0 and a0.Parent == hrp) or (a1 and a1.Parent == hrp) then
				return d
			end
		end
	end
	return nil
end

function TrainingDummyRider:Init() end

function TrainingDummyRider:Start()
	CollectionService:GetInstanceRemovedSignal(TAG):Connect(function(rig)
		roots[rig :: Model] = nil
	end)

	RunService.RenderStepped:Connect(function()
		for _, inst in CollectionService:GetTagged(TAG) do
			local rig = inst :: Model
			local joint = roots[rig]
			-- Re-resolved when the rig replaces its skeleton (a re-seat), not every frame.
			if not (joint and joint.Parent) then
				joint = rootJoint(rig)
				roots[rig] = joint
			end
			if joint then
				joint.Transform = CFrame.identity
			end
		end
	end)
end

return TrainingDummyRider
