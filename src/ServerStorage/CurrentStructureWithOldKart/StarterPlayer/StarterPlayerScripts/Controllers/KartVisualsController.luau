--@title: KartVisualsController
--@author: wharkk
--@date: 04/22/26
--[[@description:
	Rebuilds cosmetic kart visuals locally on each client. The server only
	replicates physics essentials (Body, wheels, chassis, knuckles, seat),
	so the client clones the full template from
	ReplicatedStorage.Assets.KartModels and welds the cosmetic meshes to
	the server's Body via local WeldConstraints. The local cosmetics are
	parented under the server's kart model, so cascade destruction cleans
	them up when the kart is despawned.

	Front cosmetic markings are WeldConstraint'd to the server's physics
	wheel, so they spin and tilt with the front knuckle's steering for
	free.

	Rear visuals (wheel mesh + tire-marking) are decoupled from the rear
	physics wheel: the server's physics rear wheel is hidden client-side,
	a cosmetic copy of the wheel mesh is anchored alongside the marking,
	and both are CFrame-driven each Heartbeat. Each rear wheel and its
	marking share a pivot at the wheel hub, so they yaw together as a
	rigid pair when the driver steers (scaled by REAR_VISUAL_STEER_SCALE).
	Spin angle is integrated from Body.Speed. Physics rear wheels stay
	motor-hinged straight to body, so this never destabilises the rig.

	Triggers:
		Workspace.Karts.ChildAdded (new karts spawning)
		existing karts on module start (player joined mid race)
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local kartModelsFolder = ReplicatedStorage.Assets.KartModels

local WHEEL_NAMES = { "WheelFL", "WheelFR", "WheelRL", "WheelRR" }
local REAR_WHEELS = { WheelRL = true, WheelRR = true }
local MARKING_FOR_WHEEL: { [string]: string } = {
	WheelFL = "Wheel_FL_Tire_Marking",
	WheelFR = "Wheel_FR_Tire_Marking",
	WheelRL = "Wheel_RL_Tire_Marking",
	WheelRR = "Wheel_RR_Tire_Marking",
}
local REAR_VISUAL_STEER_SCALE = 0.3
local DEFAULT_MAX_STEER_ANGLE = 30

local KartVisualsController = {}

local kartsFolder: Instance
local built: { [Instance]: boolean } = {}
local cosmeticRearByKart: { [Instance]: { body: BasePart, groups: { any } } } = {}

local function findAttachment(model: Instance, name: string)
	for _, attachment in model:QueryDescendants("Attachment") do
		if attachment.Name == name then
			return attachment
		end
	end

	return nil
end

local function resolveTemplate(kartModel: Instance)
	local statsKey = kartModel:GetAttribute("StatsKey")
	if statsKey then
		local byKey = kartModelsFolder:FindFirstChild(statsKey)
		if byKey then
			return byKey
		end
	end

	return kartModelsFolder:FindFirstChild(kartModel.Name)
end

local function wheelAxleFrame(size: Vector3): (CFrame, number)
	local sx, sy, sz = size.X, size.Y, size.Z
	if sx <= sy and sx <= sz then
		return CFrame.new(), math.max(sy, sz) / 2
	elseif sy <= sx and sy <= sz then
		return CFrame.Angles(0, 0, math.rad(90)), math.max(sx, sz) / 2
	end
	return CFrame.Angles(0, math.rad(-90), 0), math.max(sx, sy) / 2
end

local function collectWheelMarkings(localClone: Instance): { [BasePart]: string }
	local result: { [BasePart]: string } = {}
	for _, wheelName in WHEEL_NAMES do
		local att = findAttachment(localClone, wheelName)
		local wheelPart = att and att.Parent
		if not (wheelPart and wheelPart:IsA("BasePart")) then
			continue
		end

		for _, child in wheelPart:GetChildren() do
			if child:IsA("Weld") or child:IsA("WeldConstraint") then
				local partner = if child.Part0 == wheelPart then child.Part1 else child.Part0
				if partner and partner:IsA("BasePart") and partner ~= wheelPart then
					result[partner] = wheelName
				end
			end
		end

		local fallbackName = MARKING_FOR_WHEEL[wheelName]
		if fallbackName then
			for _, candidate in localClone:QueryDescendants(`BasePart#{fallbackName}`) do
				if not result[candidate] then
					result[candidate] = wheelName
				end
			end
		end
	end

	return result
end

local function buildVisuals(kartModel: Instance)
	if built[kartModel] then
		return
	end

	local rigFolder = kartModel:WaitForChild("Rig", 5)
	if not rigFolder then
		return
	end

	local bodyRef = rigFolder:FindFirstChild("Body") :: ObjectValue?
	if not bodyRef then
		return
	end
	local body = bodyRef.Value
	while not body do
		body = bodyRef.Changed:Wait()
	end

	local serverSeatAnchor = findAttachment(kartModel, "SeatAnchor")
	local serverChassis = serverSeatAnchor and serverSeatAnchor.Parent
	if not (serverChassis and serverChassis:IsA("BasePart")) then
		return
	end

	local serverWheelByName: { [string]: BasePart } = {}
	for _, wheelName in WHEEL_NAMES do
		local att = findAttachment(kartModel, wheelName)
		local wheelPart = att and att.Parent
		if wheelPart and wheelPart:IsA("BasePart") then
			serverWheelByName[wheelName] = wheelPart
		end
	end

	local template = resolveTemplate(kartModel)
	if not template then
		return
	end

	local localClone = template:Clone()

	local templateSeatAnchor = findAttachment(localClone, "SeatAnchor")
	local templateChassis = templateSeatAnchor and templateSeatAnchor.Parent
	if not (templateChassis and templateChassis:IsA("BasePart")) then
		localClone:Destroy()
		return
	end

	local delta = serverChassis.CFrame * templateChassis.CFrame:Inverse()

	local essentials = { [templateChassis] = true }
	for _, name in WHEEL_NAMES do
		local att = findAttachment(localClone, name)
		if att and att.Parent and att.Parent:IsA("BasePart") then
			essentials[att.Parent] = true
		end
	end

	local rearGroups: { [string]: { pivotPos: Vector3, parts: { any } } } = {}
	for wheelName in REAR_WHEELS do
		local templateAtt = findAttachment(localClone, wheelName)
		local templateWheel = templateAtt and templateAtt.Parent
		if templateWheel and templateWheel:IsA("BasePart") then
			local correctedCFrame = delta * templateWheel.CFrame
			local hubLocal = body.CFrame:ToObjectSpace(correctedCFrame)
			rearGroups[wheelName] = {
				pivotPos = hubLocal.Position,
				parts = {},
			}
		end
	end

	local function addToRearGroup(wheelName: string, part: BasePart, partLocal: CFrame, axisLocal: Vector3, radius: number)
		local group = rearGroups[wheelName]
		if not group then
			return
		end
		table.insert(group.parts, {
			part = part,
			partLocal = partLocal,
			axisLocal = axisLocal,
			radius = radius,
			angle = 0,
		})
	end

	local markingByPart = collectWheelMarkings(localClone)

	for _, part in localClone:QueryDescendants("BasePart") do
		if essentials[part] then
			continue
		end

		part.CFrame = delta * part.CFrame
		part.CanCollide = false
		part.Massless = true

		local hostWheelName = markingByPart[part]
		local isRearMarking = hostWheelName and REAR_WHEELS[hostWheelName]

		if isRearMarking then
			part.Anchored = true
			local hubLocal = body.CFrame:ToObjectSpace(part.CFrame)
			local axleRotation, radius = wheelAxleFrame(part.Size)
			addToRearGroup(hostWheelName, part, hubLocal, axleRotation.RightVector, radius)
		else
			part.Anchored = false
			local hostWheel = hostWheelName and serverWheelByName[hostWheelName]
			local weldConstraint = Instance.new("WeldConstraint")
			weldConstraint.Part0 = hostWheel or body
			weldConstraint.Part1 = part
			weldConstraint.Parent = part
		end

		part.Parent = kartModel
	end

	for wheelName in REAR_WHEELS do
		local serverWheel = serverWheelByName[wheelName]
		if serverWheel then
			serverWheel.Transparency = 1
		end

		local templateAtt = findAttachment(localClone, wheelName)
		local templateWheel = templateAtt and templateAtt.Parent
		if not (templateWheel and templateWheel:IsA("BasePart")) then
			continue
		end

		templateWheel.CFrame = delta * templateWheel.CFrame
		templateWheel.CanCollide = false
		templateWheel.Massless = true
		templateWheel.Anchored = true

		for _, child in templateWheel:GetChildren() do
			if child:IsA("Attachment") or child:IsA("Weld") or child:IsA("WeldConstraint") then
				child:Destroy()
			end
		end

		local hubLocal = body.CFrame:ToObjectSpace(templateWheel.CFrame)
		local axleRotation, radius = wheelAxleFrame(templateWheel.Size)
		addToRearGroup(wheelName, templateWheel, hubLocal, axleRotation.RightVector, radius)

		templateWheel.Parent = kartModel
	end

	localClone:Destroy()
	built[kartModel] = true

	local hasGroups = false
	for _ in rearGroups do
		hasGroups = true
		break
	end

	if hasGroups then
		local groupList = {}
		for _, group in rearGroups do
			table.insert(groupList, group)
		end
		cosmeticRearByKart[kartModel] = { body = body, groups = groupList }
	end
end

local function onKartAdded(kart: Instance)
	if not kart:IsA("Model") then
		return
	end

	task.spawn(buildVisuals, kart)
end

function KartVisualsController:Init()
	kartsFolder = workspace:WaitForChild("Karts")
end

function KartVisualsController:Start()
	kartsFolder.ChildAdded:Connect(onKartAdded)
	kartsFolder.ChildRemoved:Connect(function(kart)
		built[kart] = nil
		cosmeticRearByKart[kart] = nil
	end)

	RunService.Heartbeat:Connect(function(dt)
		for kart, data in cosmeticRearByKart do
			local body = data.body
			if not body or not body.Parent then
				cosmeticRearByKart[kart] = nil
				continue
			end

			local speed = body:GetAttribute("Speed") or 0
			local steerSmoothed = body:GetAttribute("SteerSmoothed") or 0
			local maxSteerAngle = body:GetAttribute("MaxSteerAngle") or DEFAULT_MAX_STEER_ANGLE
			local steerYaw = math.rad(-steerSmoothed * maxSteerAngle * REAR_VISUAL_STEER_SCALE)
			local yawRotation = CFrame.Angles(0, steerYaw, 0)
			local bodyCFrame = body.CFrame

			for _, group in data.groups do
				local pivot = group.pivotPos
				local yawAroundPivot = CFrame.new(pivot) * yawRotation * CFrame.new(-pivot)
				local groupRoot = bodyCFrame * yawAroundPivot

				for _, partEntry in group.parts do
					partEntry.angle += (speed / partEntry.radius) * dt
					partEntry.part.CFrame = groupRoot * partEntry.partLocal * CFrame.fromAxisAngle(partEntry.axisLocal, partEntry.angle)
				end
			end
		end
	end)

	for _, kart in kartsFolder:GetChildren() do
		onKartAdded(kart)
	end
end

return KartVisualsController
