--!strict
--@title: SteeringMesh
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--[[@description:
	Resolves a kart Body's in-cockpit steering joint and whether it is a disc wheel or
	handlebars, so WheelAnimator and DriverGripIK never disagree about one model.

	Tag the steering mesh (or its Motor6D) "Handlebars" / "SteeringWheel" to force the
	answer; untagged models fall back to the mesh proportions.
]]

local CollectionService = game:GetService("CollectionService")

local SteeringMesh = {}

local HANDLEBAR_TAG = "Handlebars"
local STEER_WHEEL_TAG = "SteeringWheel"
-- Longest dimension vs the median. Real wheels in this game measure 1.12-1.44; the ATV's
-- bars measure 4.12, so the threshold sits in open space between the two populations.
local BAR_ASPECT = 2.0

export type Steering = {
	joint: Motor6D,
	grip: BasePart?,
	isBar: boolean,
	axis: Vector3,
}

function SteeringMesh.resolve(body: BasePart): Steering?
	local joint = body:FindFirstChild("Motor6D_SteeringWheel") :: Motor6D?
	if not joint then return nil end
	local grip = joint.Part1

	local function tagged(tag: string): boolean
		return CollectionService:HasTag(joint :: Instance, tag)
			or (grip ~= nil and CollectionService:HasTag(grip, tag))
	end

	local isBar = false
	if tagged(HANDLEBAR_TAG) then
		isBar = true
	elseif not tagged(STEER_WHEEL_TAG) and grip then
		local dims = { grip.Size.X, grip.Size.Y, grip.Size.Z }
		table.sort(dims)
		isBar = dims[3] > dims[2] * BAR_ASPECT
	end

	local axis: Vector3
	if isBar then
		-- SpinAxis is ignored for bars: the templates stamp "X" on every kart's joint
		-- uniformly, which is the disc normal for a wheel but the bar's own length here.
		axis = Vector3.yAxis
	else
		local a = joint:GetAttribute("SpinAxis")
		axis = if a == "Y" then Vector3.yAxis elseif a == "Z" then Vector3.zAxis else Vector3.xAxis
	end

	return { joint = joint, grip = grip, isBar = isBar, axis = axis }
end

-- Longest local axis of a part + its length along it: the bar's span, used to place grips.
function SteeringMesh.longAxis(part: BasePart): (Vector3, number)
	local s = part.Size
	if s.X >= s.Y and s.X >= s.Z then return Vector3.xAxis, s.X end
	if s.Y >= s.Z then return Vector3.yAxis, s.Y end
	return Vector3.zAxis, s.Z
end

return SteeringMesh
