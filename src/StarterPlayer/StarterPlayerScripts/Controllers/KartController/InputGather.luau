--!strict
--@title: InputGather
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--@date: 06/03/26
--[[@description:
	Reads UserInputService into the kart Input struct. Keyboard only
	for the demo: WASD or arrows for steer/throttle/brake, Shift for drift hop,
	Space to slow (soft corner lift-off), U for unstuck, keys 1/2 for coin (-1/+1).

	startListening() wires UIS once. snapshot() returns the current
	input state on demand. coinDeltaCallback is called with -1 or +1
	on the coin keys.

	input.steer is always the raw -1/0/+1 from currently-held arrow /
	A-D keys. The sim layer (Tick.run) reads input.steer at the rising
	edge of input.drift to lock state.driftDir for Mario-Kart-style
	drift; the live input.steer during a held drift modulates the arc
	width (tighten / widen / straighten) without flipping drift
	direction. This module no longer snaps the value at drift press.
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

-- Touch / on-screen input source, merged into snapshot() on top of the keyboard.
-- The mobile HUD (MobileHud controller) writes these fields; when `active` is
-- false this whole block is ignored, so keyboard-only play is unaffected. Kept
-- as plain public state (no require back into the HUD) to avoid a cycle.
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

-- Race start-line gate. RoundService freezes karts before GO via the
-- KartDriveEnable remote (wired in KartController:Init). While false the kart is
-- held on the line but can still charge a Mario-Kart rocket start: we force the
-- handbrake (slow) on so brake-priority pins the kart at 0, zero the steer, but
-- let THROTTLE (W) pass through. Holding W against the forced brake is a burnout
-- that winds up state.revCharge. At GO driveEnabled flips true: the forced brake
-- releases, and a player still holding W gets the falling-edge launch (the kick +
-- boost in Tick.luau) sized by how long they revved. Server also drops this
-- driver's pose stream while locked, so nobody rolls off the line early.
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
	-- Drift / handbrake is on Shift (the big slide button). Space is the soft
	-- "slow" modifier — polled in snapshot. (Swapped from the earlier Space-drift /
	-- Shift-slow layout per request.)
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

-- Public trigger so on-screen buttons (MobileHud) can fire the same unstuck
-- path as the V key without re-implementing the remote wiring.
function InputGather.requestUnstuck()
	fireUnstuck()
end

-- Look-behind (rear-view camera) is a purely visual, driver-side peek read by
-- KartCamera each render frame -- it is NOT part of the simmed Input struct, so
-- it lives here as a poll rather than a field on snapshot(). Bound to Ctrl. The
-- touch field lets the mobile HUD wire a rear-view button without a require cycle.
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
		-- Diagnostic logging for the debug-toggle keys. Logged BEFORE the
		-- gpe early-return so we can see when Roblox is silently dropping
		-- them (chat focused, another UI swallowed it, etc).
		if kc == Enum.KeyCode.P
			or kc == Enum.KeyCode.F7
			or kc == Enum.KeyCode.F3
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
			-- Toggle the kart hitbox visualization. Each kart has a
			-- transparent _hitboxViz part welded to its Body (created
			-- in Spawn.luau); flipping this attribute makes the part
			-- visible on every kart you can see (own + remote).
			-- ForceField material green box = the actual contact OBB
			-- the integrator uses for kart-vs-kart collision.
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
			-- Toggle the Ground-Y debug panel in DebugHUD. Shows raw vs.
			-- smoothed resting Y, filter err and tau used this tick, and
			-- kart Y itself — useful when tuning the integrator's low-pass
			-- against a bumpy mesh road. Bound to P (not F5/F7) because
			-- Studio reserves F5 for Play and laptops often map F-keys to
			-- media controls behind a Fn-lock that swallows the keypress.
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
		elseif kc == Enum.KeyCode.F3 then
			-- Toggle the kart debug viz (3D arrows + classified contact spheres).
			-- Same workspace attribute OwnKartView's render bind reads via
			-- DebugFlags.read("Viz"); flipping it here makes the viz visible
			-- in-game without command-bar access.
			local now = workspace:GetAttribute("Kart_Viz") == true
			workspace:SetAttribute("Kart_Viz", not now)
			pcall(function()
				StarterGui:SetCore("SendNotification", {
					Title = "Kart debug viz",
					Text = if not now then "ON (F3 to toggle)" else "OFF",
					Duration = 2,
				})
			end)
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
	-- Start-line freeze with rocket-start charging: handbrake forced on (slow) so
	-- the kart stays pinned at 0, steer zeroed so it can't rotate off the line, but
	-- throttle is read live so holding W winds up the burnout rev (Tick.luau). At GO
	-- driveEnabled flips and the falling edge of the forced brake launches a player
	-- who kept W held. drift/brake suppressed so no hop or reverse pre-GO.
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
	-- Re-poll the simple keys via UIS:IsKeyDown each snapshot. The
	-- InputBegan/InputEnded events fire reliably in isolation, but with
	-- 3-4 keys held simultaneously (e.g. Shift+W+A+S) cheap keyboards
	-- and OS focus-loss can drop individual events. The most painful
	-- symptom: hold A, tap+release S → InputEnded for S never arrives,
	-- so `brake` stays "true" forever. Polling IsKeyDown each tick
	-- forces module state to match what the OS *currently* reports the
	-- key state to be — no missed events can leave anything stuck.
	steerLeft = UserInputService:IsKeyDown(Enum.KeyCode.A)
		or UserInputService:IsKeyDown(Enum.KeyCode.Left)
	steerRight = UserInputService:IsKeyDown(Enum.KeyCode.D)
		or UserInputService:IsKeyDown(Enum.KeyCode.Right)
	throttle = UserInputService:IsKeyDown(Enum.KeyCode.W)
		or UserInputService:IsKeyDown(Enum.KeyCode.Up)
	brake = UserInputService:IsKeyDown(Enum.KeyCode.S)
		or UserInputService:IsKeyDown(Enum.KeyCode.Down)
	-- Space = brake ("frana"), priority over throttle (see Integrator): held, it
	-- stops the kart and holds it. Holding it together with W (gas) at a standstill
	-- is a burnout. Field is `slow` for back-compat. Polled like the other held keys.
	local slow = UserInputService:IsKeyDown(Enum.KeyCode.Space)
	-- drift (Shift) is ALSO polled via IsKeyDown, not just the InputBegan
	-- event. When the player has Roblox shift-lock enabled, pressing Shift
	-- arrives with gameProcessedEvent=true and the InputBegan handler bails
	-- at the `if gpe then return end` guard before `drift = true` ever runs,
	-- so event-only drift silently never fired for shift-lock users.
	-- IsKeyDown reports the raw physical key state regardless of shift-lock,
	-- so polling it here makes drift work for everyone (and, like the other
	-- keys, self-heals any dropped InputEnded release).
	drift = UserInputService:IsKeyDown(Enum.KeyCode.LeftShift)
		or UserInputService:IsKeyDown(Enum.KeyCode.RightShift)

	local steer = 0
	if steerLeft then steer = steer - 1 end
	if steerRight then steer = steer + 1 end

	-- Merge the on-screen touch source on top of the keyboard. No-op unless the
	-- mobile HUD set touch.active, so PC play is byte-for-byte unchanged.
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
