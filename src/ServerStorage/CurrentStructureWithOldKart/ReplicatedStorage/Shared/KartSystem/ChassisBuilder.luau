--@title: chassis_builder
--@author: wharkk
--@date: 04/20/26
--[[@description:
	Assembles a runtime physics rig from a minimal kart model. The model is
	expected to contain only the chassis mesh (holds SeatAnchor) and the
	four wheel meshes, plus two attributes (BodyBoundsSize, BodyBoundsLocalCenter)
	that describe the visual kart's bounding box relative to the chassis.

	Use ChassisBuilder.CreateMinimalClone(template) to build that minimal
	model from a full template in ReplicatedStorage.KartModels. The server
	side of KartService does this so cosmetic meshes never exist on the
	server in the first place; clients rebuild cosmetic visuals locally
	from the template (see kart_visuals_client).

	Rear wheels are motor-hinged directly to the Body so they spin with
	ground speed. Front wheels use a two-joint chain (Body -> invisible
	Knuckle -> Wheel): a Servo hinge on Body steers the knuckle around the
	body's up axis, a Motor hinge on the knuckle spins the wheel around its
	axle. The wheel visibly pivots when the driver steers.

	Convention a kart template must follow:
		SeatAnchor (Attachment, LookVector is kart forward)
		WheelFL, WheelFR, WheelRL, WheelRR (Attachments, parented to their wheel mesh)

	Optional:
		Collider (Attachment on the part that should collide)

	USAGE:
		-- Quick check that a template meets the convention
		ChassisBuilder.Validate(template: Model): (boolean, string?)

		-- Produces a minimal model (chassis + wheels) ready to hand to Build
		ChassisBuilder.CreateMinimalClone(template: Model): Model?

		-- Transforms a minimal model into a drivable rig at spawn_cframe
		ChassisBuilder.Build(kart_model: Model, stats: table, spawn_cframe: CFrame): rig

	FEATURES:
		Never touches cosmetic meshes on the server
		Aligns kart forward to SeatAnchor on spawn
		Auto detects wheel axles from each wheel's shortest dimension
		Front wheels visually pivot around the body's up axis when steering
		Exposes a Rig folder on the model for downstream modules to read
]]

local WHEEL_NAMES = { "WheelFL", "WheelFR", "WheelRL", "WheelRR" }
local FRONT_WHEELS = { WheelFL = true, WheelFR = true }

local STEER_SERVO_SPEED = 20
local STEER_SERVO_TORQUE = math.huge
local WHEEL_MOTOR_TORQUE = 1e6

local KNUCKLE_PHYSICAL = PhysicalProperties.new(1, 0.3, 0, 1, 1)
local X_TO_UP = CFrame.Angles(0, 0, math.rad(90))

local ChassisBuilder = {}

local function findAttachment(model, name)
	for _, attachment in model:QueryDescendants("Attachment") do
		if attachment.Name == name then
			return attachment
		end
	end

	return nil
end

local function weld(part0, part1)
	local weldConstraint = Instance.new("WeldConstraint")
	weldConstraint.Part0 = part0
	weldConstraint.Part1 = part1
	weldConstraint.Parent = part0

	return weldConstraint
end

local function noCollide(part0, part1)
	local nc = Instance.new("NoCollisionConstraint")
	nc.Part0 = part0
	nc.Part1 = part1
	nc.Parent = part0
	return nc
end

local function addObjectValue(parent, name, value)
	local objectValue = Instance.new("ObjectValue")
	objectValue.Name = name
	objectValue.Value = value
	objectValue.Parent = parent

	return objectValue
end

local function wheelAxleFrame(size)
	local sx, sy, sz = size.X, size.Y, size.Z
	if sx <= sy and sx <= sz then
		return CFrame.new(), math.max(sy, sz) / 2

	elseif sy <= sx and sy <= sz then
		return CFrame.Angles(0, 0, math.rad(90)), math.max(sx, sz) / 2
	end

	return CFrame.Angles(0, math.rad(-90), 0), math.max(sx, sy) / 2
end

