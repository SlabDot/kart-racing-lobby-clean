local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Config = require(ReplicatedStorage:WaitForChild("Config"))

local CameraController = {}

local function getCamera()
	local cam = Workspace.CurrentCamera
	while not cam do
		Workspace:GetPropertyChangedSignal("CurrentCamera"):Wait()
		cam = Workspace.CurrentCamera
	end
	return cam
end

function CameraController.LockToBoard(boardCFrame)
	local cam = getCamera()
	cam.CameraType = Enum.CameraType.Scriptable
	cam.FieldOfView = Config.Camera.FieldOfView

	local c = Config.Camera
	local eye = boardCFrame * CFrame.new(0, c.Height, c.Distance).Position
	local target = boardCFrame * CFrame.new(0, c.LookHeight, c.LookForward).Position
	cam.CFrame = CFrame.lookAt(eye, target, Vector3.yAxis)
end

return CameraController
