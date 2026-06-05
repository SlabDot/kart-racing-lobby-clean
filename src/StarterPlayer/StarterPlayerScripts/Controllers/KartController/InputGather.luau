--!strict
--@title: InputGather
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Reads UserInputService into the kart Input struct: WASD/arrows for
	steer/throttle/brake, Shift for drift, Space to slow, V for unstuck, 1/2 for coin.
	startListening() wires UIS once; snapshot() returns current input on demand.
	input.steer stays the raw -1/0/+1; the sim locks driftDir at the drift rising edge.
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

local UNSTUCK_KEY = Enum.KeyCode.V

-- Touch source merged into snapshot() on top of the keyboard; MobileHud writes
-- these. Ignored unless `active`. Plain public state (no require back) to avoid a cycle.
InputGather.touch = {
	active = false,
	steer = 0, -- -1 / 0 / +1
	throttle = false,
	brake = false,
	drift = false,
	slow = false,
}

InputGather.coinDeltaCallback = nil :: ((number) -> ())?
InputGather.unstuckCallback = nil :: (() -> ())?

-- Race start-line gate (RoundService via KartDriveEnable). While false the kart is
-- pinned: forced handbrake at 0, steer zeroed, but THROTTLE passes through so holding
-- W is a burnout winding up state.revCharge. At GO the forced brake releases and the
-- falling edge launches a held-W player (kick + boost in Tick.luau) sized by rev time.
InputGather.driveEnabled = true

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
	-- Drift/handbrake on Shift; Space is the soft "slow" modifier (polled in snapshot).
	return kc == Enum.KeyCode.LeftShift or kc == Enum.KeyCode.RightShift
end

local function fireCoin(delta: number)
	local cb = InputGather.coinDeltaCallback
	if cb then cb(delta) end
end

local function fireUnstuck()
	local cb = InputGather.unstuckCallback
	if cb then cb() end
end

-- Lets MobileHud buttons fire the same unstuck path as the V key.
function InputGather.requestUnstuck()
	fireUnstuck()
end

-- Look-behind is a visual driver-side peek read by KartCamera, NOT part of the
-- simmed Input struct, so it polls here rather than living on snapshot(). Bound to Ctrl.
InputGather.touch.lookBehind = false
function InputGather.isLookBehindHeld(): boolean
	return UserInputService:IsKeyDown(Enum.KeyCode.LeftControl)
		or UserInputService:IsKeyDown(Enum.KeyCode.RightControl)
		or (InputGather.touch.active and InputGather.touch.lookBehind == true)
end

