local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local Config = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Configs"):WaitForChild("Config"))

local CameraController = {}

local lastBoardCFrame  = nil  -- the local player's home board
local spectatingCFrame = nil  -- non-nil while visiting another player's board
local activeTween      = nil  -- cancel any in-flight tween before starting a new one

local function getCamera()
	local cam = Workspace.CurrentCamera
	while not cam do
		Workspace:GetPropertyChangedSignal("CurrentCamera"):Wait()
		cam = Workspace.CurrentCamera
	end
	return cam
end

local function boardEyeCFrame(boardCFrame)
	local c = Config.Camera
	local eye    = boardCFrame * CFrame.new(0, c.Height, c.Distance).Position
	local target = boardCFrame * CFrame.new(0, c.LookHeight, c.LookForward).Position
	return CFrame.lookAt(eye, target, Vector3.yAxis)
end

-- Instantly snap camera to a board (used for own board on slot-assign).
function CameraController.LockToBoard(boardCFrame)
	lastBoardCFrame  = boardCFrame
	spectatingCFrame = nil
	if activeTween then activeTween:Cancel() activeTween = nil end
	local cam = getCamera()
	cam.CameraType = Enum.CameraType.Scriptable
	cam.FieldOfView = Config.Camera.FieldOfView
	cam.CFrame = boardEyeCFrame(boardCFrame)
end

-- Smoothly fly to another player's board. Calls onArrived() when done.
function CameraController.SpectateBoard(boardCFrame, onArrived)
	spectatingCFrame = boardCFrame
	if activeTween then activeTween:Cancel() activeTween = nil end
	local cam = getCamera()
	cam.CameraType = Enum.CameraType.Scriptable
	cam.FieldOfView = Config.Camera.FieldOfView
	local destCF = boardEyeCFrame(boardCFrame)
	activeTween = TweenService:Create(cam,
		TweenInfo.new(0.55, Enum.EasingStyle.Quad, Enum.EasingDirection.InOut),
		{ CFrame = destCF })
	activeTween:Play()
	if onArrived then
		activeTween.Completed:Connect(function(state)
			if state == Enum.PlaybackState.Completed then onArrived() end
		end)
	end
end

-- Smoothly return to the local player's own board.
function CameraController.ReturnHome()
	if not lastBoardCFrame then return end
	spectatingCFrame = nil
	if activeTween then activeTween:Cancel() activeTween = nil end
	local cam = getCamera()
	local destCF = boardEyeCFrame(lastBoardCFrame)
	activeTween = TweenService:Create(cam,
		TweenInfo.new(0.45, Enum.EasingStyle.Quad, Enum.EasingDirection.InOut),
		{ CFrame = destCF })
	activeTween:Play()
end

function CameraController.IsSpectating()
	return spectatingCFrame ~= nil
end

-- Aim the camera at an arbitrary world point. Used during patron / spacegod
-- rounds so the player can see their LL on the central voting platform
-- (otherwise it would teleport off-screen — the per-board lock above doesn't
-- follow the LL).
function CameraController.LookAtPoint(worldPos, opts)
	opts = opts or {}
	local height   = opts.height   or 70
	local distance = opts.distance or 95
	local lookY    = opts.lookY    or 0

	local cam = getCamera()
	cam.CameraType = Enum.CameraType.Scriptable
	cam.FieldOfView = opts.fov or Config.Camera.FieldOfView

	local eye = worldPos + Vector3.new(0, height, distance)
	local target = worldPos + Vector3.new(0, lookY, 0)
	cam.CFrame = CFrame.lookAt(eye, target, Vector3.yAxis)
end

-- Restore the most recently used board lock. No-op if LockToBoard was
-- never called.
function CameraController.RestoreBoard()
	if lastBoardCFrame then
		CameraController.LockToBoard(lastBoardCFrame)
	end
end

return CameraController
