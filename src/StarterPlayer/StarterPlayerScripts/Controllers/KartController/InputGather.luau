--!strict
--@title: InputGather
--@author: wharkk
--@date: 04/28/26
--[[@description:
	Reads UserInputService into the kart Input struct. Keyboard only
	for the demo: WASD or arrows for steer/throttle/brake, Space or
	LeftShift for drift hop, U for unstuck, keys 1/2 for coin delta (-1 / +1).

	startListening() wires UIS once. snapshot() returns the current
	input state on demand. coinDeltaCallback is called with -1 or +1
	on the coin keys.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterGui = game:GetService("StarterGui")
local UserInputService = game:GetService("UserInputService")

local Types = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Kart"):WaitForChild("Types"))
local RuntimeToggles = require(script.Parent:WaitForChild("RuntimeToggles"))

local InputGather = {}

local steerLeft = false
local steerRight = false
local throttle = false
local brake = false
local drift = false
local driftSteer = 0

local UNSTUCK_KEY = Enum.KeyCode.V

InputGather.coinDeltaCallback = nil :: ((number) -> ())?
InputGather.unstuckCallback = nil :: (() -> ())?

local function isSteerLeft(kc: Enum.KeyCode): boolean
	return kc == Enum.KeyCode.A or kc == Enum.KeyCode.Left
end
local function isSteerRight(kc: Enum.KeyCode): boolean
	return kc == Enum.KeyCode.D or kc == Enum.KeyCode.Right
end
local function isThrottle(kc: Enum.KeyCode): boolean
	return kc == Enum.KeyCode.W or kc == Enum.KeyCode.Up
end
local function isBrake(kc: Enum.KeyCode): boolean
	return kc == Enum.KeyCode.S or kc == Enum.KeyCode.Down
end
local function isDrift(kc: Enum.KeyCode): boolean
	return kc == Enum.KeyCode.Space or kc == Enum.KeyCode.LeftShift
end

local function fireCoin(delta: number)
	local cb = InputGather.coinDeltaCallback
	if cb then cb(delta) end
end

local function fireUnstuck()
	local cb = InputGather.unstuckCallback
	if cb then cb() end
end

function InputGather.startListening()
	UserInputService.InputBegan:Connect(function(input, gpe)
		if gpe then return end
		local kc = input.KeyCode
		if isSteerLeft(kc) then
			steerLeft = true
			if drift then driftSteer = -1 end
		elseif isSteerRight(kc) then
			steerRight = true
			if drift then driftSteer = 1 end
		elseif isThrottle(kc) then throttle = true
		elseif isBrake(kc) then brake = true
		elseif isDrift(kc) then
			drift = true
			driftSteer = 0
			if steerLeft then driftSteer = driftSteer - 1 end
			if steerRight then driftSteer = driftSteer + 1 end
		elseif kc == UNSTUCK_KEY then fireUnstuck()
		elseif kc == Enum.KeyCode.One then fireCoin(-1)
		elseif kc == Enum.KeyCode.Two then fireCoin(1)
		elseif kc == Enum.KeyCode.F2 then
			-- Start a timed freeze. Auto-unfreezes after FreezeDurationFrames
			-- frames; logs per-frame body/state/snap positions during the
			-- window. The freeze start uses nil snapshots — OwnKartView's
			-- next tick will populate position info via tickFreeze.
			if not RuntimeToggles.FreezeClient then
				RuntimeToggles.beginFreeze(nil, nil, nil)
				pcall(function()
					StarterGui:SetCore("SendNotification", {
						Title = "Client FROZEN",
						Text = string.format("Frozen for %d frames (~%dms). Check output console.",
							RuntimeToggles.FreezeDurationFrames,
							math.floor(RuntimeToggles.FreezeDurationFrames * 1000 / 60)),
						Duration = 2,
					})
				end)
			end
		end
	end)

	UserInputService.InputEnded:Connect(function(input, _)
		local kc = input.KeyCode
		if isSteerLeft(kc) then steerLeft = false
		elseif isSteerRight(kc) then steerRight = false
		elseif isThrottle(kc) then throttle = false
		elseif isBrake(kc) then brake = false
		elseif isDrift(kc) then drift = false
		end
	end)
end

function InputGather.snapshot(): Types.Input
	local steer
	if drift then
		steer = driftSteer
	else
		steer = 0
		if steerLeft then steer = steer - 1 end
		if steerRight then steer = steer + 1 end
	end
	return {
		tick = 0,
		steer = steer,
		throttle = throttle,
		brake = brake,
		drift = drift,
	}
end

return InputGather
