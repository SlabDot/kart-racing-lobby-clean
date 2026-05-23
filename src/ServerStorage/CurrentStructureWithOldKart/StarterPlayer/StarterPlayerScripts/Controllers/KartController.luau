--@title: KartController
--@author: wharkk
--@date: 04/22/26
--[[@description:
	Listens for the local player sitting in a kart VehicleSeat and
	wires up the follow camera, HUD, and client side physics loop so
	throttle and steer are as responsive as the local framerate. Tears
	everything down when the player stands up.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage.Shared
local KartSystem = Shared.KartSystem
local Config = ReplicatedStorage.Config

local KartCamera = require(KartSystem.KartCamera)
local KartPhysics = require(KartSystem.KartPhysics)
local KartStats = require(Config.KartStats)
local Defaults = require(Config.Defaults)
local Network = require(Shared.Network)

local KartController = {}

local player = Players.LocalPlayer
local camera: any
local hud: ScreenGui
local speedLabel: TextLabel
local hudConn: RBXScriptConnection?
local physicsHandle: any
local latestDriveEnabled = false

local function resolveStats(statsKey: string)
	local merged = {}
	for k, v in Defaults do
		merged[k] = v
	end
	
	local override = KartStats[statsKey]
	if override then
		for k, v in override do
			merged[k] = v
		end
	end
	
	return merged
end

local function findKartModelFromSeat(seat: Instance)
	local node: Instance? = seat
	while node and node.Parent do
		if node:IsA("Model") and node:GetAttribute("IsKart") then
			return node
		end
		
		node = node.Parent
	end
	
	return nil
end

local function collectObjectValues(folder: Instance?)
	local objectValues = {}
	if not folder then 
		return objectValues 
	end
	
	for _, objectValue in folder:QueryDescendants("ObjectValue") do
		if not objectValue.Value then
			continue
		end
		
		objectValues[objectValue.Name] = objectValue.Value
	end
	
	return objectValues
end

local function buildClientRig(kartModel: Instance)
	local rigFolder = kartModel:WaitForChild("Rig", 5)
	if not rigFolder then
		warn(`[{script.Name}]: buildClientRig: WaitForChild("Rig") timed out on {kartModel:GetFullName()}`)
		return nil
	end

	local bodyRef = rigFolder:WaitForChild("Body", 5) :: ObjectValue?
	local seatRef = rigFolder:WaitForChild("Seat", 5) :: ObjectValue?
	if not bodyRef or not seatRef then
		warn(`[{script.Name}]: buildClientRig: WaitForChild Body/Seat ObjectValue timed out (body={bodyRef and "ok" or "nil"}, seat={seatRef and "ok" or "nil"})`)
		return nil
	end

	local body = bodyRef.Value
	while not body do
		body = bodyRef.Changed:Wait()
	end
	local seat = seatRef.Value
	while not seat do
		seat = seatRef.Changed:Wait()
	end

	local linearRef = body:WaitForChild("DriveVelocity", 5)
	local angularRef = body:WaitForChild("TurnVelocity", 5)
	if not linearRef or not angularRef then
		warn(`[{script.Name}]: buildClientRig: WaitForChild DriveVelocity/TurnVelocity timed out on {body:GetFullName()} (linear={linearRef and "ok" or "nil"}, angular={angularRef and "ok" or "nil"})`)
	end


	local wheelHinges = {}
	local wheelRadii = {}
	local wheelsFolder = rigFolder:FindFirstChild("Wheels")
	if wheelsFolder then
		for _, objectValue in wheelsFolder:QueryDescendants("ObjectValue") do
			local hinge = objectValue.Value
			while not hinge do
				hinge = objectValue.Changed:Wait()
			end
			wheelHinges[objectValue.Name] = hinge
			wheelRadii[objectValue.Name] = objectValue:GetAttribute("Radius") or 1
		end
	end

	local steerHinges = {}
	local steerFolder = rigFolder:FindFirstChild("SteerHinges")
	if steerFolder then
		for _, objectValue in steerFolder:QueryDescendants("ObjectValue") do
			local hinge = objectValue.Value
			while not hinge do
				hinge = objectValue.Changed:Wait()
			end
			steerHinges[objectValue.Name] = hinge
		end
	end

	return {
		Body = body,
		Seat = seat,
		LinearVelocity = linearRef,
		AngularVelocity = angularRef,
		WheelHinges = wheelHinges,
		WheelRadii = wheelRadii,
		SteerHinges = steerHinges,
	}
end

local function detachHud()
	if hudConn then
		hudConn:Disconnect()
		hudConn = nil
	end
	
	hud.Enabled = false
end

local function attachHud(body: BasePart)
	detachHud()
	
	hud.Enabled = true
	
	hudConn = RunService.RenderStepped:Connect(function()
		if not body.Parent then
			detachHud()
			
			return
		end
		
		local speed = body:GetAttribute("Speed") or 0
		speedLabel.Text = tostring(math.floor(math.abs(speed) + 0.5))
	end)
end

local function stopPhysics()
	if physicsHandle then
		physicsHandle.Stop()
		physicsHandle = nil
	end
end

local activeSeatSession = 0

local function onSeated(isSeated: boolean, seat: Instance)
	activeSeatSession += 1
	local sessionId = activeSeatSession

	if isSeated and seat and seat:IsA("VehicleSeat") then
		task.spawn(function()
			local kartModel = findKartModelFromSeat(seat)
			if not kartModel then
				return
			end

			local statsKey = kartModel:GetAttribute("StatsKey") or kartModel.Name
			local stats = resolveStats(statsKey)
			local rig = buildClientRig(kartModel)

			if sessionId ~= activeSeatSession then
				return
			end
			if not rig then
				return
			end

			camera:Attach(rig.Body, seat, stats)
			attachHud(rig.Body)

			stopPhysics()
			physicsHandle = KartPhysics.AttachClient(rig, stats)
			physicsHandle.SetDriveEnabled(latestDriveEnabled)
		end)
	else
		camera:Detach()
		detachHud()
		stopPhysics()
	end
end

local function bindCharacter(character: Model)
	local humanoid = character:WaitForChild("Humanoid")
	humanoid.Seated:Connect(onSeated)
end

function KartController:Init()
	camera = KartCamera.new()
	hud = player:WaitForChild("PlayerGui"):WaitForChild("KartHUD")
	speedLabel = hud.Frame:WaitForChild("Speed")
end

function KartController:Start()
	Network.OnClientEvent("KartDriveEnable"):Connect(function(enabled: boolean)
		latestDriveEnabled = enabled
		if physicsHandle and physicsHandle.SetDriveEnabled then
			physicsHandle.SetDriveEnabled(enabled)
		end
	end)

	if player.Character then
		bindCharacter(player.Character)
	end
	
	player.CharacterAdded:Connect(bindCharacter)
end

return KartController
