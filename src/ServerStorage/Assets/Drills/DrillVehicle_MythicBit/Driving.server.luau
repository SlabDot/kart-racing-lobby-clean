local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local vehicle = script.Parent

local tag = "[Drill " .. vehicle.Name .. "]"
print(tag, "Booting up Pre-Rigged Controls...")

local function waitChild(parent, name, timeout)
	local child = parent:WaitForChild(name, timeout or 5)
	if not child then
		warn(tag, "missing child '" .. name .. "' on " .. parent:GetFullName() .. " — drill controls disabled")
	end
	return child
end

local seat = waitChild(vehicle, "DriveSeat")
if not seat then return end
seat.HeadsUpDisplay = false

local chassis = waitChild(vehicle, "Vehicle Body")
if not chassis then return end

local drillBit = waitChild(vehicle, "Drill Bit")
if not drillBit then return end

local engineSound = chassis:FindFirstChild("Running")

local drillHinge = waitChild(drillBit, "HingeConstraint")
if not drillHinge then return end

local esc = waitChild(chassis, "BodyAngularVelocity")
if not esc then return end

local leftMotors = {}
local rightMotors = {}
local dustEmitters = {}
local frontSteeringAttachments = {}

-- Look for PhysicsWheel parts anywhere in the drill (descendants), not just direct
-- children. Some authored models nest them under a sub-model.
for _, part in ipairs(vehicle:GetDescendants()) do
	if part.Name == "PhysicsWheel" and part:IsA("BasePart") then
		local driveHinge = part:FindFirstChildWhichIsA("HingeConstraint")
		local weldWheel = part:FindFirstChildWhichIsA("WeldConstraint")
		if driveHinge then
			local relativePos = seat.CFrame:PointToObjectSpace(part.Position)
			if relativePos.X < 0 then
				table.insert(leftMotors, driveHinge)
			else
				table.insert(rightMotors, driveHinge)
			end
			if weldWheel and weldWheel.Part1 and string.find(weldWheel.Part1.Name, "Front") then
				table.insert(frontSteeringAttachments, {
					attachment = driveHinge.Attachment0,
					baseCFrame = driveHinge.Attachment0.CFrame,
				})
			end
		end
	end
	if part:IsA("BasePart") and string.find(part.Name, "Wheel") and part.Name ~= "PhysicsWheel" then
		local dust = part:FindFirstChildOfClass("ParticleEmitter")
		if dust then
			table.insert(dustEmitters, dust)
			dust.Enabled = false
		end
	end
end

print(tag, string.format("Found motors L=%d R=%d, steering=%d, dust=%d",
	#leftMotors, #rightMotors, #frontSteeringAttachments, #dustEmitters))
if #leftMotors == 0 and #rightMotors == 0 then
	warn(tag, "no PhysicsWheel parts with HingeConstraints — drill will not drive forward")
end

local TURN_SPEED = 5
local DRILL_RPM = 15
local YAW_TURN_SPEED = 1.5
local MAX_WHEEL_ANGLE = 30

RunService.Heartbeat:Connect(function()
	local throttle = seat.ThrottleFloat
	local steer = seat.SteerFloat
	local currentSpeed = chassis.AssemblyLinearVelocity.Magnitude

	local MAX_SPEED = 25
	local ownerId = vehicle:GetAttribute("Owner")
	if ownerId then
		local player = Players:GetPlayerByUserId(ownerId)
		if player and player:FindFirstChild("Upgrades") then
			local stat = player.Upgrades:FindFirstChild("DrillSpeed")
			if stat then MAX_SPEED = stat.Value end
		end
	end

	if engineSound then
		local speedRatio = math.clamp(currentSpeed / MAX_SPEED, 0, 1)
		engineSound.PlaybackSpeed = 0.8 + (speedRatio * 0.7)
	end

	local isMoving = currentSpeed > 2
	for _, dust in ipairs(dustEmitters) do dust.Enabled = isMoving end

	if throttle == 0 and currentSpeed < 1 then steer = 0 end

	local targetSteerAngle = math.rad(-steer * MAX_WHEEL_ANGLE)
	for _, steerData in ipairs(frontSteeringAttachments) do
		steerData.attachment.CFrame = steerData.baseCFrame * CFrame.Angles(0, targetSteerAngle, 0)
	end
	esc.AngularVelocity = Vector3.new(0, -steer * YAW_TURN_SPEED, 0)

	local baseSpeed = -throttle * MAX_SPEED
	local turnOffset = steer * TURN_SPEED
	local leftTarget = baseSpeed - turnOffset
	local rightTarget = baseSpeed + turnOffset
	local maxAccel = (throttle == 0 and steer == 0) and 200 or 80

	for _, motor in ipairs(leftMotors) do
		motor.AngularVelocity = leftTarget
		motor.MotorMaxAcceleration = maxAccel
	end
	for _, motor in ipairs(rightMotors) do
		motor.AngularVelocity = rightTarget
		motor.MotorMaxAcceleration = maxAccel
	end

	if math.abs(throttle) > 0.05 then
		drillHinge.AngularVelocity = DRILL_RPM
	else
		drillHinge.AngularVelocity = 0
	end
end)

seat:GetPropertyChangedSignal("Occupant"):Connect(function()
	if not engineSound then return end
	if seat.Occupant then engineSound:Play() else engineSound:Stop() end
end)
