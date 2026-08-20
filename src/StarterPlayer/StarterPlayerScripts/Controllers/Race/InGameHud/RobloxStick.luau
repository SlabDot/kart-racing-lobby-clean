--!strict
--@title: InGameHud.RobloxStick
--[[@description:
	Drives the kart off ROBLOX's own touch thumbstick instead of our authored one, for the staff
	MobileAssist scheme "roblox". The PlayerModule already ships a dynamic stick that appears under
	whichever thumb lands first and is the control every Roblox player has muscle memory for, so this
	borrows it: TouchControls leaves the default controls enabled, hides our joystick, and we poll the
	move vector each frame into InputGather.touch exactly as the authored stick writes it.

	The move vector is a WALK intent, so it arrives as (x, 0, -forward); the kart only wants a steer
	axis and the two pedals out of it, mapped through the same angular cone the authored stick uses.

	CAVEAT worth knowing before judging the mode: the driver is a SEATED humanoid, and Roblox decides
	on its own whether to draw touch controls for one. If the stick never appears on a device, that is
	the PlayerModule declining, not this module failing -- the authored "custom" scheme is the fallback.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local InputGather = Import("InputGather")

local RobloxStick = {}

local player = Players.LocalPlayer

-- Same shape as Joystick's pedal cone: past the centre band and above a downward cone is throttle, so
-- a thumb swept sideways for a corner keeps the gas.
local PEDAL_ENGAGE = 0.22
local THROTTLE_CONE = 0.35
local THROTTLE_CONE_HELD = 0.55
local BRAKE_ON = -0.45

local controlsCache: any = nil
local conn: RBXScriptConnection? = nil
-- Does this stick own the pedals too? False when the steer mode keeps authored Gas / Brake buttons --
-- writing the pedals anyway would overwrite whatever the player is holding, every frame.
local twoAxis = false

local function getControls(): any
	if controlsCache then
		return controlsCache
	end
	local ps = player:FindFirstChild("PlayerScripts")
	local pm = ps and ps:FindFirstChild("PlayerModule")
	if not pm then
		return nil
	end
	local ok, module = pcall(require, pm)
	if not ok then
		return nil
	end
	local ok2, controls = pcall(function()
		return module:GetControls()
	end)
	controlsCache = ok2 and controls or nil
	return controlsCache
end

local function step()
	local controls = getControls()
	local t = InputGather.touch
	local mv: Vector3? = nil
	if controls then
		local ok, v = pcall(function()
			return controls:GetMoveVector()
		end)
		if ok and typeof(v) == "Vector3" then
			mv = v
		end
	end
	if not mv then
		t.steer = 0
		if twoAxis then
			t.throttle, t.brake = false, false
		end
		return
	end
	local x = math.clamp(mv.X, -1, 1)
	local y = math.clamp(-mv.Z, -1, 1) -- walk-forward is -Z; the kart wants +up
	local mag = math.min(math.sqrt(x * x + y * y), 1)
	t.steer = x
	if not twoAxis then
		return
	end
	if mag < PEDAL_ENGAGE then
		t.throttle, t.brake = false, false
	elseif y <= BRAKE_ON then
		t.throttle, t.brake = false, true
	else
		local cone = if t.throttle then THROTTLE_CONE_HELD else THROTTLE_CONE
		t.throttle, t.brake = y >= -mag * cone, false
	end
end

function RobloxStick.setActive(on: boolean, pedals: boolean?)
	twoAxis = on and pedals == true
	-- The thumb never leaves the stick here either, so the button pad's lift-off grace would only delay
	-- every slow-down (see InputGather.TOUCH_THROTTLE_GRACE).
	InputGather.touch.stickPedals = twoAxis
	if on == (conn ~= nil) then
		return
	end
	if on then
		conn = RunService.RenderStepped:Connect(step)
	else
		if conn then
			conn:Disconnect()
			conn = nil
		end
		local t = InputGather.touch
		t.steer, t.throttle, t.brake = 0, false, false
	end
end

return RobloxStick