local function buildWheelCollider(wheel, name, stats)
	local axleRotation, radius = wheelAxleFrame(wheel.Size)
	local axleLength = math.min(wheel.Size.X, wheel.Size.Y, wheel.Size.Z)
	local cylinder = Instance.new("Part")
	cylinder.Name = "WheelCollider_" .. name
	cylinder.Shape = Enum.PartType.Cylinder
	cylinder.Size = Vector3.new(axleLength, radius * 2, radius * 2)
	cylinder.Transparency = 1
	cylinder.CanCollide = true
	cylinder.Anchored = false
	cylinder.Massless = false
	cylinder.CustomPhysicalProperties = PhysicalProperties.new(
		stats.WheelDensity or 2.5,
		stats.WheelFriction or 1.5,
		stats.WheelElasticity or 0,
		stats.WheelFrictionWeight or 2,
		1
	)
	cylinder.CFrame = wheel.CFrame * axleRotation
	cylinder.Parent = wheel.Parent
	return cylinder
end

local function computeBounds(parts)
	local minX, minY, minZ = math.huge, math.huge, math.huge
	local maxX, maxY, maxZ = -math.huge, -math.huge, -math.huge

	for _, part in parts do
		local cf = part.CFrame
		local hx, hy, hz = part.Size.X / 2, part.Size.Y / 2, part.Size.Z / 2
		for _, sx in { -1, 1 } do
			for _, sy in { -1, 1 } do
				for _, sz in { -1, 1 } do
					local c = cf * Vector3.new(sx * hx, sy * hy, sz * hz)
					if c.X < minX then 
						minX = c.X 
					end

					if c.Y < minY then 
						minY = c.Y 
					end

					if c.Z < minZ then 
						minZ = c.Z 
					end

					if c.X > maxX then 
						maxX = c.X 
					end

					if c.Y > maxY then
						maxY = c.Y
					end

					if c.Z > maxZ then
						maxZ = c.Z 
					end
				end
			end
		end
	end

	local center = Vector3.new((minX + maxX) / 2, (minY + maxY) / 2, (minZ + maxZ) / 2)
	local size = Vector3.new(maxX - minX, maxY - minY, maxZ - minZ)

	return center, size
end

local function stripJoints(model)
	for _, joint in model:QueryDescendants("Weld") do
		joint:Destroy()
	end

	for _, joint in model:QueryDescendants("WeldConstraint") do
		joint:Destroy()
	end
end

local function buildKnuckle(body, wheel, corner)
	local knuckle = Instance.new("Part")
	knuckle.Name = "Knuckle_" .. corner
	knuckle.Size = Vector3.new(0.5, 0.5, 0.5)
	knuckle.Transparency = 1
	knuckle.CanCollide = false
	knuckle.Massless = false
	knuckle.Anchored = false
	knuckle.CustomPhysicalProperties = KNUCKLE_PHYSICAL
	knuckle.CFrame = CFrame.new(wheel.Position) * body.CFrame.Rotation
	knuckle.Parent = body.Parent

	local steerJointWorld = CFrame.new(wheel.Position) * body.CFrame.Rotation * X_TO_UP

	local attBody = Instance.new("Attachment")
	attBody.Name = "SteerMount_" .. corner
	attBody.Parent = body
	attBody.WorldCFrame = steerJointWorld

	local attKnuckle = Instance.new("Attachment")
	attKnuckle.Name = "SteerPivot"
	attKnuckle.Parent = knuckle
	attKnuckle.WorldCFrame = steerJointWorld

	local steerHinge = Instance.new("HingeConstraint")
	steerHinge.Name = "SteerHinge_" .. corner
	steerHinge.Attachment0 = attBody
	steerHinge.Attachment1 = attKnuckle
	steerHinge.ActuatorType = Enum.ActuatorType.Servo
	steerHinge.TargetAngle = 0
	steerHinge.AngularSpeed = STEER_SERVO_SPEED
	steerHinge.ServoMaxTorque = STEER_SERVO_TORQUE
	steerHinge.LimitsEnabled = true
	steerHinge.LowerAngle = -45
	steerHinge.UpperAngle = 45
	steerHinge.Parent = body

	return knuckle, steerHinge
end

