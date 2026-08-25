--!strict
--@title: CameraFreeLook
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Free-look orbit for KartCamera: right-mouse-drag on desktop, one-finger drag on touch, RIGHT STICK
	on a controller (deflection is the hold; it recentres when you let go). Pure
	transform module: step(dt) advances state, applyOffset() returns the orbited position; it
	never touches the Camera object.

	The same drag serves both views, through two different calls. A chase lens ORBITS -- applyOffset
	swings the camera around the kart and it keeps looking at it. A first-person lens cannot move at
	all (it is bolted to the driver's head), so it TURNS instead: rotate() takes the view direction
	through the identical yaw/pitch, which is the same rotation orbiting works out to. WindowFocusReleased is treated as a synthetic mouse-up so the
	camera doesn't latch on when alt-tabbing mid-drag.

	Touch drags are ignored when gameProcessedEvent is set, which is how a finger on MobileHud's
	steer/gas/drift buttons drives instead of orbiting -- those buttons sink their own touches.
]]

local UserInputService = game:GetService("UserInputService")

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Kart = Shared:WaitForChild("Kart")
local MathUtil = require(Kart:WaitForChild("Util"):WaitForChild("MathUtil"))

local CameraFreeLook = {}

local TUNE = table.freeze({
	SENSITIVITY = 0.003,
	-- Higher than the mouse: a thumb swipe covers far fewer pixels than a mouse drag, and looking
	-- behind has to be reachable in one swipe rather than three.
	TOUCH_SENSITIVITY = 0.005,
	-- RADIANS PER SECOND at full deflection, not per event: a stick reports a POSITION where a mouse
	-- reports a movement, so it is integrated in step() instead of being orbited per InputChanged.
	-- ~2.6 rad/s puts a full turn behind you in a bit over a second of held stick.
	PAD_SENSITIVITY = 2.6,
	PAD_DEADZONE = 0.2,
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
	step: (dt: number, returnSpeed: number?) -> (),
	applyOffset: (cameraPos: Vector3, focusPos: Vector3, rightDir: Vector3) -> Vector3,
	rotate: (dir: Vector3, rightDir: Vector3) -> Vector3,
	blend: () -> number,
	detach: () -> (),
}

local alpha = MathUtil.expAlpha

local function normalizeAngle(angle: number): number
	return MathUtil.shortestArcDelta(angle, 0)
end

function CameraFreeLook.attach(): Handle
	local isLookHeld = false
	-- The specific finger that started the orbit. Latched so a second finger (holding gas, tapping an
	-- ability) neither hijacks the drag nor ends it on ITS lift.
	local touchInput: InputObject? = nil
	-- Right-stick deflection, held between events. There is no button to hold here, so DEFLECTION is
	-- the hold: pushing the stick engages free-look, letting it centre releases it back to default.
	local padLook = Vector2.zero
	local mouseCaptured = false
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
	local gamepadLostConn: RBXScriptConnection? = nil
	local focusReleasedConn: RBXScriptConnection? = nil

	-- Release ONLY our own lock, and always back to a movable mode. savedMouseBehavior is sanitized on
	-- capture to never be a Lock* state, so a prior leak can't be re-applied here (which would otherwise
	-- permanently stick the cursor).
	local function restoreMouseBehavior()
		if not mouseCaptured then return end
		mouseCaptured = false
		if UserInputService.MouseBehavior == Enum.MouseBehavior.LockCurrentPosition then
			UserInputService.MouseBehavior = savedMouseBehavior or Enum.MouseBehavior.Default
		end
		savedMouseBehavior = nil
	end

	-- captureMouse only for the mouse path: a touch drag must not lock a cursor it never took.
	local function setLookHeld(held: boolean, captureMouse: boolean)
		if isLookHeld == held then return end

		isLookHeld = held
		returningToDefault = not held

		if held then
			targetYaw = currentYaw
			targetPitch = currentPitch
			if not captureMouse then
				return
			end
			mouseCaptured = true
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

	local function orbit(delta: Vector3, sensitivity: number)
		targetYaw = normalizeAngle(targetYaw - delta.X * sensitivity)
		targetPitch = math.clamp(targetPitch + delta.Y * sensitivity, TUNE.MIN_PITCH, TUNE.MAX_PITCH)
	end

	inputBeganConn = UserInputService.InputBegan:Connect(function(input, gameProcessedEvent)
		if gameProcessedEvent then return end
		if input.UserInputType == Enum.UserInputType.MouseButton2 then
			setLookHeld(true, true)
		elseif input.UserInputType == Enum.UserInputType.Touch and touchInput == nil then
			touchInput = input
			setLookHeld(true, false)
		end
	end)

	inputEndedConn = UserInputService.InputEnded:Connect(function(input, _gameProcessedEvent)
		if input.UserInputType == Enum.UserInputType.MouseButton2 then
			setLookHeld(false, false)
		elseif touchInput ~= nil and input == touchInput then
			touchInput = nil
			setLookHeld(false, false)
		end
	end)

	inputChangedConn = UserInputService.InputChanged:Connect(function(input, _gameProcessedEvent)
		-- Handled BEFORE the isLookHeld guard, unlike the mouse and touch paths: those are only ever
		-- read while an already-held button/finger is dragging, but the stick is what DOES the holding —
		-- gate it on isLookHeld and free-look could never engage from a controller at all.
		if input.KeyCode == Enum.KeyCode.Thumbstick2 then
			local v = Vector2.new(input.Position.X, input.Position.Y)
			padLook = if v.Magnitude > TUNE.PAD_DEADZONE then v else Vector2.zero
			-- captureMouse false: there is no cursor involved, and locking one would strand it.
			setLookHeld(padLook ~= Vector2.zero, false)
			return
		end
		if not isLookHeld then return end
		if input.UserInputType == Enum.UserInputType.MouseMovement then
			orbit(input.Delta, TUNE.SENSITIVITY)
		elseif touchInput ~= nil and input == touchInput then
			orbit(input.Delta, TUNE.TOUCH_SENSITIVITY)
		end
	end)

	focusReleasedConn = UserInputService.WindowFocusReleased:Connect(function()
		touchInput = nil
		padLook = Vector2.zero
		setLookHeld(false, false)
	end)
	-- A pad unplugged mid-look never sends a centring frame, which would spin the camera forever.
	gamepadLostConn = UserInputService.GamepadDisconnected:Connect(function()
		padLook = Vector2.zero
		setLookHeld(false, false)
	end)

	local handle = {} :: Handle

	-- returnSpeed is the player's Settings > Video camera speed: it only divides the RECENTRE tau, never
	-- the drag response, so a fast setting snaps back behind the kart without making the drag itself jumpy.
	function handle.step(dt: number, returnSpeed: number?)
		-- Integrated per frame, not per event: a held stick sends no further InputChanged once it stops
		-- moving, so orbiting on the event alone would nudge once and stop dead.
		if padLook ~= Vector2.zero then
			-- Signs match the mouse: pushing right looks right, pushing up looks up. Stick Y is +1 UP
			-- while a mouse drag upward is a NEGATIVE delta, hence the flip on Y only.
			orbit(Vector3.new(padLook.X, -padLook.Y, 0), TUNE.PAD_SENSITIVITY * dt)
		end
		local tau = if isLookHeld
			then TUNE.RESPONSE_TAU
			else TUNE.RETURN_TAU / math.max(returnSpeed or 1, 0.1)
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

		local blendTarget = if isLookHeld or returningToDefault then 1 else 0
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

	-- The look direction under the same drag, for a lens that has nowhere to orbit to. Composed in the
	-- order applyOffset uses -- yaw about world Y, then pitch about the YAWED right -- so a drag reads
	-- identically whichever view it happens in, and switching views mid-drag doesn't jump.
	function handle.rotate(dir: Vector3, rightDir: Vector3): Vector3
		if freeLookBlend <= 0 then
			return dir
		end
		local yawRotation = CFrame.fromAxisAngle(Vector3.yAxis, currentYaw)
		local yawedRight = yawRotation:VectorToWorldSpace(rightDir)
		local pitchRotation = CFrame.fromAxisAngle(yawedRight, -currentPitch)
		return pitchRotation:VectorToWorldSpace(yawRotation:VectorToWorldSpace(dir))
	end

	function handle.blend(): number
		return freeLookBlend
	end

	function handle.detach()
		touchInput = nil
		padLook = Vector2.zero
		setLookHeld(false, false)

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
		if gamepadLostConn then
			gamepadLostConn:Disconnect()
			gamepadLostConn = nil
		end

		restoreMouseBehavior()
		-- Hard guarantee: free-look is tearing down (kart despawn / transition to match/training/lobby), so
		-- the cursor must never be left in our lock mode — otherwise a mid-drag transition freezes the mouse.
		if UserInputService.MouseBehavior == Enum.MouseBehavior.LockCurrentPosition then
			UserInputService.MouseBehavior = Enum.MouseBehavior.Default
		end

		isLookHeld = false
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
