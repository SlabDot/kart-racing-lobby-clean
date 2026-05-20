-- Drill input: keyboard fallback + custom on-screen TouchGui buttons.
--
-- Why we override at all: Roblox's default PlayerModule.VehicleController
-- normally drives seat.Throttle/Steer from WASD/gamepad/touch automatically,
-- but it fails to engage when we force-seat players via server-side :Sit.
-- So we read input on the client and write the seat properties directly.
--
-- Only writes when keyboard OR TouchGui is actively providing input (or did
-- so the previous frame, to flush a release back to 0). When nothing of ours
-- is contributing, PlayerModule's gamepad input still wins.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Platform = require(ReplicatedStorage.Shared.Util.Platform)

local DrillInput = {}

-- Persistent state of the on-screen TouchGui buttons.
local touchThrottle = 0
local touchSteer = 0

local currentSeat
local lastWriteThrottle = 0
local lastWriteSteer = 0
local touchGui  -- ScreenGui reference, toggled visible only when in a drill

local function isDrillSeat(seat)
	if not seat or not seat:IsA("VehicleSeat") then return false end
	local model = seat:FindFirstAncestorWhichIsA("Model")
	return model ~= nil and string.find(model.Name, "DrillVehicle") ~= nil
end

local function readKeyboardThrottle()
	local up = UserInputService:IsKeyDown(Enum.KeyCode.W) or UserInputService:IsKeyDown(Enum.KeyCode.Up)
	local down = UserInputService:IsKeyDown(Enum.KeyCode.S) or UserInputService:IsKeyDown(Enum.KeyCode.Down)
	return (up and 1 or 0) + (down and -1 or 0)
end

local function readKeyboardSteer()
	local left = UserInputService:IsKeyDown(Enum.KeyCode.A) or UserInputService:IsKeyDown(Enum.KeyCode.Left)
	local right = UserInputService:IsKeyDown(Enum.KeyCode.D) or UserInputService:IsKeyDown(Enum.KeyCode.Right)
	return (right and 1 or 0) + (left and -1 or 0)
end

-- Hooks a GuiButton so that holding it sets `value` on the appropriate axis
-- and releasing it (mouse up OR finger leaving the button) clears it.
local function hookHoldButton(button, axis, value)
	if not button then return end

	local function set(v)
		if axis == "throttle" then touchThrottle = v
		else touchSteer = v end
	end

	button.MouseButton1Down:Connect(function() set(value) end)
	button.MouseButton1Up:Connect(function() set(0) end)
	button.MouseLeave:Connect(function() set(0) end)
	-- Touch-specific: InputEnded covers cases where the finger lifts off the
	-- screen without ever firing MouseButton1Up.
	button.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.Touch
			or input.UserInputType == Enum.UserInputType.MouseButton1 then
			set(0)
		end
	end)
end

local function wireTouchGui(playerGui)
	local sg = playerGui:WaitForChild("TouchGui", 30)
	if not sg then
		warn("[DrillInput] TouchGui missing from PlayerGui")
		return
	end
	touchGui = sg
	sg.Enabled = false  -- hidden until the player sits in a drill

	-- Touch-only device check: if this client isn't a touchscreen, don't even
	-- wire the buttons. PC mouse users + console gamepad users never see this.
	if not Platform.IsMobile() then return end

	local arrows = sg:WaitForChild("ArrowContainer", 10)
	local controls = sg:WaitForChild("Controls", 10)
	if not arrows or not controls then
		warn("[DrillInput] TouchGui missing ArrowContainer or Controls")
		return
	end

	hookHoldButton(arrows:FindFirstChild("LeftArrow"), "steer", -1)
	hookHoldButton(arrows:FindFirstChild("RightArrow"), "steer", 1)
	hookHoldButton(controls:FindFirstChild("GasButton"), "throttle", 1)
	hookHoldButton(controls:FindFirstChild("BrakeButton"), "throttle", -1)
end

function DrillInput.Init() end

function DrillInput.Start()
	local player = Players.LocalPlayer
	local playerGui = player:WaitForChild("PlayerGui")
	task.spawn(wireTouchGui, playerGui)

	RunService.Heartbeat:Connect(function()
		local char = player.Character
		local humanoid = char and char:FindFirstChildOfClass("Humanoid")
		local seatPart = humanoid and humanoid.SeatPart

		if isDrillSeat(seatPart) then
			if seatPart ~= currentSeat then
				currentSeat = seatPart
				lastWriteThrottle = 0
				lastWriteSteer = 0
				print("[DrillInput] Tracking", seatPart:GetFullName())
			end
			if touchGui and Platform.IsMobile() and not touchGui.Enabled then
				touchGui.Enabled = true
			end

			-- Combine keyboard + TouchGui. Whichever is non-zero wins; if both
			-- contribute, sum and clamp.
			local kbT = readKeyboardThrottle()
			local kbS = readKeyboardSteer()
			local t = math.clamp(kbT + touchThrottle, -1, 1)
			local s = math.clamp(kbS + touchSteer, -1, 1)

			-- Only stomp seat.Throttle/Steer when *our* inputs contribute, so
			-- gamepad input through PlayerModule still works untouched.
			if t ~= 0 or lastWriteThrottle ~= 0 then
				seatPart.Throttle = t
				lastWriteThrottle = t
			end
			if s ~= 0 or lastWriteSteer ~= 0 then
				seatPart.Steer = s
				lastWriteSteer = s
			end
		else
			if currentSeat then
				currentSeat = nil
				lastWriteThrottle = 0
				lastWriteSteer = 0
			end
			if touchGui and touchGui.Enabled then touchGui.Enabled = false end
		end
	end)
end

return DrillInput