local function buildWheelJoints(body, wheel, corner)
	local axleRotation = wheelAxleFrame(wheel.Size)
	local axleJointWorld = wheel.CFrame * axleRotation

	local spinAttach0Parent = body
	local steerHinge = nil
	if FRONT_WHEELS[corner] then
		local knuckle, hinge = buildKnuckle(body, wheel, corner)
		spinAttach0Parent = knuckle
		steerHinge = hinge
	end

	local attSpinMount = Instance.new("Attachment")
	attSpinMount.Name = "WheelMount_" .. corner
	attSpinMount.Parent = spinAttach0Parent
	attSpinMount.WorldCFrame = axleJointWorld

	local attAxle = Instance.new("Attachment")
	attAxle.Name = "Axle"
	attAxle.Parent = wheel
	attAxle.WorldCFrame = axleJointWorld

	local spinHinge = Instance.new("HingeConstraint")
	spinHinge.Name = "Hinge_" .. corner
	spinHinge.Attachment0 = attSpinMount
	spinHinge.Attachment1 = attAxle
	spinHinge.ActuatorType = Enum.ActuatorType.Motor
	spinHinge.AngularVelocity = 0
	spinHinge.MotorMaxTorque = WHEEL_MOTOR_TORQUE
	spinHinge.Parent = body

	return spinHinge, steerHinge
end

function ChassisBuilder.Validate(template)
	if not (template and template:IsA("Model")) then
		return false, `expected a Model got {typeof(template)}`
	end

	if not findAttachment(template, "SeatAnchor") then
		return false, `kart "{template.Name}" missing SeatAnchor attachment`
	end

	for _, name in WHEEL_NAMES do
		local att = findAttachment(template, name)
		if not att then
			return false, `kart "{template.Name}" missing {name} attachment`
		end

		if not (att.Parent and att.Parent:IsA("BasePart")) then
			return false, `kart "{template.Name}" {name} must be parented to a BasePart`
		end
	end

	return true
end

function ChassisBuilder.CreateMinimalClone(template)
	local ok, err = ChassisBuilder.Validate(template)
	if not ok then
		warn(`[{script.Name}]: CreateMinimalClone failed: {err}`)
		return nil
	end

	local templateSeatAnchor = findAttachment(template, "SeatAnchor")
	local templateChassis = templateSeatAnchor.Parent

	local wheelSet = {}
	for _, name in WHEEL_NAMES do
		local att = findAttachment(template, name)
		wheelSet[att.Parent] = true
	end

	local nonWheelParts = {}
	for _, part in template:QueryDescendants("BasePart") do
		if not wheelSet[part] then
			table.insert(nonWheelParts, part)
		end
	end

	local templateBoundsCenter, templateBoundsSize = computeBounds(nonWheelParts)
	local chassisLocalCenter = templateChassis.CFrame:PointToObjectSpace(templateBoundsCenter)

	local model = Instance.new("Model")
	model.Name = template.Name
	model:SetAttribute("BodyBoundsSize", templateBoundsSize)
	model:SetAttribute("BodyBoundsLocalCenter", chassisLocalCenter)

	local chassisClone = templateChassis:Clone()
	chassisClone.Parent = model

	for _, name in WHEEL_NAMES do
		local att = findAttachment(template, name)
		local wheelClone = att.Parent:Clone()
		wheelClone.Parent = model
	end

	stripJoints(model)

	return model
end