function InputGather.startListening()
	print("[KartDebug] InputGather.startListening() -- key listener attached")
	UserInputService.InputBegan:Connect(function(input, gpe)
		local kc = input.KeyCode
		-- Log debug-toggle keys BEFORE the gpe early-return so we can see when
		-- Roblox silently drops them (chat focused, another UI swallowed it).
		if kc == Enum.KeyCode.P
			or kc == Enum.KeyCode.F7
			or kc == Enum.KeyCode.X
			or kc == Enum.KeyCode.F2
		then
			print(string.format("[KartDebug] InputBegan kc=%s gpe=%s",
				tostring(kc), tostring(gpe)))
		end
		if gpe then return end
		if isSteerLeft(kc) then steerLeft = true
		elseif isSteerRight(kc) then steerRight = true
		elseif isThrottle(kc) then throttle = true
		elseif isBrake(kc) then brake = true
		elseif isDrift(kc) then drift = true
		elseif kc == UNSTUCK_KEY then fireUnstuck()
		elseif kc == Enum.KeyCode.One then fireCoin(-1)
		elseif kc == Enum.KeyCode.Two then fireCoin(1)
		elseif kc == Enum.KeyCode.H then
			-- Toggle the welded _hitboxViz part on every visible kart. The green
			-- ForceField box is the contact OBB the integrator uses for kart-vs-kart.
			local now = workspace:GetAttribute("Kart_HitboxViz") == true
			local nextVal = not now
			workspace:SetAttribute("Kart_HitboxViz", nextVal)
			print(string.format("[KartDebug] H pressed -- Hitbox viz %s",
				if nextVal then "ON" else "OFF"))
			pcall(function()
				StarterGui:SetCore("SendNotification", {
					Title = "Kart hitbox viz",
					Text = if nextVal then "ON (H to toggle)" else "OFF",
					Duration = 2,
				})
			end)
		elseif kc == Enum.KeyCode.P then
			-- Toggle the Ground-Y debug panel. Bound to P, not F-keys, which Studio/
			-- laptops often swallow behind Play or an Fn-lock.
			local now = workspace:GetAttribute("Kart_GroundY") == true
			local nextVal = not now
			workspace:SetAttribute("Kart_GroundY", nextVal)
			print(string.format("[KartDebug] P pressed -- Ground-Y debug %s (workspace.Kart_GroundY=%s)",
				if nextVal then "ON" else "OFF",
				tostring(nextVal)))
			pcall(function()
				StarterGui:SetCore("SendNotification", {
					Title = "Ground-Y debug",
					Text = if nextVal then "ON (P to toggle)" else "OFF",
					Duration = 2,
				})
			end)
		elseif kc == Enum.KeyCode.X then
			-- Toggle the kart debug viz (3D arrows + contact spheres) via Kart_Viz.
			local now = workspace:GetAttribute("Kart_Viz") == true
			local nextOn = not now
			workspace:SetAttribute("Kart_Viz", nextOn)
			-- Also open/close the Stats panel so X is a single debug-on key. Lazy
			-- require (cached) so InputGather doesn't hard-depend on MenuManager.
			pcall(function()
				local MenuManager = require(script.Parent.Parent:WaitForChild("MenuManager"))
				if nextOn then
					MenuManager.open("Stats")
				else
					MenuManager.close("Stats")
				end
			end)
			pcall(function()
				StarterGui:SetCore("SendNotification", {
					Title = "Kart debug viz",
					Text = if nextOn then "ON (X to toggle)" else "OFF",
					Duration = 2,
				})
			end)
		elseif kc == Enum.KeyCode.F2 then
			-- Start a timed freeze; OwnKartView's next tick populates positions via tickFreeze.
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
	-- Start-line freeze (see driveEnabled): handbrake forced on, steer zeroed, but
	-- throttle read live so W winds the rocket-start rev; drift/brake suppressed.
	if not InputGather.driveEnabled then
		local throttleHeld = UserInputService:IsKeyDown(Enum.KeyCode.W)
			or UserInputService:IsKeyDown(Enum.KeyCode.Up)
			or (InputGather.touch.active and InputGather.touch.throttle)
		return {
			tick = 0,
			steer = 0,
			throttle = throttleHeld,
			brake = false,
			drift = false,
			slow = true,
		}
	end
	-- Re-poll held keys via IsKeyDown each snapshot: with several keys down, cheap
	-- keyboards / focus-loss can drop an InputEnded and leave a key stuck true forever.
	-- Polling forces module state to match what the OS currently reports.
	steerLeft = UserInputService:IsKeyDown(Enum.KeyCode.A)
		or UserInputService:IsKeyDown(Enum.KeyCode.Left)
	steerRight = UserInputService:IsKeyDown(Enum.KeyCode.D)
		or UserInputService:IsKeyDown(Enum.KeyCode.Right)
	throttle = UserInputService:IsKeyDown(Enum.KeyCode.W)
		or UserInputService:IsKeyDown(Enum.KeyCode.Up)
	brake = UserInputService:IsKeyDown(Enum.KeyCode.S)
		or UserInputService:IsKeyDown(Enum.KeyCode.Down)
	-- Space = brake, priority over throttle (see Integrator); held with W at a
	-- standstill is a burnout. Field is `slow` for back-compat.
	local slow = UserInputService:IsKeyDown(Enum.KeyCode.Space)
	-- drift (Shift) is ALSO polled, not event-only: with shift-lock, Shift arrives
	-- gameProcessed=true and the InputBegan handler bails before drift=true. IsKeyDown
	-- reports the raw key regardless, so polling makes drift work for shift-lock users.
	drift = UserInputService:IsKeyDown(Enum.KeyCode.LeftShift)
		or UserInputService:IsKeyDown(Enum.KeyCode.RightShift)

	local steer = 0
	if steerLeft then steer = steer - 1 end
	if steerRight then steer = steer + 1 end

	-- Merge the touch source on top of the keyboard; no-op unless touch.active.
	local t = InputGather.touch
	if t.active then
		steer = math.clamp(steer + t.steer, -1, 1)
		throttle = throttle or t.throttle
		brake = brake or t.brake
		drift = drift or t.drift
		slow = slow or t.slow
	end

	return {
		tick = 0,
		steer = steer,
		throttle = throttle,
		brake = brake,
		drift = drift,
		slow = slow,
	}
end

return InputGather
