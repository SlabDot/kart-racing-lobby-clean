-- Client-side drill physics. Runs on the chassis's network owner (the player
-- driving it) so input → motor response is immediate, with no server round
-- trip. The server side (DrillControls.luau) keeps only anti-theft + engine
-- sound, which need to be authoritative / replicated.
--
-- Reads seat.ThrottleFloat / seat.SteerFloat — DrillInput.luau writes those
-- from keyboard / on-screen buttons, and PlayerModule writes them on console
-- (gamepad) and mobile (touch joystick) through Roblox's built-in driver.
--
-- The local property writes (motor AngularVelocity, BodyAngularVelocity,
-- Attachment.CFrame) don't replicate, but the resulting physics (chassis +
-- wheel CFrames) replicate from owner → server → other clients — same
-- mechanism every Roblox vehicle uses.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local DrillPhysics = {}

local TURN_SPEED = 5
local DRILL_RPM = 15
local YAW_TURN_SPEED = 1.5
local MAX_WHEEL_ANGLE = 30
local DEFAULT_MAX_SPEED = 25

local localPlayer = Players.LocalPlayer

-- Cached per-drill setup. Rebuilt each time we sit in a new drill.
local currentDrill, currentRig

local function isDrillSeat(seat)
	if not seat or not seat:IsA("VehicleSeat") then return false end
	local model = seat:FindFirstAncestorWhichIsA("Model")
	return model ~= nil and string.find(model.Name, "DrillVehicle") ~= nil
end

local function isOwner(drill)
	return drill:GetAttribute("Owner") == localPlayer.UserId
end

local function buildRig(drill, seat)
	local chassis = drill:FindFirstChild("Vehicle Body")
	local drillBit = drill:FindFirstChild("Drill Bit")
	if not (chassis and drillBit) then return nil end

	local drillHinge = drillBit:FindFirstChildWhichIsA("HingeConstraint")
	local esc = chassis:FindFirstChild("BodyAngularVelocity")
	if not (drillHinge and esc) then return nil end

	local leftMotors, rightMotors = {}, {}
	local dustEmitters = {}
	local frontSteer = {}

	for _, part in ipairs(drill:GetDescendants()) do
		if part.Name == "PhysicsWheel" and part:IsA("BasePart") then
			local hinge = part:FindFirstChildWhichIsA("HingeConstraint")
			local weld = part:FindFirstChildWhichIsA("WeldConstraint")
			if hinge then
				local rel = seat.CFrame:PointToObjectSpace(part.Position)
				if rel.X < 0 then
					table.insert(leftMotors, hinge)
				else
					table.insert(rightMotors, hinge)
				end
				if weld and weld.Part1 and string.find(weld.Part1.Name, "Front") then
					table.insert(frontSteer, {
						attachment = hinge.Attachment0,
						baseCFrame = hinge.Attachment0.CFrame,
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

	if #leftMotors == 0 and #rightMotors == 0 then return nil end

	return {
		seat = seat, chassis = chassis,
		drillHinge = drillHinge, esc = esc,
		leftMotors = leftMotors, rightMotors = rightMotors,
		frontSteer = frontSteer, dustEmitters = dustEmitters,
	}
end

function DrillPhysics.Init() end

function DrillPhysics.Start()
	RunService.Heartbeat:Connect(function()
		local char = localPlayer.Character
		local humanoid = char and char:FindFirstChildOfClass("Humanoid")
		local seat = humanoid and humanoid.SeatPart

		if not isDrillSeat(seat) then
			currentDrill, currentRig = nil, nil
			return
		end

		local drill = seat:FindFirstAncestorWhichIsA("Model")
		if not isOwner(drill) then
			-- Someone else's drill — don't try to drive it.
			currentDrill, currentRig = nil, nil
			return
		end

		if drill ~= currentDrill then
			currentDrill = drill
			currentRig = buildRig(drill, seat)
		end
		local rig = currentRig
		if not rig then return end

		local throttle = rig.seat.ThrottleFloat
		local steer = rig.seat.SteerFloat
		local currentSpeed = rig.chassis.AssemblyLinearVelocity.Magnitude

		local maxSpeed = DEFAULT_MAX_SPEED
		local upgrades = localPlayer:FindFirstChild("Upgrades")
		if upgrades then
			local stat = upgrades:FindFirstChild("DrillSpeed")
			if stat then maxSpeed = stat.Value end
		end

		for _, dust in ipairs(rig.dustEmitters) do dust.Enabled = currentSpeed > 2 end

		local angle = math.rad(-steer * MAX_WHEEL_ANGLE)
		for _, sd in ipairs(rig.frontSteer) do
			sd.attachment.CFrame = sd.baseCFrame * CFrame.Angles(0, angle, 0)
		end
		rig.esc.AngularVelocity = Vector3.new(0, -steer * YAW_TURN_SPEED, 0)

		local baseSpeed = -throttle * maxSpeed
		local turnOffset = steer * TURN_SPEED
		local leftTarget = baseSpeed - turnOffset
		local rightTarget = baseSpeed + turnOffset
		local accel = (throttle == 0 and steer == 0) and 200 or 80

		for _, m in ipairs(rig.leftMotors) do
			m.AngularVelocity = leftTarget
			m.MotorMaxAcceleration = accel
		end
		for _, m in ipairs(rig.rightMotors) do
			m.AngularVelocity = rightTarget
			m.MotorMaxAcceleration = accel
		end

		rig.drillHinge.AngularVelocity = math.abs(throttle) > 0.05 and DRILL_RPM or 0
	end)
end

return DrillPhysics