function ChassisBuilder.Build(kartModel, stats, spawnCFrame)
	local ok, err = ChassisBuilder.Validate(kartModel)
	if not ok then
		warn(`[{script.Name}]: Build failed: {err}`)
		return
	end

	local seatAnchor = findAttachment(kartModel, "SeatAnchor")
	local chassis = seatAnchor.Parent
	if not (chassis and chassis:IsA("BasePart")) then
		warn(`[{script.Name}]: Build failed: SeatAnchor must be parented to a BasePart`)
		return
	end

	local delta = spawnCFrame * seatAnchor.WorldCFrame:Inverse()
	for _, part in kartModel:QueryDescendants("BasePart") do
		part.CFrame = delta * part.CFrame
	end

	local physicsDrive = stats.UsePhysicsDrive == true

	local wheelMeshes, wheelRadii, wheelColliders = {}, {}, {}
	for _, name in WHEEL_NAMES do
		local mesh = findAttachment(kartModel, name).Parent
		wheelMeshes[name] = mesh

		local _, radius = wheelAxleFrame(mesh.Size)
		wheelRadii[name] = radius

		mesh.Anchored = false
		mesh.CanCollide = false
		if physicsDrive then
			mesh.Massless = true
			local cylinder = buildWheelCollider(mesh, name, stats)
			weld(cylinder, mesh)
			wheelColliders[name] = cylinder
		else
			mesh.Massless = true
		end
	end

	local colliderAtt = findAttachment(kartModel, "Collider")
	local colliderPart = colliderAtt and colliderAtt.Parent

	local bodySize = kartModel:GetAttribute("BodyBoundsSize") or chassis.Size
	local bodyLocalCenter = kartModel:GetAttribute("BodyBoundsLocalCenter") or Vector3.zero
	local bodyPosition = chassis.CFrame:PointToWorldSpace(bodyLocalCenter)

	local body = Instance.new("Part")
	body.Name = "Body"
	body.Size = bodySize
	body.Transparency = 1
	body.CanCollide = not physicsDrive and colliderPart == nil
	body.Anchored = false
	body.Massless = false
	body.CustomPhysicalProperties = PhysicalProperties.new(stats.BodyDensity, stats.BodyFriction, stats.BodyElasticity, 1, 1)
	body.CFrame = CFrame.new(bodyPosition) * (chassis.CFrame - chassis.CFrame.Position)
	body.Parent = kartModel

	kartModel.PrimaryPart = body

	chassis.Anchored = false
	chassis.CanCollide = physicsDrive and colliderPart == nil
	chassis.Massless = true
	weld(body, chassis)

	if colliderPart and colliderPart:IsA("BasePart") then
		colliderPart.CanCollide = true
	end

	local wheelHinges = {}
	local steerHinges = {}
	for corner, wheel in wheelMeshes do
		local spinHinge, steerHinge = buildWheelJoints(body, wheel, corner)
		wheelHinges[corner] = spinHinge

		if steerHinge then
			steerHinges[corner] = steerHinge
		end
	end

	local seat = Instance.new("VehicleSeat")
	seat.Name = "DriverSeat"
	seat.Size = Vector3.new(2, 0.5, 2)
	seat.Transparency = 1
	seat.CanCollide = false
	seat.Massless = true
	seat.HeadsUpDisplay = false
	seat.CFrame = seatAnchor.WorldCFrame
	seat.Parent = kartModel
	weld(body, seat)

	local rootAtt = Instance.new("Attachment")
	rootAtt.Name = "RootAttachment"
	rootAtt.Parent = body

	local linear = Instance.new("LinearVelocity")
	linear.Name = "DriveVelocity"
	linear.Attachment0 = rootAtt
	linear.RelativeTo = Enum.ActuatorRelativeTo.World
	linear.VelocityConstraintMode = Enum.VelocityConstraintMode.Vector
	linear.VectorVelocity = Vector3.zero
	linear.MaxForce = 0
	linear.Parent = body

	local angular = Instance.new("AngularVelocity")
	angular.Name = "TurnVelocity"
	angular.Attachment0 = rootAtt
	angular.RelativeTo = Enum.ActuatorRelativeTo.World
	angular.AngularVelocity = Vector3.zero
	angular.MaxTorque = 0
	angular.Parent = body

	kartModel:SetAttribute("IsKart", true)

	local refs = Instance.new("Folder")
	refs.Name = "Rig"
	refs.Parent = kartModel

	addObjectValue(refs, "Body", body)
	addObjectValue(refs, "Seat", seat)

	local wheelsFolder = Instance.new("Folder")
	wheelsFolder.Name = "Wheels"
	wheelsFolder.Parent = refs

	for corner, hinge in wheelHinges do
		local objectValue = addObjectValue(wheelsFolder, corner, hinge)
		objectValue:SetAttribute("Radius", wheelRadii[corner])
	end

	if next(steerHinges) then
		local steerFolder = Instance.new("Folder")
		steerFolder.Name = "SteerHinges"
		steerFolder.Parent = refs

		for corner, hinge in steerHinges do
			addObjectValue(steerFolder, corner, hinge)
		end
	end

	if physicsDrive then
		local motorTorque = stats.MotorMaxTorque or WHEEL_MOTOR_TORQUE
		for _, hinge in wheelHinges do
			hinge.MotorMaxTorque = motorTorque
		end

		for _, cylinder in wheelColliders do
			noCollide(cylinder, body)
			noCollide(cylinder, chassis)
		end
	end

	return {
		Model = kartModel,
		Body = body,
		Seat = seat,
		LinearVelocity = linear,
		AngularVelocity = angular,
		WheelHinges = wheelHinges,
		WheelRadii = wheelRadii,
		SteerHinges = steerHinges,
	}
end

return ChassisBuilder
