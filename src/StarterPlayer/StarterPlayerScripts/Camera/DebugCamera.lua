--[[
	Debug free-fly camera.

	Controls:
	  F            -- toggle debug fly on/off (off = lock back to board view)
	  W A S D      -- move along camera forward / right
	  Q E          -- move down / up (world Y)
	  LeftShift    -- 3× speed
	  RightMouse   -- hold to look around
	  P            -- print current pose to output as a Config snippet
	  L            -- toggle: print pose every second while flying

	The print maps the camera into the local space of the player's board so
	the values can be pasted directly into Config.Camera. LookForward /
	LookHeight are derived by intersecting the look direction with the board
	plane (Y = 0 in board-local space).
--]]

local UserInputService = game:GetService("UserInputService")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local DebugCamera = {}

local enabled = false
local boardCFrame = CFrame.new()
local yaw, pitch = 0, 0
local position = Vector3.zero
local speed = 40
local sprintMul = 3
local mouseLook = false
local autoPrint = false
local lastAutoPrint = 0

local function getCamera()
	return Workspace.CurrentCamera
end

function DebugCamera.SetBoardCFrame(cf)
	boardCFrame = cf
end

local function syncFromCamera()
	local cam = getCamera()
	if not cam then return end
	position = cam.CFrame.Position
	local rx, ry = cam.CFrame:ToOrientation()
	pitch = rx
	yaw = ry
end

local function applyCamera()
	local cam = getCamera()
	if not cam then return end
	cam.CameraType = Enum.CameraType.Scriptable
	cam.CFrame = CFrame.new(position) * CFrame.fromOrientation(pitch, yaw, 0)
end

local function projectLookOntoBoard(localCF)
	-- Returns the (X, Y, Z) board-local point where the camera's forward ray
	-- hits the board plane Y = 0, or nil if it doesn't.
	local origin = localCF.Position
	local dir = localCF.LookVector
	if math.abs(dir.Y) < 1e-4 then return nil end
	local t = -origin.Y / dir.Y
	if t <= 0 then return nil end
	return origin + dir * t
end

function DebugCamera.PrintPose()
	local cam = getCamera()
	if not cam then return end
	local cf = cam.CFrame
	local localCF = boardCFrame:Inverse() * cf
	local lp = localCF.Position
	local hit = projectLookOntoBoard(localCF)

	print(("──── CAMERA POSE  (FOV %.1f) ────"):format(cam.FieldOfView))
	print(("World:        (%.2f, %.2f, %.2f)"):format(cf.Position.X, cf.Position.Y, cf.Position.Z))
	print(("Board-local:  (X=%.2f  Y=%.2f  Z=%.2f)"):format(lp.X, lp.Y, lp.Z))
	if hit then
		print(("Look target on board plane:  (X=%.2f  Z=%.2f)"):format(hit.X, hit.Z))
		print("Paste into Config.Camera:")
		print(("    Height       = %.1f,"):format(lp.Y))
		print(("    Distance     = %.1f,"):format(lp.Z))
		print(("    LookHeight   = 0,"))
		print(("    LookForward  = %.1f,"):format(hit.Z))
		print(("    FieldOfView  = %.1f,"):format(cam.FieldOfView))
	else
		print("(Look ray does not hit board plane — pitch is too flat to derive LookForward)")
	end
	print("──────────────────────────────────")
end

local function setEnabled(state)
	enabled = state
	if state then
		syncFromCamera()
		applyCamera()
		print("[DebugCam] ON — WASD/QE move · RMB look · P print · L toggle auto-print · F exit")
	else
		mouseLook = false
		UserInputService.MouseBehavior = Enum.MouseBehavior.Default
		UserInputService.MouseIconEnabled = true
		print("[DebugCam] OFF — locking back to board view")
		-- Re-lock to board using Config values via CameraController.
		local CameraController = require(script.Parent:WaitForChild("CameraController"))
		CameraController.LockToBoard(boardCFrame)
	end
end

function DebugCamera.Init(initialBoardCF)
	boardCFrame = initialBoardCF or CFrame.new()

	UserInputService.InputBegan:Connect(function(input, processed)
		if processed then return end
		if input.KeyCode == Enum.KeyCode.F then
			setEnabled(not enabled)
		elseif input.KeyCode == Enum.KeyCode.P then
			DebugCamera.PrintPose()
		elseif input.KeyCode == Enum.KeyCode.L then
			autoPrint = not autoPrint
			print("[DebugCam] auto-print " .. (autoPrint and "ON (1Hz)" or "OFF"))
		elseif input.UserInputType == Enum.UserInputType.MouseButton2 and enabled then
			mouseLook = true
			UserInputService.MouseBehavior = Enum.MouseBehavior.LockCurrentPosition
			UserInputService.MouseIconEnabled = false
		end
	end)

	UserInputService.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton2 then
			mouseLook = false
			UserInputService.MouseBehavior = Enum.MouseBehavior.Default
			UserInputService.MouseIconEnabled = true
		end
	end)

	UserInputService.InputChanged:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseMovement and mouseLook then
			local sens = 0.005
			yaw = yaw - input.Delta.X * sens
			pitch = math.clamp(pitch - input.Delta.Y * sens, -math.pi / 2 + 0.05, math.pi / 2 - 0.05)
		end
	end)

	RunService.RenderStepped:Connect(function(dt)
		if not enabled then return end

		local rotCF = CFrame.fromOrientation(pitch, yaw, 0)
		local forward = rotCF.LookVector
		local right = rotCF.RightVector
		local up = Vector3.yAxis

		local move = Vector3.zero
		if UserInputService:IsKeyDown(Enum.KeyCode.W) then move += forward end
		if UserInputService:IsKeyDown(Enum.KeyCode.S) then move -= forward end
		if UserInputService:IsKeyDown(Enum.KeyCode.D) then move += right end
		if UserInputService:IsKeyDown(Enum.KeyCode.A) then move -= right end
		if UserInputService:IsKeyDown(Enum.KeyCode.E) then move += up end
		if UserInputService:IsKeyDown(Enum.KeyCode.Q) then move -= up end

		if move.Magnitude > 0 then
			move = move.Unit
			local s = speed
			if UserInputService:IsKeyDown(Enum.KeyCode.LeftShift) then s = s * sprintMul end
			position += move * s * dt
		end

		applyCamera()

		if autoPrint then
			lastAutoPrint += dt
			if lastAutoPrint >= 1 then
				lastAutoPrint = 0
				DebugCamera.PrintPose()
			end
		end
	end)
end

function DebugCamera.IsEnabled()
	return enabled
end

return DebugCamera
