--!strict
--@title: CameraFreeLook
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Right-mouse-drag free-look orbit for KartCamera. Pure transform module:
	step(dt) advances state, applyOffset() returns the orbited position; it
	never touches the Camera object. WindowFocusReleased is treated as a
	synthetic mouse-up so the camera doesn't latch on when alt-tabbing mid-drag.
]]

local UserInputService = game:GetService("UserInputService")

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Kart = Shared:WaitForChild("Kart")
local MathUtil = require(Kart:WaitForChild("Util"):WaitForChild("MathUtil"))

local CameraFreeLook = {}

local TUNE = table.freeze({
	SENSITIVITY = 0.003,
	RESPONSE_TAU = 0.08,
	RETURN_TAU = 0.28,
	BLEND_TAU = 0.12,
	MIN_PITCH = math.rad(-55),
	MAX_PITCH = math.rad(35),
	EPSILON = math.rad(0.05),
})

local DEFAULT_YAW = 0
local DEFAULT_PITCH = 0

export type Handle = {
	step: (dt: number) -> (),
	applyOffset: (cameraPos: Vector3, focusPos: Vector3, rightDir: Vector3) -> Vector3,
	blend: () -> number,
	detach: () -> (),
}

local alpha = MathUtil.expAlpha

local function normalizeAngle(angle: number): number
	return MathUtil.shortestArcDelta(angle, 0)
end

function CameraFreeLook.attach(): Handle
	local isRightMouseHeld = false
	local currentYaw = DEFAULT_YAW
	local currentPitch = DEFAULT_PITCH
	local targetYaw = DEFAULT_YAW
	local targetPitch = DEFAULT_PITCH
	local returningToDefault = false
	local freeLookBlend = 0
	local savedMouseBehavior: Enum.MouseBehavior? = nil

	local inputBeganConn: RBXScriptConnection? = nil
	local inputEndedConn: RBXScriptConnection? = nil
	local inputChangedConn: RBXScriptConnection? = nil
	local focusReleasedConn: RBXScriptConnection? = nil

	-- Release ONLY our own lock, and always back to a movable mode. savedMouseBehavior is sanitized on
	-- capture to never be a Lock* state, so a prior leak can't be re-applied here (which would otherwise
	-- permanently stick the cursor).
	local function restoreMouseBehavior()
		if UserInputService.MouseBehavior == Enum.MouseBehavior.LockCurrentPosition then
			UserInputService.MouseBehavior = savedMouseBehavior or Enum.MouseBehavior.Default
		end
		savedMouseBehavior = nil
	end

	local function setRightMouseHeld(held: boolean)
		if isRightMouseHeld == held then return end

		isRightMouseHeld = held
		returningToDefault = not held

		if held then
			targetYaw = currentYaw
			targetPitch = currentPitch
			-- Never stash a locked mode as the restore target: if a previous free-look leaked, the mouse is
			-- already LockCurrentPosition here, and saving that would make every future restore re-lock it.
			local current = UserInputService.MouseBehavior
			savedMouseBehavior = if current == Enum.MouseBehavior.LockCurrentPosition
					or current == Enum.MouseBehavior.LockCenter
				then Enum.MouseBehavior.Default
				else current
			UserInputService.MouseBehavior = Enum.MouseBehavior.LockCurrentPosition
		else
			targetYaw = DEFAULT_YAW
			targetPitch = DEFAULT_PITCH
			restoreMouseBehavior()
		end
	end

	inputBeganConn = UserInputService.InputBegan:Connect(function(input, gameProcessedEvent)
		if gameProcessedEvent or input.UserInputType ~= Enum.UserInputType.MouseButton2 then return end
		setRightMouseHeld(true)
	end)

	inputEndedConn = UserInputService.InputEnded:Connect(function(input, _gameProcessedEvent)
		if input.UserInputType == Enum.UserInputType.MouseButton2 then
			setRightMouseHeld(false)
		end
	end)

	inputChangedConn = UserInputService.InputChanged:Connect(function(input, _gameProcessedEvent)
		if not isRightMouseHeld or input.UserInputType ~= Enum.UserInputType.MouseMovement then return end

		local delta = input.Delta
		targetYaw = normalizeAngle(targetYaw - delta.X * TUNE.SENSITIVITY)
		targetPitch = math.clamp(targetPitch + delta.Y * TUNE.SENSITIVITY, TUNE.MIN_PITCH, TUNE.MAX_PITCH)
	end)

	focusReleasedConn = UserInputService.WindowFocusReleased:Connect(function()
		setRightMouseHeld(false)
	end)

	local handle = {} :: Handle

	function handle.step(dt: number)
		local tau = if isRightMouseHeld then TUNE.RESPONSE_TAU else TUNE.RETURN_TAU
		local a = alpha(dt, tau)

		currentYaw = normalizeAngle(currentYaw + MathUtil.shortestArcDelta(targetYaw, currentYaw) * a)
		currentPitch += (targetPitch - currentPitch) * a

		if returningToDefault
			and math.abs(currentYaw - DEFAULT_YAW) <= TUNE.EPSILON
			and math.abs(currentPitch - DEFAULT_PITCH) <= TUNE.EPSILON
		then
			currentYaw = DEFAULT_YAW
			currentPitch = DEFAULT_PITCH
			targetYaw = DEFAULT_YAW
			targetPitch = DEFAULT_PITCH
			returningToDefault = false
		end

		local blendTarget = if isRightMouseHeld or returningToDefault then 1 else 0
		freeLookBlend += (blendTarget - freeLookBlend) * alpha(dt, TUNE.BLEND_TAU)
		if freeLookBlend < 0.001 then freeLookBlend = 0 end
	end

	function handle.applyOffset(cameraPos: Vector3, focusPos: Vector3, rightDir: Vector3): Vector3
		if freeLookBlend <= 0 then return cameraPos end
		local yawRotation = CFrame.fromAxisAngle(Vector3.yAxis, currentYaw)
		local yawedOffset = yawRotation:VectorToWorldSpace(cameraPos - focusPos)
		local yawedRight = yawRotation:VectorToWorldSpace(rightDir)
		local pitchRotation = CFrame.fromAxisAngle(yawedRight, -currentPitch)
		return focusPos + pitchRotation:VectorToWorldSpace(yawedOffset)
	end

	function handle.blend(): number
		return freeLookBlend
	end

	function handle.detach()
		setRightMouseHeld(false)

		if inputBeganConn then
			inputBeganConn:Disconnect()
			inputBeganConn = nil
		end
		if inputEndedConn then
			inputEndedConn:Disconnect()
			inputEndedConn = nil
		end
		if inputChangedConn then
			inputChangedConn:Disconnect()
			inputChangedConn = nil
		end
		if focusReleasedConn then
			focusReleasedConn:Disconnect()
			focusReleasedConn = nil
		end

		restoreMouseBehavior()
		-- Hard guarantee: free-look is tearing down (kart despawn / transition to match/training/lobby), so
		-- the cursor must never be left in our lock mode — otherwise a mid-drag transition freezes the mouse.
		if UserInputService.MouseBehavior == Enum.MouseBehavior.LockCurrentPosition then
			UserInputService.MouseBehavior = Enum.MouseBehavior.Default
		end

		isRightMouseHeld = false
		currentYaw = DEFAULT_YAW
		currentPitch = DEFAULT_PITCH
		targetYaw = DEFAULT_YAW
		targetPitch = DEFAULT_PITCH
		returningToDefault = false
		freeLookBlend = 0
	end

	return handle
end

return CameraFreeLook
