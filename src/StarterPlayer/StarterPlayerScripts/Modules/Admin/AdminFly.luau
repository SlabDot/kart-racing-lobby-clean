-- Client-side fly mode. Triggered by the server via Remotes.AdminFly:FireClient(on).
-- Uses a BodyVelocity + BodyGyro on HumanoidRootPart and reads WASD + camera to
-- pick a direction. Cancels on respawn or when toggled off.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local Remotes = require(ReplicatedStorage.Shared.Remotes)

local AdminFly = {}

local SPEED = 80
local localPlayer = Players.LocalPlayer

local active = false
local bodyVel: BodyVelocity? = nil
local bodyGyro: BodyGyro? = nil
local renderConn: RBXScriptConnection? = nil
local diedConn: RBXScriptConnection? = nil

local function teardown()
	active = false
	if renderConn then renderConn:Disconnect(); renderConn = nil end
	if diedConn then diedConn:Disconnect(); diedConn = nil end
	if bodyVel then bodyVel:Destroy(); bodyVel = nil end
	if bodyGyro then bodyGyro:Destroy(); bodyGyro = nil end
end

local function start()
	local char = localPlayer.Character
	local root = char and char:FindFirstChild("HumanoidRootPart")
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if not (root and hum) then return end

	teardown()
	active = true

	bodyVel = Instance.new("BodyVelocity")
	bodyVel.MaxForce = Vector3.new(math.huge, math.huge, math.huge)
	bodyVel.Velocity = Vector3.zero
	bodyVel.Parent = root

	bodyGyro = Instance.new("BodyGyro")
	bodyGyro.MaxTorque = Vector3.new(math.huge, math.huge, math.huge)
	bodyGyro.P = 9000
	bodyGyro.D = 500
	bodyGyro.CFrame = root.CFrame
	bodyGyro.Parent = root

	-- Stop fly if the character dies/respawns; the server will re-issue on
	-- next /fly if it wants the new character to fly too.
	diedConn = hum.Died:Connect(teardown)

	renderConn = RunService.RenderStepped:Connect(function()
		if not (bodyVel and bodyGyro and root.Parent) then teardown(); return end
		local camera = workspace.CurrentCamera
		local move = Vector3.zero
		if UserInputService:IsKeyDown(Enum.KeyCode.W) then move += camera.CFrame.LookVector end
		if UserInputService:IsKeyDown(Enum.KeyCode.S) then move -= camera.CFrame.LookVector end
		if UserInputService:IsKeyDown(Enum.KeyCode.D) then move += camera.CFrame.RightVector end
		if UserInputService:IsKeyDown(Enum.KeyCode.A) then move -= camera.CFrame.RightVector end
		if UserInputService:IsKeyDown(Enum.KeyCode.Space) then move += Vector3.yAxis end
		if UserInputService:IsKeyDown(Enum.KeyCode.LeftShift) then move -= Vector3.yAxis end
		if move.Magnitude > 0 then move = move.Unit * SPEED end
		bodyVel.Velocity = move
		bodyGyro.CFrame = CFrame.new(Vector3.zero, camera.CFrame.LookVector)
	end)
end

function AdminFly.Init() end

function AdminFly.Start()
	Remotes.AdminFly.OnClientEvent:Connect(function(on)
		if on then start() else teardown() end
	end)

	-- If we were flying and respawn, server can re-issue; meanwhile clean up.
	localPlayer.CharacterAdded:Connect(function()
		if active then
			task.wait(0.5)
			if active then start() end
		end
	end)
end

return AdminFly
