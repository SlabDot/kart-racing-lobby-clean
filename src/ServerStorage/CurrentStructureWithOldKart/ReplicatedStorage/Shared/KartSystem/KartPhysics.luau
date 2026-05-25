--@title: kart_physics
--@author: wharkk
--@date: 04/20/26
--[[@description:
	Two drive paths gated by stats.UsePhysicsDrive.

	Physics-drive path (UsePhysicsDrive == true): wheels are collidable
	load-bearing parts (ChassisBuilder sets that up under the same flag).
	Each wheel motor's AngularVelocity targets currentSpeed / wheelRadius.
	Ground friction transmits the torque into body translation. Walls are
	just walls - native physics collisions, no raycast, no bounce timer,
	no rotation lock. Body yaw emerges from steered-wheel ground forces.
	X/Z angular drift damped each frame so collisions don't tip the kart.

	Legacy path (UsePhysicsDrive == false): writes LinearVelocity each
	frame, walls handled via raycast + magnetic-style repulsion (continuous
	force scaling non-linearly with proximity) plus a proximity-driven
	speed cap so head-on contact compresses top speed Mario-Kart-style.
	Used through 2026-04-28; kept here as a fallback while physics-drive
	is being validated.

	Both paths share:
		Throttle ramping (Acceleration / BrakeForce / ReverseAcceleration /
			StuckReverseAccel / CoastDecel)
		Sustain bonus (timeAtMax accumulator + currentBonusSpeed ramp)
		Server speed-cap watch (horizontal-only velocity)
		Steering ease via SteerResponse and Servo HingeConstraint TargetAngle
		Body attribute writes (Speed, SteerSmoothed, DriftActive, Grounded,
			BonusActive)
		Driver character excluded from any raycast filters
		GameLogic-tagged parts excluded from raycast filters

	USAGE:
		KartPhysics.AttachServer(rig: table, stats: table): { Stop: () -> () }
		KartPhysics.AttachClient(rig: table, stats: table): { Stop, SetDriveEnabled }
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local CollectionService = game:GetService("CollectionService")

local KartPhysics = {}

local MAX_CONSTRAINT_FORCE = 1e6

local SPEED_CAP_TOLERANCE = 1.5
local VIOLATION_COOLDOWN = 1
local OWNERSHIP_RESTORE_DELAY = 1.5
local DEFAULT_MAX_STEER_ANGLE = 30
local DEFAULT_STEER_RESPONSE = 6
local AIRBORNE_ANGULAR_DAMPING = 4
local UPRIGHT_RESPONSE = 6
local WALL_RAY_DISTANCE = 25
local WALL_NORMAL_THRESHOLD = 0.7
local WALL_COLLISION_SPEED_FLOOR = 0.3
local GAME_LOGIC_TAG = "GameLogic"
local SUSTAIN_BONUS_TOLERANCE = 0.75
local SUSTAIN_BONUS_RAMP_TIME = 0.5
local STUCK_REVERSE_THRESHOLD = 5
local DEFAULT_STUCK_REVERSE_ACCEL = 80
local DEFAULT_MOTOR_TORQUE = 1.5e5
local WALL_REPULSION_FALLOFF = 2

local function buildRaycastFilter(body)
	local filter = { body.Parent }
	for _, tagged in CollectionService:GetTagged(GAME_LOGIC_TAG) do
		table.insert(filter, tagged)
	end

	return filter
end

local function groundRaycast(body, rayLength)
	local params = RaycastParams.new()
	params.FilterDescendantsInstances = { body.Parent }
	params.FilterType = Enum.RaycastFilterType.Exclude

	return workspace:Raycast(body.Position, Vector3.new(0, -rayLength, 0), params)
end

local function wallRaycast(body, direction, distance, ignoreModel)
	local params = RaycastParams.new()
	local filter = buildRaycastFilter(body)
	if ignoreModel then
		table.insert(filter, ignoreModel)
	end
	params.FilterDescendantsInstances = filter
	params.FilterType = Enum.RaycastFilterType.Exclude

	return workspace:Raycast(body.Position, direction.Unit * distance, params)
end

local function moveToward(current, target, maxDelta)
	local diff = target - current
	if math.abs(diff) <= maxDelta then
		return target
	end

	return current + math.sign(diff) * maxDelta
end

local function setSteer(steerHinges, angle)
	for _, hinge in steerHinges do
		hinge.TargetAngle = angle
	end
end

local function spinWheelsCosmetic(wheelHinges, wheelRadii, speed)
	for corner, hinge in wheelHinges do
		hinge.AngularVelocity = speed / (wheelRadii[corner] or 1)
	end
end

local function driveWheelMotors(wheelHinges, wheelRadii, currentSpeed, motorTorque)
	for corner, hinge in wheelHinges do
		local radius = wheelRadii[corner] or 1
		hinge.MotorMaxTorque = motorTorque
		hinge.AngularVelocity = currentSpeed / radius
	end
end

local function freewheelMotors(wheelHinges)
	for _, hinge in wheelHinges do
		hinge.MotorMaxTorque = 0
		hinge.AngularVelocity = 0
	end
end

local function assertRig(rig, caller)
	assert(rig and rig.Body and rig.Seat, `[{script.Name}]: {caller} called with bad rig, missing {if rig.Body then "" else '"Body"'} {if not rig.Body and not rig.Seat then " and " else ""} {if rig.Seat then "" else '"Seat"'}`)
end

local function clampHorizontalVelocity(body, cap)
	local assemblyLinearVelocity = body.AssemblyLinearVelocity
	local horizontal = Vector3.new(assemblyLinearVelocity.X, 0, assemblyLinearVelocity.Z)
	if horizontal.Magnitude > 0.01 then
		local clamped = horizontal.Unit * cap
		body.AssemblyLinearVelocity = Vector3.new(clamped.X, assemblyLinearVelocity.Y, clamped.Z)
	end
end

local function rampThrottle(currentSpeed, throttle, maxForward, stats, dt)
	local targetSpeed, rate
	if throttle ~= 0 then
		targetSpeed = throttle > 0 and maxForward or -stats.ReverseMaxSpeed
		local opposing = (throttle > 0 and currentSpeed < 0) or (throttle < 0 and currentSpeed > 0)
		local accel
		if opposing then
			accel = stats.BrakeForce
		elseif throttle > 0 then
			accel = stats.Acceleration
		else
			if math.abs(currentSpeed) < STUCK_REVERSE_THRESHOLD then
				accel = stats.StuckReverseAccel or DEFAULT_STUCK_REVERSE_ACCEL
			else
				accel = stats.ReverseAcceleration or stats.BrakeForce
			end
		end
		rate = accel * math.abs(throttle) * dt
	else
		targetSpeed = 0
		rate = stats.CoastDecel * dt
	end

	return moveToward(currentSpeed, targetSpeed, rate)
end

function KartPhysics.AttachServer(rig, stats)
	assert(RunService:IsServer(), `[{script.Name}]: AttachServer must be called from the server`)
	assertRig(rig, "AttachServer")

	local body = rig.Body
	local seat = rig.Seat
	local linear = rig.LinearVelocity
	local angular = rig.AngularVelocity
	local wheelHinges = rig.WheelHinges or {}
	local wheelRadii = rig.WheelRadii or {}
	local steerHinges = rig.SteerHinges or {}
	local maxSteerAngle = stats.MaxSteerAngle or DEFAULT_MAX_STEER_ANGLE
	local steerResponse = stats.SteerResponse or DEFAULT_STEER_RESPONSE
	local physicsDrive = stats.UsePhysicsDrive == true
	local motorTorque = stats.MotorMaxTorque or DEFAULT_MOTOR_TORQUE

	if not physicsDrive then
		linear.VelocityConstraintMode = Enum.VelocityConstraintMode.Vector
		linear.RelativeTo = Enum.ActuatorRelativeTo.World
		linear.VectorVelocity = Vector3.zero
	end

	local currentSteer = 0
	local lastViolation = 0
	local restoreAt = nil
	local violationCount = 0

	local conn = RunService.Heartbeat:Connect(function(dt)
		if not body.Parent or not body:IsDescendantOf(workspace) then
			return
		end

		local occupant = seat.Occupant
		local now = os.clock()

		if occupant then
			angular.MaxTorque = 0

			currentSteer = moveToward(currentSteer, seat.Steer, steerResponse * dt)
			setSteer(steerHinges, -currentSteer * maxSteerAngle)

			local vel = body.AssemblyLinearVelocity
			local observed = math.sqrt(vel.X * vel.X + vel.Z * vel.Z)
			local cap = (stats.MaxSpeed + (stats.SustainBonusSpeed or 0)) * SPEED_CAP_TOLERANCE

			if observed > cap and (now - lastViolation) >= VIOLATION_COOLDOWN then
				lastViolation = now
				violationCount += 1

				body:SetNetworkOwner(nil)
				clampHorizontalVelocity(body, stats.MaxSpeed)
				restoreAt = now + OWNERSHIP_RESTORE_DELAY

				local driverName = occupant.Parent and occupant.Parent.Name or "unknown"
				warn(`[{script.Name}]: Speed cap violation detected for {driverName} in kart {rig._kartId} (speed: {observed} > {cap}), violation {violationCount}`)
			end

			if restoreAt and now >= restoreAt then
				restoreAt = nil
				local driver = occupant.Parent and Players:GetPlayerFromCharacter(occupant.Parent)
				if driver then
					body:SetNetworkOwner(driver)
				end
			end

			return
		end

		restoreAt = nil
		currentSteer = moveToward(currentSteer, 0, steerResponse * dt)
		setSteer(steerHinges, -currentSteer * maxSteerAngle)

		if physicsDrive then
			for _, hinge in wheelHinges do
				hinge.MotorMaxTorque = motorTorque
				hinge.AngularVelocity = 0
			end
		else
			local forward = seat.CFrame.LookVector
			local currentVel = body.AssemblyLinearVelocity
			local speed = forward:Dot(currentVel) * math.max(0, 1 - 2 * dt)
			if math.abs(speed) < 0.2 then
				speed = 0
			end

			linear.VectorVelocity = forward * speed + Vector3.new(0, currentVel.Y, 0)
			linear.MaxForce = MAX_CONSTRAINT_FORCE
			angular.AngularVelocity = Vector3.zero
			angular.MaxTorque = MAX_CONSTRAINT_FORCE

			spinWheelsCosmetic(wheelHinges, wheelRadii, speed)
		end
	end)

	return {
		Stop = function()
			if conn then
				conn:Disconnect()
				conn = nil
			end

			linear.MaxForce = 0
			angular.MaxTorque = 0

			if physicsDrive then
				freewheelMotors(wheelHinges)
			else
				for _, hinge in wheelHinges do
					hinge.AngularVelocity = 0
				end
			end

			setSteer(steerHinges, 0)
		end,
	}
end

function KartPhysics.AttachClient(rig, stats)
	assert(RunService:IsClient(), `[{script.Name}]: AttachClient must be called from the client`)
	assertRig(rig, "AttachClient")

	local body = rig.Body
	local seat = rig.Seat
	local linear = rig.LinearVelocity
	local angular = rig.AngularVelocity
	local wheelHinges = rig.WheelHinges or {}
	local wheelRadii = rig.WheelRadii or {}
	local steerHinges = rig.SteerHinges or {}
	local maxSteerAngle = stats.MaxSteerAngle or DEFAULT_MAX_STEER_ANGLE
	local steerResponse = stats.SteerResponse or DEFAULT_STEER_RESPONSE
	local physicsDrive = stats.UsePhysicsDrive == true
	local motorTorque = stats.MotorMaxTorque or DEFAULT_MOTOR_TORQUE
	local wallRepulsionRange = stats.WallRepulsionRange or math.max(WALL_RAY_DISTANCE, body.Size.Z / 2 + 1.5)
	local wallRepulsionStrength = stats.WallRepulsionStrength or stats.MaxSpeed * 1.5

	if physicsDrive then
		linear.MaxForce = 0
		angular.MaxTorque = 0
	else
		linear.VelocityConstraintMode = Enum.VelocityConstraintMode.Vector
		linear.RelativeTo = Enum.ActuatorRelativeTo.World
		angular.MaxTorque = 0
	end

	body:SetAttribute("MaxSteerAngle", maxSteerAngle)

	local currentSpeed = 0
	local currentSteer = 0
	local driveEnabled = false
	local timeAtMax = 0
	local bonusActive = false
	local currentBonusSpeed = 0
	local groundMissStreak = 0
	local lastGroundNormal = Vector3.new(0, 1, 0)

	local conn = RunService.Heartbeat:Connect(function(dt)
		if not body.Parent or not body:IsDescendantOf(workspace) then
			return
		end

		local throttle = seat.Throttle
		local rawSteer = seat.Steer

		if not driveEnabled then
			throttle = 0
			rawSteer = 0
		end

		currentSteer = moveToward(currentSteer, rawSteer, steerResponse * dt)

		local forward = seat.CFrame.LookVector
		local rightVec = seat.CFrame.RightVector
		local currentVel = body.AssemblyLinearVelocity
		local actualForwardSpeed = forward:Dot(currentVel)

		if not physicsDrive then
			angular.MaxTorque = 0
		end

		local groundHit = groundRaycast(body, stats.GroundRayLength)

		if groundHit then
			groundMissStreak = 0
			lastGroundNormal = groundHit.Normal
		else
			groundMissStreak += 1
		end

		if groundMissStreak >= 3 then
			body:SetAttribute("Grounded", false)
			body.AssemblyAngularVelocity = body.AssemblyAngularVelocity * math.max(0, 1 - AIRBORNE_ANGULAR_DAMPING * dt)
			if physicsDrive then
				freewheelMotors(wheelHinges)
			else
				spinWheelsCosmetic(wheelHinges, wheelRadii, currentSpeed)
				linear.MaxForce = 0
			end

			return
		end

		if throttle > 0 and (physicsDrive and actualForwardSpeed or currentSpeed) >= stats.MaxSpeed - SUSTAIN_BONUS_TOLERANCE then
			timeAtMax += dt
			if timeAtMax >= stats.SustainBonusTime then
				bonusActive = true
			end
		else
			timeAtMax = 0
			bonusActive = false
		end

		local targetBonusSpeed = bonusActive and stats.SustainBonusSpeed or 0
		local bonusRampRate = stats.SustainBonusSpeed / SUSTAIN_BONUS_RAMP_TIME
		currentBonusSpeed = moveToward(currentBonusSpeed, targetBonusSpeed, bonusRampRate * dt)

		local maxForward = stats.MaxSpeed + currentBonusSpeed

		currentSpeed = rampThrottle(currentSpeed, throttle, maxForward, stats, dt)

		local groundNormal = (groundHit and groundHit.Normal) or lastGroundNormal
		local groundForward = forward - groundNormal * forward:Dot(groundNormal)
		groundForward = groundForward.Magnitude > 0.001 and groundForward.Unit or forward
		local groundRight = rightVec - groundNormal * rightVec:Dot(groundNormal)
		groundRight = groundRight.Magnitude > 0.001 and groundRight.Unit or rightVec

		local lateralVel = groundRight:Dot(currentVel)
		local speedFactor = math.clamp(math.abs(currentSpeed) / stats.MaxSpeed, 0, 1)
		local sliding = math.abs(lateralVel) > stats.MaxSpeed * stats.DriftSlipThreshold
		local drifting = sliding or (math.abs(currentSteer) > stats.DriftSteerThreshold and speedFactor > stats.DriftSpeedThreshold)

		if physicsDrive then
			driveWheelMotors(wheelHinges, wheelRadii, currentSpeed, motorTorque)
			setSteer(steerHinges, -currentSteer * maxSteerAngle)

			local bodyUp = body.CFrame.UpVector
			local rotAxis = bodyUp:Cross(groundNormal)
			local axisMag = rotAxis.Magnitude
			local current = body.AssemblyAngularVelocity
			local uprightX, uprightZ = 0, 0
			if axisMag > 0.001 then
				local rotAngle = math.asin(math.min(1, axisMag))
				local axisUnit = rotAxis / axisMag
				uprightX = axisUnit.X * rotAngle * UPRIGHT_RESPONSE
				uprightZ = axisUnit.Z * rotAngle * UPRIGHT_RESPONSE
			end
			body.AssemblyAngularVelocity = Vector3.new(uprightX, current.Y, uprightZ)
		else
			local slide = drifting and stats.DriftSlide or 0
			local desired = groundForward * currentSpeed + groundRight * lateralVel * slide

			if currentSpeed > 0 and desired.Magnitude > 0.5 then
				local driverCharacter = seat.Occupant and seat.Occupant.Parent
				local wallHit = wallRaycast(body, forward, wallRepulsionRange, driverCharacter)
				if wallHit and math.abs(wallHit.Normal.Y) < WALL_NORMAL_THRESHOLD then
					local proximity = math.clamp(1 - wallHit.Distance / wallRepulsionRange, 0, 1)
					local strength = wallRepulsionStrength * proximity ^ WALL_REPULSION_FALLOFF
					desired += wallHit.Normal * strength

					local speedCap = stats.MaxSpeed * (1 - proximity * (1 - WALL_COLLISION_SPEED_FLOOR))
					if currentSpeed > speedCap then
						currentSpeed = speedCap
					end
				end
			end

			linear.VectorVelocity = desired
			if desired:Dot(forward) < 0 and currentSpeed < 5 then
				linear.MaxForce = MAX_CONSTRAINT_FORCE * 0.25
			else
				linear.MaxForce = MAX_CONSTRAINT_FORCE
			end

			local turnScale = stats.LowSpeedTurnBias + (1 - stats.LowSpeedTurnBias) * speedFactor
			local turnRate = -currentSteer * stats.TurnSpeed * turnScale
			if currentSpeed < 0 then
				turnRate = -turnRate
			end

			local bodyUp = body.CFrame.UpVector
			local rotAxis = bodyUp:Cross(groundNormal)
			local axisMag = rotAxis.Magnitude
			local uprightX, uprightZ = 0, 0
			if axisMag > 0.001 then
				local rotAngle = math.asin(math.min(1, axisMag))
				local axisUnit = rotAxis / axisMag
				uprightX = axisUnit.X * rotAngle * UPRIGHT_RESPONSE
				uprightZ = axisUnit.Z * rotAngle * UPRIGHT_RESPONSE
			end

			body.AssemblyAngularVelocity = Vector3.new(uprightX, turnRate, uprightZ)

			spinWheelsCosmetic(wheelHinges, wheelRadii, currentSpeed)
		end

		body:SetAttribute("Speed", physicsDrive and actualForwardSpeed or currentSpeed)
		body:SetAttribute("SteerSmoothed", currentSteer)
		body:SetAttribute("DriftActive", drifting)
		body:SetAttribute("Grounded", true)
		body:SetAttribute("BonusActive", bonusActive)
	end)

	return {
		Stop = function()
			if conn then
				conn:Disconnect()
				conn = nil
			end

			linear.MaxForce = 0
			angular.MaxTorque = 0

			if physicsDrive then
				freewheelMotors(wheelHinges)
			else
				for _, hinge in wheelHinges do
					hinge.AngularVelocity = 0
				end
			end
		end,
		SetDriveEnabled = function(enabled: boolean)
			driveEnabled = enabled
		end,
	}
end

return KartPhysics